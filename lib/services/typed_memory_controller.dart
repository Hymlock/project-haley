// Owner-typed memory review: the screen the voice path sends people to.
//
// Reuses the encrypted OwnerMemory and the MemoryTurnRouter consent gate; it
// is not a second store. One request at a time:
//   submit(text)   -> a direct remember / recall / change / forget request.
//                     A write becomes ONE exact proposed change, nothing stored.
//   shown(id)      -> the proposal is visible on screen; only now can it be confirmed.
//   confirm(id)    -> a separate action that commits exactly that proposal.
//   cancel(id)     -> exact cancel: nothing changes.
//   suspend()      -> focus / lifecycle / lock loss: any proposal and any
//                     shown fact are dropped.
//
// Races: every store operation runs strictly one after another, and each is
// stamped with a generation. An operation that was replaced or suspended
// before it finished returns null ("stale") and leaves no proposal behind, so
// a late answer can never overwrite, publish over, or invalidate newer work.
// A confirm that was already committing when the page was suspended can not be
// recalled from the store; its outcome is kept as a value-free [takeNotice].
//
// Never calls a model or tool dispatcher, never suggests or lists facts, never
// logs. Text that is not a direct memory request is refused with guidance.
import 'memory_turn_router.dart';
import 'owner_memory.dart';

enum TypedMemoryPhase { idle, reviewing, result }

/// What the screen shows. [proposalId] is set only while reviewing.
final class TypedMemoryView {
  const TypedMemoryView._(this.phase, this.message, [this.proposalId]);
  static const idle = TypedMemoryView._(TypedMemoryPhase.idle, '');
  final TypedMemoryPhase phase;
  final String message;
  final String? proposalId;
  bool get reviewing => phase == TypedMemoryPhase.reviewing;
}

/// The typed page has no model: anything reaching it is a bug, so it fails loudly.
final class _NoModel implements ChatModelPort {
  @override
  Future<String> reply(String ownerText) => throw StateError('The typed memory page never calls a model.');
}

final class TypedMemoryController {
  TypedMemoryController(this._memory) : _router = MemoryTurnRouter(_memory, _NoModel());

  final OwnerMemory _memory;
  Future<String> capacityReport() => _memory.capacityReport();
  final MemoryTurnRouter _router;
  int _generation = 0;
  String? _proposalId;
  bool _shown = false;
  TypedMemoryView _view = TypedMemoryView.idle;
  Future<void> _tail = Future<void>.value();
  String? _notice;

  static const guidance =
      'Type a direct request, such as "remember my locker is 12", "what is my locker", '
      '"change my locker to 14" or "forget my locker".';
  static const cancelled = 'Cancelled. Nothing changed.';
  static const expired = 'That change was not confirmed, so nothing changed.';
  static const savedAway = 'A change you confirmed was saved while you were away.';
  static const notSavedAway = 'A change you confirmed was not saved. Nothing changed.';
  static const maxLength = OwnerMemory.maxValue + OwnerMemory.maxSubject + 80;

  TypedMemoryView get view => _view;
  bool get canConfirm => _view.reviewing && _shown && _router.armed;

  /// Value-free outcome of a confirm that finished after the page was suspended.
  String? takeNotice() {
    final n = _notice;
    _notice = null;
    return n;
  }

  /// Runs store work strictly in order, so an older operation always settles
  /// (and cleans up) before a newer one touches the router.
  Future<T> _serial<T>(Future<T> Function() body) {
    final run = _tail.then((_) => body());
    _tail = run.then<void>((_) {}, onError: (Object _) {});
    return run;
  }

  /// A new request replaces any proposal still on screen (which then expires).
  /// Null when it was replaced or suspended before it finished.
  Future<TypedMemoryView?> submit(String raw) {
    final mine = ++_generation;
    _drop();
    _view = TypedMemoryView.idle;
    final text = raw.trim();
    if (text.isEmpty || text.length > maxLength || OwnerMemory.commandOf(text) == MemoryCommand.none) {
      return Future.value(_view = const TypedMemoryView._(TypedMemoryPhase.result, guidance));
    }
    return _serial(() async {
      if (mine != _generation) return null; // replaced before it started: never reaches the store
      final routed = await _router.route(text, MemorySource.ownerTyped);
      if (mine != _generation) {
        _router.interrupt(); // its proposal, if any, dies here, before newer work runs
        return null;
      }
      final id = routed.readBackId;
      if (id != null) {
        _proposalId = id;
        return _view = TypedMemoryView._(TypedMemoryPhase.reviewing, routed.spoken, id);
      }
      return _view = TypedMemoryView._(TypedMemoryPhase.result, routed.spoken);
    });
  }

  /// Called once the proposal [id] is actually on screen (after layout).
  void shown(String id) {
    if (id != _proposalId || !_view.reviewing) return;
    _shown = true;
    _router.readBackShown(id);
  }

  /// The separate confirm action for exactly the proposal [id]. Null when the
  /// page was suspended or replaced meanwhile; see [takeNotice].
  Future<TypedMemoryView?> confirm(String id) {
    if (id != _proposalId || !canConfirm) {
      _drop();
      return Future.value(_view = const TypedMemoryView._(TypedMemoryPhase.result, expired));
    }
    final mine = ++_generation;
    _proposalId = null;
    _shown = false;
    return _serial(() async {
      // Suspended or replaced before the commit began: nothing is written.
      if (mine != _generation) {
        _notice = notSavedAway;
        return null;
      }
      if (!_router.armed || !_memory.awaitingAnswer) {
        _drop();
        return _view = const TypedMemoryView._(TypedMemoryPhase.result, expired);
      }
      final reply = await _router.route('yes', MemorySource.ownerTyped);
      final committed = _committed(reply.spoken);
      if (mine != _generation) {
        _notice = committed ? savedAway : notSavedAway;
        return null;
      }
      return _view = TypedMemoryView._(TypedMemoryPhase.result, reply.spoken);
    });
  }

  static bool _committed(String reply) =>
      reply == 'Saved.' || reply == 'Forgotten.' || reply == 'Memory reset.' || reply.startsWith('Changed. ');

  /// Exact cancel of proposal [id]: nothing is written.
  TypedMemoryView cancel(String id) {
    _generation++;
    _drop();
    return _view = const TypedMemoryView._(TypedMemoryPhase.result, cancelled);
  }

  /// Focus, lifecycle or lock loss: drop any proposal and any fact on screen.
  void suspend() {
    _generation++;
    _drop();
    _view = TypedMemoryView.idle;
  }

  void _drop() {
    _proposalId = null;
    _shown = false;
    _router.interrupt();
    if (_memory.awaitingAnswer) _memory.invalidate();
  }
}
