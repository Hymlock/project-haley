import 'haley_wake_phrase.dart';

enum WakePhraseChange {
  activated,
  unchanged,
  notDetected,
  cancelled,
  busy,
  failed,
}

/// The owner can try a candidate without publishing it to live recognition.
/// [probe] must be the voice adapter's temporary, explicitly requested test:
/// its result means that this exact candidate was detected from that sample.
/// [persist] must atomically write the validated active setting or throw
/// without changing durable state. It never stores the temporary candidate.
/// The live transcript matcher and UI read the same committed [active].
final class WakePhraseSelection {
  HaleyWakePhrase _active;
  final Future<void> Function(String activeDisplay) _persist;
  final Future<bool> Function(HaleyWakePhrase candidate) _probe;

  bool _probing = false;
  bool _saving = false;
  bool _cancelRequested = false;

  factory WakePhraseSelection({
    required String? saved,
    required Future<void> Function(String activeDisplay) persist,
    required Future<bool> Function(HaleyWakePhrase candidate) probe,
  }) => WakePhraseSelection._(_restore(saved), persist, probe);

  WakePhraseSelection._(this._active, this._persist, this._probe);

  HaleyWakePhrase get active => _active;
  bool get busy => _probing || _saving;

  static HaleyWakePhrase _restore(String? phrase) {
    try {
      return HaleyWakePhrase(phrase ?? HaleyWakePhrase.defaultDisplay);
    } on FormatException {
      return HaleyWakePhrase(HaleyWakePhrase.defaultDisplay);
    }
  }

  /// An in-progress durable save cannot be cancelled. While testing,
  /// cancellation leaves the old active phrase live and discards the result.
  bool cancelProbe() {
    if (!_probing) return false;
    _cancelRequested = true;
    return true;
  }

  Future<WakePhraseChange> tryChange(String phrase) async {
    if (busy) return WakePhraseChange.busy;
    final candidate = HaleyWakePhrase(phrase);
    if (candidate.display == _active.display) return WakePhraseChange.unchanged;
    _cancelRequested = false;
    _probing = true;
    try {
      final detected = await _probe(candidate);
      if (_cancelRequested) return WakePhraseChange.cancelled;
      if (!detected) return WakePhraseChange.notDetected;
      _probing = false;
      _saving = true;
      await _persist(candidate.display);
      _active = candidate;
      return WakePhraseChange.activated;
    } catch (_) {
      return _cancelRequested
          ? WakePhraseChange.cancelled
          : WakePhraseChange.failed;
    } finally {
      _probing = false;
      _saving = false;
      _cancelRequested = false;
    }
  }
}
