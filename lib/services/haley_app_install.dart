// Install an app file the owner picked or named (#2367): one clear yes that names the app, its
// version and where the file is, then her shell where it is connected, else Android's own installer.
// Haley never offers this for a file by herself. An install cannot be undone, and she says so before.
import 'package:flutter/services.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'haley_questions.dart';
import 'haley_shell.dart';

typedef AppFile = ({String label, String version, String path});

abstract final class HaleyAppInstall {
  static const _files = MethodChannel('haley/files');
  static const switchKey = 'haley_install_apps';

  static Future<T?> _ask<T>(String method, [Object? arguments]) async {
    try {
      return await _files.invokeMethod<T>(method, arguments);
    } on Object {
      return null;
    }
  }

  /// The app in [path], or why she cannot ask about it.
  static Future<({AppFile? app, String? no})> look(String path) async {
    if ((await SharedPreferences.getInstance()).getBool(switchKey) == false) {
      return (app: null, no: 'Installing app files is turned off. Say "turn on installing app files" and ask again.');
    }
    if ((await _ask<Map<Object?, Object?>>('access'))?['locked'] == true) return (app: null, no: 'Unlock your phone, then ask me again.');
    final m = await _ask<Map<Object?, Object?>>('apkInfo', {'path': path});
    if (m == null) return (app: null, no: 'I cannot read an app in ${path.split('/').last}. Pick the file in Files, or check its name. Nothing was installed.');
    return (app: (label: '${m['label']}', version: '${m['version']}', path: '${m['path'] ?? path}'), no: null);
  }

  static String question(AppFile app, String where) => 'Install ${app.label}, version ${app.version}, from $where? An install cannot be undone.';

  /// After the owner's yes.
  static Future<String> install(AppFile app, {Future<String?> Function(String command)? shell}) async {
    if ((await _ask<Map<Object?, Object?>>('access'))?['locked'] == true) return 'Unlock your phone, then ask me again. Nothing was installed.';
    final run = shell ?? (String c) => HaleyShell.run(c, timeout: const Duration(minutes: 2));
    final out = await run("pm install -r '${app.path.replaceAll("'", r"'\''")}'");
    if (out != null && out.contains('Success')) return '${app.label} ${app.version} is installed.';
    // No shell, or it could not: Android's installer says why, where there is a why.
    if (await _ask<bool>('canInstall') == false) {
      return await _ask<bool>('installSettings') == true
          ? 'Android does not let Haley install apps yet. I opened that setting: allow it there, then ask me again. Nothing was installed.'
          : 'Android does not let Haley install apps yet. Allow "Install unknown apps" for Haley in Android settings. Nothing was installed.';
    }
    return await _ask<bool>('install', {'path': app.path}) == true
        ? "Android's installer is open for ${app.label} ${app.version}. Tap Install there to finish."
        : 'I could not open the installer for ${app.label}. Nothing was installed.';
  }
}

final class HaleyAppInstallRoute {
  HaleyAppInstallRoute({this.shell});
  static final instance = HaleyAppInstallRoute();
  final Future<String?> Function(String command)? shell;

  static final _this = RegExp(r'^install (?:this|that|the|it)(?: (?:app file|apk file|app|apk|file))?(?: (?:that )?i (?:just )?(?:picked|selected|chose))?$');
  static final _named = RegExp(r'^install (?:the |this )?(?:(?:app|file) )?(.+\.apk)$', caseSensitive: false);

  /// The app file picked on the Files page; asked about once.
  static String? pickedPath;
  static const _pickedKey = 'haley_install_picked';

  /// Picked on her screen; kept where the card, another engine, can read it too.
  static Future<void> pick(String? path) async {
    pickedPath = path;
    final p = await SharedPreferences.getInstance();
    path == null ? await p.remove(_pickedKey) : await p.setString(_pickedKey, path);
  }

  static Future<String?> _picked() async {
    final p = await SharedPreferences.getInstance();
    await p.reload();
    final path = pickedPath ?? p.getString(_pickedKey);
    pickedPath = null;
    await p.remove(_pickedKey);
    return path;
  }

  AppFile? _app;
  DateTime? _until;
  bool get _waiting => _app != null && DateTime.now().isBefore(_until!);

  static String _plain(String said) => said.trim().replaceAll(RegExp(r'[.!?]+$'), '');

  bool wants(String said) {
    if (_waiting && HaleyReply.read(said, verbs: const {'install'}) != null) return true;
    final t = _plain(said), low = t.toLowerCase();
    return _named.hasMatch(t) || _this.hasMatch(low) && (pickedPath != null || RegExp(r'\b(?:this|apk|app|file)\b').hasMatch(low));
  }

  Future<String> answer(String said) async {
    final reply = _waiting ? HaleyReply.read(said, verbs: const {'install'}) : null;
    final asked = _app;
    _app = null;
    if (reply != null) return reply == HaleyReply.no ? 'Okay, nothing was installed.' : HaleyAppInstall.install(asked!, shell: shell);
    final name = _named.firstMatch(_plain(said))?[1];
    final path = name == null ? await _picked() : (name.contains('/') ? name : 'Download/$name');
    if (path == null) return 'Pick the app file in Files first, or say its name, such as "install my game.apk" for one in Downloads.';
    final found = await HaleyAppInstall.look(path);
    if (found.app == null) return found.no!;
    _app = found.app;
    _until = DateTime.now().add(const Duration(seconds: 90));
    return HaleyQuestions.instance.ask('install-app', HaleyAppInstall.question(found.app!, name == null ? 'the file you picked' : path),
        waiting: () => _waiting, drop: () => _app = null, verbs: const {'install'});
  }
}
