// Picture settings said with the request or set by hand go to the picture maker the same way,
// and the answer says what was really made.
import 'dart:async';

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:private_agent/services/haley_image_voice_intent.dart';
import 'package:private_agent/services/haley_picture_options.dart';
import 'package:private_agent/services/haley_skill_book.dart';
import 'package:private_agent/services/wake_image_tool.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  setUp(() => HaleyPictureOptions.lastSeed = null);

  test('plain requests send the bare prompt as before', () {
    final a = HaleyPictureOptions.read('a green rabbit');
    expect(a.custom, isFalse);
    expect(a.args(), 'a green rabbit');
    expect(a.args(jobId: 'j1'), {'prompt': 'a green rabbit', 'jobId': 'j1'});
    // Shape words inside the picture itself are not settings.
    expect(HaleyPictureOptions.read('a big dog on a wide beach').custom, isFalse);
  });

  test('shape, size, steps and seed are read and taken out of the prompt', () {
    final w = HaleyImageVoiceIntent.fromOwnerTranscript('make a wide picture of a lighthouse with 8 steps')! as GenerateLocalImage;
    final a = HaleyPictureOptions.read(w.description);
    expect((a.prompt, a.width, a.height, a.steps, a.seed), ('a lighthouse', 768, 512, 8, null));
    final b = HaleyPictureOptions.read('a castle at 1024 by 768, seed 42');
    expect((b.prompt, b.width, b.height, b.seed), ('a castle', 1024, 768, 42));
    expect(b.args(), {'prompt': 'a castle', 'seed': 42, 'width': 1024, 'height': 768});
    final c = HaleyPictureOptions.read('a forest in portrait format in more detail');
    expect((c.prompt, c.width, c.height, c.steps), ('a forest', 512, 768, 8));
    expect(HaleyPictureOptions.read('a ship using 40 steps').steps, 12, reason: 'capped');
  });

  test('"same seed" reuses the last picture\'s seed, and the answer words what was made', () {
    expect(HaleyPictureOptions.read('a fox with the same seed').seed, isNull);
    final ask = HaleyPictureOptions.read('a fox in wide format');
    final how = HaleyPictureOptions.made({'seed': 777, 'model': 'FLUX', 'width': 768, 'height': 512, 'steps': 4}, ask);
    expect(how, 'Made with FLUX at 768 by 512, 4 steps, seed 777.');
    expect(HaleyPictureOptions.lastSeed, 777);
    final again = HaleyPictureOptions.read('a fox with the same seed');
    expect((again.prompt, again.seed), ('a fox', 777));
    final small = HaleyPictureOptions.made({'seed': 1, 'model': 'SDXS', 'width': 384, 'height': 384, 'steps': 1}, ask);
    expect(small, contains('one square size'));
    expect(HaleyPictureOptions.made({'seed': 5}, HaleyPictureOptions.read('a cat')), isNull);
    // The small model standing in for FLUX is said, never quiet; with nothing to say nothing is added.
    expect(HaleyPictureOptions.made({'seed': 5, 'note': 'I used the small one.'}, HaleyPictureOptions.read('a cat')), 'I used the small one.');
    expect(HaleyPictureOptions.made({'seed': 5, 'note': ''}, HaleyPictureOptions.read('a cat')), isNull);
    expect(HaleyPictureOptions.note({'note': 'x'}), ' x');
  });

  test('the wake image tool sends the settings and says what was made', () async {
    const channel = MethodChannel('com.local.haley/generated_images');
    final messenger = TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
    Object? sent;
    messenger.setMockMethodCallHandler(channel, (call) async {
      switch (call.method) {
        case 'available':
          return true;
        case 'generate':
          sent = call.arguments;
          return {'id': 'g1234567890123-abcdef12', 'version': 'a' * 64, 'preview': Uint8List.fromList([1, 2, 3]), 'seed': 9,
            'model': 'FLUX', 'width': 512, 'height': 768, 'steps': 8};
      }
      return null;
    });
    addTearDown(() => messenger.setMockMethodCallHandler(channel, null));
    final said = await WakeImageTool(onQueue: (work, stop) => work()).run(const GenerateLocalImage('a tower in tall format with 8 steps'));
    expect(sent, {'prompt': 'a tower', 'width': 512, 'height': 768, 'steps': 8});
    expect(said, contains('Made with FLUX at 512 by 768, 8 steps, seed 9.'));
  });

  test('accepted voice picture cleared in queue cannot enter the Android renderer', () async {
    const channel = MethodChannel('com.local.haley/generated_images');
    final messenger = TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
    final calls = <String>[];
    messenger.setMockMethodCallHandler(channel, (call) async {
      calls.add(call.method);
      if (call.method == 'available') return true;
      if (call.method == 'generate') fail('Cleared voice turn reached the native renderer');
      return null;
    });
    addTearDown(() => messenger.setMockMethodCallHandler(channel, null));
    final entered = Completer<void>();
    final release = Completer<void>();
    final wake = WakeImageTool(onQueue: (make, _) async {
      entered.complete();
      await release.future;
      return make();
    });
    final intent = HaleyImageVoiceIntent.fromOwnerTranscript('make a picture of a green lighthouse');
    expect(intent, isA<GenerateLocalImage>());
    final reply = wake.run(intent!);
    await entered.future;
    wake.clear();
    release.complete();
    expect(await reply, isEmpty);
    expect(wake.presentation.value, isNull);
    expect(calls, ['available', 'cancel']);
  });

  test('the skill book still finds picture requests with settings', () {
    expect(HaleySkillBook.match('make a wide picture of a lighthouse with 8 steps')?.id, 'media.picture');
  });
}
