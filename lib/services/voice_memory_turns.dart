// Voice memory gate: sits IN FRONT of the canonical HaleyVoiceChatController.
//
// Only two kinds of transcript stop here: an explicit memory command
// ("remember my ...", "change my ...", "forget my ...", "what is my ...") and
// the answer to an armed read-back. Everything else returns
// [VoiceMemoryTurn.notMemory] and the screen hands it, unchanged, to the
// existing chat controller (ordinary chat, history and generated-image intents
// keep their own path). Model, OCR, app and tool text are never routed in: the
// gate only ever sees owner transcripts.
//
// A write is allowed only when every one of these holds:
// * the session is visible, unlocked and audio-allowed, and no other turn is busy;
// * the native capture of that transcript was "clean" (not heard over our own
//   reply, not cut at the utterance cap; unknown counts as not clean);
// * the speech route can prove completion of one exact utterance;
// * the single read-back utterance ended COMPLETED (head at the last frame,
//   unmuted, still allowed) while the same generation and challenge stayed live;
// * the next admitted transcript is a standalone yes with the exact challenge,
//   inside 60 s, also captured clean.
// Anything else leaves memory unchanged. Completion is not proof of audibility.
import 'owner_memory.dart';
import 'tracked_speech.dart';

enum VoiceMemoryTurn { notMemory, readBackArmed, memory, refused, muted, ignored, cancelled, error }

final class VoiceMemoryTurns {
  VoiceMemoryTurns(this._memory, this._speech);

  final OwnerMemory _memory;
  final TrackedSpeechPort _speech;

  bool _visible = false, _unlocked = false, _audioAllowed = false;
  bool _inFlight = false;
  int _generation = 0;
  String? _armedChallenge;
  String? _capture; // quality of the next transcript, from the native 'capture' event

  static const typedOnly =
      'I can only save that by voice when I can confirm you heard my question. Use the typed memory screen instead.';
  static const unclear = 'I did not hear that clearly enough to change my memory. Nothing changed.';
  static const notFinished = 'I had not finished asking, so nothing changed.';

  bool get _eligible => _visible && _unlocked && _audioAllowed;
  bool get armed => _armedChallenge != null;
  bool get busy => _inFlight;

  void updateAccess({required bool visible, required bool unlocked, required bool audioAllowed}) {
    final was = _eligible;
    _visible = visible;
    _unlocked = unlocked;
    _audioAllowed = audioAllowed;
    if (was && !_eligible) interrupt();
  }

  /// Native 'capture' event: precedes the transcript it describes.
  void noteCapture(Object? quality) => _capture = quality is String ? quality : null;

  /// Barge-in, stop phrase, lock, focus or lifecycle loss.
  void interrupt() {
    _generation++;
    _inFlight = false;
    _capture = null;
    _disarm();
    _speech.cancel();
  }

  void _disarm() {
    _armedChallenge = null;
    _memory.invalidate();
  }

  Future<VoiceMemoryTurn> handleTranscript(String heard, {bool otherTurnBusy = false}) async {
    final capture = _capture;
    _capture = null; // one capture note per transcript
    final text = heard.trim();
    final clean = capture == 'clean';
    final challenge = _armedChallenge;
    final command = OwnerMemory.commandOf(text);
    if (_inFlight) return VoiceMemoryTurn.ignored; // a read-back is playing: nothing may talk over it
    if (challenge == null && command == MemoryCommand.none) {
      if (_memory.awaitingAnswer) _memory.invalidate(); // never leave an undelivered read-back open
      return VoiceMemoryTurn.notMemory;
    }
    if (!_eligible || _inFlight || otherTurnBusy || text.isEmpty || text.length > 1200) {
      if (challenge != null) _disarm(); // an answer we can not take is a no
      return VoiceMemoryTurn.ignored;
    }
    final mine = ++_generation;
    _inFlight = true;
    bool live() => mine == _generation && _eligible;
    try {
      // The turn after an armed read-back is its answer, whatever it says.
      if (challenge != null) {
        _armedChallenge = null;
        if (!clean) {
          _memory.invalidate();
          if (live()) await _speech.speak(unclear);
          return VoiceMemoryTurn.refused;
        }
        final reply = await _memory.answer(text, source: MemorySource.ownerVoice, dedicatedTurn: true, challenge: challenge);
        if (live()) await _speech.speak(reply);
        return VoiceMemoryTurn.memory;
      }
      if (_memory.awaitingAnswer) _memory.invalidate();

      if (command == MemoryCommand.write) {
        if (!_speech.provesCompletion) {
          await _speech.speak(typedOnly);
          return VoiceMemoryTurn.refused;
        }
        if (!clean) {
          await _speech.speak(unclear);
          return VoiceMemoryTurn.refused;
        }
      }

      final handled = await _memory.handle(text, MemorySource.ownerVoice);
      if (!live()) {
        _memory.invalidate();
        return VoiceMemoryTurn.cancelled;
      }
      if (handled == null) return VoiceMemoryTurn.notMemory; // classifier and parser disagree: not ours
      if (!_memory.awaitingAnswer) {
        await _speech.speak(handled); // a recall or a refusal: nothing to arm
        return VoiceMemoryTurn.memory;
      }
      final issued = _memory.pendingChallenge!;
      final played = await _speech.speak(handled);
      if (played.completed && live() && _memory.pendingChallenge == issued) {
        _armedChallenge = issued;
        return VoiceMemoryTurn.readBackArmed;
      }
      _memory.invalidate();
      return played.end == SpeechEnd.muted ? VoiceMemoryTurn.muted : VoiceMemoryTurn.cancelled;
    } on Exception {
      _disarm();
      return live() ? VoiceMemoryTurn.error : VoiceMemoryTurn.cancelled;
    } finally {
      if (mine == _generation) _inFlight = false;
    }
  }
}
