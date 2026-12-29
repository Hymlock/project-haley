import 'dart:async';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:flutter/material.dart' show Icons;
import 'package:private_agent/services/haley_live_camera.dart';
import 'package:private_agent/services/haley_shelf_catalog.dart';

/// Records every call to the camera and answers like the Android side.
final class _Camera implements LiveCameraEngine {
  final calls = <String>[];
  bool savedVideo = true;
  String text = 'Salida de emergencia. No fumar en el edificio.';
  bool opens = true, fresh = false, held = false, lightOk = true;

  @override
  Future<Map<String, Object?>> call(String method, [Map<String, Object?> args = const {}]) async {
    calls.add(args.isEmpty ? method : '$method $args');
    return switch (method) {
      'open' => opens ? {'ok': true, 'fresh': fresh} : {'ok': false, 'message': 'Unlock the phone first, then ask again.'},
      'held' => {'ok': held, 'status': held ? 'OK' : 'NO'},
      'frame' => {'ok': true, 'image': Uint8List.fromList([0xff, 0xd8, 1, 2, 3])},
      'readText' => {'ok': true, 'text': text},
      'photo' => {'ok': true, 'name': 'Haley photo', 'place': 'Pictures/Haley'},
      'zoom' => {'ok': true, 'times': 2.0},
      'light' => {'ok': lightOk, if (!lightOk) 'message': 'This camera has no flash.'},
      'startVideo' => {'ok': true},
      'stopVideo' => {'ok': true, 'place': 'Movies/Haley', 'savedVideo': savedVideo},
      'close' => {'ok': true, 'savedVideo': savedVideo && calls.contains('startVideo')},
      _ => {'ok': true},
    };
  }
}

void main() {
  late _Camera cam;
  late HaleyLiveCamera haley;
  final asked = <String>[];
  final translated = <String>[];

  setUp(() {
    cam = _Camera();
    asked.clear();
    translated.clear();
    haley = HaleyLiveCamera(
      engine: cam,
      vision: (jpeg, q) async {
        asked.add(q);
        return 'A red coffee mug on a wooden desk.';
      },
      translate: (text, from, to) async {
        translated.add('$from>$to $text');
        return 'Emergency exit. No smoking in the building.';
      },
    );
  });

  Future<String> say(String t) async {
    expect(haley.wants(t), isTrue, reason: t);
    return (await haley.answer(t))!;
  }

  test('"open my camera and tell me what this is" opens Haley\'s camera and describes the frame', () async {
    expect(await say('Hey Haley, open my camera and tell me what this is'), 'A red coffee mug on a wooden desk.');
    expect(cam.calls.first, 'open {mode: look}');
    expect(cam.calls, contains('frame'));
    expect(cam.calls.last, 'caption {text: A red coffee mug on a wooden desk.}', reason: 'the answer shows over the preview');
    expect(await say('what about this'), isNotEmpty, reason: 'follow-ups while the camera is open');
    expect(await say('how many cups are there'), 'A red coffee mug on a wooden desk.');
    expect(asked.last, contains('how many cups are there'));
  });

  test('"open my camera and translate this" reads the text on the phone and translates it', () async {
    expect(await say('open my camera and translate this for me'), 'From Spanish: Emergency exit. No smoking in the building.');
    expect(cam.calls, containsAllInOrder(['open {mode: read}', 'readText']));
    expect(translated.single, startsWith('es>en Salida de emergencia'));
    cam.text = 'Good morning';
    expect(await say('translate this to French'), 'From English: Emergency exit. No smoking in the building.');
    expect(translated.last, 'en>fr Good morning');
    cam.text = '';
    expect(await say('read this'), contains('do not see any text'));
  });

  test('a newer preview tap takes over before an older voice answer can replace it', () async {
    final inferenceStarted = Completer<void>();
    final older = Completer<String>();
    final spoken = <String>[];
    final h = HaleyLiveCamera(engine: cam, vision: (_, __) {
      inferenceStarted.complete();
      return older.future;
    })..say = spoken.add;
    final pending = h.answer('open my camera and tell me what this is');
    await inferenceStarted.future.timeout(const Duration(seconds: 2));
    final latest = await h.tapped('read');
    expect(latest, contains('Salida de emergencia'));
    expect(spoken, [latest]);
    older.complete('The abandoned visual answer.');
    expect(await pending, contains('request ended'));
    expect(cam.calls.where((call) => call.contains('The abandoned visual answer.')), isEmpty);
  });

  test('closing the live sign request suppresses a late translation', () async {
    var active = true;
    final h = HaleyLiveCamera(
      engine: cam,
      translate: (_, __, ___) async {
        active = false;
        return 'Do not show this late result.';
      },
    );
    expect(await h.answer('translate this sign', stillActive: () => active),
        contains('did not show a translation'));
    expect(cam.calls, containsAllInOrder(['open {mode: read, live: true}', 'readText']));
    expect(cam.calls.where((x) => x.startsWith('caption')), isEmpty);
  });

  test('the camera-specific flash wording operates only the open preview', () async {
    expect(await haley.answer('turn on the flash for the camera'),
        'Open Haley’s camera first to turn on its flash.');
    expect(cam.calls, isEmpty);
    await say('open my camera');
    cam.calls.clear();
    expect(await say('turn on the flash for the camera'), 'The light is on.');
    expect(cam.calls.where((call) => call.startsWith('light')), ['light {on: true}']);
    cam.calls.clear();
    expect(await say('turn off the flash for the camera'), 'The light is off.');
    expect(cam.calls.where((call) => call.startsWith('light')), ['light {on: false}']);
    expect(cam.calls.where((call) => call.startsWith('open')), isEmpty);
    cam.lightOk = false;
    expect(await say('turn on the camera flash'), 'This camera has no flash.');

    final wakeEngine = _Camera();
    final wake = HaleyLiveCamera(
      engine: wakeEngine,
      vision: (jpeg, q) async => 'No image expected.',
      translate: (text, from, to) async => text,
      card: true,
    );
    expect(await wake.answer("open Haley's live camera"), isNotNull);
    wakeEngine.calls.clear();
    expect(await wake.answer('turn on the flash for the camera'), 'The light is on.');
    expect(wakeEngine.calls.where((call) => call.startsWith('light')), ['light {on: true}']);
    expect(wakeEngine.calls.where((call) => call.startsWith('open')), isEmpty);
  });

  test('the light and zoom are the camera\'s while it is open, and nobody else\'s words', () async {
    for (final t in ['turn on the light', 'zoom in', "it's too dark"]) {
      expect(haley.wants(t), isFalse, reason: t);
      expect(haley.takes(t), isFalse, reason: t);
    }
    await say('open my camera and tell me what this is');
    expect(haley.takes('turn on the flashlight'), isTrue, reason: 'before the everyday flashlight command');
    expect(await say('Haley, turn on the light'), 'The light is on.');
    expect(cam.calls, contains('light {on: true}'));
    expect(await say('turn the flash off'), 'The light is off.');
    expect(await say('zoom in a little bit'), 'Zoom is at 2 times.');
    expect(cam.calls, contains('zoom {step: 1.4}'));
    await say('zoom to three times');
    expect(cam.calls, contains('zoom {times: 3.0}'));
    expect(haley.wants('turn on the lights in the kitchen'), isFalse);
  });

  test('"open my camera and take a picture" saves it and says where', () async {
    expect(await say('Hey Haley, open my camera and take a picture.'), startsWith('Took the picture and saved it to your Haley folder. What should I do with it?'));
    expect(cam.calls, containsAllInOrder(['open {mode: photo}', 'photo']));
    expect(await say('take another photo'), startsWith('Took the picture'));
  });

  test('a missing video receipt cannot be announced as a save', () async {
    cam.savedVideo = false;
    await say('open my camera and start recording video');
    expect(await say('stop recording'), contains('could not verify'));
    await say('start recording');
    expect(await say('close the camera'), contains('could not verify'));
  });

  test('"open my camera and start recording video", then stop by voice, then close', () async {
    expect(await say('open my camera and start recording video'), 'Recording. Say stop recording when you are done.');
    expect(haley.recording, isTrue);
    expect(await say('stop recording'), 'Stopped. The video is saved to your Haley folder.');
    expect(await say('start recording'), startsWith('Recording'));
    expect(await say('close the camera'), 'Closed the camera and saved the video.');
    expect(haley.open, isFalse);
    expect(haley.wants('stop recording'), isFalse, reason: 'with the camera closed, other tools own it');
  });

  test('"take a picture", a selfie and a timer take it, from the card too, and a closed camera is known', () async {
    final card = HaleyLiveCamera(engine: cam, card: true, tick: Duration.zero);
    expect(card.takes('take a selfie in 3 seconds'), isTrue);
    expect(await card.answer('take a selfie in 3 seconds'), startsWith('Took the picture and saved it to your Haley folder.'));
    expect(cam.calls.first, 'open {mode: photo, front: true}');
    expect(cam.calls.where((c) => c.startsWith('caption')).take(3), ['caption {text: 3}', 'caption {text: 2}', 'caption {text: 1}']);
    card.open = false;
    expect(card.wants('open the camera'), isFalse, reason: "the phone's own camera app");
    expect(card.wants('open my camera and tell me what this is'), isTrue);
    for (final t in ['take a photo', 'Take a picture.', 'record a video', 'take a picture with the front camera', 'take a photo with a ten second timer']) {
      expect(card.takes(t), isTrue, reason: t);
    }
    for (final t in ['take a picture of my screen', 'take a note', 'what is this', 'flip the picture']) {
      expect(card.takes(t), isFalse, reason: t);
    }
  });

  test('"take a picture and ..." takes it, then does what was asked with that picture, from either side', () async {
    for (final (t, then) in [
      ('take a picture and tell me what it is', 'frame'),
      ('Haley, take a picture of this and tell me what this is', 'frame'),
      ('take a photo of the sign and translate it', 'readText'),
      ('snap a pic of this menu and translate it to English', 'readText'),
      ('take a picture and read it to me', 'readText'),
      ('take a picture of my homework and solve it', 'frame'),
      ('take a picture with your camera and identify it', 'frame'),
    ]) {
      for (final card in [true, false]) {
        cam.calls.clear();
        final h = HaleyLiveCamera(engine: cam, card: card, tick: Duration.zero, vision: haley.vision, translate: haley.translate);
        expect(h.takes(t), isTrue, reason: t);
        expect(await h.answer(t), isNotEmpty);
        expect(cam.calls, containsAllInOrder(['photo', then]), reason: t);
      }
    }
    for (final t in ['take a picture and send it to Sam', 'take a picture of my screen and tell me what it is', 'take a picture and set it as my wallpaper']) {
      expect(haley.takes(t), isFalse, reason: t);
    }
  });

  test('a camera that just opened waits for the owner to aim, and uses the picture taken by touch', () async {
    cam.fresh = true;
    final h = HaleyLiveCamera(engine: cam, tick: Duration.zero, vision: haley.vision, translate: haley.translate);
    await h.answer('take a picture and tell me what it is');
    expect(cam.calls.where((c) => c.contains('Point me at it')), hasLength(3));
    expect(cam.calls, contains('photo'));
    cam.calls.clear();
    cam.held = true;
    h.open = false;
    await h.answer('take a picture and tell me what it is');
    expect(cam.calls, isNot(contains('photo')), reason: 'the owner already took it');
    expect(cam.calls, contains('frame'));
  });

  test('the choices on the camera answer like their words and are said', () async {
    final said = <String>[];
    haley.say = said.add;
    expect(await haley.tapped('describe'), 'A red coffee mug on a wooden desk.');
    expect(await haley.tapped('translate'), startsWith('From Spanish'));
    expect(await haley.tapped('read'), startsWith('It says'));
    expect(await haley.tapped('solve'), isNotEmpty);
    expect(asked.last, startsWith('Solve what'));
    expect(await haley.tapped('format'), isNull);
    expect(said, hasLength(4));
  });

  test('the shelf opens the camera it describes, from either side', () {
    final says = [for (final s in haleyShelf) for (final e in s.entries) if (e.icon == Icons.camera_outlined || e.title.contains('camera')) ?e.say];
    expect(says, ["open Haley's camera"]);
    for (final s in says) {
      for (final card in [true, false]) {
        expect(HaleyLiveCamera(engine: cam, card: card).takes(s), isTrue, reason: s);
      }
    }
  });

  test('closed camera stop and close never open it, document scanning reads the frame', () async {
    expect(await say('stop recording video'), contains('not recording'));
    expect(await say('close camera'), contains('already closed'));
    expect(cam.calls, isEmpty);
    expect(await say('scan this document'), contains('Salida'));
    expect(cam.calls.where((c) => c.startsWith('readText')), hasLength(1));
  });

  test('a locked phone is said plainly; ordinary requests are not camera requests', () async {
    cam.opens = false;
    expect(await say('open the camera and tell me what this is'), 'Unlock the phone first, then ask again.');
    for (final t in ['what is this song', 'read my messages', 'translate hello to Spanish', 'open pandora', 'record a voice note']) {
      expect(haley.wants(t), isFalse, reason: t);
    }
  });

  test('language guess for text read from a picture', () {
    expect(HaleyLiveCamera.guessLanguage('Salida de emergencia. No fumar en el edificio.'), 'es');
    expect(HaleyLiveCamera.guessLanguage('Sortie de secours. Ne pas fumer dans le bâtiment.'), 'fr');
    expect(HaleyLiveCamera.guessLanguage('Notausgang. Bitte nicht rauchen.'), 'de');
    expect(HaleyLiveCamera.guessLanguage('非常口'), 'zh');
    expect(HaleyLiveCamera.guessLanguage('出口はこちらです'), 'ja');
    expect(HaleyLiveCamera.guessLanguage('Выход'), 'ru');
    expect(HaleyLiveCamera.guessLanguage('Exit this way'), 'en');
  });

  test('the solver and "what do you see" are this camera now (owner, Dec 9), even with it closed', () async {
    expect(haley.open, isFalse);
    for (final s in ['solve this', 'split this bill', 'solve this equation', 'what do you see', 'look at this', 'what am I holding', 'identify this', 'identify this plant', 'what kind of bird is that', 'use your camera to tell me what this is']) {
      expect(haley.wants(s), isTrue, reason: s);
    }
    for (final s in ['what is this', 'what kind of music is this', 'identify this song', 'look at this screen', 'solve my problem with my landlord']) {
      expect(haley.wants(s), isFalse, reason: s);
    }
    final said = await haley.answer('open my camera and solve this');
    expect(cam.calls.first, contains('open'));
    expect(asked.single, startsWith('Solve what the camera sees'));
    expect(said, isNotEmpty);
  });
}
