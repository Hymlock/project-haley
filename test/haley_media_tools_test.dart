import 'package:flutter_test/flutter_test.dart';
import 'package:private_agent/models/task_step.dart';
import 'package:private_agent/services/haley_media_tools.dart';

void main() {
  group('planner surface', () {
    test('actions are namespaced and the prompt stays compact', () {
      expect(HaleyMediaTools.actions, {
        'media_image_generate',
        'media_audio_generate',
        'media_song_generate',
        'media_list',
      });
      for (final action in HaleyMediaTools.actions) {
        expect(HaleyMediaTools.prompt, contains(action), reason: action);
      }
      expect(HaleyMediaTools.prompt.length, lessThan(700));
    });

    test('wants() is a coarse media gate, not a phrase route', () {
      final tools = HaleyMediaTools(images: (_, [__]) async => null, audio: (_, [__]) async => null);
      expect(tools.wants('make me a picture of a teapot and a sound for it'), isTrue);
      expect(tools.wants('what is the weather'), isFalse);
    });
  });

  group('smallest end-to-end: model JSON -> tool -> catalog note', () {
    test('audio goal generates through the existing bridge contract', () async {
      final calls = <String>[];
      final tools = HaleyMediaTools(
        images: (method, [args]) async => throw StateError('unused'),
        audio: (method, [args]) async {
          calls.add(method);
          return switch (method) {
            'available' => true,
            'generate' => {'id': 'g1', 'version': 'v1'},
            _ => null,
          };
        },
      );
      final step = TaskStep.tryParse(
          '{"action":"media_audio_generate","params":{"description":"a wooden door creak","seconds":4},"reasoning":"make the sound","is_complete":false}');
      expect(step, isNotNull);
      final result = await tools.run(step!);
      expect(result.ok, isTrue);
      expect(result.note, contains('Generated audio'));
      expect(result.note, contains('review'));
      expect(calls, ['available', 'generate']);
      expect(tools.observe(), contains('last audio: "a wooden door creak"'));
    });

    test('unavailable engine is a plain failure, never a fake success', () async {
      final tools = HaleyMediaTools(
        images: (_, [__]) async => null,
        audio: (method, [__]) async => method == 'available' ? false : null,
      );
      final result = await tools.run(TaskStep(
          action: 'media_audio_generate', params: const {'description': 'rain'}));
      expect(result.ok, isFalse);
      expect(result.note, contains('not available'));
    });

    test('out-of-range seconds and empty descriptions fail before the bridge', () async {
      var bridgeCalls = 0;
      final tools = HaleyMediaTools(
        images: (_, [__]) async => bridgeCalls++,
        audio: (_, [__]) async => bridgeCalls++,
      );
      expect(
          (await tools.run(TaskStep(
                  action: 'media_audio_generate',
                  params: const {'description': 'rain', 'seconds': 30})))
              .ok,
          isFalse);
      expect(
          (await tools.run(TaskStep(action: 'media_image_generate', params: const {}))).ok,
          isFalse);
      expect(bridgeCalls, 0);
    });
  });
}
