import 'dart:typed_data';

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:private_agent/services/haley_code_reader.dart';
import 'package:private_agent/services/haley_live_camera.dart';
import 'package:private_agent/services/haley_screen_only.dart';

final class _Camera implements LiveCameraEngine {
  final calls = <String>[];
  int frames = 0;
  bool opens = true;

  @override
  Future<Map<String, Object?>> call(String method, [Map<String, Object?> args = const {}]) async {
    calls.add(args.isEmpty ? method : '$method $args');
    if (method == 'open' && !opens) return {'ok': false, 'message': 'Unlock the phone first, then ask again.'};
    if (method == 'frame') return {'ok': true, 'image': Uint8List.fromList([9, ++frames])};
    return {'ok': true};
  }
}

void main() {
  final binding = TestWidgetsFlutterBinding.ensureInitialized();
  const channel = MethodChannel('haley/picture');
  late _Camera cam;
  late Map<int, Map<String, Object?>> codes; // by the last byte of the picture
  final opened = <Uri>[], shown = <String>[];
  Uint8List? up, screen;
  var now = DateTime(2026, 12, 12, 9);

  HaleyCodeReader reader({bool card = false}) => HaleyCodeReader(
        card: card,
        camera: () => HaleyLiveCamera(engine: cam, tick: Duration.zero),
        up: () => up,
        picture: () async => null,
        screen: () async => screen,
        open: (u) async {
          opened.add(u);
          return true;
        },
        show: (b, label) => shown.add(label),
        clock: () => now,
      );

  setUp(() {
    cam = _Camera();
    codes = {};
    up = screen = null;
    opened.clear();
    shown.clear();
    binding.defaultBinaryMessenger.setMockMethodCallHandler(channel, (c) async {
      final a = c.arguments as Map;
      if (c.method == 'qrMake') return {'status': 'OK', 'bytes': Uint8List.fromList([1])};
      return codes[(a['bytes'] as Uint8List).last] ?? {'status': 'NOT_FOUND'};
    });
  });

  test('every way of asking, and where each one looks', () {
    const asks = {
      'Haley, scan the QR code.': CodePlace.any,
      'read this barcode': CodePlace.any,
      "what's this QR code": CodePlace.any,
      'can you scan a Q.R. code please': CodePlace.any,
      'what does this bar code say?': CodePlace.any,
      'open my camera and scan the QR code': CodePlace.any,
      'scan the barcode with the camera': CodePlace.camera,
      'scan the barcode on this cereal box': CodePlace.camera,
      'read the QR code in this picture': CodePlace.picture,
      'what does the QR code in that photo say': null,
      'what does the QR code on my screen': CodePlace.screen,
      'read the qr code on my screen': CodePlace.screen,
    };
    asks.forEach((said, where) {
      if (where != null) expect(HaleyCodeReader.place(said), where, reason: said);
    });
    for (final other in ['what is a QR code', 'how do barcodes work', 'read this page', 'read the code in main.dart', 'make a QR code for my wifi', 'scan this document', 'find my QR code photo']) {
      expect(HaleyCodeReader.place(other), isNull, reason: other);
    }
    expect(HaleyScreenOnly.find('scan the QR code'), isNull, reason: 'the owner is not sent to her screen for it');
  });

  test('the camera looks until it finds the code; the link opens only on "open it"', () async {
    codes[3] = {'status': 'OK', 'text': 'https://menu.example/table/4', 'format': 'QR_CODE'};
    final r = reader();
    expect(r.wants('scan the QR code'), isTrue);
    final said = (await r.answer('scan the QR code'))!.spoken;
    expect(said, 'It goes to https://menu.example/table/4. Say "open it" and I will.');
    expect(cam.frames, 3);
    expect(cam.calls.first, 'open {mode: look, front: false, live: true}');
    expect(cam.calls.last, 'caption {text: $said}');
    expect(opened, isEmpty);
    expect(r.wants('yes, open it'), isTrue);
    expect((await r.answer('yes, open it'))!.spoken, 'Opening menu.example.');
    expect(opened.single.toString(), 'https://menu.example/table/4');
    expect(r.wants('open it'), isFalse, reason: 'once');
  });

  test('the offer ends with the next request, and after a minute', () async {
    codes[1] = {'status': 'OK', 'text': 'https://a.example', 'format': 'QR_CODE'};
    final r = reader();
    await r.answer('scan the qr code');
    expect(r.wants('find my report'), isFalse);
    expect(r.wants('open it'), isFalse);
    cam = _Camera();
    await r.answer('scan the qr code');
    now = now.add(const Duration(minutes: 2));
    expect(r.wants('open it'), isFalse);
  });

  test('from the card the link goes to the phone side, which checks the lock', () async {
    codes[1] = {'status': 'OK', 'text': 'https://a.example/x', 'format': 'QR_CODE'};
    final r = reader(card: true);
    await r.answer('scan the qr code');
    expect((await r.answer('open the link'))!.result, {'launch': 'haley-link:https://a.example/x'});
    expect(opened, isEmpty);
  });

  test('the picture that is up is read first; without a code in it the camera opens', () async {
    up = Uint8List.fromList([77]);
    codes[77] = {'status': 'OK', 'text': 'hello', 'format': 'QR_CODE'};
    expect((await reader().answer('scan the qr code'))!.spoken, 'It says: hello');
    expect(cam.calls, isEmpty);
    codes = {1: {'status': 'OK', 'text': '5012345678900', 'format': 'EAN_13'}};
    expect((await reader().answer('scan the barcode'))!.spoken, 'It is a product barcode, number 5012345678900.');
    expect((await reader().answer('read the qr code in this picture'))!.spoken, 'I do not see a code in that picture.');
  });

  test('the screen, a locked phone, and nothing found', () async {
    expect((await reader().answer('read the qr code on my screen'))!.spoken, contains('Screen Control'));
    screen = Uint8List.fromList([5]);
    expect((await reader().answer('read the qr code on my screen'))!.spoken, 'I do not see a code on your screen.');
    expect((await reader().answer('scan the qr code'))!.spoken, startsWith('I do not see a code. Hold it flat'));
    cam.opens = false;
    expect((await reader().answer('scan the qr code'))!.spoken, 'Unlock the phone first, then ask again.');
  });

  test('invisible direction controls do not survive QR readback', () {
    for (final code in [0x200b, 0x200f, 0x202a, 0x202e, 0x2066, 0x2069]) {
      final hidden = String.fromCharCode(code);
      final result = HaleyCodeReader.told({'text': 'first${hidden}second'});
      expect(result.say, contains('first second'));
      expect(result.link, isNull);
    }
  });

  test('what a code holds, in words', () {
    String say(String text) => HaleyCodeReader.told({'text': text, 'format': 'QR_CODE'}).say;
    expect(say(r'WIFI:T:WPA;S:Cafe\; Blue;P:s3cret\:x;;'), 'It is for the Wi-Fi network Cafe; Blue. The password is s3cret:x');
    expect(say('WIFI:T:nopass;S:Guest;;'), 'It is for the Wi-Fi network Guest. It has no password.');
    expect(say('tel:+15550100'), 'It is a phone number: +15550100.');
    expect(say('BEGIN:VCARD\nVERSION:3.0\nN:Doe;Jo\nFN:Jo Doe\nTEL;TYPE=CELL:555-0100\nEND:VCARD'), 'It is a contact card: Jo Doe, 555-0100.');
    expect(HaleyCodeReader.told({'text': 'javascript:alert(1)'}).link, isNull);
    expect(HaleyCodeReader.told({'text': 'intent://x#Intent;end'}).link, isNull);
  });

  test('a QR code is made from the owner\'s own letters', () async {
    expect(HaleyCodeReader.made('Make a QR code for Haley.example/Menu'), 'Haley.example/Menu');
    expect(HaleyCodeReader.made('make a QR code for example dot com slash menu'), 'example.com/menu');
    expect(HaleyCodeReader.made('make a qr code for this link'), isNull);
    expect((await reader().answer('make a QR code that says Table Four'))!.spoken, 'Here is the QR code for Table Four.');
    expect(shown, ['QR code: Table Four']);
  });
}
