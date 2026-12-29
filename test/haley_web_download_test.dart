import 'dart:async';
import 'dart:io';

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:path_provider_platform_interface/path_provider_platform_interface.dart';
import 'package:private_agent/services/haley_file_drop.dart';
import 'package:private_agent/services/haley_filing.dart';
import 'package:private_agent/services/haley_library.dart';
import 'package:private_agent/services/haley_name_match.dart';
import 'package:private_agent/services/haley_undo.dart';
import 'package:private_agent/services/haley_web_download.dart';
import 'package:private_agent/services/haley_web_pages.dart';
import 'package:shared_preferences/shared_preferences.dart';

class _Paths extends PathProviderPlatform {
  _Paths(this.root);
  final String root;
  @override
  Future<String?> getApplicationSupportPath() async => root;
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  late Directory tmp, phone;
  final asked = <String>[], said = <String>[];
  const page = '''<a href="/files/annual-report.pdf">Report</a><a href='menu.pdf#2'>Menu</a><a href="menu.pdf">again</a>
    <a href="http://plain.example.com/x.pdf">x</a><a href="https://192.168.1.1/router.pdf">r</a><a href="song.mp3">s</a>''';

  Future<http.StreamedResponse> site(http.BaseRequest r) async {
    asked.add('${r.method} ${r.url}');
    http.StreamedResponse give(List<int> body, String type, [Map<String, String> more = const {}]) =>
        http.StreamedResponse(Stream.value(r.method == 'HEAD' ? const <int>[] : body), 200, headers: {'content-type': type, 'content-length': '${body.length}', ...more});
    return switch (r.url.path) {
      '/page' => give(page.codeUnits, 'text/html; charset=utf-8'),
      '/shut.pdf' => http.StreamedResponse(const Stream.empty(), 403),
      '/gone.pdf' => http.StreamedResponse(const Stream.empty(), 404),
      '/empty' => give('<p>nothing</p>'.codeUnits, 'text/html'),
      '/home' => http.StreamedResponse(const Stream.empty(), 302, headers: {'location': 'https://192.168.1.1/admin.pdf'}),
      '/cut.pdf' => http.StreamedResponse(Stream.value(r.method == 'HEAD' ? const [] : [1]), 200, headers: {'content-type': 'application/pdf', 'content-length': '9'}),
      '/get' => give([1, 2, 3], 'application/pdf', {'content-disposition': 'attachment; filename="../Trip plan.pdf"'}),
      _ => give([1, 2, 3], 'application/pdf'),
    };
  }

  HaleyWebDownload make({String? front, String? clip, bool online = true, Duration patience = const Duration(seconds: 5), Future<void> Function(Duration)? wait, Future<http.StreamedResponse> Function(http.BaseRequest)? at}) => HaleyWebDownload(
      client: () => MockClient.streaming((r, _) => (at ?? site)(r)), page: () async => front, copied: () async => clip, online: () => online, say: said.add, patience: patience, wait: wait);

  setUp(() async {
    asked.clear();
    said.clear();
    tmp = await Directory.systemTemp.createTemp('haley_web_download');
    phone = Directory('${tmp.path}/phone')..createSync();
    PathProviderPlatform.instance = _Paths('${tmp.path}/own');
    SharedPreferences.setMockInitialValues({});
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger.setMockMethodCallHandler(const MethodChannel('haley/files'), (c) async {
      if (c.method == 'free') return 1 << 40;
      if (c.method != 'copyIn') return null;
      final a = c.arguments as Map, to = File('${phone.path}/${a['path']}')..parent.createSync(recursive: true);
      await File('${tmp.path}/own/haley/incoming/${'${a['from']}'.substring('incoming:'.length)}').copy(to.path);
      return {'size': await to.length(), 'sha': 'x'};
    });
    HaleyFileDrop.filing = HaleyFiling(lib: HaleyLibrary(storageRoot: phone), own: () async => Directory('${tmp.path}/own'));
  });
  tearDown(() => tmp.delete(recursive: true));

  Future<String> ask(HaleyWebDownload d, String words) async {
    expect(d.wants(words), isTrue, reason: words);
    return (await d.answer(words)).spoken;
  }

  List<String> kept() => [for (final f in phone.listSync(recursive: true)) if (f is File && !f.path.contains('.haley')) f.uri.pathSegments.last];

  test('the page in front: its files are named, one is picked, asked about, and filed', () async {
    final d = make(front: 'example.com/page');
    expect(await ask(d, 'Download the PDF from this page.'), 'example.com has 2 PDFs. Did you mean Report or Menu?');
    expect(HaleyNameMatch.instance.choices, ['Report', 'Menu'], reason: 'on the card too');
    expect(await HaleyNameMatch.instance.reply('the second one'), 'Download menu.pdf, 1 KB, from example.com?');
    expect(asked.where((a) => a.contains('menu') && a.startsWith('GET')), isEmpty, reason: 'nothing is fetched before the yes');
    final marks = HaleyUndo.instance.marks;
    expect(await ask(d, 'yes'), startsWith('menu.pdf is downloaded. It is in '));
    expect(kept(), contains('menu.pdf'));
    expect(HaleyUndo.instance.marks, marks + 1);
    expect(asked.where((a) => a.contains('192.168') || a.contains('plain.example')), isEmpty);
    expect(await ask(make(front: 'example.com/page'), 'download the annual report pdf'), startsWith('Download annual-report.pdf, '));
    expect(await ask(make(), 'download the pdf from example.com/page'), startsWith('example.com has 2 PDFs.'));
    expect(await ask(make(front: 'example.com/page'), 'download the tax pdf from this page'), contains('I found no "tax" among the 2'));
    final many = HaleyWebDownload.links([for (var i = 0; i < 9; i++) '<a class="x" href="/f$i.pdf"><b>Form W-$i</b> (PDF)</a>', '<a href="z.pdf">Download</a>'].join(), Uri.parse('https://example.com/'), RegExp(r'\.pdf$'));
    expect([many[4].called, many.last.called], ['Form W-4', 'z.pdf']);
    expect(await ask(make(front: 'example.com/empty'), 'download this file'), contains('I found no file to download'));
  });

  test('a copied link and a spoken address; no gets nothing; the name is plain', () async {
    final d = make(clip: 'http://example.com/get');
    expect(await ask(d, 'download the link I copied'), 'Download Trip plan.pdf, 1 KB, from example.com?');
    expect(await ask(d, 'no'), 'Okay, nothing was downloaded.');
    expect(kept(), isEmpty);
    expect(d.wants('yes'), isFalse);
    expect(await ask(make(), 'download example.com/a.pdf'), startsWith('Download a.pdf'));
    expect(await ask(make(), 'download the link I copied'), contains('no web address on your clipboard'));
    expect(await ask(make(), 'download this file'), contains('I do not see a web page in front'));
  });

  test('the home network, a page instead of a file, a cut one and no internet say so and keep nothing', () async {
    expect(await ask(make(), 'download example.com/home'), contains('I could not reach'));
    expect(asked.where((a) => a.contains('192.168')), isEmpty);
    expect(await ask(make(), 'download example.com/shut.pdf'), allOf(contains('only gives files to a person'), contains('in your browser yourself')));
    expect(await ask(make(), 'download example.com/gone.pdf'), contains('nothing at that address'));
    final d = make();
    await ask(d, 'download example.com/cut.pdf');
    expect(await ask(d, 'yes'), contains('was not downloaded: the connection broke off'));
    expect(kept(), isEmpty);
    expect(Directory('${tmp.path}/own/haley/incoming').listSync(), isEmpty);
    asked.clear();
    expect(await ask(make(online: false), 'download example.com/a.pdf'), contains('Want me to turn them on?'));
    expect(asked, isEmpty);
  });

  test('a long one goes on by itself, says how far it is, can be stopped, or is announced', () async {
    for (final stop in [true, false]) {
      said.clear();
      final body = StreamController<List<int>>();
      final d = make(patience: const Duration(milliseconds: 50), at: (r) async => http.StreamedResponse(
          r.method == 'HEAD' ? const Stream.empty() : body.stream, 200, headers: {'content-type': 'video/mp4', 'content-length': '4'}));
      await ask(d, 'download example.com/film.mp4');
      body.add([1, 2]);
      expect(await ask(d, 'yes'), allOf(startsWith('Downloading film.mp4.'), contains('whether it finished or stopped')));
      expect(await ask(d, 'how is the download'), contains('50 percent of 1 KB'));
      if (stop) expect(await ask(d, 'stop the download'), contains('I stopped downloading film.mp4'));
      body.add([3, 4]);
      unawaited(body.close());
      for (var i = 0; i < 100 && d.wants('stop the download'); i++) {
        await Future<void>.delayed(const Duration(milliseconds: 20));
      }
      expect(d.wants('stop the download'), isFalse);
      await Future<void>.delayed(const Duration(milliseconds: 20));
      expect(said, stop ? isEmpty : [startsWith('film.mp4 is downloaded.')]);
      expect(kept(), stop ? isEmpty : contains('film.mp4'));
      if (!stop) expect(await ask(d, 'is my download finished'), startsWith('film.mp4 is downloaded.'));
    }
  });

  test('on the wake card a short one is answered once, a long one is handed over', () async {
    final later = <Future<String>>[];
    HaleyWebDownload.tellLater = later.add;
    addTearDown(() => HaleyWebDownload.tellLater = null);
    // Drive both sides of the deadline explicitly: time spent in temporary
    // filesystem operations on a busy host does not label the fast fixture.
    final fastDeadline = Completer<void>();
    final d = make(wait: (_) => fastDeadline.future);
    await ask(d, 'download example.com/a.pdf');
    expect(await ask(d, 'yes'), startsWith('a.pdf is downloaded.'));
    fastDeadline.complete();
    await pumpEventQueue();
    expect(later, isEmpty);
    final body = StreamController<List<int>>();
    final fetchStarted = Completer<void>();
    final slowDeadline = Completer<void>();
    final slow = make(wait: (_) => slowDeadline.future, at: (r) async {
      if (r.method == 'GET') fetchStarted.complete();
      return http.StreamedResponse(
          r.method == 'HEAD' ? const Stream.empty() : body.stream, 200,
          headers: {'content-type': 'video/mp4', 'content-length': '1'});
    });
    await ask(slow, 'download example.com/film.mp4');
    final confirmed = ask(slow, 'yes');
    await fetchStarted.future;
    slowDeadline.complete();
    expect(await confirmed, startsWith('Downloading film.mp4.'));
    body.add([1]);
    unawaited(body.close());
    expect(await later.single, startsWith('film.mp4 is downloaded.'));
    expect(said, isEmpty);
  });

  test('other features keep their words, and only a browser bar is an address', () {
    final d = make();
    for (final other in ['download the chat model', 'download spotify', 'download whatsapp', 'show my downloads', 'what files did I download today', 'stop the download of gemma', 'stop the download', 'yes', 'download the voice model file']) {
      expect(d.wants(other), isFalse, reason: other);
    }
    expect(HaleyWebPages.barAddress([(id: 'com.app:id/title', text: 'evil.com/a'), (id: 'com.android.chrome:id/url_bar', text: 'example.com/page')]), 'example.com/page');
    expect(HaleyWebPages.barAddress([(id: 'com.android.chrome:id/url_bar', text: 'Search or type URL')]), isNull);
  });
}
