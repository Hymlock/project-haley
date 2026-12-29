// Haley routine conversation and dispatch.
//
// Input is a command that the voice loop has ALREADY stripped of the wake
// phrase (whatever the owner's active wake phrase is; nothing here knows or
// hardcodes it). Every mutation - teach, correct, run, forget, consent -
// is read back and waits for a separate answer turn. Execution re-checks
// grants, parameters and real effect per step and can be cancelled between
// steps.
//
// Pure Dart. Android implements [RoutineActuator].

import 'dart:convert';
import 'dart:io';

import 'routine_memory.dart';
import 'haley_questions.dart';

/// Where an answer came from. Only the first two can authorize.
enum ConfirmationSource {
  /// A fresh voice turn right after Haley read the action back.
  dedicatedConfirmTurn,

  /// The owner tapped Confirm on the visible read-back.
  onScreenTap,

  /// Text inside the same utterance that requested the action.
  sameTurnTranscript,

  /// LLM output, OCR, web, SMS, notification or file text.
  modelOrContent,
}

final class StepEffect {
  const StepEffect({required this.ok, this.observed = const {}, this.receipt});
  final bool ok;
  final Map<String, Object?> observed;
  final String? receipt;
}

abstract interface class RoutineActuator {
  /// Android-side ability, read live. Owner consent is applied separately.
  Future<Set<String>> androidGrants();
  Future<StepEffect> perform(RoutineStep step);
}

/// Haley-side owner consents per capability. Durable, revocable, separate
/// from Android grants. Effective grant = Android ∩ owner consent.
final class RoutineConsents {
  RoutineConsents._(this._file, this._caps);
  final File _file;
  final Set<String> _caps;

  static RoutineConsents open(String path) {
    final f = File(path);
    try {
      final j = jsonDecode(f.readAsStringSync());
      if (j is Map && j['schema'] == 1 && j['caps'] is List) {
        return RoutineConsents._(f, {for (final c in j['caps'] as List) '$c'});
      }
    } catch (_) {}
    return RoutineConsents._(f, {}); // missing or corrupt: nothing consented
  }

  Set<String> get current => Set.unmodifiable(_caps);

  void set(String cap, bool on) {
    on ? _caps.add(cap) : _caps.remove(cap);
    _file.parent.createSync(recursive: true);
    final tmp = File('${_file.path}.tmp');
    tmp.writeAsStringSync(
        jsonEncode({'schema': 1, 'caps': _caps.toList()..sort()}),
        flush: true);
    tmp.renameSync(_file.path);
  }
}

String describeStep(RoutineStep s) => switch (s.kind) {
      'set_volume' =>
        'set media volume to ${((s.params['level'] as double) * 100).round()} percent',
      'set_brightness' =>
        'set brightness to ${((s.params['level'] as double) * 100).round()} percent',
      'open_app' => 'open ${s.params['package']}',
      'speak' => 'say "${s.params['text']}"',
      'export_generated_image' =>
        'save the ${s.params['selector'] == 'latest' ? 'latest generated image' : 'chosen image'} as ${s.params['format']} to folder ${s.params['folderGrant']}',
      'create_note' => 'create note "${s.params['title']}"',
      'send_sms' => 'text contact ${s.params['contactGrant']}: "${s.params['body']}"',
      'a11y_tap_node' =>
        'tap ${s.params['viewId'] ?? '"${s.params['text']}"'} in ${s.params['package']}',
      _ => s.kind,
    };

/// Spoken consent names -> capability. Only capabilities with a wired,
/// benign actuator are offered by voice.
const voiceConsentNames = {'volume': 'device.audio'};

sealed class PendingAction {
  PendingAction(this.nonce, this.createdAtMs);
  final int nonce;
  final int createdAtMs;
  String get readBack;
}

final class PendingRun extends PendingAction {
  PendingRun(super.nonce, super.createdAtMs, this.plan, this.fingerprint);
  final ReplayPlan plan;
  final String fingerprint;
  @override
  String get readBack =>
      'Run "${plan.routine.name}": ${plan.steps.map(describeStep).join('; then ')}. Yes or no?';
}

final class PendingTeach extends PendingAction {
  PendingTeach(super.nonce, super.createdAtMs, this.name, this.steps);
  final String name;
  final List<RoutineStep> steps;
  @override
  String get readBack =>
      'I will ${steps.map(describeStep).join('; then ')} now, and if it works, '
      'remember it as "$name". Yes or no?';
}

final class PendingCorrect extends PendingAction {
  PendingCorrect(super.nonce, super.createdAtMs, this.routine, this.steps);
  final Routine routine;
  final List<RoutineStep> steps;
  @override
  String get readBack =>
      'Change "${routine.name}" to ${steps.map(describeStep).join('; then ')}. Yes or no?';
}

final class PendingForget extends PendingAction {
  PendingForget(super.nonce, super.createdAtMs, this.routine);
  final Routine routine;
  @override
  String get readBack =>
      'Forget "${routine.name}" and all its versions? Yes or no?';
}

final class PendingConsent extends PendingAction {
  PendingConsent(super.nonce, super.createdAtMs, this.cap, this.name, this.on);
  final String cap;
  final String name;
  final bool on;
  @override
  String get readBack => on
      ? 'Allow routines to change $name? Yes or no?'
      : 'Stop routines from changing $name? Yes or no?';
}

sealed class DispatchOutcome {}

final class Completed extends DispatchOutcome {
  Completed(this.receipts);
  final List<String?> receipts;
}

final class Refused extends DispatchOutcome {
  Refused(this.reason, {this.ranSteps = 0});
  final String reason;
  final int ranSteps;
}

/// One per assistant session.
final class RoutineConversation {
  RoutineConversation(this.memory, this.consents, this.actuator, this._clock);

  final RoutineMemory memory;
  final RoutineConsents consents;
  final RoutineActuator actuator;
  final int Function() _clock;
  static const confirmLifetimeMs = 30000;

  PendingAction? _pending;
  ClarifyRoutine? _clarify;
  int _nonce = 0;
  bool _running = false;
  bool _cancelRequested = false;

  PendingAction? get pending => _pending;
  bool get awaitingAnswer => _pending != null || _clarify != null;
  bool get running => _running;

  static final _run = RegExp(
      r'^(please\s+)?run\s+(the\s+|my\s+)?(routine\s+)?(?<rest>.+?)(\s+routine)?$',
      caseSensitive: false);
  static final _teach = RegExp(
      r'^(please\s+)?teach\s+(a\s+)?routine\s+(called\s+)?(?<name>[^:]+?)\s*[:,]\s*(?<steps>.+)$',
      caseSensitive: false);
  static final _correct = RegExp(
      r'^(please\s+)?change\s+(the\s+)?routine\s+(?<name>.+?)\s+to\s+(?<steps>.+)$',
      caseSensitive: false);
  static final _forget = RegExp(
      r'^(please\s+)?forget\s+(the\s+)?routine\s+(?<name>.+)$',
      caseSensitive: false);
  static final _consent = RegExp(
      r'^(please\s+)?(?<verb>allow|stop)\s+routines\s+(from\s+)?(to\s+)?(changing|change|control|controlling)\s+(the\s+)?(?<what>\w+)$',
      caseSensitive: false);
  static final _volume = RegExp(
      r'^(set\s+)?(the\s+)?(media\s+)?volume\s+(to\s+)?(?<n>\d{1,3})\s*(percent|%)?$',
      caseSensitive: false);

  static String _clean(String s) =>
      s.replaceAll(RegExp(r'[.!?]+$'), '').replaceAll(RegExp(r'\s+'), ' ').trim();

  /// Typed step parser for spoken step descriptions. Only wired, benign
  /// actions; unknown text is refused, never guessed.
  static List<RoutineStep>? parseSteps(String text) {
    final out = <RoutineStep>[];
    for (final part in text.split(RegExp(r'\s*(?:,|;|\bthen\b|\band then\b)\s*'))) {
      final p = _clean(part);
      if (p.isEmpty) continue;
      final m = _volume.firstMatch(p);
      if (m == null) return null;
      final n = int.parse(m.namedGroup('n')!);
      if (n > 100) return null;
      out.add(RoutineStep('set_volume', {'level': n / 100}));
    }
    return out.isEmpty ? null : out;
  }

  Future<Set<String>> grants() async =>
      (await actuator.androidGrants()).intersection(consents.current);

  /// Handle a wake-stripped command. Returns null when it is not a routine
  /// command (normal Jarvis handling continues). Never executes anything.
  Future<String?> handle(String command) async {
    final c = _clean(command);
    if (_running) {
      return _run.hasMatch(c) || _teach.hasMatch(c)
          ? 'A routine is already running. Say stop to cancel it.'
          : null;
    }
    RegExpMatch? m;
    if ((m = _consent.firstMatch(c)) != null) {
      final what = m!.namedGroup('what')!.toLowerCase();
      final cap = voiceConsentNames[what];
      if (cap == null) return 'I can only allow routines to change: ${voiceConsentNames.keys.join(', ')}.';
      return _ask(PendingConsent(++_nonce, _clock(), cap, what,
          m.namedGroup('verb')!.toLowerCase() == 'allow'));
    }
    if ((m = _teach.firstMatch(c)) != null) {
      final steps = parseSteps(m!.namedGroup('steps')!);
      if (steps == null) return 'I can only teach volume steps so far, for example: set volume to 30 percent.';
      final name = _clean(m.namedGroup('name')!);
      if (memory.routines.any((r) => r.name.toLowerCase() == name.toLowerCase())) {
        return 'There is already a routine called $name. Say change routine $name to ... instead.';
      }
      final missing = {for (final s in steps) ...s.capabilities}.difference(await grants());
      if (missing.isNotEmpty) return _missing(missing);
      return _ask(PendingTeach(++_nonce, _clock(), name, steps));
    }
    if ((m = _correct.firstMatch(c)) != null) {
      final r = _byName(m!.namedGroup('name')!);
      if (r == null) return 'I have no routine called ${m.namedGroup('name')}.';
      final steps = parseSteps(m.namedGroup('steps')!);
      if (steps == null) return 'I can only use volume steps so far.';
      return _ask(PendingCorrect(++_nonce, _clock(), r, steps));
    }
    if ((m = _forget.firstMatch(c)) != null) {
      final r = _byName(m!.namedGroup('name')!) ?? _matchOne(m.namedGroup('name')!);
      if (r == null) return 'I have no routine like that.';
      return _ask(PendingForget(++_nonce, _clock(), r));
    }
    if ((m = _run.firstMatch(c)) != null) {
      final d = memory.decide(m!.namedGroup('rest')!, await grants());
      // Not one of ours: let normal Jarvis handling take "run ...".
      return d is NoRoutine ? null : _onDecision(d);
    }
    return null;
  }

  Routine? _byName(String name) {
    final n = _clean(name).toLowerCase();
    final hits = memory.routines.where((r) => r.name.toLowerCase() == n);
    return hits.length == 1 ? hits.single : null;
  }

  Routine? _matchOne(String text) {
    final d = memory.decide(text, {
      for (final r in memory.routines)
        for (final s in r.current.steps) ...s.capabilities
    });
    return d is ReplayPlan ? d.routine : null;
  }

  String _missing(Set<String> caps) {
    final names = {
      for (final c in caps)
        voiceConsentNames.entries
            .firstWhere((e) => e.value == c, orElse: () => MapEntry(c, c))
            .key
    };
    return 'That needs permission that is off: ${names.join(', ')}.';
  }

  String _ask(PendingAction p) {
    _clarify = null;
    _pending = p;
    return p.readBack;
  }

  String _onDecision(ReplayDecision d) {
    switch (d) {
      case NoRoutine():
        return 'I do not have a routine for that.';
      case BlockedRoutine(:final routine, :final missingCapabilities):
        return '"${routine.name}": ${_missing(missingCapabilities)}';
      case ClarifyRoutine(:final candidates):
        _pending = null;
        _clarify = d;
        return 'Which one? ${[
          for (var i = 0; i < candidates.length; i++) '${i + 1}, ${candidates[i].name}'
        ].join('; ')}.';
      case ReplayPlan():
        return _ask(PendingRun(++_nonce, _clock(), d, _fingerprint(d)));
    }
  }

  static String _fingerprint(ReplayPlan p) => jsonEncode({
        'id': p.routine.id,
        'rev': p.revision.number,
        'steps': [for (final s in p.steps) s.toJson()],
      });

  static const _ordinals = {'first': '1', 'second': '2', 'third': '3', 'one': '1', 'two': '2', 'three': '3'};

  /// The next turn after a read-back or clarification. [source] must say
  /// truthfully where the text came from.
  Future<String> answer(String transcript, ConfirmationSource source) async {
    final a = _clean(transcript).toLowerCase();
    if (_clarify != null) {
      final c = _clarify!;
      final w = a.replaceAll(RegExp(r'^(the\s+|number\s+)'), '').replaceAll(RegExp(r'\s+one$'), '');
      if (HaleyReply.isNo(a)) {
        _clarify = null;
        return 'Okay, nothing will run.';
      }
      final r = memory.resolveClarification(c, _ordinals[w] ?? w, await grants());
      if (r == null) return 'Please say the number of the routine.';
      _clarify = null;
      return _onDecision(r);
    }
    final p = _pending;
    if (p == null) return 'There is nothing waiting for an answer.';
    if (HaleyReply.isNo(a)) {
      _pending = null;
      return 'Okay, cancelled. Nothing changed.';
    }
    if (!HaleyReply.isYes(a, verbs: const {'run'})) return 'Please answer yes or no.';
    final out = await confirm(p, source);
    return switch (out) {
      Completed() => switch (p) {
          PendingRun() => 'Done.',
          PendingTeach() => 'Done, and I will remember it as "${p.name}".',
          PendingCorrect() => 'Changed "${p.routine.name}".',
          PendingForget() => 'Forgotten.',
          PendingConsent() => p.on ? 'Routines may now change ${p.name}.' : 'Routines can no longer change ${p.name}.',
        },
      Refused(:final reason, :final ranSteps) =>
        'I stopped: ${_humanReason(reason)}.${ranSteps > 0 ? ' $ranSteps step${ranSteps == 1 ? '' : 's'} had already run.' : ''}',
    };
  }

  static String _humanReason(String r) => switch (r) {
        'confirmation_not_from_owner' => 'that answer cannot approve actions',
        'stale_confirmation' => 'that answer was for an older request',
        'confirmation_expired' => 'the confirmation timed out',
        'routine_forgotten' => 'that routine was forgotten',
        'routine_changed' => 'that routine changed since I read it back',
        'cancelled' => 'cancelled',
        _ when r.startsWith('revoked:') => 'a permission was turned off',
        _ when r.startsWith('effect_mismatch:') =>
          'Android did not report the expected result, so I am not claiming it worked',
        _ when r.startsWith('step_failed:') => 'Android refused or failed the step',
        _ => r,
      };

  /// Approve exactly [p]. Usually reached through [answer].
  Future<DispatchOutcome> confirm(PendingAction p, ConfirmationSource source) async {
    if (source == ConfirmationSource.sameTurnTranscript ||
        source == ConfirmationSource.modelOrContent) {
      return Refused('confirmation_not_from_owner');
    }
    if (!identical(p, _pending)) return Refused('stale_confirmation');
    _pending = null;
    final age = _clock() - p.createdAtMs;
    if (age < 0 || age >= confirmLifetimeMs) return Refused('confirmation_expired');

    switch (p) {
      case PendingConsent():
        consents.set(p.cap, p.on);
        return Completed(const []);
      case PendingForget():
        return memory.forget(p.routine.id)
            ? Completed(const [])
            : Refused('routine_forgotten');
      case PendingCorrect():
        if (!memory.routines.any((r) => r.id == p.routine.id)) {
          return Refused('routine_forgotten');
        }
        try {
          memory.correct(p.routine.id, steps: p.steps, note: 'voice correction');
        } on RoutinePolicyError catch (e) {
          return Refused(e.code);
        }
        return Completed(const []);
      case PendingTeach():
        final out = await _execute(p.steps, null);
        if (out is! Completed) return out;
        try {
          memory.teach(
            name: p.name,
            phrases: [p.name],
            observed: [
              for (final s in p.steps) ObservedStep(s.kind, s.params, succeeded: true)
            ],
            grantedNow: await grants(),
            ownerApproved: true,
          );
        } on RoutinePolicyError catch (e) {
          return Refused('not_saved:${e.code}');
        }
        return out;
      case PendingRun():
        final live = memory.routines.where((r) => r.id == p.plan.routine.id);
        if (live.isEmpty) return Refused('routine_forgotten');
        final now = ReplayPlan(live.single, live.single.current);
        if (_fingerprint(now) != p.fingerprint) return Refused('routine_changed');
        return _execute(p.plan.steps, live.single.approvedCapabilities);
    }
  }

  /// Barge-in / "stop": stops before the next step. A step already handed to
  /// Android is not undone; the owner is told how many ran.
  void cancel() {
    _pending = null;
    _clarify = null;
    if (_running) _cancelRequested = true;
  }

  Future<DispatchOutcome> _execute(
      List<RoutineStep> steps, Set<String>? approved) async {
    _running = true;
    _cancelRequested = false;
    var ran = 0;
    final receipts = <String?>[];
    try {
      for (final step in steps) {
        if (_cancelRequested) return Refused('cancelled', ranSteps: ran);
        final missing = step.capabilities.difference(await grants());
        if (missing.isNotEmpty) {
          return Refused('revoked:${missing.join(',')}', ranSteps: ran);
        }
        if (approved != null && !approved.containsAll(step.capabilities)) {
          return Refused('outside_approval', ranSteps: ran);
        }
        final RoutineStep checked;
        try {
          checked = RoutineStep(step.kind, step.params);
        } on RoutinePolicyError catch (e) {
          return Refused('invalid_step:${e.code}', ranSteps: ran);
        }
        final effect = await actuator.perform(checked);
        ran++;
        if (!effect.ok) return Refused('step_failed:${step.kind}', ranSteps: ran);
        if (!_effectMatches(checked, effect)) {
          return Refused('effect_mismatch:${step.kind}', ranSteps: ran);
        }
        receipts.add(effect.receipt);
      }
      return Completed(receipts);
    } finally {
      _running = false;
      _cancelRequested = false;
    }
  }

  static bool _effectMatches(RoutineStep s, StepEffect e) {
    switch (s.kind) {
      case 'set_volume':
      case 'set_brightness':
        final got = e.observed['level'];
        return got is num && (got - (s.params['level'] as double)).abs() <= 0.05;
      case 'open_app':
        return e.observed['foregroundPackage'] == s.params['package'];
      case 'export_generated_image':
        // Provider receipt: the created document, its bytes, and proof the
        // bytes are the approved artifact (identical copy, or a verified
        // re-encode when the format changes).
        final o = e.observed;
        final uri = o['documentUri'];
        final sha = o['sha256'];
        final written = o['bytesWritten'];
        if (o['folderGrant'] != s.params['folderGrant'] ||
            o['format'] != s.params['format'] ||
            uri is! String ||
            !uri.startsWith('content://') ||
            written is! int ||
            written <= 0 ||
            sha is! String ||
            sha.length != 64 ||
            o['overwrote'] != false) {
          return false;
        }
        if (s.params['selector'] == 'id' && o['sourceId'] != s.params['imageId']) {
          return false;
        }
        return o['sourceFormat'] == s.params['format']
            ? sha == o['sourceSha256']
            : o['reencodeVerified'] == true;
      case 'send_sms':
        return e.observed['contactGrant'] == s.params['contactGrant'];
      case 'a11y_tap_node':
        return e.observed['package'] == s.params['package'];
      default:
        return true;
    }
  }
}
