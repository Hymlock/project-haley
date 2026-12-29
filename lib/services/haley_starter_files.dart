// Starter files: SOUL.md (who Haley is), USER.md (how the owner likes to be
// spoken to) and AGENT.md (how she works). They live in Haley's private
// storage through HermesEvolutionService, are edited in Haley settings, and
// are never written to shared storage by themselves (no plaintext copies on
// disk). On first run Haley introduces them once; "Export as files" writes the
// three .md files to a private temporary folder and opens Android's share
// sheet, so the owner chooses where copies go. The temporary copies are
// deleted afterwards.
import 'dart:io';

import 'package:path_provider/path_provider.dart';
import 'package:share_plus/share_plus.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'hermes_evolution_service.dart';

final class StarterFile {
  const StarterFile(this.name, this.what, this.text);
  final String name, what, text;
}

typedef StarterShare = Future<bool> Function(List<String> paths);

class HaleyStarterFiles {
  HaleyStarterFiles({
    Future<SharedPreferences> Function()? prefs,
    Future<Directory> Function()? temp,
    StarterShare? share,
    List<StarterFile> Function()? files,
  })  : _prefs = prefs ?? SharedPreferences.getInstance,
        _temp = temp ?? getTemporaryDirectory,
        _share = share ?? _shareSheet,
        _files = files ?? _fromHermes;

  static final instance = HaleyStarterFiles();
  static const _introKey = 'haley_starter_files_intro_v1';

  final Future<SharedPreferences> Function() _prefs;
  final Future<Directory> Function() _temp;
  final StarterShare _share;
  final List<StarterFile> Function() _files;

  static List<StarterFile> _fromHermes() {
    final h = HermesEvolutionService.instance;
    return [
      StarterFile('SOUL.md', "who Haley is: her name, manner and limits", h.soulMd),
      StarterFile('USER.md', 'how you like to be spoken to (no remembered facts)', h.userMd),
      StarterFile('AGENT.md', 'how Haley works: protocols and learned skills', h.agentMd),
    ];
  }

  static Future<bool> _shareSheet(List<String> paths) async {
    final r = await SharePlus.instance.share(ShareParams(
      files: [for (final p in paths) XFile(p, mimeType: 'text/markdown')],
      text: "Haley's starter files",
    ));
    return r.status == ShareResultStatus.success;
  }

  List<StarterFile> get files => _files();

  /// True until the owner has seen the one-time introduction.
  Future<bool> introPending() async => !((await _prefs()).getBool(_introKey) ?? false);

  Future<void> introSeen() async => (await _prefs()).setBool(_introKey, true);

  /// Writes the three files to a fresh private temporary folder and opens the
  /// share sheet. Returns a sentence for the screen.
  Future<String> export() async {
    final dir = Directory('${(await _temp()).path}/haley_starter_${DateTime.now().millisecondsSinceEpoch}');
    try {
      await dir.create(recursive: true);
      final paths = <String>[];
      for (final f in files) {
        final file = File('${dir.path}/${f.name}');
        await file.writeAsString(f.text.endsWith('\n') ? f.text : '${f.text}\n', flush: true);
        paths.add(file.path);
      }
      final shared = await _share(paths);
      return shared ? 'Shared SOUL.md, USER.md and AGENT.md.' : 'Nothing was shared.';
    } on Object {
      return 'The starter files could not be prepared.';
    } finally {
      if (await dir.exists()) await dir.delete(recursive: true);
    }
  }
}
