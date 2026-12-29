import 'dart:async';
import 'dart:math';

import 'package:flutter/foundation.dart';

import 'haley_name_match.dart';
import 'jarvis_memory_gate.dart' show JarvisTurnOrigin;

/// Where a request was taken in.
enum AskSurface { screen, card, bubble, suggestion, studio, telegram }

/// Who is really asking, and how. Today's rules still go by [JarvisTurnOrigin], which says `unknown`
/// for half of these; this is what they will go by once each way in has moved to the one path.
enum AskSource { ownerVoice, ownerTyped, ownerTap, ownerRemote, proactive, external }

/// One request, from the moment it is taken until everything it started has ended. Every way in
/// makes one, and nothing is decided by it yet (one-turn design, step B): the order
/// of the rules, the waiting questions and what is remembered at submission stay where they are.
class HaleyAsk {
  HaleyAsk(String words, {required AskSurface surface, required AskSource source, String? parent,
    bool locked = false, String? rootTurnId})
      : this._(words, surface: surface, source: source, parent: parent,
          locked: locked, rootTurnId: rootTurnId);

  HaleyAsk._(this.words, {required this.surface, required this.source, this.parent,
    this.locked = false, String? rootTurnId, String? nativeTurnId})
      : id = 'ask-${DateTime.now().microsecondsSinceEpoch}-${_made++}',
        turnId = nativeTurnId ?? _newTurnId(), _rootTurnId = rootTurnId;

  static final _opaqueId = RegExp(r'^[0-9a-f]{32}$');

  /// Only for the registered in-process Android wake channel, never a model or
  /// activity extra. Identity has no effect on source, permissions or lock.
  factory HaleyAsk.nativeCard(String words, {required AskSource source,
    required bool locked, Object? nativeTurnId}) =>
      HaleyAsk._(words, surface: AskSurface.card, source: source, locked: locked,
        nativeTurnId: nativeTurnId is String && _opaqueId.hasMatch(nativeTurnId)
            ? nativeTurnId : null);

  static int _made = 0;

  static final _random = Random.secure();
  static String _newTurnId() => List.generate(16,
      (_) => _random.nextInt(256).toRadixString(16).padLeft(2, '0')).join();

  final String id;
  /// Opaque identity for persistence, independent of words and wall-clock time.
  final String turnId;
  final String? _rootTurnId;
  String get rootTurnId => _rootTurnId ?? turnId;
  final String words;

  /// When the owner said it.
  final DateTime at = DateTime.now();
  final AskSurface surface;
  final AskSource source;

  /// The request this one is a step or a second try of.
  final String? parent;

  /// Which of the owner's requests this is, counted as they are taken; a step has its request's.
  int? get turn => _turn;
  int? _turn;
  final bool locked;

  HaleyAsk step(String words) => HaleyAsk(words, surface: surface, source: source,
      parent: id, locked: locked, rootTurnId: rootTurnId);

  /// The request being answered by the code that asks. Only to be read: work that outlives a request
  /// still sees it here, so a new request is never made a step of it by this alone.
  static HaleyAsk? get current => Zone.current[#haleyAsk] as HaleyAsk?;
  static HaleyAsk? get root => Zone.current[#haleyRootAsk] as HaleyAsk?;

  /// Runs [answer] as this request. It starts at once, so what the owner had in front when they
  /// spoke is still what [answer] finds.
  T take<T>(T Function() answer) {
    _turn = parent == null ? HaleyNameMatch.instance.newRequest() : current?._turn;
    onTaken?.call(this);
    debugPrint('[HaleyAsk] $id ${surface.name} ${source.name}${parent == null ? '' : ' of $parent'}');
    return runZoned(answer, zoneValues: {
      #haleyAsk: this,
      #haleyRootAsk: parent == null ? this : root,
    });
  }

  @visibleForTesting
  static void Function(HaleyAsk ask)? onTaken;

  /// For a caller that names no source. An unknown one is never taken for the owner.
  static AskSource sourceOf(JarvisTurnOrigin origin) => switch (origin) {
        JarvisTurnOrigin.ownerVoice => AskSource.ownerVoice,
        JarvisTurnOrigin.ownerTyped => AskSource.ownerTyped,
        JarvisTurnOrigin.proactive => AskSource.proactive,
        JarvisTurnOrigin.external || JarvisTurnOrigin.unknown => AskSource.external,
      };
}
