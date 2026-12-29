// Speech output whose completion is bound to one exact utterance.
//
// The canonical offline voice (VoiceConversation, Amy/Piper via sherpa-onnx)
// only emits "spoken" after the AudioTrack playback head reached the last
// frame, but the event carries no utterance id, and the screen completes the
// same completer on interrupt. So "the future returned" does not prove "the
// owner heard this text". This adapter needs the native side to return an
// utterance id from `speak` and to echo it in the "spoken" event (see
// HALEY-VOICE-MEMORY-delta.md / SpeechLedger.java). Anything else (no id, an
// old id, barge-in, stop, timeout, failure) is NOT completion.
import 'dart:async';

/// Exactly one end per speak() call. [completed] means the native playback
/// head reached the last frame of THAT utterance, unmuted and still allowed:
/// handed to the mixer, not proof that the owner heard it.
enum SpeechEnd { completed, cancelled, failed, muted, timedOut }

final class SpeechResult {
  const SpeechResult(this.id, this.end);
  final String? id;
  final SpeechEnd end;
  bool get completed => end == SpeechEnd.completed;
}

abstract interface class TrackedSpeechPort {
  /// False when the audio route can not prove playback completion of a
  /// specific utterance (stock build, platform TTS, neural/network voice).
  bool get provesCompletion;

  /// Speaks [text]; completes with [SpeechEnd.completed] only after the
  /// native player reports that exact utterance fully played.
  Future<SpeechResult> speak(String text);

  /// Barge-in, stop, lock, lifecycle loss: ends the current utterance as cancelled.
  void cancel();
}

/// Adapter over the native lane: [start] invokes native `speak` and returns
/// the utterance id (null if refused); native events are fed to [onEvent].
final class NativeTrackedSpeech implements TrackedSpeechPort {
  NativeTrackedSpeech({
    required Future<String?> Function(String text) start,
    required void Function() cancelNative,
    this.timeout = const Duration(seconds: 50),
    this.provesCompletion = true,
  })  : _start = start, // ignore: prefer_initializing_formals
        _cancelNative = cancelNative; // ignore: prefer_initializing_formals

  final Future<String?> Function(String text) _start;
  final void Function() _cancelNative;
  final Duration timeout;
  @override
  final bool provesCompletion;

  Completer<SpeechResult>? _done;
  String? _current;
  // End events whose id arrived before speak() returned it; the first end per id wins.
  final Map<String, SpeechEnd> _early = {};

  static const _ends = {
    'spoken': SpeechEnd.completed,
    'speechCancelled': SpeechEnd.cancelled,
    'speechFailed': SpeechEnd.failed,
    'speechMuted': SpeechEnd.muted,
  };

  /// Replies being said right now through the wake voice, and all the time spent on them.
  /// Every spoken reply after the wake phrase goes through here, whichever route answered.
  static int active = 0;
  static int saidMs = 0;

  @override
  Future<SpeechResult> speak(String text) => _timed(text);

  /// Starts a reply that is still being written; [more] adds to it, and it ends after the last of it.
  Future<SpeechResult> speakOpen(String first, Future<String?> Function(String text) start) => _timed(first, start: start);

  /// More of the reply being said. [send] gets its utterance id; nothing is sent once it is over.
  Future<void> more(void Function(String id) send) => _adding = _adding.then((_) async {
        final id = await _opened;
        if (id != null) send(id); // the phone ignores an utterance that is over
      });
  Future<void> _adding = Future.value();
  Future<String?> _opened = Future.value();

  Future<SpeechResult> _timed(String text, {Future<String?> Function(String text)? start}) async {
    final clock = Stopwatch()..start();
    active++;
    try {
      final ack = _ack;
      if (ack != null) {
        _ack = null;
        await ack;
      }
      return await _speak(text, start: start);
    } finally {
      active--;
      saidMs += clock.elapsedMilliseconds;
    }
  }

  /// A short ready line ("One moment.") said while the real reply is still being worked out.
  /// The reply that follows waits for it to finish instead of cutting it off.
  Future<void>? _ack;
  Future<void> acknowledge(String text) {
    final clock = Stopwatch()..start();
    active++;
    final done = _speak(text).then<void>((_) {}, onError: (Object _) {}).whenComplete(() {
      active--;
      saidMs += clock.elapsedMilliseconds;
    });
    return _ack = done;
  }

  Future<SpeechResult> _speak(String text, {Future<String?> Function(String text)? start}) async {
    _finish(SpeechEnd.cancelled); // a new utterance supersedes the old one
    final done = Completer<SpeechResult>();
    _done = done;
    _current = null;
    _early.clear();
    final opening = (start ?? _start)(text);
    if (start != null) _opened = opening.then<String?>((id) => id, onError: (Object _) => null);
    final id = await opening;
    if (!identical(_done, done)) return SpeechResult(id, SpeechEnd.cancelled);
    if (id == null || id.isEmpty) {
      _done = null;
      return const SpeechResult(null, SpeechEnd.failed);
    }
    _current = id;
    final early = _early.remove(id);
    if (early != null) _finish(early);
    // Long replies get the time they take to say (about 14 characters a second), and then some.
    final limit = start != null ? const Duration(minutes: 25) : timeout + Duration(seconds: text.length > 500 ? text.length ~/ 8 : 0);
    return done.future.timeout(limit, onTimeout: () {
      if (identical(_done, done)) {
        _done = null;
        _current = null;
        _cancelNative();
      }
      return SpeechResult(id, SpeechEnd.timedOut);
    });
  }

  /// Native event from `com.local.haley/local_voice_events`.
  void onEvent(String type, Object? value) {
    final end = _ends[type];
    if (end != null) {
      if (value is! String || value.isEmpty || _done == null) return; // id-less or idle: never an end
      if (_current == null) {
        _early.putIfAbsent(value, () => end); // arrived before speak() returned its id
      } else if (value == _current) {
        _finish(end);
      } // any other id is a stale callback from an earlier utterance
      return;
    }
    if (type == 'barge' || type == 'wakeAgain' || type == 'stopped') _finish(SpeechEnd.cancelled);
  }

  @override
  void cancel() {
    final had = _done != null;
    _finish(SpeechEnd.cancelled);
    if (had) _cancelNative();
  }

  void _finish(SpeechEnd end) {
    final done = _done;
    final id = _current;
    _done = null;
    _current = null;
    if (done != null && !done.isCompleted) done.complete(SpeechResult(id, end));
  }
}
