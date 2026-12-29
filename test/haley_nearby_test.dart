import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:dart_cast/dart_cast.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:private_agent/screens/haley_nearby_screen.dart';
import 'package:private_agent/services/haley_cast.dart';
import 'package:private_agent/services/haley_nearby.dart';
import 'package:private_agent/services/haley_nearby_voice.dart';
import 'package:private_agent/services/haley_undo.dart';
import 'package:private_agent/services/haley_undo_doors.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'support/haley_both_ways.dart';

/// Devices around the phone: what is put together into one device, what the words mean, and real
/// sockets against stand-ins for a TV. No device of the house is touched.
void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  HttpOverrides.global = null; // the stand-in TVs are real servers on this computer

  final at = DateTime(2026, 12, 12, 20);
  const tvText = {'type': '_googlecast._tcp.', 'name': 'Chromecast-abc', 'host': '192.168.1.20', 'port': 8009, 'txt': {'id': 'abc', 'fn': 'Living Room TV', 'md': 'Chromecast', 'ca': '4101'}};
  final sights = [
    HaleyNearby.mdnsSighting(tvText)!,
    Sighting(ids: {'uuid:u1'}, host: '192.168.1.20', name: 'Samsung Q60', rank: 4, kind: NearbyKind.tv, services: const [NearbyService('renderer', port: 9197, control: 'http://192.168.1.20:9197/av')]),
    HaleyNearby.mdnsSighting({'type': '_ipp._tcp', 'name': 'HP ENVY 6000', 'host': '192.168.1.30', 'port': 631, 'txt': {'UUID': 'P1', 'ty': 'HP ENVY 6000 series'}})!,
    Sighting(ids: {'netbios:desk'}, host: '192.168.1.40', name: 'DESK', rank: 3, kind: NearbyKind.computer, mac: 'aa:bb:cc:dd:ee:ff', services: const [NearbyService('files', port: 445)]),
  ];
  const attached = [
    {'kind': 'bluetooth', 'id': 'h1', 'name': 'Galaxy Buds', 'class': 0x0404, 'connected': true},
    {'kind': 'bluetooth', 'id': 'h2', 'name': 'Honda', 'class': 0x0408, 'connected': false},
    {'kind': 'usb', 'drive': true, 'id': '12AB-34CD', 'name': 'SanDisk USB drive', 'path': '12AB-34CD'},
  ];

  late List<(String, Object?)> native;
  late List<String> asked;
  var found = <Sighting>[], there = true, openOk = true, printed = 'OK';
  Object? heard;

  HaleyNearby nearby({Future<String?> Function(String)? shell}) => HaleyNearby(
        native: (m, [a]) async {
          native.add((m, a));
          return switch (m) { 'attached' => attached, 'services' => const <Object?>[], 'open' => openOk, 'print' => printed, 'near' => heard, _ => null };
        },
        localAddress: () async => InternetAddress('192.168.1.5'),
        network: (me, _) async => found,
        answers: (h, p) async {
          asked.add(h);
          return there;
        },
        shell: shell ?? (_) async => null,
        clock: () => at,
      );

  setUp(() {
    native = [];
    asked = [];
    found = sights;
    there = true;
    heard = null;
    SharedPreferences.setMockInitialValues({HaleyNearby.switchKey: true});
    HaleyPrefsDoor.install();
    HaleyUndo.instance = HaleyUndo();
  });


  test('app and wake refuse casting before reading devices or touching a photo', () async {
    final h = await HaleyBothWays.start(
      TestWidgetsFlutterBinding.ensureInitialized(), standIn: false);
    const words = 'cast this photo to the TV';
    for (final ask in [h.screen, h.card]) {
      await ask(words);
      expect(h.spoken, contains('Devices on my home network'));
      expect(h.trace.where((call) => call.startsWith('haley/nearby.') ||
          call.startsWith('haley/photos.') || call.startsWith('haley/images.')), isEmpty);
    }
  });

  test('cast permission is checked before file preparation and after it', () async {
    final n = nearby();
    final cast = _Cast();
    var reads = 0;
    final voice = HaleyNearbyVoice(nearby: n, cast: cast, file: (what) async {
      reads++;
      await n.setOn(false);
      return ((path: 'trip.mp4', title: 'trip.mp4', private: false), '');
    });
    await n.setOn(false);
    expect((await voice.answer('cast trip.mp4 to the TV'))?.spoken, HaleyNearbyVoice.off);
    expect(reads, 0);
    expect(native, isEmpty);
    expect(cast.did, isEmpty);

    await n.setOn(true);
    await n.look(); // seeded synthetic TV; no actual network access
    native.clear();
    expect((await voice.answer('cast trip.mp4 to the TV'))?.spoken, HaleyNearbyVoice.off);
    expect(reads, 1);
    expect(cast.did, isEmpty);
  });

  test('two TVs do not stage an unpinned photo; an exact receiver can proceed', () async {
    final n = nearby();
    final cast = _Cast();
    final second = HaleyNearby.mdnsSighting({...tvText, 'host': '192.168.1.21',
      'txt': {'id': 'xyz', 'fn': 'Bedroom TV', 'ca': '4101'}})!;
    found = [...sights, second];
    await n.look();
    final requests = <String>[];
    final voice = HaleyNearbyVoice(nearby: n, cast: cast, file: (what) async {
      requests.add(what);
      return ((path: 'synthetic.jpg', title: 'synthetic.jpg', private: false), '');
    });
    expect((await voice.answer('cast this photo to the TV'))?.spoken,
      allOf(contains('Bedroom TV'), contains('Living Room TV'), contains('exact device name')));
    expect(requests, isEmpty);
    expect(cast.did, isEmpty);
    expect((await voice.answer('cast this photo to the Bedroom TV'))?.spoken,
      'Bedroom TV accepted synthetic.jpg for display.');
    expect(requests, ['this photo']);
    expect(cast.did, ['play Bedroom TV image/jpeg']);
  });

  test('Android cast settings are only controls, even with a matching TV', () async {
    final voice = HaleyNearbyVoice(nearby: nearby());
    try {
      openOk = true;
      expect((await voice.answer('cast my screen to the TV'))?.spoken,
        "I opened Android's Cast settings. Choose a display there to start mirroring.");
      expect(native.map((call) => (call.$1, (call.$2 as Map)['page'])), [('open', 'cast')]);
      openOk = false;
      expect((await voice.answer('cast my screen to the TV'))?.spoken,
        "I could not open Android's page for that.");
    } finally {
      openOk = true;
    }
  });

  group('one record for each device', () {
    test('the same address, or any mark in common, is one device with the best name', () {
      final all = HaleyNearby.merge(sights, at);
      expect(all.map((d) => (d.name, d.kind)), [('Living Room TV', NearbyKind.tv), ('HP ENVY 6000', NearbyKind.printer), ('DESK', NearbyKind.computer)]);
      expect(all.first.service('cast')!.port, 8009);
      expect(all.first.service('renderer'), isNotNull);
      expect(all.first.ids, containsAll(['cast:abc', 'uuid:u1']));
    });

    test('a later sighting can join two that stood apart', () {
      final all = HaleyNearby.merge([
        Sighting(ids: {'a'}, name: 'A', rank: 1), Sighting(ids: {'b'}, name: 'B', rank: 2), Sighting(ids: {'a', 'b'}),
      ], at);
      expect(all.single.name, 'B');
    });

    test('a speaker cast group is a speaker; codes are not names; nothing outside the house', () {
      expect(HaleyNearby.mdnsSighting({...tvText, 'txt': {'id': 'x', 'fn': 'Kitchen', 'ca': '2052'}})!.kind, NearbyKind.speaker);
      expect(HaleyNearby.mdnsSighting({'type': '_matter._tcp', 'name': '8F2A-01', 'host': '192.168.1.9', 'port': 5540})!.name, '');
      expect(HaleyNearby.mdnsSighting({...tvText, 'host': '8.8.8.8'}), isNull);
      expect(HaleyNearby.private('172.32.0.1'), isFalse);
      expect(HaleyNearby.private('172.16.0.1'), isTrue);
    });

    test('a Windows name answer gives the name and the address that wakes it', () {
      Uint8List reply(List<(String, int, int)> names) => Uint8List.fromList([
            0x48, 0x4c, 0x84, 0, 0, 0, 0, 1, 0, 0, 0, 0, ...List.filled(34, 0), 0, 0x21, 0, 1, 0, 0, 0, 0, 0, 0, names.length,
            for (final (n, type, flags) in names) ...[...ascii.encode(n.padRight(15)), type, flags, 0],
            0xaa, 0xbb, 0xcc, 0xdd, 0xee, 0xff, 0, 0,
          ]);
      final s = HaleyNearby.netbiosSighting(reply([('HOME', 0, 0x84), ('DESK', 0, 0x04), ('DESK', 0x20, 0x04)]), '192.168.1.40')!;
      expect((s.name, s.mac), ('DESK', 'aa:bb:cc:dd:ee:ff'));
      expect(HaleyNearby.netbiosSighting(reply([('DESK', 0, 4)]).sublist(0, 60), 'x'), isNull);
      expect(HaleyNearby.netbiosSighting(Uint8List(200), 'x'), isNull);
    });

    test('the wake packet', () {
      final p = HaleyNearby.wakePacket('AA-BB-CC-DD-EE-FF');
      expect(p.length, 102);
      expect(p.take(6), everyElement(0xff));
      expect(p.sublist(96), [0xaa, 0xbb, 0xcc, 0xdd, 0xee, 0xff]);
      expect(HaleyNearby.mac('not it'), '');
      expect(HaleyNearby.mac('00:00:00:00:00:00'), '');
    });
  });

  group('kept', () {
    test('a name and a room stay through the next look and a new start, and undo takes them back', () async {
      final n = nearby();
      HaleyNearby.instance = n;
      await n.look();
      final tv = n.devices.firstWhere((d) => d.kind == NearbyKind.tv);
      expect(await n.note(tv, name: 'Movie Wall', room: 'den'), isTrue);
      found = [HaleyNearby.mdnsSighting({...tvText, 'host': '192.168.1.77'})!]; // a new address, the same TV
      await n.look();
      expect(n.devices.first.name, 'Movie Wall');
      expect(n.devices.first.host, '192.168.1.77');
      final again = nearby();
      await again.load();
      expect(again.devices.first.name, 'Movie Wall');
      await n.forget(n.devices.first);
      expect(n.devices.any((d) => d.name == 'Movie Wall'), isFalse);
    });

    test('with the switch off the home network is not touched', () async {
      SharedPreferences.setMockInitialValues({});
      final n = nearby();
      final now = await n.look();
      expect(now.where((d) => d.onNetwork), isEmpty);
      expect(native.map((c) => c.$1), ['attached']);
    });

    test('the wake address is learned once and kept while the PC is asleep', () async {
      final n = nearby();
      await n.look();
      found = [Sighting(ids: {'netbios:desk'}, host: '192.168.1.40', name: 'DESK', rank: 3, kind: NearbyKind.computer)];
      await n.look();
      expect(n.devices.firstWhere((d) => d.name == 'DESK').mac, 'aa:bb:cc:dd:ee:ff');
    });
  });

  group('words', () {
    late HaleyNearbyVoice v;
    late _Cast cast;
    Future<String?> say(String s) async => (await v.answer(s))?.spoken;

    setUp(() async {
      cast = _Cast();
      final n = nearby();
      await n.look();
      v = HaleyNearbyVoice(nearby: n, cast: cast, mayListen: () async => true, file: (w) async => ((path: 'x/trip.mp4', title: 'trip.mp4', private: false), ''));
    });

    test('what is taken', () {
      for (final (said, op) in const [
        ('what devices are connected', NearbyOp.list), ('what devices are on my network', NearbyOp.list), ('what printers do I have', NearbyOp.list),
        ('find devices', NearbyOp.list), ("what's plugged in", NearbyOp.list),
        ('connect to my headphones', NearbyOp.connect), ('connect to my car', NearbyOp.connect), ('connect to my smart watch', NearbyOp.connect),
        ('connect my galaxy buds', NearbyOp.connect), ('disconnect from the honda', NearbyOp.connect),
        ('pair a new bluetooth device', NearbyOp.pair), ('pair new headphones', NearbyOp.pair),
        ('find my earbuds', NearbyOp.find), ('where are my headphones?', NearbyOp.find),
        ('cast my screen to the TV', NearbyOp.screen), ('share my screen', NearbyOp.screen),
        ('rename the printer to Inky', NearbyOp.rename), ('call the living room tv the big one', NearbyOp.rename), ('the printer is in the office', NearbyOp.room),
        ('forget the printer', NearbyOp.forget), ('my pc address', null),
        ('the mac address of my pc is aa bb cc dd ee 01', NearbyOp.address),
        ('is my PC on?', NearbyOp.awake), ('wake up my pc', NearbyOp.wake), ('Haley, turn on my computer please', NearbyOp.wake),
        ('cast this photo to the TV', NearbyOp.cast), ('play trip.mp4 on the living room tv', NearbyOp.cast), ('put my last video on the bedroom tv', NearbyOp.cast), ('cast my last song', NearbyOp.cast),
        ('print this', NearbyOp.print), ('print report.pdf', NearbyOp.print), ('print my last photo', NearbyOp.print), ('open the usb drive', NearbyOp.drive),
      ]) {
        expect(v.parse(said)?.op, op, reason: said);
      }
    });

    test('what is left to others', () {
      for (final said in const [
        'find my phone', 'find my car', 'find the photo of the red car', 'wake me up at 7', 'turn on the lamp', 'turn on the tv', 'is the tv on', 'is it on',
        'play jazz on the speaker', 'send this photo to Sam', 'send report.pdf to Dana', 'print hello world in python', 'pause', 'pause the tv', 'stop', 'turn up the volume',
        'connect to Google', 'connect my gmail', 'call mom', 'call the office', 'forget my locker code', 'put milk in the shopping list', 'rename report.pdf to taxes.pdf',
        'show my photos', 'what is on my calendar', 'open the garage', 'list my tasks', 'show my screen time', 'send this to my computer',
      ]) {
        expect(v.parse(said), isNull, reason: said);
      }
    });

    test('while something is cast, the TV is steered; the phone\'s own music is not', () {
      cast.on = true;
      for (final (said, op) in const [
        ('pause the TV', 'pause'), ('stop casting', 'stop'), ('resume on the tv', 'resume'), ('turn up the tv', 'louder'), ('turn the tv volume down', 'louder'),
        ('set the tv volume to 30 percent', 'volume'), ('mute the living room tv', 'volume'), ('skip ahead 2 minutes on the tv', 'seek'), ('stop the video on the tv', 'stop'),
      ]) {
        expect(v.parse(said)?.steer, op, reason: said);
      }
      expect(v.parse('skip ahead 2 minutes on the tv')!.by, 120);
      for (final said in const ['pause', 'stop', 'play some jazz', 'turn up the volume', 'stop the timer', 'pause the music', 'play the news']) {
        expect(v.parse(said), isNull, reason: said);
      }
      expect(v.private('pause the tv'), isFalse);
      expect(v.private('wake up my pc'), isFalse);
      expect(v.private('cast this photo to the tv'), isTrue);
      expect(v.private('what devices are connected'), isTrue);
    });

    test('the list says what is there, and the switch when it is off', () async {
      final all = await say('what devices are connected');
      expect(all, allOf(contains('Living Room TV'), contains('DESK (computer)'), contains('Connected by Bluetooth: Galaxy Buds'), contains('SanDisk'), contains('not connected: Honda')));
      expect(await say('what printers do I have'), 'On your home network: HP ENVY 6000.');
      await v.nearby.setOn(false);
      expect(await say('what devices are connected'), contains(HaleyNearbyVoice.off));
    });

    test('casting asks for the right device, says what happened, and undo stops it', () async {
      expect(await say('cast trip.mp4 to the tv'), 'Living Room TV accepted trip.mp4 for playback.');
      expect(cast.did, ['play Living Room TV video/mp4']);
      cast.wrong = 'Living Room TV answered, but it could not play trip.mp4.';
      expect(await say('cast trip.mp4 to the tv'), cast.wrong);
      await v.nearby.setOn(false);
      expect(await say('cast trip.mp4 to the tv'), HaleyNearbyVoice.off);
      expect(cast.did.length, 2);
    });

    test('a room with the kind finds the device', () async {
      expect(await say('the tv is in the den'), 'Okay, Living Room TV is in the den.');
      expect(v.match('den tv').single.name, 'Living Room TV');
      expect(await say('rename the den tv to Movie Wall'), 'Okay, Living Room TV is now called Movie Wall.');
      expect(await say('cast trip.mp4 to the movie wall'), 'Movie Wall accepted trip.mp4 for playback.');
    });

    test('a PC: on, asleep, and never "awake" for a signal that was only sent', () async {
      expect(await say('is my pc on'), 'Yes, DESK is on.');
      expect(await say('wake up my pc'), 'DESK is already on.');
      there = false;
      expect(await say('is my pc on'), contains('does not answer'));
      final n = v.nearby;
      await n.note(n.devices.firstWhere((d) => d.name == 'HP ENVY 6000'), name: 'Inky');
      expect(asked.toSet(), {'192.168.1.40'});
    });

    test('how close, by what is heard', () async {
      heard = {'h1': -50};
      expect(await say('find my earbuds'), contains('very close'));
      heard = {'h1': -90};
      expect(await say('find my earbuds'), contains('far off'));
      heard = null;
      expect(await say('find my earbuds'), contains('could not listen'));
    });

    test('printing hands the file to Android and tells the truth', () async {
      expect(await say('print report.pdf'), contains('tap Print'));
      expect(native.last.$1, 'print');
      printed = 'KIND';
      addTearDown(() => printed = 'OK');
      expect(await say('print report.docx'), contains('save it as a PDF'));
    });

    testWidgets('the page shows every device and names one', (t) async {
      await t.runAsync(() async {
        await t.pumpWidget(MaterialApp(home: HaleyNearbyScreen(voice: v)));
        await Future<void>.delayed(const Duration(milliseconds: 50));
      });
      await t.pumpAndSettle();
      expect(find.text('Living Room TV'), findsOneWidget);
      expect(find.text('Devices on my home network'), findsOneWidget);
      await t.tap(find.text('Living Room TV'));
      await t.pumpAndSettle();
      expect(find.text('Play my last video'), findsOneWidget);
      await t.tap(find.text('Name and room'));
      await t.pumpAndSettle();
      await t.enterText(find.byType(TextField).first, 'Movie Wall');
      await t.tap(find.text('Save'));
      await t.pumpAndSettle();
      expect(find.text('Movie Wall'), findsOneWidget);
    });
  });

  group('real sockets', () {
    late Directory dir;
    setUp(() => dir = Directory.systemTemp.createTempSync('cast'));
    tearDown(() => dir.deleteSync(recursive: true));

    test('a description is read only from the device that sent it, and only a small one', () async {
      final s = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
      addTearDown(() => s.close(force: true));
      var body = _renderer;
      s.listen((r) {
        r.response.write(body);
        r.response.close();
      });
      final page = 'http://127.0.0.1:${s.port}/d.xml';
      Future<Sighting?> read([String from = '127.0.0.1']) => HaleyNearby.describe(page, from, home: (_) => true);
      final d = (await read())!;
      expect((d.name, d.kind, d.ids.single), ('Bed & Room TV', NearbyKind.tv, 'uuid:u-9'));
      expect(d.services.single.control, 'http://127.0.0.1:${s.port}/av');
      expect(d.services.single.volume, ''); // points at another machine: never used
      expect(await read('192.168.1.1'), isNull);
      expect(await HaleyNearby.describe(page, '127.0.0.1'), isNull); // not a home address
      body = 'x' * 300000;
      expect(await read(), isNull);
    });

    test('"refused" means it is on, silence does not', () async {
      final s = await ServerSocket.bind(InternetAddress.loopbackIPv4, 0);
      final port = s.port;
      expect(await HaleyNearby.answersAt('127.0.0.1', [port]), isTrue);
      await s.close();
      // Windows tries a refused port again for about two seconds; a phone says so at once.
      expect(await HaleyNearby.answersAt('127.0.0.1', [port], wait: const Duration(seconds: 6)), isTrue);
      expect(await HaleyNearby.answersAt('127.0.0.1', []), isFalse);
    });

    test('a DLNA TV gets a picture as a picture, the file over the network, and its stop', () async {
      final actions = <String>[];
      var uri = '';
      final tv = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
      addTearDown(() => tv.close(force: true));
      tv.listen((r) async {
        final body = await utf8.decoder.bind(r).join();
        final action = RegExp(r'#(\w+)').firstMatch(r.headers.value('soapaction') ?? '')![1]!;
        actions.add(action);
        if (action == 'SetAVTransportURI') {
          expect(body, allOf(contains('image/jpeg'), contains('object.item.imageItem.photo'), isNot(contains('video/mp4'))));
          uri = HaleyNearby.tag(body, 'CurrentURI');
        }
        r.response.write('<s:Envelope><s:Body></s:Body></s:Envelope>');
        await r.response.close();
      });
      final file = File('${dir.path}/a.jpg')..writeAsBytesSync(List.generate(5000, (i) => i % 251));
      var dropped = 0;
      final d = NearbyDevice(ids: {'uuid:u'}, found: 'Old TV', kind: NearbyKind.tv, seen: at, host: '127.0.0.1',
          services: [NearbyService('renderer', port: tv.port, control: 'http://127.0.0.1:${tv.port}/av')]);
      final cast = HaleyCast();
      expect(await cast.play(d, CastThing.of(file.path, done: () async => dropped++)!), '');
      expect(cast.active, isTrue);
      expect(actions.take(2), ['SetAVTransportURI', 'Play']);
      final got = await (await HttpClient().getUrl(Uri.parse(uri))).close();
      expect(got.headers.contentType?.mimeType, 'image/jpeg');
      expect((await got.expand((b) => b).toList()).length, 5000);
      expect(await HaleyCast().steer('stop'), 'Stopped on Old TV.', reason: 'asked from the other engine');
      expect(actions, contains('Stop'));
      expect((cast.active, dropped), (false, 1));
      await expectLater(HttpClient().getUrl(Uri.parse(uri)).then((r) => r.close()), throwsA(anything), reason: 'nothing is served any more');
      expect(await cast.steer('pause'), isNull);
    });

    test('a Chromecast is told what the file is; a refusal is said and leaves nothing running', () async {
      final song = File('${dir.path}/a.mp3')..writeAsBytesSync(List.filled(100, 1));
      final thing = CastThing.of(song.path)!;
      final ch = _Channel();
      final d = NearbyDevice(ids: {'cast:x'}, found: 'Kitchen', kind: NearbyKind.speaker, seen: at, host: '127.0.0.1', services: const [NearbyService('cast', port: 8009)]);
      CastSession make(NearbyDevice d, CastThing t) => ChromecastSession.withMocks(
          device: CastDevice(id: 'x', name: 'Kitchen', protocol: CastProtocol.chromecast, address: InternetAddress('127.0.0.1'), port: 8009), channel: TypedCastChannel(ch, t));
      final cast = HaleyCast(session: make);
      expect(await cast.play(d, thing), '');
      expect((ch.load!['contentType'], (ch.load!['metadata'] as Map)['metadataType']), ('audio/mpeg', 3));
      expect(await cast.steer('volume', 0.3), 'Volume 30 percent on Kitchen.');
      expect(await cast.steer('pause'), 'Paused on Kitchen.');
      await cast.stop();
      expect(cast.active, isFalse);
      final no = _Channel()..refuse = true;
      final bad = HaleyCast(session: (d, t) => ChromecastSession.withMocks(
          device: CastDevice(id: 'x', name: 'Kitchen', protocol: CastProtocol.chromecast, address: InternetAddress('127.0.0.1'), port: 8009), channel: TypedCastChannel(no, t)));
      expect(await bad.play(d, thing), 'Kitchen answered, but it could not play a.');
      expect((bad.active, no.closed), (false, true));

      bool revoked = false;
      var discarded = 0;
      final changed = _Channel()..duringConnect = () { revoked = true; };
      final stillAllowed = HaleyCast(session: (d, t) => ChromecastSession.withMocks(
        device: CastDevice(id: 'x', name: 'Kitchen', protocol: CastProtocol.chromecast,
          address: InternetAddress.loopbackIPv4, port: 8009),
        channel: TypedCastChannel(changed, t)));
      final guarded = CastThing.of(song.path, done: () async { discarded++; },
        blocked: () async => revoked ? 'No longer allowed.' : null)!;
      expect(await stillAllowed.play(d, guarded), 'No longer allowed.');
      expect((changed.load, changed.closed, stillAllowed.active, discarded), (null, true, false, 1));

    });

    test('kinds a TV cannot take', () {
      expect(CastThing.of('a/report.pdf'), isNull);
      expect(CastThing.of('a/noending'), isNull);
      expect(CastThing.of('a/Trip.MP4')!.title, 'Trip');
    });
  });
}

const _renderer = '''<?xml version="1.0"?><root xmlns="urn:schemas-upnp-org:device-1-0"><device>
<deviceType>urn:schemas-upnp-org:device:MediaRenderer:1</deviceType><friendlyName>Bed &amp; Room TV</friendlyName>
<manufacturer>LG</manufacturer><modelName>OLED</modelName><UDN>uuid:U-9</UDN><serviceList>
<service><serviceType>urn:schemas-upnp-org:service:AVTransport:1</serviceType><controlURL>/av</controlURL></service>
<service><serviceType>urn:schemas-upnp-org:service:RenderingControl:1</serviceType><controlURL>http://10.0.0.9/rc</controlURL></service>
</serviceList></device></root>''';

class _Cast extends HaleyCast {
  bool on = false;
  String wrong = '';
  final did = <String>[];
  @override
  bool get active => on;
  @override
  Future<String> play(NearbyDevice device, CastThing thing) async {
    did.add('play ${device.name} ${thing.mime}');
    return wrong;
  }
}

/// A Chromecast's side of the talk.
class _Channel {
  final _out = StreamController<Map<String, dynamic>>.broadcast();
  bool refuse = false, closed = false;
  Map<String, dynamic>? load;
  void Function()? duringConnect;
  Future<void> connect(String host, {int port = 8009}) async { duringConnect?.call(); }
  Stream<dynamic> get messageStream => _out.stream;
  Future<void> close() async => closed = true;

  void _say(String namespace, Map<String, Object?> payload) =>
      Future.microtask(() => _out.add({'namespace': namespace, 'sourceId': 'receiver-0', 'payload': payload}));

  void sendMessage({required String namespace, required String sourceId, required String destinationId, required String payload}) {
    final m = jsonDecode(payload) as Map<String, dynamic>;
    switch (m['type']) {
      case 'LAUNCH':
        _say('urn:x-cast:com.google.cast.receiver', {
          'type': 'RECEIVER_STATUS', 'requestId': m['requestId'],
          'status': {'applications': [{'appId': 'CC1AD845', 'sessionId': 's', 'transportId': 't'}], 'volume': {'level': 0.5, 'muted': false}},
        });
      case 'LOAD':
        load = m['media'] as Map<String, dynamic>;
        _say('urn:x-cast:com.google.cast.media', refuse
            ? {'type': 'LOAD_FAILED', 'requestId': m['requestId']}
            : {'type': 'MEDIA_STATUS', 'requestId': m['requestId'], 'status': [{'mediaSessionId': 1, 'playerState': 'PLAYING', 'currentTime': 0, 'volume': {'level': 1, 'muted': false}}]});
    }
  }
}
