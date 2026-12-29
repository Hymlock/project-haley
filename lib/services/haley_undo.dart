// One "undo" and "go back" for everything Haley does (owner, Dec 11: "We need a universal go back
// as well"). The list itself is shared by both engines and the wake panel (HaleyUndoLog.java);
// whoever does something here leaves the way back with [HaleyUndo.did].
import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';

import 'haley_intercepts.dart' show HaleyTurnResult;

/// How a way back went. `done`: it is back. `failed`: not now, "undo" tries it again. `gone`: it is
/// not as she left it any more; without words the one before it is taken back instead. `redo` does
/// it once more and answers the same way, so "undo" and "redo" can go back and forth.
final class Undone {
  const Undone.done(this.say, {this.more = const {}, this.redo}) : how = 'done';
  const Undone.failed(this.say) : how = 'failed', more = const {}, redo = null;
  const Undone.gone([this.say = '']) : how = 'gone', more = const {}, redo = null;

  /// Part of a request that another part already put back: not worth a word.
  const Undone.nothing() : how = 'nothing', say = '', more = const {}, redo = null;
  final String how, say;
  final Map<String, Object?> more;
  final Future<Undone> Function()? redo;
  Map<String, Object?> toMap() => {...more, 'how': how, 'say': say};
}

/// One request of the owner, from its first word to the end of the work it started (owner, Dec 12:
/// "We have to have the system that actually is robust enough to not fail in the first place").
/// Everything Haley changes while it runs is filed here by the doors it has to pass
/// (haley_undo_doors.dart), whether or not the feature thought of undo. One "undo" takes all of it
/// back.
class UndoScope {
  UndoScope._(this.group);
  final String group;

  static UndoScope? get current => Zone.current[#haleyUndo] as UndoScope?;

  /// Ways back, or plain words that there is none, left by the feature itself. They know more than
  /// the doors do.
  int byHand = 0;
  final _unfiled = <String>{};
  Stopwatch? _over;

  /// Work can go on after the answer; a timer left running for good is not the owner's request.
  bool get live => (_over?.elapsed ?? Duration.zero) < const Duration(minutes: 30);

  /// Something was changed that a door cannot put back, and [say] tells the owner so, unless the
  /// feature has left something better by the end of the request.
  void changed(String say) {
    if (say.isEmpty) return;
    _unfiled.add(say);
    if (_over != null) scheduleMicrotask(_settle);
  }

  void _settle() {
    if (byHand == 0) {
      for (final say in _unfiled) {
        HaleyUndo.instance._cannot(say, group);
      }
    }
    _unfiled.clear();
  }

  void _end() {
    _over ??= Stopwatch()..start();
    _settle();
  }
}

/// Whoever does something for the owner may call one of these once it is done. Forgetting it is no
/// longer a failure: the doors file what nobody did.
///  * [did] with the way back. Check there that it is still as she left it, and answer [Undone.gone]
///    when the owner changed it since; give [Undone.redo] where it can be done again.
///  * [cannot] with one plain sentence, for what has gone out or cannot be taken back.
///  * [moved] when another app or screen was opened.
/// Several of them that are one request to the owner (a taught skill, a task) run inside [asOne].
/// The list lives in Haley's one process (HaleyUndoLog.java), shared by both engines and the panel.
class HaleyUndo {
  HaleyUndo({MethodChannel? channel}) : _channel = channel ?? const MethodChannel('haley/undo');
  static HaleyUndo instance = HaleyUndo();

  /// The entry put away something "bring it back" can mean.
  static const closed = 'closed';

  /// A finished card was put out of the way: "undo" means the thing before it, "bring it back" the card.
  static const tidied = 'tidied';

  final MethodChannel _channel;
  final _ways = <int, Future<Undone> Function()>{};
  bool _served = false;
  int _next = 0;

  /// How many entries were left here, so a caller can see whether an action left its own.
  int marks = 0;

  /// Set while one spoken command runs that also touches the wake panel's cards: both go back as one.
  String? group;

  String? get _group => group ?? UndoScope.current?.group;

  String? get currentGroup => _group;

  /// Everything done inside [run] goes back with one "undo".
  /// Inside another one it is a part of that request, with its own account of what it changed.
  static Future<T> asOne<T>(Future<T> Function() run) async {
    final scope = UndoScope._(UndoScope.current?.group ?? 'one-${DateTime.now().microsecondsSinceEpoch}-${_scopes++}');
    try {
      return await runZoned(run, zoneValues: {#haleyUndo: scope});
    } finally {
      scope._end();
    }
  }

  static int _scopes = 0;

  /// Putting something back is not itself something to undo.
  static Future<T> _outside<T>(Future<T> Function() run) => runZoned(run, zoneValues: {#haleyUndo: null});

  /// "Undo" or "Redo" while there is something for it, for the button on Haley's own screen.
  final button = ValueNotifier<String?>(null);

  /// Her screen is up: hear about the button from the start.
  void listen() => _serve();

  void _serve() {
    if (_served) return;
    _channel.setMethodCallHandler((call) async {
      if (call.method == 'button') button.value = call.arguments as String?;
      if (call.method != 'reverse') return null;
      final way = _ways.remove(call.arguments);
      if (way == null) return const Undone.gone().toMap();
      Undone r;
      try {
        r = await _outside(way);
      } on Object {
        r = const Undone.failed('I could not put that back.');
      }
      if (r.how == 'failed') _ways[call.arguments as int] = way;
      final redo = r.redo;
      if (redo == null) return r.toMap();
      _ways[++_next] = redo;
      return {...r.toMap(), 'redo': _next};
    });
    _served = true;
  }

  Future<void> _tell(String method, [Object? args]) async {
    try {
      _serve();
      await _channel.invokeMethod<void>(method, args);
    } on Object {
      // No phone behind it (a test, the PC): nothing is kept.
    }
  }

  void did(Future<Undone> Function() back, {String? kind}) {
    UndoScope.current?.byHand++;
    _file(back, _group, kind);
  }

  /// For the doors: the way back of something [scope] changed.
  void file(UndoScope scope, Future<Undone> Function() back) => _file(back, scope.group, null);

  void _file(Future<Undone> Function() back, String? group, String? kind) {
    marks++;
    final id = ++_next;
    _ways[id] = back;
    while (_ways.length > 120) {
      _ways.remove(_ways.keys.first);
    }
    unawaited(_tell('did', {'id': id, 'group': group, 'kind': kind}));
  }

  /// What she did has no way back: "undo" says so and never takes an older thing back instead.
  void cannot(String say) {
    UndoScope.current?.byHand++;
    _cannot(say, _group);
  }

  void _cannot(String say, String? group) {
    marks++;
    unawaited(_tell('cannot', {'say': say, 'group': group}));
  }

  /// Another app or screen was opened: "go back" now means that one.
  void moved() => unawaited(_tell('moved'));

  // The same lines stand in HaleyUndoLog.java (a test compares them).
  static const lead = r'^(?:(?:please|ok|okay|and|then|now|no|oops|wait|can you|could you) )*';
  static const plain = r'(?:undo(?: (?:that|it|this|them|those|the last (?:one|thing|action|change|command)|what you (?:just )?did))?|(?:put|change|set|switch) (?:it|that|them|those|everything) back(?: (?:to )?(?:how|where|the way) (?:it|they|that) (?:was|were)(?: before)?)?|take (?:that|it) back|undo (?:the last )?([2-9]|two|three|four|five|six)(?: (?:things|times|steps|changes))?)';
  static const reopen = r'(?:bring (?:it|them|that|those|the queue) back|bring back (?:it|them|that|those|(?:the |that |my |those |these )?(?:last )?(?:closed )?(?:cards?|queue))|reopen (?:it|them|that|those|(?:the |that |my )?(?:last |closed )?(?:cards?|queue)))';
  static const redo = r'(?:redo(?: (?:that|it|this|them|those|the last (?:one|thing|action|change)))?|undo (?:that |the |my |your |this )?(?:last )?undo|do (?:that|it) again after all)';
  static const back = r'go back(?: (?:one )?step)?';
  static const tail = r'(?: please| again| now)*$';
  static final _words = RegExp('$lead(?:$plain|$reopen|$redo|$back)$tail');
  static final _undoWords = RegExp('$lead(?:$plain|$redo)$tail');
  static final _redoWords = RegExp('$lead$redo$tail');

  static String _clean(String text) => text
      .toLowerCase()
      .replaceAll(RegExp(r"[^a-z0-9' ]"), ' ')
      .replaceAll(RegExp(r'\s+'), ' ')
      .trim()
      .replaceFirst(RegExp(r'^(?:(?:hey|ok|okay) )?(?:haley|hailey|hayley) '), '');

  static bool wants(String text) => _words.hasMatch(_clean(text));

  /// Takes back what she did last. Null when there is nothing in the list: the older routes that
  /// know "undo" (a project, a trashed file, the studio) get the words next.
  Future<HaleyTurnResult?> answer(String text) async {
    Map<Object?, Object?>? r;
    try {
      _serve();
      r = await _channel.invokeMapMethod<Object?, Object?>('undo', {'words': _clean(text)});
    } on Object {
      return null;
    }
    final say = r?['say'];
    if (say is String && say.isNotEmpty) {
      if (r!['launch'] == 'media-untrash') return HaleyTurnResult(await _photosBack(r['uris']));
      return HaleyTurnResult(say);
    }
    // The phone's list answered but had no words for it (W4.5): say plainly that it cannot
    // be put back instead of letting the words fall through to "nothing to undo" or to chat.
    return switch (r?['how']) {
      'failed' => const HaleyTurnResult('I could not put that back.'),
      'gone' => const HaleyTurnResult(
          'That cannot be put back now. It has been changed since I did it, or it is already back how it was.'),
      final String _ => const HaleyTurnResult('I cannot put that back.'),
      _ => null,
    };
  }

  /// Takes back the newest thing, for a pick that was put right ("no, I meant the other one").
  /// True only when it really is back.
  /// Only what was done as [group] is taken back: when something newer was done anywhere in Haley,
  /// the phone's list refuses.
  Future<bool> takeBack(String? group) async {
    if (group == null) return false;
    try {
      _serve();
      final r = await _channel.invokeMapMethod<Object?, Object?>('undo', {'words': 'undo', 'only': group});
      return r?['how'] == 'done';
    } on Object {
      return false;
    }
  }

  /// Photos, videos and songs out of Android's trash, inside Haley's own screen (the wake panel
  /// steps aside and asks itself).
  static Future<String> _photosBack(Object? uris) async {
    Object? status;
    try {
      status = (await const MethodChannel('haley/media_library').invokeMapMethod<Object?, Object?>('untrash', {'uris': uris}))?['status'];
    } on Object {
      status = null;
    }
    return switch (status) {
      'OK' => "Done. It is back from your phone's trash.",
      'DECLINED' => 'Okay. I left it in the trash.',
      'LOCKED' => 'Unlock your phone first.',
      'BUSY' => 'Android is still asking about the last ones. Answer that first.',
      _ => 'I could not check that it came back. Look in the trash of your gallery.',
    };
  }

  /// Nothing took the words: said plainly, never left to the chat model.
  static bool nothingWants(String text) => _undoWords.hasMatch(_clean(text));
  static Future<HaleyTurnResult?> nothing(String text) async => HaleyTurnResult(_redoWords.hasMatch(_clean(text))
      ? 'There is nothing to redo right now.'
      : "There is nothing of mine to undo right now. A photo I deleted may still be in your phone's trash.");
}
