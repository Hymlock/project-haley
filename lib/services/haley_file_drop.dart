// Files from the owner's computer, over the home Wi-Fi (#2367): nothing to install there. Haley
// serves one small page; the computer opens it, the code she said is typed in, and the files come
// across whole, into her own storage first and from there into the owner's folders like everything
// else she files. Off until turned on. It stops by itself ten minutes after the last file, after
// five wrong codes, and when the switch goes off; while it runs her one notice says so.
import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:math';

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:path_provider/path_provider.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'haley_file_drop_page.dart';
import 'haley_files.dart';
import 'haley_filing.dart';
import 'haley_nearby.dart';
import 'haley_library.dart';
import 'haley_questions.dart';
import 'haley_undo.dart';

/// One file from the computer: on its way, here, or why not.
final class DropFile {
  DropFile({required this.id, required this.name, required this.size, required this.at, this.come = 0, this.state = 'coming', this.path, this.why = ''});

  /// The computer's own mark for it, so trying again replaces what failed.
  final String id, name;

  /// Bytes; -1 when the computer did not say.
  final int size;
  int come;
  DateTime at;

  /// coming, here or failed.
  String state, why;

  /// Where it was filed; null while it waits for that.
  String? path;

  /// The owner pressed Cancel on the phone.
  bool stop = false;

  bool get coming => state == 'coming';
  double? get part => size > 0 ? (come / size).clamp(0, 1).toDouble() : null;

  Map<String, Object?> toJson() => {'id': id, 'name': name, 'size': size, 'at': at.millisecondsSinceEpoch, 'state': state, 'path': path, 'why': why};
  static DropFile of(Map<String, Object?> m) => DropFile(
      id: '${m['id']}', name: '${m['name']}', size: m['size'] as int? ?? -1, at: DateTime.fromMillisecondsSinceEpoch(m['at'] as int? ?? 0),
      state: '${m['state']}', path: m['path'] as String?, why: '${m['why'] ?? ''}');
}

abstract final class HaleyFileDrop {
  static const switchKey = 'haley_file_drop';
  static const idleStop = Duration(minutes: 10);
  static const port = 47601;
  static const _files = MethodChannel('haley/files'), _away = MethodChannel('haley/away');

  static HttpServer? _server;
  static String? _code;
  static DateTime _lastUse = DateTime.now();
  static Timer? _timer;
  static int _wrong = 0;
  static HaleyFiling? _filing;
  static HaleyFiling get filing => _filing ?? HaleyFiling.instance;
  @visibleForTesting
  static set filing(HaleyFiling f) => _filing = f;

  /// For the Files page: started, stopped, or a file came.
  static final changed = ValueNotifier<int>(0);

  /// What has come, or tried to, since it was started; the newest last.
  static final files = <DropFile>[];
  static List<DropFile> get received => [for (final f in files) if (f.state == 'here') f];

  /// Everything that ever came from the computer, the newest last, until the owner clears it.
  static const historyKey = 'haley_file_drop_history';
  static const _kept = 100;
  static Future<List<DropFile>> history() async {
    try {
      final p = await SharedPreferences.getInstance();
      await p.reload();
      return [for (final m in jsonDecode(p.getString(historyKey) ?? '[]') as List) DropFile.of(Map<String, Object?>.from(m as Map))];
    } on Object {
      return [];
    }
  }

  static Future<void> _keep(List<DropFile> all) async => (await SharedPreferences.getInstance())
      .setString(historyKey, jsonEncode([for (final f in all.skip(max(0, all.length - _kept))) f.toJson()]));

  static Future<void> _last = Future.value();
  static Future<void> _remember(DropFile f) => _last = _last.then((_) async {
        // One at a time: two files that finish together both stay in the list.
        await _keep([for (final o in await history()) if (o.id != f.id) o, f]);
        changed.value++;
      }).catchError((Object _) {});

  /// Empties the list; the files stay where they are.
  static Future<void> clearHistory() async {
    final was = await history();
    if (was.isEmpty) return;
    await _keep(const []);
    changed.value++;
    HaleyUndo.instance.did(() async {
      await _keep([...was, ...await history()]);
      changed.value++;
      return const Undone.done('Your list of files from the computer is back.');
    });
  }

  /// Whether the last [open] left Android's list of apps showing (nothing open yet).
  static bool lastChose = false;

  /// The far end of Open, the same from the page, the list and her voice. Says why when it cannot.
  static Future<String?> open(DropFile f) async {
    if (f.path == null) return '${f.name} is not filed yet. Try again in a moment.';
    try {
      final said = await HaleyFiles.instance.execute('open', f.path!, confirmed: true);
      lastChose = said == HaleyFiles.chooser;
      return said == HaleyFiles.noApp ? HaleyFiles.noAppSays(f.name) : null;
    } on Object {
      return 'I could not open ${f.name}. It may have been moved or deleted since it came.';
    }
  }

  static Future<bool> allowed() async {
    final p = await SharedPreferences.getInstance();
    await p.reload(); // it may have been changed from the other engine, her screen or the card
    return p.getBool(switchKey) ?? false;
  }

  /// Her screen and the card each have an engine: stops the one that receives when it is not this one.
  static Future<bool> stopOther() async {
    try {
      return await _away.invokeMethod<bool>('stopReceiving') ?? false;
    } on Object {
      return false;
    }
  }

  static Future<void> turn(bool value) async => (await SharedPreferences.getInstance()).setBool(switchKey, value);

  static bool get running => _server != null;
  static String? get code => _code;
  /// Without http://, so a short reply never turns it into "a link" and nothing has to be typed for nothing.
  static String get address => _server == null ? '' : '${_server!.address.address}:${_server!.port}';

  static String get _ready => 'I am ready for your files. On your computer, open $address in a web browser and enter the code '
      '${_code!.substring(0, 3)} ${_code!.substring(3)}. Both need to be on the same Wi-Fi. I stop by myself after 10 minutes without a file.';

  static Future<String> start({@visibleForTesting InternetAddress? at}) async {
    if (!await allowed()) return 'Receiving files from your computer is off.';
    if (running) return _ready;
    final home = at ?? await HaleyNearby.homeAddress();
    if (home == null) return 'Your phone is not on Wi-Fi, so receiving did not start. Put both devices on the same Wi-Fi network.';
    try {
      if (await const MethodChannel('haley/local_network').invokeMethod<bool>('request') == false) {
        return 'Android has not allowed local network access. Receiving did not start. Tap Allow if Android asks, then choose Receive from my computer in Files.';
      }
    } on Object {
      // Nothing to ask for on this phone.
    }
    await stopOther();
    HttpServer server;
    try {
      try {
        server = await HttpServer.bind(home, port);
      } on SocketException {
        server = await HttpServer.bind(home, 0);
      }
    } on Object {
      return 'I could not start receiving files. Check that the phone is still on your home Wi-Fi, then open Receive from my computer in Files.';
    }
    _server = server;
    _code = (100000 + Random.secure().nextInt(900000)).toString();
    _wrong = 0;
    _lastUse = DateTime.now();
    files.clear();
    _timer = Timer.periodic(const Duration(seconds: 30), (_) async {
      if (DateTime.now().difference(_lastUse) > idleStop || !await allowed()) await stop();
    });
    server.listen((r) => unawaited(_serve(r).catchError((Object _) {})));
    await _tell(0);
    return _ready;
  }

  static Future<void> stop() async {
    final was = _server;
    _timer?.cancel();
    _timer = null;
    _server = null;
    _code = null;
    for (final f in files) {
      if (f.coming) f.stop = true;
    }
    await was?.close(force: true);
    if (was != null) await _tell(null);
  }

  static Future<void> _tell(int? files, [DropFile? now]) async {
    changed.value++;
    try {
      await _away.invokeMethod<void>('receiving', {
        'files': files,
        if (now != null) 'now': 'Receiving ${now.name}${now.part == null ? '' : ', ${(now.part! * 100).floor()}%'}',
      });
    } on Object {
      // No notice to keep here.
    }
  }

  static Future<void> _serve(HttpRequest r) async {
    Future<void> say(int status, String words) async {
      r.response
        ..statusCode = status
        ..headers.contentType = ContentType('text', 'plain', charset: 'utf-8')
        ..write(words);
      await r.response.close();
    }

    if (r.method == 'GET' && r.uri.path == '/') {
      r.response.headers
        ..contentType = ContentType.html
        ..set('Cache-Control', 'no-store');
      r.response.write(haleyFileDropPage);
      await r.response.close();
      return;
    }
    if (r.method != 'POST' || !const {'/code', '/drop', '/why'}.contains(r.uri.path)) return say(404, 'Not here.');
    if (!await allowed()) {
      await say(403, 'Receiving files was turned off on the phone.');
      return stop();
    }
    if (_code == null || r.headers.value('x-haley-code')?.replaceAll(RegExp(r'\D'), '') != _code) {
      final over = ++_wrong >= 5;
      if (over) _code = null; // at once: guesses already on their way get nothing
      await say(403, over ? 'That was five wrong codes, so Haley stopped. Ask her to start again.' : 'That is not the code Haley gave you.');
      if (over) await stop();
      return;
    }
    _lastUse = DateTime.now();
    if (r.uri.path == '/code') return say(200, 'ok');

    final sent = r.headers.value('x-file-id') ?? '';
    final mark = RegExp(r'^[a-z0-9]{1,20}$').hasMatch(sent) ? sent : '${DateTime.now().microsecondsSinceEpoch}';
    if (r.uri.path == '/why') return say(200, files.where((f) => f.id == mark && !f.coming).lastOrNull?.why ?? '');

    final name = safeName(r.headers.value('x-file-name') ?? '');
    final room = await free() ?? 1 << 30, size = r.contentLength;
    final file = DropFile(id: mark, name: name, size: size, at: DateTime.now());
    // The same file again while the first try still hangs: the first one ends.
    for (final f in files) {
      if (f.id == mark) f.stop = true;
    }
    files
      ..removeWhere((f) => f.id == mark)
      ..add(file);
    if (files.length > 200) files.removeWhere((f) => !f.coming && files.length > 200);
    Future<void> failed(int status, String why) async {
      file
        ..state = 'failed'
        ..why = why;
      if (files.contains(file)) await _remember(file); // not one that was sent again meanwhile
      if (running) await _tell(received.length);
      await say(status, why);
    }

    if (full(size, room)) return failed(507, 'There is not enough room on your phone for it: it is ${HaleyLibrary.size(size)}.');
    await _tell(received.length, file);
    final dir = Directory('${(await getApplicationSupportDirectory()).path}/haley/incoming');
    await dir.create(recursive: true);
    final id = '${DateTime.now().microsecondsSinceEpoch}-$name';
    final part = File('${dir.path}/$id.part');
    var come = 0, told = DateTime.now();
    var why = 'It did not come across whole, so nothing was kept.';
    try {
      final out = await part.open(mode: FileMode.write);
      try {
        await for (final bytes in r) {
          final now = _lastUse = DateTime.now();
          file.come = come += bytes.length;
          if (full(come, room)) { // a sender that gave no size
            why = 'There is not enough room on your phone for it.';
            throw const FileSystemException('full');
          }
          if (file.stop) {
            why = 'It was stopped on the phone. Nothing was kept.';
            throw const HttpException('stopped');
          }
          if (now.difference(told).inMilliseconds >= 500) {
            told = now;
            unawaited(_tell(received.length, file));
          }
          await out.writeFrom(bytes);
        }
        await out.flush();
      } finally {
        await out.close();
      }
      if (size >= 0 && come != size) throw const HttpException('cut short');
      await part.rename('${dir.path}/$id');
    } on Object {
      if (await part.exists()) await part.delete();
      return failed(500, why);
    }
    final path = await filed(id);
    file
      ..state = 'here'
      ..come = come
      ..at = DateTime.now()
      ..path = path;
    await _remember(file);
    if (running) await _tell(received.length);
    return say(200, path == null ? 'Arrived. Haley files it on your phone as soon as she can.' : 'Arrived. It is on your phone, in ${HaleyFiles.parent(path)}.');
  }

  /// Files what waits in haley/incoming as [id]; where it went, or null when that has to wait.
  static Future<String?> filed(String id) async {
    try {
      await filing.sync();
      final copy = await filing.copyOf('incoming:$id');
      String plain(String p) => p.replaceAll('\\', '/');
      if (copy != null) return plain(copy.file.path).substring(plain(filing.lib.storageRoot.path).length + 1);
    } on Object {
      // It is safe in her own storage, and filed at the next chance.
    }
    return null;
  }

  /// No room for [bytes]: they are copied once more, into the owner's folder.
  static bool full(int bytes, int room) => bytes * 2 + 200 * 1024 * 1024 > room;

  static Future<int?> free() async {
    try {
      return await _files.invokeMethod<int>('free');
    } on Object {
      return null;
    }
  }

  /// A plain file name, whatever the computer sent.
  static String safeName(String sent) {
    var s = sent;
    try {
      s = Uri.decodeComponent(sent);
    } on Object {
      // Not encoded.
    }
    s = s.split(RegExp(r'[/\\]')).last.replaceAll(RegExp(r'[\x00-\x1f<>:"|?*]'), '').replaceFirst(RegExp(r'^[.\s]+'), '').trim();
    if (s.isEmpty) return 'file';
    final dot = s.lastIndexOf('.'), ext = dot > 0 && s.length - dot <= 9 ? s.substring(dot) : '';
    final stem = s.substring(0, s.length - ext.length);
    return '${String.fromCharCodes(stem.runes.take(60)).trim()}$ext';
  }
}

final class HaleyFileDropRoute {
  static const _computer = r'(?:my |the )?(?:computer|pc|laptop)';
  static final _start = RegExp('^(?:send|receive|get|move|transfer|copy) (?:a |an |the |some |my )?(?:files?|photos?|pictures?|documents?|videos?) from $_computer'
      r'(?: to (?:my |the |this )?phone)?$|^(?:start|open) (?:the )?file (?:drop|receiver)$');
  static final _stop = RegExp(r'^(?:stop|close|end) (?:the )?file (?:drop|receiver)$|^stop receiving(?: files)?(?: from ' '$_computer' r')?$');
  static const _from = '(?:from|off) $_computer';
  static final _what = RegExp('^(?:what|which files?|what files?|did (?:my |the |any )?files?|has anything|have (?:my |the |any )?files?|show (?:me )?(?:the |my )?files?) '
      '(?:has |have |that )?(?:come|came|comes|arrived?|got here)(?: in| over| through)? $_from(?: yet| ok| okay)?\$|^show (?:me )?(?:the |my )?files? $_from\$');
  static final _openLast = RegExp('^open (?:the |my )?(?:last |latest |newest |new )?(?:file|photo|picture|document|video) (?:that (?:came|arrived) |i sent )?$_from\$');
  static DateTime? _until;
  static bool get _waiting => _until != null && DateTime.now().isBefore(_until!);

  static String _plain(String said) => said
      .trim()
      .toLowerCase()
      .replaceAll(RegExp(r'[.!?,]+$'), '')
      .replaceFirst(RegExp(r'^(?:please |can you |could you )+'), '')
      .replaceFirst(RegExp(r' please$'), '');

  bool wants(String said) {
    final t = _plain(said);
    return _start.hasMatch(t) || _stop.hasMatch(t) || _what.hasMatch(t) || _openLast.hasMatch(t) || _waiting && HaleyReply.read(said) != null;
  }

  /// What came, said in full: the newest first, where each is, and what did not arrive.
  static Future<String> _came() async {
    final all = (await HaleyFileDrop.history()).reversed.toList(), now = HaleyFileDrop.files.where((f) => f.coming);
    final onWay = [for (final f in now) '${f.name} is on its way${f.part == null ? '' : ', ${(f.part! * 100).floor()} percent here'}.'];
    if (all.isEmpty && onWay.isEmpty) return 'No files have come from your computer yet. Say "send a file from my computer" and I get ready for them.';
    String one(DropFile f) => f.state == 'here'
        ? '${f.name}${f.path == null ? ', not filed yet' : ', in ${HaleyFiles.parent(f.path!)}'}.'
        : '${f.name} did not arrive. ${f.why}';
    final more = all.length - 5;
    return [...onWay, if (all.isNotEmpty) 'From your computer, the newest first: ${all.take(5).map(one).join(' ')}', if (more > 0) 'And $more more, on the Files page.'].join(' ');
  }

  Future<String> answer(String said) async {
    final t = _plain(said);
    if (_what.hasMatch(t)) return _came();
    if (_openLast.hasMatch(t)) {
      final last = (await HaleyFileDrop.history()).where((f) => f.state == 'here').lastOrNull;
      if (last == null) return 'No file has come from your computer yet.';
      return await HaleyFileDrop.open(last) ?? (HaleyFileDrop.lastChose ? HaleyFiles.chooseSays(last.name) : 'Opening ${last.name}.');
    }
    if (_stop.hasMatch(t)) {
      if (!HaleyFileDrop.running) return await HaleyFileDrop.stopOther() ? 'I stopped receiving.' : 'I was not receiving any files.';
      final n = HaleyFileDrop.received.length;
      await HaleyFileDrop.stop();
      return 'I stopped receiving. ${n == 0 ? 'No files came' : n == 1 ? 'One file came' : '$n files came'}.';
    }
    _until = null; // answered, or asked afresh: no old Yes and No stay on the card
    if (!_start.hasMatch(t)) {
      if (HaleyReply.read(said) == HaleyReply.no) return 'Okay, it stays off.';
      await HaleyFileDrop.turn(true);
    }
    if (!await HaleyFileDrop.allowed()) {
      _until = DateTime.now().add(const Duration(seconds: 90));
      return HaleyQuestions.instance.ask('file-drop', 'Receiving files from your computer is off. Turn it on and start?',
          waiting: () => _waiting, drop: () => _until = null);
    }
    return HaleyFileDrop.start();
  }
}
