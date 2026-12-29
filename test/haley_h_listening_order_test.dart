import 'package:flutter_test/flutter_test.dart';
import 'package:private_agent/services/haley_first_slice.dart';
import 'package:private_agent/services/haley_listening_order.dart';
import 'package:private_agent/services/jarvis_service.dart';

void main() {
  test(
    'an exact hands-free switch is not the same as starting one conversation',
    () {
      expect(foregroundHandsFreeToggle('activate always on'), isTrue);
      expect(foregroundHandsFreeToggle('turn off always on'), isFalse);
      expect(foregroundHandsFreeToggle('how do I turn off always on'), isNull);
      expect(foregroundHandsFreeToggle('start listening'), isNull);
      expect(foregroundHandsFreeToggle('stop listening'), isNull);
    },
  );

  test(
    'a standalone task cancellation stays distinct from ending the talk',
    () {
      for (final phrase in [
        'stop',
        'cancel',
        'abort',
        'please cancel the current task!',
        'stop task',
        'stop this task now',
      ]) {
        expect(
          HaleyListeningOrder.forScreen(phrase),
          HaleyListeningOrder.cancelTask,
          reason: phrase,
        );
        expect(
          HaleyListeningOrder.interruptsTask(phrase.toLowerCase()),
          true,
          reason: phrase,
        );
      }
      for (final phrase in ['thank you', 'go to sleep', "that's all"]) {
        expect(
          HaleyListeningOrder.forScreen(phrase),
          HaleyListeningOrder.standDown,
          reason: phrase,
        );
        expect(
          HaleyListeningOrder.interruptsTask(phrase),
          false,
          reason: phrase,
        );
      }
    },
  );

  test(
    'task words embedded in another request do not preempt that request',
    () {
      for (final phrase in [
        'what does "stop task" mean?',
        'write down cancel task',
        'make a picture named stop task',
        "don't stop the task",
        'cancel the timer',
        'stop recording',
      ]) {
        expect(HaleyListeningOrder.forScreen(phrase), isNull, reason: phrase);
        expect(
          HaleyListeningOrder.interruptsTask(phrase),
          false,
          reason: phrase,
        );
      }
    },
  );

  test(
    'wake aliases and active recording keep the existing listener behavior',
    () {
      expect(
        JarvisService.isStopListening('Hey Haley, stop listenin now.'),
        true,
      );
      expect(
        HaleyListeningOrder.endsConversation(
          'stop recording',
          studioRecording: false,
        ),
        false,
      );
      expect(
        HaleyListeningOrder.endsConversation(
          'stop recording',
          studioRecording: true,
        ),
        false,
      );
      expect(JarvisService.isStopListening('stop the song'), false);
    },
  );
}
