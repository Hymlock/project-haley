// Haley offline routine memory: teach, correct, replay and forget typed,
// allowlisted routines.
//
// Pure Dart (dart:io + dart:convert only) so it runs offline, without Flutter,
// in host tests. This module never executes anything itself: it returns a
// typed [ReplayPlan] that a trusted Android adapter executes through ordinary
// platform APIs, re-checking grants immediately before each mutation.
//
// Safety rules enforced here:
// * Only step kinds in [RoutineStepKinds.allowlist] can be stored. Raw shell,
//   coordinate taps, typed keystrokes into arbitrary UI and package installs
//   are not representable.
// * A routine is taught only from steps that the adapter reports as having
//   succeeded under capabilities that were granted at the time.
// * A routine's approved capability set is fixed at teach time. A correction
//   that needs a capability outside it is refused: memory never expands
//   authorization. A fresh owner-approved teach is required instead.
// * Replay re-checks current grants. Any revoked capability blocks the whole
//   plan before a single step runs.
// * Matching is deterministic and offline. Close candidates produce a
//   clarification instead of a guess.
// * Forget purges the routine and all its revisions from disk.

import 'dart:convert';
import 'dart:io';

/// Thrown when input would violate the routine policy.
final class RoutinePolicyError implements Exception {
  RoutinePolicyError(this.code, this.message);
  final String code;
  final String message;
  @override
  String toString() => 'RoutinePolicyError($code): $message';
}

typedef RoutineStepValidator = Map<String, Object> Function(Map<String, Object?> p);

/// Definition of one allowlisted step kind.
final class RoutineStepKind {
  const RoutineStepKind._(
    this.name, {
    required this.mutating,
    required this.validate,
    required this.capabilitiesFor,
  });

  final String name;

  /// Mutating steps need an explicit per-run confirmation from the owner.
  final bool mutating;
  final RoutineStepValidator validate;
  final Set<String> Function(Map<String, Object> params) capabilitiesFor;
}

abstract final class RoutineStepKinds {
  static final _package = RegExp(r'^[A-Za-z][A-Za-z0-9_]*(\.[A-Za-z][A-Za-z0-9_]*)+$');
  static final _grantId = RegExp(r'^[A-Za-z0-9_-]{1,64}$');

  static String _text(Map<String, Object?> p, String key, int max,
      {bool allowEmpty = false}) {
    final v = p[key];
    if (v is! String) {
      throw RoutinePolicyError('bad_param', '$key must be text.');
    }
    final clean = v
        .replaceAll(
            RegExp(r'[\u0000-\u001f\u007f-\u009f\u202a-\u202e\u2066-\u2069]'),
            ' ')
        .replaceAll(RegExp(r'\s+'), ' ')
        .trim();
    if (!allowEmpty && clean.isEmpty) {
      throw RoutinePolicyError('bad_param', '$key is empty.');
    }
    if (clean.runes.length > max) {
      throw RoutinePolicyError('bad_param', '$key is longer than $max.');
    }
    return clean;
  }

  static double _level(Map<String, Object?> p) {
    final v = p['level'];
    if (v is! num || v.isNaN || v < 0 || v > 1) {
      throw RoutinePolicyError('bad_param', 'level must be 0..1.');
    }
    return v.toDouble();
  }

  static void _only(Map<String, Object?> p, Set<String> keys) {
    final extra = p.keys.toSet().difference(keys);
    if (extra.isNotEmpty) {
      throw RoutinePolicyError('bad_param', 'Unknown parameters: $extra.');
    }
  }

  static final openApp = RoutineStepKind._(
    'open_app',
    mutating: false,
    validate: (p) {
      _only(p, {'package'});
      final pkg = p['package'];
      if (pkg is! String || pkg.length > 128 || !_package.hasMatch(pkg)) {
        throw RoutinePolicyError('bad_param', 'package is not a package name.');
      }
      return {'package': pkg};
    },
    capabilitiesFor: (_) => {'app.launch'},
  );

  static final setVolume = RoutineStepKind._(
    'set_volume',
    mutating: false,
    validate: (p) {
      _only(p, {'level'});
      return {'level': _level(p)};
    },
    capabilitiesFor: (_) => {'device.audio'},
  );

  static final setBrightness = RoutineStepKind._(
    'set_brightness',
    mutating: false,
    validate: (p) {
      _only(p, {'level'});
      return {'level': _level(p)};
    },
    capabilitiesFor: (_) => {'device.display'},
  );

  static final speak = RoutineStepKind._(
    'speak',
    mutating: false,
    validate: (p) {
      _only(p, {'text'});
      return {'text': _text(p, 'text', 280)};
    },
    capabilitiesFor: (_) => const {},
  );

  /// Copy a Haley-generated image into a folder the owner granted through
  /// the system picker. The selector is resolved by the adapter at run time
  /// (`latest`) or names one exact image id.
  static final exportGeneratedImage = RoutineStepKind._(
    'export_generated_image',
    mutating: true,
    validate: (p) {
      _only(p, {'selector', 'imageId', 'folderGrant', 'format'});
      final selector = p['selector'];
      if (selector != 'latest' && selector != 'id') {
        throw RoutinePolicyError('bad_param', 'selector must be latest or id.');
      }
      final out = <String, Object>{'selector': selector as String};
      if (selector == 'id') {
        final id = p['imageId'];
        if (id is! String || !_grantId.hasMatch(id)) {
          throw RoutinePolicyError('bad_param', 'imageId is required.');
        }
        out['imageId'] = id;
      } else if (p.containsKey('imageId')) {
        throw RoutinePolicyError('bad_param', 'imageId only with selector id.');
      }
      final folder = p['folderGrant'];
      if (folder is! String || !_grantId.hasMatch(folder)) {
        throw RoutinePolicyError('bad_param', 'folderGrant is required.');
      }
      out['folderGrant'] = folder;
      final format = p['format'] ?? 'png';
      if (format != 'png' && format != 'jpg') {
        throw RoutinePolicyError('bad_param', 'format must be png or jpg.');
      }
      out['format'] = format as String;
      return out;
    },
    capabilitiesFor: (p) =>
        {'media.generated.read', 'folder:${p['folderGrant']}'},
  );

  static final createNote = RoutineStepKind._(
    'create_note',
    mutating: true,
    validate: (p) {
      _only(p, {'title', 'body'});
      return {
        'title': _text(p, 'title', 96),
        'body': _text(p, 'body', 4000, allowEmpty: true),
      };
    },
    capabilitiesFor: (_) => {'notes.write'},
  );

  /// Send an SMS to one contact the owner picked (adapter-resolved id, never
  /// a free-typed number from model output). Needs the Android SEND_SMS
  /// grant plus Haley's own per-contact consent; always confirmed per run.
  static final sendSms = RoutineStepKind._(
    'send_sms',
    mutating: true,
    validate: (p) {
      _only(p, {'contactGrant', 'body'});
      final c = p['contactGrant'];
      if (c is! String || !_grantId.hasMatch(c)) {
        throw RoutinePolicyError('bad_param', 'contactGrant is required.');
      }
      return {'contactGrant': c, 'body': _text(p, 'body', 480)};
    },
    capabilitiesFor: (p) => {'sms.send', 'contact:${p['contactGrant']}'},
  );

  /// Scoped accessibility action: tap a node identified by its view id or
  /// exact visible text, only inside one named app the owner approved for
  /// accessibility control. No coordinates, no typing, no system UI
  /// (Settings, installer, permission dialogs are refused here and must be
  /// refused again by the Android adapter).
  static final accessibilityTap = RoutineStepKind._(
    'a11y_tap_node',
    mutating: true,
    validate: (p) {
      _only(p, {'package', 'viewId', 'text'});
      final pkg = p['package'];
      if (pkg is! String || !_package.hasMatch(pkg)) {
        throw RoutinePolicyError('bad_param', 'package is required.');
      }
      if (_systemPackages.contains(pkg) ||
          pkg.startsWith('com.android.') ||
          pkg.contains('packageinstaller') ||
          pkg.contains('permissioncontroller')) {
        throw RoutinePolicyError('system_ui', 'System UI is never automated.');
      }
      final hasId = p['viewId'] != null, hasText = p['text'] != null;
      if (hasId == hasText) {
        throw RoutinePolicyError('bad_param', 'Give exactly one of viewId/text.');
      }
      return {
        'package': pkg,
        if (hasId) 'viewId': _text(p, 'viewId', 128),
        if (hasText) 'text': _text(p, 'text', 96),
      };
    },
    capabilitiesFor: (p) => {'a11y.control:${p['package']}'},
  );

  static const _systemPackages = {
    'android',
    'com.google.android.packageinstaller',
    'com.google.android.permissioncontroller',
    'com.android.settings',
    'com.android.systemui',
  };

  static final Map<String, RoutineStepKind> allowlist = {
    for (final k in [
      openApp,
      setVolume,
      setBrightness,
      speak,
      exportGeneratedImage,
      createNote,
      sendSms,
      accessibilityTap,
    ])
      k.name: k,
  };
}

/// One validated, typed step.
final class RoutineStep {
  RoutineStep._(this.kind, this.params);

  factory RoutineStep(String kind, Map<String, Object?> params) {
    final def = RoutineStepKinds.allowlist[kind];
    if (def == null) {
      throw RoutinePolicyError('not_allowlisted', 'Step "$kind" is not allowed.');
    }
    return RoutineStep._(kind, Map.unmodifiable(def.validate(params)));
  }

  final String kind;
  final Map<String, Object> params;

  RoutineStepKind get definition => RoutineStepKinds.allowlist[kind]!;
  bool get mutating => definition.mutating;
  Set<String> get capabilities => definition.capabilitiesFor(params);

  Map<String, Object?> toJson() => {'kind': kind, 'params': params};

  static RoutineStep fromJson(Object? json) {
    if (json is! Map) throw RoutinePolicyError('corrupt', 'Bad step.');
    final params = json['params'];
    if (params is! Map) throw RoutinePolicyError('corrupt', 'Bad params.');
    return RoutineStep('${json['kind']}', params.cast<String, Object?>());
  }

  @override
  bool operator ==(Object other) =>
      other is RoutineStep &&
      other.kind == kind &&
      jsonEncode(other.params) == jsonEncode(params);
  @override
  int get hashCode => Object.hash(kind, jsonEncode(params));
}

/// What the adapter observed when the owner performed a step while teaching.
final class ObservedStep {
  const ObservedStep(this.kind, this.params, {required this.succeeded});
  final String kind;
  final Map<String, Object?> params;
  final bool succeeded;
}

final class RoutineRevision {
  RoutineRevision(this.number, this.steps, this.note, this.createdAtMs);
  final int number;
  final List<RoutineStep> steps;
  final String note;
  final int createdAtMs;

  Map<String, Object?> toJson() => {
        'number': number,
        'steps': [for (final s in steps) s.toJson()],
        'note': note,
        'createdAtMs': createdAtMs,
      };

  static RoutineRevision fromJson(Object? j) {
    if (j is! Map || j['steps'] is! List) {
      throw RoutinePolicyError('corrupt', 'Bad revision.');
    }
    return RoutineRevision(
      j['number'] as int,
      List.unmodifiable((j['steps'] as List).map(RoutineStep.fromJson)),
      '${j['note'] ?? ''}',
      j['createdAtMs'] as int,
    );
  }
}

final class Routine {
  Routine._(this.id, this.name, this.phrases, this.approvedCapabilities,
      this.revisions);

  final String id;
  final String name;
  final List<String> phrases;

  /// Fixed at teach time. Corrections may not exceed it.
  final Set<String> approvedCapabilities;
  final List<RoutineRevision> revisions;

  RoutineRevision get current => revisions.last;

  Map<String, Object?> toJson() => {
        'id': id,
        'name': name,
        'phrases': phrases,
        'approvedCapabilities': approvedCapabilities.toList()..sort(),
        'revisions': [for (final r in revisions) r.toJson()],
      };

  static Routine fromJson(Object? j) {
    if (j is! Map || j['revisions'] is! List || j['phrases'] is! List) {
      throw RoutinePolicyError('corrupt', 'Bad routine.');
    }
    final r = Routine._(
      '${j['id']}',
      '${j['name']}',
      [for (final p in j['phrases'] as List) '$p'],
      {for (final c in (j['approvedCapabilities'] as List)) '$c'},
      [for (final r in j['revisions'] as List) RoutineRevision.fromJson(r)],
    );
    if (r.revisions.isEmpty) throw RoutinePolicyError('corrupt', 'No revision.');
    for (final rev in r.revisions) {
      for (final s in rev.steps) {
        if (!r.approvedCapabilities.containsAll(s.capabilities)) {
          throw RoutinePolicyError('corrupt', 'Stored step exceeds approval.');
        }
      }
    }
    return r;
  }
}

/// Outcome of looking up an utterance.
sealed class ReplayDecision {}

final class NoRoutine extends ReplayDecision {}

final class ClarifyRoutine extends ReplayDecision {
  ClarifyRoutine(this.candidates);

  /// Present as a numbered list; resolve with [RoutineMemory.resolveClarification].
  final List<Routine> candidates;
}

final class BlockedRoutine extends ReplayDecision {
  BlockedRoutine(this.routine, this.missingCapabilities);
  final Routine routine;
  final Set<String> missingCapabilities;
}

final class ReplayPlan extends ReplayDecision {
  ReplayPlan(this.routine, this.revision);
  final Routine routine;
  final RoutineRevision revision;
  List<RoutineStep> get steps => revision.steps;

  /// Must be shown and confirmed before the adapter runs any step.
  bool get needsConfirmation => steps.any((s) => s.mutating);
}

/// Deterministic offline phrase matcher. Small canonical vocabulary so that
/// rephrasings ("put my newest artwork in Covers") reach the same routine as
/// the taught wording ("save the latest generated image to the covers folder").
abstract final class RoutineMatcher {
  static const _stop = {
    'a', 'an', 'the', 'my', 'me', 'to', 'in', 'into', 'on', 'of', 'for',
    'please', 'can', 'could', 'you', 'would', 'and', 'it',
    'that', 'this', 'with', 'up', 'run', 'do', 'routine', 'again', 'now',
    'just', 'i', 'want', 'like', 'some', 'our', 'we',
  };
  static const _canon = {
    'newest': 'latest', 'recent': 'latest', 'last': 'latest',
    'picture': 'image', 'pic': 'image', 'photo': 'image', 'artwork': 'image',
    'art': 'image', 'images': 'image', 'pictures': 'image', 'drawing': 'image',
    'put': 'save', 'copy': 'save', 'store': 'save', 'export': 'save',
    'file': 'save', 'saved': 'save',
    'album': 'folder', 'directory': 'folder',
    'made': 'generated', 'created': 'generated', 'generate': 'generated',
    'begin': 'start', 'launch': 'open', 'starting': 'start',
    'quiet': 'mute', 'silence': 'mute', 'silent': 'mute',
    'dim': 'dark', 'darker': 'dark',
    'morning': 'morning', 'bedtime': 'night', 'sleep': 'night',
  };

  static Set<String> tokens(String text) {
    final words = text
        .toLowerCase()
        .replaceAll(RegExp(r"[^a-z0-9' ]"), ' ')
        .replaceAll("'s", '')
        .split(RegExp(r'\s+'));
    final out = <String>{};
    for (var w in words) {
      if (w.isEmpty || _stop.contains(w)) continue;
      w = _canon[w] ?? w;
      if (w.length > 4 && w.endsWith('s') && !w.endsWith('ss')) {
        w = w.substring(0, w.length - 1);
      }
      out.add(_canon[w] ?? w);
    }
    return out;
  }

  /// Fraction of the query's tokens explained by the best phrase, blended
  /// with coverage of that phrase. 0..1.
  static double score(String utterance, Routine r) {
    final q = tokens(utterance);
    if (q.isEmpty) return 0;
    var best = 0.0;
    for (final phrase in [r.name, ...r.phrases]) {
      final p = tokens(phrase);
      if (p.isEmpty) continue;
      final hit = q.intersection(p).length;
      final s = 0.5 * hit / q.length + 0.5 * hit / p.length;
      if (s > best) best = s;
    }
    return best;
  }
}

/// Durable offline routine store. One instance per process; reopen to
/// simulate restart.
final class RoutineMemory {
  RoutineMemory._(this._file, this._routines, this._clock, this._nextId);

  static const schema = 1;
  static const matchThreshold = 0.6;
  static const ambiguityMargin = 0.12;
  static const maxRoutines = 200;
  static const maxSteps = 24;

  final File _file;
  final List<Routine> _routines;
  final int Function() _clock;
  int _nextId;

  /// The adapter passes the currently granted capabilities at each call.
  static RoutineMemory open(String path, {int Function()? clock}) {
    final file = File(path);
    final clk = clock ?? () => DateTime.now().millisecondsSinceEpoch;
    if (!file.existsSync()) return RoutineMemory._(file, [], clk, 1);
    try {
      final j = jsonDecode(file.readAsStringSync());
      if (j is! Map || j['schema'] != schema || j['routines'] is! List) {
        throw RoutinePolicyError('corrupt', 'Unknown schema.');
      }
      final list = [for (final r in j['routines'] as List) Routine.fromJson(r)];
      return RoutineMemory._(file, list, clk, (j['nextId'] as int?) ?? 1);
    } catch (_) {
      // Fail closed: keep the bytes for inspection, replay nothing.
      final quarantine = File('$path.corrupt-${clk()}');
      file.renameSync(quarantine.path);
      return RoutineMemory._(file, [], clk, 1);
    }
  }

  List<Routine> get routines => List.unmodifiable(_routines);

  void _persist() {
    _file.parent.createSync(recursive: true);
    final tmp = File('${_file.path}.tmp');
    final body = const JsonEncoder.withIndent(' ').convert({
      'schema': schema,
      'nextId': _nextId,
      'routines': [for (final r in _routines) r.toJson()],
    });
    final raf = tmp.openSync(mode: FileMode.write);
    try {
      raf.writeStringSync(body);
      raf.flushSync();
    } finally {
      raf.closeSync();
    }
    tmp.renameSync(_file.path); // atomic replace on the same volume
  }

  static String _cleanPhrase(String s) {
    final c = s.replaceAll(RegExp(r'\s+'), ' ').trim();
    if (c.isEmpty || c.runes.length > 120) {
      throw RoutinePolicyError('bad_phrase', 'Phrase must be 1..120 chars.');
    }
    return c;
  }

  List<RoutineStep> _validateSteps(List<RoutineStep> steps) {
    if (steps.isEmpty || steps.length > maxSteps) {
      throw RoutinePolicyError('bad_steps', 'Need 1..$maxSteps steps.');
    }
    return List.unmodifiable(steps);
  }

  /// Teach from steps the owner just performed. Every step must have
  /// succeeded and be allowlisted, and every capability it used must be
  /// granted right now. The owner's explicit approval of this teach is
  /// required ([ownerApproved]).
  Routine teach({
    required String name,
    required List<String> phrases,
    required List<ObservedStep> observed,
    required Set<String> grantedNow,
    required bool ownerApproved,
  }) {
    if (!ownerApproved) {
      throw RoutinePolicyError('not_approved', 'Owner did not approve.');
    }
    if (observed.any((o) => !o.succeeded)) {
      throw RoutinePolicyError('unsuccessful', 'Only successful steps teach.');
    }
    final steps =
        _validateSteps([for (final o in observed) RoutineStep(o.kind, o.params)]);
    final caps = {for (final s in steps) ...s.capabilities};
    final missing = caps.difference(grantedNow);
    if (missing.isNotEmpty) {
      throw RoutinePolicyError('not_granted', 'Not granted: $missing.');
    }
    final cleanName = _cleanPhrase(name);
    final cleanPhrases = {for (final p in phrases) _cleanPhrase(p)}.toList();
    if (_routines.any(
        (r) => r.name.toLowerCase() == cleanName.toLowerCase())) {
      throw RoutinePolicyError('duplicate', 'A routine has that name.');
    }
    if (_routines.length >= maxRoutines) {
      throw RoutinePolicyError('full', 'Too many routines.');
    }
    final r = Routine._(
      'r${_nextId++}',
      cleanName,
      cleanPhrases,
      Set.unmodifiable(caps),
      [RoutineRevision(1, steps, 'taught', _clock())],
    );
    _routines.add(r);
    _persist();
    return r;
  }

  Routine _byId(String id) => _routines.firstWhere((r) => r.id == id,
      orElse: () => throw RoutinePolicyError('unknown', 'No such routine.'));

  /// Correct a routine's steps (goal, format or explicit target) and/or add
  /// phrasings. Creates a new revision. Refuses any capability outside the
  /// routine's original approval.
  Routine correct(
    String routineId, {
    List<RoutineStep>? steps,
    List<String> addPhrases = const [],
    required String note,
  }) {
    final old = _byId(routineId);
    final newSteps = steps == null ? old.current.steps : _validateSteps(steps);
    final caps = {for (final s in newSteps) ...s.capabilities};
    final expansion = caps.difference(old.approvedCapabilities);
    if (expansion.isNotEmpty) {
      throw RoutinePolicyError('capability_expansion',
          'Correction needs new authority $expansion; teach again with approval.');
    }
    final phrases = {
      ...old.phrases,
      for (final p in addPhrases) _cleanPhrase(p),
    }.toList();
    final updated = Routine._(
      old.id,
      old.name,
      phrases,
      old.approvedCapabilities,
      [
        ...old.revisions,
        RoutineRevision(old.current.number + 1, newSteps,
            note.length > 200 ? note.substring(0, 200) : note, _clock()),
      ],
    );
    _routines[_routines.indexOf(old)] = updated;
    _persist();
    return updated;
  }

  /// Look up an utterance and produce a plan, clarification or block.
  ReplayDecision decide(String utterance, Set<String> grantedNow) {
    final scored = [
      for (final r in _routines) (r, RoutineMatcher.score(utterance, r)),
    ]..sort((a, b) => b.$2.compareTo(a.$2));
    if (scored.isEmpty || scored.first.$2 < matchThreshold) return NoRoutine();
    final close = scored
        .where((e) =>
            e.$2 >= matchThreshold && scored.first.$2 - e.$2 < ambiguityMargin)
        .map((e) => e.$1)
        .toList();
    if (close.length > 1) return ClarifyRoutine(List.unmodifiable(close));
    return _plan(scored.first.$1, grantedNow);
  }

  /// Resolve a clarification by spoken number (1-based) or exact name.
  /// Anything else returns null and the caller asks again.
  ReplayDecision? resolveClarification(
      ClarifyRoutine c, String answer, Set<String> grantedNow) {
    final a = answer.trim().toLowerCase();
    final n = int.tryParse(a.replaceAll(RegExp(r'^(number|option)\s+'), ''));
    Routine? pick;
    if (n != null && n >= 1 && n <= c.candidates.length) {
      pick = c.candidates[n - 1];
    } else {
      final named = c.candidates.where((r) => r.name.toLowerCase() == a);
      if (named.length == 1) pick = named.single;
    }
    if (pick == null) return null;
    // The routine may have been forgotten or changed meanwhile.
    final live = _routines.where((r) => r.id == pick!.id);
    if (live.isEmpty) return NoRoutine();
    return _plan(live.single, grantedNow);
  }

  ReplayDecision _plan(Routine r, Set<String> grantedNow) {
    final needed = {for (final s in r.current.steps) ...s.capabilities};
    final missing = needed.difference(grantedNow);
    if (missing.isNotEmpty) return BlockedRoutine(r, missing);
    return ReplayPlan(r, r.current);
  }

  /// Remove the routine and every revision from disk. Returns false if it
  /// did not exist.
  bool forget(String routineId) {
    final before = _routines.length;
    _routines.removeWhere((r) => r.id == routineId);
    if (_routines.length == before) return false;
    _persist();
    return true;
  }
}
