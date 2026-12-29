import 'dart:async';
import 'dart:io';
import 'package:private_agent/services/haley_voice_chat_controller.dart';

Future<void> main() async {
  var checks = 0;
  void check(bool value, String label) {
    if (!value) throw StateError(label);
    checks++;
  }

  final calls = <(String, List<Map<String, String>>)>{};
  final spoken = <String>[];
  final delayed = Completer<String>();
  final canceledPlay = Completer<void>();
  final playReached = Completer<void>();
  var stops = 0;
  final voice = HaleyVoiceChatController(
    (prompt, history) async {
      calls.add((prompt, history));
      if (prompt == 'delay') return delayed.future;
      if (prompt == 'broken') throw const FormatException();
      if (prompt == 'stop playback') return 'playing';
      return 'local reply';
    },
    (value) async {
      spoken.add(value);
      if (value == 'playing') {
        playReached.complete();
        await canceledPlay.future;
      }
    },
    () => stops++,
  );
  void access(bool visible, bool unlocked, bool mic) => voice.updateAccess(
    visible: visible,
    unlocked: unlocked,
    audioAllowed: mic,
  );
  check(
    await voice.handleTranscript('ambient') == VoiceTurnResult.ignored,
    'closed ignores speech',
  );
  access(true, false, true);
  check(
    await voice.handleTranscript('locked') == VoiceTurnResult.ignored,
    'lock gate',
  );
  access(true, true, false);
  check(
    await voice.handleTranscript('denied') == VoiceTurnResult.ignored,
    'permission gate',
  );
  access(true, true, true);
  check(
    await voice.handleTranscript('') == VoiceTurnResult.ignored,
    'empty ignored',
  );
  check(
    await voice.handleTranscript('hi') == VoiceTurnResult.spoken,
    'first answer',
  );
  check(
    await voice.handleTranscript('and then?') == VoiceTurnResult.spoken,
    'follow-up',
  );
  check(
    calls.last.$2.length == 2 && calls.last.$2.first['content'] == 'hi',
    'follow-up received prior real turn',
  );
  check(spoken.length == 2, 'no stray answers');
  final old = voice.handleTranscript('delay');
  check(voice.isBusy, 'busy while the model is generating');
  check(
    await voice.handleTranscript('other') == VoiceTurnResult.ignored,
    'one response at a time',
  );
  check(
    voice.isBusy,
    'discarding another utterance must not clear the active turn',
  );
  voice.interrupt();
  check(!voice.isBusy, 'explicit interruption clears only that turn');
  delayed.complete('private late answer');
  check(
    await old == VoiceTurnResult.cancelled && spoken.length == 2,
    'barge-in blocks stale playback',
  );
  final play = voice.handleTranscript('stop playback');
  await playReached.future;
  check(voice.isBusy, 'busy until the audio ends');
  access(true, false, true);
  canceledPlay.complete();
  check(
    await play == VoiceTurnResult.cancelled && stops == 2,
    'lock cancels playback',
  );
  access(true, true, true);
  check(
    await voice.handleTranscript('again') == VoiceTurnResult.spoken &&
        calls.last.$2.isEmpty,
    'lock clears remembered session',
  );
  check(
    await voice.handleTranscript('broken') == VoiceTurnResult.error,
    'failure reports no success',
  );
  for (var i = 0; i < 6; i++) {
    check(
      await voice.handleTranscript('step $i') == VoiceTurnResult.spoken,
      'bounded sequence',
    );
  }
  check(calls.last.$2.length <= 6, 'retains at most three completed pairs');
  access(false, true, true);
  check(
    await voice.handleTranscript('background') == VoiceTurnResult.ignored,
    'background never uses model',
  );
  stdout.writeln('PASS: $checks local voice conversation lifecycle checks');
}
