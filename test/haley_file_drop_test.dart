import 'dart:convert';
import 'dart:io';

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:path_provider_platform_interface/path_provider_platform_interface.dart';
import 'package:private_agent/services/haley_file_drop.dart';
import 'package:private_agent/services/haley_filing.dart';
import 'package:private_agent/services/haley_library.dart';
import 'package:private_agent/services/haley_undo.dart';
import 'package:shared_preferences/shared_preferences.dart';

class _Paths extends PathProviderPlatform {
  _Paths(this.root);
  final String root;
  @override
  Future<String?> getApplicationSupportPath() async => root;
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  late Directory tmp;
  final told = <Object?>[];
  var free = 1 << 40;

  setUp(() async {
    tmp = await Directory.systemTemp.createTemp('drop');
    PathProviderPlatform.instance = _Paths('${tmp.path}/own');
    SharedPreferences.setMockInitialValues({'haley_file_drop': true});
    told.clear();
    free = 1 << 40;
    final messenger = TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
    messenger.setMockMethodCallHandler(const MethodChannel('haley/away'), (c) async {
      told.add((c.arguments as Map)['files']);
      return null;
    });
    final phone = Directory('${tmp.path}/phone')..createSync();
    // The phone's side of "copyIn": from her own storage into the owner's folder.
    messenger.setMockMethodCallHandler(const MethodChannel('haley/files'), (c) async {
      if (c.method == 'free') return free;
      if (c.method != 'copyIn') return null;
      final a = c.arguments as Map, from = '${a['from']}';
      expect(from, startsWith('incoming:'));
      final to = File('${phone.path}/${a['path']}')..parent.createSync(recursive: true);
      await File('${tmp.path}/own/haley/incoming/${from.substring(9)}').copy(to.path);
      return {'size': await to.length(), 'sha': 'x'};
    });
    HaleyFileDrop.filing = HaleyFiling(lib: HaleyLibrary(storageRoot: phone), own: () async => Directory('${tmp.path}/own'));
  });
  tearDown(() async {
    await HaleyFileDrop.stop();
    await tmp.delete(recursive: true);
  });

  // Raw sockets: the test binding answers HttpClient itself with 400.
  Future<(int, String)> ask(String method, String path, {String? code, String? name, String? id, List<int> body = const []}) async {
    final at = Uri.parse('http://${HaleyFileDrop.address}');
    final s = await Socket.connect(at.host, at.port);
    s.write('$method $path HTTP/1.1\r\nhost: x\r\n${code == null ? '' : 'x-haley-code: $code\r\n'}${name == null ? '' : 'x-file-name: $name\r\n'}${id == null ? '' : 'x-file-id: $id\r\n'}content-length: ${body.length}\r\nconnection: close\r\n\r\n');
    s.add(body);
    final all = utf8.decode(await s.fold<List<int>>([], (a, b) => a..addAll(b)), allowMalformed: true);
    s.destroy();
    return (int.parse(all.split(' ')[1]), all.substring(all.indexOf('\r\n\r\n')));
  }

  final here = InternetAddress.loopbackIPv4;

  test('off until a yes, and the yes starts it', () async {
    SharedPreferences.setMockInitialValues({});
    expect(await HaleyFileDrop.start(at: here), contains('is off'));
    expect(HaleyFileDrop.running, isFalse);
    final r = HaleyFileDropRoute();
    expect(r.wants('yes'), isFalse);
    expect(await r.answer('send a file from my computer'), endsWith('Turn it on and start?'));
    expect(r.wants('yes'), isTrue);
    expect(await r.answer('no'), 'Okay, it stays off.');
    expect(await HaleyFileDrop.allowed(), isFalse);
  });

  test('the computer opens a page, and its files are filed by kind', () async {
    expect(await HaleyFileDrop.start(at: here), contains(HaleyFileDrop.address));
    final (ok, page) = await ask('GET', '/');
    expect(ok, 200);
    expect(page, allOf(contains('type="file" multiple'), contains("'/drop'")));
    final code = HaleyFileDrop.code!, bytes = List.generate(300000, (i) => i % 251);
    expect((await ask('POST', '/code', code: code)).$1, 200);
    final (came, said) = await ask('POST', '/drop', code: code, name: Uri.encodeComponent('../Beach day.jpg'), body: bytes);
    expect(came, 200, reason: said);
    final got = HaleyFileDrop.received.single;
    expect(got.name, 'Beach day.jpg');
    expect(got.path, contains('/Pictures/'));
    expect(await File('${tmp.path}/phone/${got.path}').readAsBytes(), bytes);
    expect(Directory('${tmp.path}/own/haley/incoming').listSync(), isEmpty);
    expect(said, contains('Arrived. It is on your phone, in '));
    expect(told.toSet(), {0, 1});
    expect(told.last, 1);
    expect((await ask('POST', '/drop', code: code, name: 'notes.txt', body: [1, 2])).$1, 200, reason: 'several files, one code');
    expect(await HaleyFileDropRoute().answer('stop the file drop'), 'I stopped receiving. 2 files came.');
    expect(told.last, isNull);
  });

  test('five wrong codes end it, and a full phone keeps nothing', () async {
    await HaleyFileDrop.start(at: here);
    free = 1000;
    expect((await ask('POST', '/drop', code: HaleyFileDrop.code!, name: 'a.txt', body: [1])).$1, 507);
    expect(HaleyFileDrop.received, isEmpty);
    for (var i = 0; i < 5; i++) {
      expect((await ask('POST', '/code', code: '1')).$1, 403);
    }
    await pumpEventQueue();
    expect(HaleyFileDrop.running, isFalse);
  });

  test('what failed says why on both sides, trying again replaces it, and the list is kept, said, and cleared with a way back', () async {
    await HaleyFileDrop.start(at: here);
    final code = HaleyFileDrop.code!;
    free = 1000;
    expect((await ask('POST', '/drop', code: code, name: 'trip.mp4', id: 'ab12', body: [1, 2, 3])).$2, contains('not enough room'));
    expect((await ask('POST', '/why', code: code, id: 'ab12')).$2, contains('not enough room'));
    expect((await ask('POST', '/why', code: '1', id: 'ab12')).$1, 403);
    final r = HaleyFileDropRoute();
    expect(r.wants('what came from my computer'), isTrue);
    expect(r.wants('did my files arrive from my PC?'), isTrue);
    expect(r.wants('what came in the mail'), isFalse);
    expect(await r.answer('what came from my computer'), contains('trip.mp4 did not arrive. There is not enough room'));
    free = 1 << 40;
    expect((await ask('POST', '/drop', code: code, name: 'trip.mp4', id: 'ab12', body: [1, 2, 3])).$1, 200);
    await HaleyFileDrop.stop();
    expect((await HaleyFileDrop.history()).single.state, 'here');
    expect(await r.answer('what came from my computer'), allOf(contains('trip.mp4, in '), isNot(contains('did not arrive'))));
    final marks = HaleyUndo.instance.marks;
    await HaleyFileDrop.clearHistory();
    expect(await HaleyFileDrop.history(), isEmpty);
    expect(HaleyUndo.instance.marks, marks + 1, reason: 'clearing it can be undone');
  });

  test('Cancel on the phone ends a file on its way and keeps nothing of it', () async {
    await HaleyFileDrop.start(at: here);
    final at = Uri.parse('http://${HaleyFileDrop.address}'), s = await Socket.connect(at.host, at.port);
    s.write('POST /drop HTTP/1.1\r\nhost: x\r\nx-haley-code: ${HaleyFileDrop.code}\r\nx-file-name: big.zip\r\ncontent-length: 1000000\r\n\r\n');
    s.add(List.filled(1000, 1));
    while (HaleyFileDrop.files.firstOrNull?.come != 1000) {
      await Future<void>.delayed(const Duration(milliseconds: 10));
    }
    expect(HaleyFileDrop.files.single.part, 0.001);
    HaleyFileDrop.files.single.stop = true;
    s.add([1]);
    while (HaleyFileDrop.files.single.coming) {
      await Future<void>.delayed(const Duration(milliseconds: 10));
    }
    s.destroy();
    expect(HaleyFileDrop.files.single.why, contains('stopped on the phone'));
    expect(Directory('${tmp.path}/own/haley/incoming').listSync(), isEmpty);
  });

  test('names are plain', () {
    expect(HaleyFileDrop.safeName('..%2F..%2F.hidden'), 'hidden');
    expect(HaleyFileDrop.safeName(r'C:\a\b:c?.pdf'), 'bc.pdf');
    expect(HaleyFileDrop.safeName('...'), 'file');
    expect(HaleyFileDrop.safeName('${'x' * 300}.pdf').length, 64);
  });
}
