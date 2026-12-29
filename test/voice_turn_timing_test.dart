import 'package:flutter_test/flutter_test.dart';
import 'package:private_agent/services/voice_turn_timing.dart';

class FakeClock extends Stopwatch {
  int now = 0;
  @override
  int get elapsedMilliseconds => now;
}

void main() {
  late FakeClock clock;
  late VoiceTurnTimer timer;
  setUp(() {
    clock = FakeClock();
    timer = VoiceTurnTimer(clock: clock, capacity: 3);
  });

  void at(int ms, VoicePhase p) {
    clock.now = ms;
    timer.mark(p);
  }

  test('a full turn splits ASR, routing, model, synthesis and endpoint-to-audio', () {
    at(1000, VoicePhase.captureEnd);
    at(1400, VoicePhase.transcript);
    at(1410, VoicePhase.chatStart);
    timer.noteNative(NativeChatTiming.fromChannel({'provisionMs': 5, 'nativeMs': 9000}));
    at(10500, VoicePhase.chatDone);
    at(10520, VoicePhase.speakStart);
    at(11300, VoicePhase.playbackRequested);
    final t = timer.history.single;
    expect([t.asrMs, t.routingMs, t.modelMs, t.synthesisMs, t.endpointToPlaybackMs], [400, 10, 9090, 780, 10300]);
    expect(t.native!.nativeMs, 9000);
    expect(t.cancelled, isFalse);
    expect(t.summary(), 'asr=400 route=10 model=9090 provision=5 native=9000 ttsToPlay=780 endpointToPlayback=10300');
    expect(timer.inTurn, isFalse);
  });

  test('a barge-in or a new endpoint closes the open turn as cancelled', () {
    at(0, VoicePhase.captureEnd);
    at(300, VoicePhase.transcript);
    at(5000, VoicePhase.captureEnd);
    expect(timer.history.single.cancelled, isTrue);
    timer.abandon();
    expect(timer.history.length, 2);
    expect(timer.inTurn, isFalse);
  });

  test('marks without an open turn are ignored; each phase keeps its first mark', () {
    at(10, VoicePhase.chatDone);
    at(20, VoicePhase.playbackRequested);
    expect(timer.history, isEmpty);
    at(100, VoicePhase.transcript); // no endpoint reported: the turn starts here
    at(150, VoicePhase.chatStart);
    at(900, VoicePhase.chatStart);
    at(1000, VoicePhase.playbackRequested);
    final t = timer.history.single;
    expect(t.asrMs, isNull);
    expect(t.marks[VoicePhase.chatStart], 50);
    expect(t.summary(), contains('asr=-'));
  });

  test('only the last turns are kept, in memory', () {
    for (var i = 0; i < 5; i++) {
      at(i * 100, VoicePhase.captureEnd);
      at(i * 100 + 10, VoicePhase.playbackRequested);
    }
    expect(timer.history.length, 3);
    expect(timer.history.first.marks[VoicePhase.playbackRequested], 10);
  });

  test('native timing accepts only non-negative integers', () {
    expect(NativeChatTiming.fromChannel(null), isNull);
    expect(NativeChatTiming.fromChannel({'provisionMs': -1, 'nativeMs': 3}), isNull);
    expect(NativeChatTiming.fromChannel({'provisionMs': 1, 'nativeMs': '3'}), isNull);
    final t = NativeChatTiming.fromChannel({'provisionMs': 1, 'nativeMs': 3, 'promptChars': 'x'})!;
    expect(t.promptChars, isNull);
  });

  test('summaries hold numbers and labels only, never text', () {
    at(0, VoicePhase.captureEnd);
    at(5, VoicePhase.playbackRequested);
    expect(timer.history.single.summary(), matches(RegExp(r'^[a-zA-Z]+=[0-9-]+( [a-zA-Z]+=[0-9-]+)*$')));
  });
}
