import 'dart:async';

typedef VoiceAnswer =
    Future<String> Function(String prompt, List<Map<String, String>> history);
typedef VoicePlayback = Future<void> Function(String text);

enum VoiceTurnResult { spoken, ignored, cancelled, error }

/// Routes visible, opted-in speech to a conversation-only answer provider.
/// No tool/automation route is accepted. Future actions must use separate
/// consent-aware dispatch; captured speech and generated output are not grants.
final class HaleyVoiceChatController {
  final VoiceAnswer _answer;
  final VoicePlayback _speak;
  final void Function() _stopAudio;
  final List<Map<String, String>> _history = [];
  bool _visible = false;
  bool _unlocked = false;
  bool _audioAllowed = false;
  bool _inFlight = false;
  int _generation = 0;

  HaleyVoiceChatController(this._answer, this._speak, this._stopAudio);

  bool get _eligible => _visible && _unlocked && _audioAllowed;

  /// Remains true through inference and audio until this exact turn ends.
  bool get isBusy => _inFlight;

  void updateAccess({
    required bool visible,
    required bool unlocked,
    required bool audioAllowed,
  }) {
    final old = _eligible;
    _visible = visible;
    _unlocked = unlocked;
    _audioAllowed = audioAllowed;
    if (old && !_eligible) {
      interrupt();
      _history.clear();
    }
  }

  /// Stops local playback immediately. Any late inference it was preparing
  /// is disregarded (cancellation of embedded inference is an extra adapter).
  void interrupt() {
    _generation++;
    _inFlight = false;
    _stopAudio();
  }

  Future<VoiceTurnResult> handleTranscript(String input) async {
    final prompt = input.trim();
    if (!_eligible || _inFlight || prompt.isEmpty || prompt.length > 1200) {
      return VoiceTurnResult.ignored;
    }
    final mine = ++_generation;
    _inFlight = true;
    final history = List<Map<String, String>>.unmodifiable(
      _history.map(Map<String, String>.unmodifiable),
    );
    bool isLive() => mine == _generation && _eligible;
    try {
      final answer = (await _answer(prompt, history)).trim();
      if (!isLive()) return VoiceTurnResult.cancelled;
      if (answer.isEmpty) return VoiceTurnResult.error;
      await _speak(_limit(answer, 500));
      if (!isLive()) return VoiceTurnResult.cancelled;
      _history.add({'role': 'user', 'content': prompt});
      _history.add({'role': 'assistant', 'content': _limit(answer, 500)});
      if (_history.length > 6) _history.removeRange(0, _history.length - 6);
      return VoiceTurnResult.spoken;
    } on Exception {
      return isLive() ? VoiceTurnResult.error : VoiceTurnResult.cancelled;
    } finally {
      if (mine == _generation) _inFlight = false;
    }
  }

  static String _limit(String input, int maximum) {
    if (input.length <= maximum) return input;
    var end = maximum;
    final tail = input.codeUnitAt(end - 1);
    if (tail >= 0xD800 && tail <= 0xDBFF) end--;
    return input.substring(0, end);
  }
}
