// Routes each turn to owner memory before the model sees it.
//
// Host-only integration shape: no permissions, no tool dispatch. The model
// port only turns text into text. Memory commands and their answers never
// reach the model, and model output is never fed back in as an owner turn.
//
// A read-back is NOT armed just because a string was returned. It is armed
// only when the caller reports it reached the owner:
// - typed: readBackShown(id) once the read-back is visible on screen.
// Voice turns arm through JarvisMemoryGate instead; this router serves the typed page.
// Stop, screen lock, focus loss and barge-in call interrupt().
import 'owner_memory.dart';

abstract interface class ChatModelPort {
  Future<String> reply(String ownerText);
}

final class RoutedReply {
  const RoutedReply(this.spoken, {required this.byMemory, this.readBackId});
  final String spoken;
  final bool byMemory;

  /// Set when [spoken] is a read-back the owner must hear or see before a yes counts.
  final String? readBackId;
}

final class MemoryTurnRouter {
  MemoryTurnRouter(this._memory, this._model);
  final OwnerMemory _memory;
  final ChatModelPort _model;

  String? _issued; // challenge of the read-back handed out
  MemorySource? _issuedVia;
  bool _armed = false;

  bool get armed => _armed;

  Future<RoutedReply> route(String text, MemorySource source, {bool dedicatedTurn = true}) async {
    if (_issued != null && _memory.awaitingAnswer && _isOwner(source)) {
      final challenge = _issued;
      final wasArmed = _armed;
      _clear();
      if (!wasArmed) {
        _memory.invalidate();
        return const RoutedReply('I had not finished asking, so nothing changed.', byMemory: true);
      }
      return RoutedReply(
          await _memory.answer(text, source: source, dedicatedTurn: dedicatedTurn, challenge: challenge),
          byMemory: true);
    }
    final handled = await _memory.handle(text, source);
    if (handled != null) {
      if (_memory.awaitingAnswer && _isOwner(source) && _memory.pendingSource == source) {
        _issued = _memory.pendingChallenge;
        _issuedVia = source;
        _armed = false;
        return RoutedReply(handled, byMemory: true, readBackId: _issued);
      }
      return RoutedReply(handled, byMemory: true);
    }
    // Only the owner's own ordinary speech goes to the model.
    if (!_isOwner(source)) return const RoutedReply('', byMemory: false);
    return RoutedReply(await _model.reply(text), byMemory: false);
  }

  /// The typed read-back [id] is visible on screen.
  void readBackShown(String id) {
    if (id != _issued || _issuedVia != MemorySource.ownerTyped) {
      interrupt();
      return;
    }
    _armed = true;
  }

  /// Stop, screen lock, focus loss, another dialog, or barge-in.
  void interrupt() {
    _clear();
    _memory.invalidate();
  }

  void _clear() {
    _issued = null;
    _issuedVia = null;
    _armed = false;
  }

  static bool _isOwner(MemorySource s) => s == MemorySource.ownerVoice || s == MemorySource.ownerTyped;
}
