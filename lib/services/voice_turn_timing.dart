// Per-turn voice latency marks. Durations only: no transcript, reply or audio
// content is ever stored, and nothing is written to disk or logged unless the
// owner turns on debug output in a test build.
//
// A turn moves through these phases, each marked once at most:
//   captureEnd  - the voice endpoint (speech stopped, ASR begins)
//   transcript  - ASR produced the final transcript
//   chatStart   - the request went to the offline model
//   chatDone    - the buffered full reply came back. Generation is not
//                 streamed, so this is NOT the first generated token.
//   speakStart  - text handed to the speech engine (synthesis begins)
//   playbackRequested - AudioTrack.play() was requested for the first audio.
//                 This is not proof that sound was audible.
// Native model work inside chatStart..chatDone can be split further by
// [NativeChatTiming]: provision, then model load + context + prefill +
// generation combined (the JNI call loads and frees the model every turn).
import 'package:flutter/foundation.dart';

enum VoicePhase { captureEnd, transcript, chatStart, chatDone, speakStart, playbackRequested }

/// Model-side numbers reported by the native chat engine for its last job.
@immutable
final class NativeChatTiming {
  const NativeChatTiming({required this.provisionMs, required this.nativeMs, this.promptChars, this.replyChars});

  final int provisionMs;
  final int nativeMs;
  final int? promptChars;
  final int? replyChars;

  /// Accepts only non-negative integers; anything else is "not reported".
  static NativeChatTiming? fromChannel(Object? raw) {
    if (raw is! Map) return null;
    int? n(Object? v) => v is int && v >= 0 ? v : null;
    final provision = n(raw['provisionMs']);
    final native = n(raw['nativeMs']);
    if (provision == null || native == null) return null;
    return NativeChatTiming(
      provisionMs: provision,
      nativeMs: native,
      promptChars: n(raw['promptChars']),
      replyChars: n(raw['replyChars']),
    );
  }
}

/// One turn's marks, in milliseconds since the turn's first mark.
@immutable
final class VoiceTurnTimes {
  const VoiceTurnTimes(this.marks, this.native, {required this.cancelled});

  final Map<VoicePhase, int> marks;
  final NativeChatTiming? native;
  final bool cancelled;

  int? between(VoicePhase from, VoicePhase to) {
    final a = marks[from], b = marks[to];
    return a == null || b == null || b < a ? null : b - a;
  }

  int? get asrMs => between(VoicePhase.captureEnd, VoicePhase.transcript);
  int? get routingMs => between(VoicePhase.transcript, VoicePhase.chatStart);
  int? get modelMs => between(VoicePhase.chatStart, VoicePhase.chatDone);
  int? get synthesisMs => between(VoicePhase.speakStart, VoicePhase.playbackRequested);
  int? get endpointToPlaybackMs => between(VoicePhase.captureEnd, VoicePhase.playbackRequested);

  /// Numbers only, for a test build's debug line or a QA receipt.
  String summary() {
    String f(String label, int? v) => '$label=${v ?? '-'}';
    return [
      f('asr', asrMs),
      f('route', routingMs),
      f('model', modelMs),
      if (native != null) ...['provision=${native!.provisionMs}', 'native=${native!.nativeMs}'],
      f('ttsToPlay', synthesisMs),
      f('endpointToPlayback', endpointToPlaybackMs),
      if (cancelled) 'cancelled',
    ].join(' ');
  }
}

/// Collects marks for the current turn and keeps the last [capacity] turns in memory.
final class VoiceTurnTimer {
  VoiceTurnTimer({Stopwatch? clock, this.capacity = 8, this.debugOutput = false})
      : _clock = (clock ?? Stopwatch())..start();

  final Stopwatch _clock;
  final int capacity;
  final bool debugOutput;
  final List<VoiceTurnTimes> _history = [];
  Map<VoicePhase, int>? _current;
  int _origin = 0;
  NativeChatTiming? _native;

  List<VoiceTurnTimes> get history => List.unmodifiable(_history);
  bool get inTurn => _current != null;

  /// Marks a phase. A new turn starts at captureEnd, or at transcript when the
  /// endpoint was not reported. Later phases without an open turn are ignored,
  /// and each phase keeps its first mark only.
  void mark(VoicePhase phase) {
    final now = _clock.elapsedMilliseconds;
    if (phase == VoicePhase.captureEnd ||
        (_current == null && phase == VoicePhase.transcript)) {
      if (_current != null) _finish(cancelled: true);
      _current = {};
      _origin = now;
      _native = null;
    }
    final turn = _current;
    if (turn == null) return;
    turn.putIfAbsent(phase, () => now - _origin);
    if (phase == VoicePhase.playbackRequested) _finish(cancelled: false);
  }

  void noteNative(NativeChatTiming? timing) {
    if (_current != null && timing != null) _native = timing;
  }

  /// Interruption, error or a reply that is shown but not spoken.
  void abandon() {
    if (_current != null) _finish(cancelled: true);
  }

  void _finish({required bool cancelled}) {
    final turn = _current;
    if (turn == null) return;
    _current = null;
    final times = VoiceTurnTimes(Map.unmodifiable(turn), _native, cancelled: cancelled);
    _history.add(times);
    if (_history.length > capacity) _history.removeAt(0);
    if (debugOutput) debugPrint('haley-voice-timing ${times.summary()}');
  }
}
