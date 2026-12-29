import 'haley_undo.dart';
import 'dart:async';
import 'jarvis_memory_gate.dart' show JarvisTurnOrigin;
import 'dart:convert';

import 'package:flutter/foundation.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'haley_job_queue.dart';
import 'personality_service.dart';

// The queue card ("View steps"). One request that takes real time, or has several parts
// still running after a few seconds, gets one run: an ordered list of steps with true
// states. The card on the screen and Haley herself read and change the same record, so a
// step cancelled on the card is cancelled for her, and a step waiting for a yes shows its
// buttons and takes the same yes by voice. Time decides whether the card shows (owner,
// Dec 6): a run that is done in a few seconds never shows one, however many parts it has.

enum RunState { queued, running, needsYou, done, failed, skipped, cancelled, uncertain }

extension RunStateWords on RunState {
  String get label => switch (this) {
        RunState.queued => 'Queued',
        RunState.running => 'Running',
        RunState.needsYou => 'Needs you',
        RunState.done => 'Done',
        RunState.failed => 'Failed',
        RunState.skipped => 'Skipped',
        RunState.cancelled => 'Cancelled',
        RunState.uncertain => 'Outcome uncertain',
      };
  bool get over => this != RunState.queued && this != RunState.running && this != RunState.needsYou;
}

class RunStep {
  RunStep(this.id, this.text);
  final int id;
  final String text;
  RunState state = RunState.queued;

  /// What Haley said about this step: the result, the reason it failed, or her question.
  String note = '';

  /// Quick answers shown as buttons while the step needs the owner ("Approve", "Deny", or choices).
  List<String> choices = const [];

  /// Completes each time this step starts waiting for the owner, so the run can go on with
  /// the steps that do not depend on it.
  Completer<void> paused = Completer<void>();

  /// What a quick answer's button says: the action by name ("Approve send", "Decline"), or
  /// the choice itself (a contact, a file).
  /// The quick answer that turns every offered choice down.
  static const neither = 'Neither';

  String labelFor(String choice) {
    if (choice == neither) return 'Neither / choose another';
    if (choice != 'Yes' && choice != 'No') return choice;
    if (choice == 'No') return 'Decline';
    const acts = {
      'send': 'send', 'text': 'send', 'message': 'send', 'email': 'send', 'reply': 'send', 'post': 'post', 'share': 'share',
      'call': 'call', 'ring': 'call', 'delete': 'delete', 'remove': 'delete', 'clear': 'delete', 'erase': 'delete',
      'pay': 'payment', 'buy': 'purchase', 'order': 'purchase', 'install': 'install', 'save': 'save', 'move': 'move',
    };
    final first = text.toLowerCase().split(RegExp(' +')).first;
    final act = acts[first];
    return act == null ? 'Approve' : 'Approve $act';
  }

  /// A result that can be opened: {'kind': 'picture'|'audio', 'id': ..., 'version': ...}.
  Map<String, Object?>? result;
  DateTime? startedAt, endedAt;

  /// The long job behind this row in the shared queue (HaleyJobQueue), when it is one.
  String? job;

  /// Waiting in line behind other long jobs: how many are ahead (0: not waiting in line).
  int line = 0;

  /// What the worker itself reports while this runs: units done of a total (0: it cannot
  /// say), and its stage in words. Never worked out from elapsed time.
  bool hasProgress = false;
  int done = 0, total = 0;
  String stage = '';

  /// Takes this step's job out of the line before it starts (set while it waits in line).
  bool Function()? onCancel;

  /// Asks the worker to stop this step while it runs (null: only the shared stop exists).
  Future<void> Function()? onStop;

  /// The owner asked to stop this step while it was running.
  bool stopAsked = false;

  /// What the row says under the step: state, place in line or the worker's own progress, note.
  String get status {
    final parts = <String>[state.label];
    if (state == RunState.queued && line > 0) parts.add(line == 1 ? 'next in line' : '$line ahead of it');
    if (state == RunState.running) {
      if (total > 0) parts.add('$done of $total');
      if (stage.isNotEmpty) parts.add(stage);
    }
    if (note.isNotEmpty && !(state == RunState.running && stage.isNotEmpty)) parts.add(note);
    return parts.join(' · ');
  }

  Map<String, Object?> toJson() => {
        'id': id, 'text': text, 'state': state.name, 'note': note,
        if (result != null) 'result': result,
        if (job != null) 'job': job,
        if (choices.isNotEmpty) 'choices': choices,
        if (choices.isNotEmpty) 'labels': [for (final c in choices) labelFor(c)],
        'status': status,
        if (line > 0) 'line': line,
        if (state == RunState.running && hasProgress)
          'progress': JobProgress(done, total, stage).toJson(),
        if (startedAt != null) 'startedAt': startedAt!.millisecondsSinceEpoch,
        if (endedAt != null) 'endedAt': endedAt!.millisecondsSinceEpoch,
      };

  /// [live]: the run belongs to the other engine, which is still there; its rows are shown
  /// as they are, not settled.
  static RunStep fromJson(Map<String, Object?> j, {bool live = false}) {
    final s = RunStep((j['id'] as num).toInt(), '${j['text']}')
      ..note = '${j['note'] ?? ''}'
      ..result = (j['result'] as Map?)?.cast<String, Object?>()
      ..job = j['job'] is String ? j['job'] as String : null;
    final was = RunState.values.firstWhere((v) => v.name == j['state'], orElse: () => RunState.uncertain);
    // A step that was still going when the app stopped is never replayed and never called done.
    s.state = was.over || live ? was : (was == RunState.queued ? RunState.cancelled : RunState.uncertain);
    if (live) {
      if (j['line'] is num) s.line = (j['line'] as num).toInt();
      final p = JobProgress.fromJson(j['progress']);
      if (p != null && s.state == RunState.running) {
        s.hasProgress = true;
        s.done = p.done;
        s.total = p.total;
        s.stage = p.stage;
      }
    }
    if (s.state != was && s.note.isEmpty) {
      s.note = was == RunState.queued ? 'Not started: Haley was closed first.' : 'Haley was closed while this was running.';
    }
    final a = j['startedAt'], b = j['endedAt'];
    if (a is num) s.startedAt = DateTime.fromMillisecondsSinceEpoch(a.toInt());
    if (b is num) s.endedAt = DateTime.fromMillisecondsSinceEpoch(b.toInt());
    return s;
  }
}

/// Admission gate for serialized local turns. A card row is not running
/// while awaiting the previous turn, and a cancelled row never takes the gate.
final class HaleyRunTurns {
  Future<void> _tail = Future<void>.value();

  Future<T?> enter<T>(
    HaleyRun run,
    RunStep step,
    Future<T> Function() work, {
    Future<void> Function()? stop,
  }) {
    final turn = _tail.then<T?>((_) async {
      if (run.cancelled || step.state != RunState.queued) return null;
      step
        ..state = RunState.running
        ..startedAt ??= DateTime.now()
        ..onStop = stop;
      run.touch();
      try {
        return await work();
      } finally {
        if (identical(step.onStop, stop)) step.onStop = null;
      }
    });
    _tail = turn.then<void>((_) {}, onError: (Object _) {});
    return turn;
  }
}

class HaleyRun extends ChangeNotifier {
  HaleyRun(this.id, this.said, List<String> steps, {DateTime? at})
      : createdAt = at ?? DateTime.now(),
        steps = [for (final (i, s) in steps.indexed) RunStep(i + 1, s)];
  HaleyRun._(this.id, this.said, this.steps, this.createdAt);

  final int id;
  final String said;
  final List<RunStep> steps;
  final DateTime createdAt;

  /// True once the card should be on the screen (the time rule). Never goes back to false.
  bool shown = false;
  bool cancelled = false;

  /// The engine that began this run (its HaleyJobQueue owner name), once saved.
  String? owner;

  /// A run of the other engine, still going there: shown here read-only, and its Cancel and
  /// Stop go through the shared queue to the engine that runs it.
  bool peer = false;
  final Completer<void> _stop = Completer<void>();

  /// Completes when the owner cancels the run.
  Future<void> get stopped => _stop.future;

  bool get over => steps.every((s) => s.state.over);
  int get doneCount => steps.where((s) => s.state == RunState.done).length;
  RunStep? get waiting => steps.where((s) => s.state == RunState.needsYou).firstOrNull;
  RunStep? get running => steps.where((s) => s.state == RunState.running).firstOrNull;

  /// "1 of 2 done", or the plain truth when it ended some other way.
  String get count {
    final n = steps.length;
    if (!over) return '$doneCount of $n done';
    if (doneCount == n) return n == 1 ? 'Done' : 'All $n done';
    final failed = steps.where((s) => s.state == RunState.failed).length;
    // One request is not a list: it either failed or was stopped, never "0 of 1".
    if (n == 1) return failed > 0 ? 'Failed' : 'Stopped';
    return '$doneCount of $n done${failed > 0 ? ', $failed failed' : ''}';
  }

  /// Said when the last step ends: what each step answered, in order, as on her own screen. Two
  /// questions asked at once want two answers, not "2 steps are done" (phone, Dec 12). A list too
  /// long to say keeps the count; its answers are on the queue card.
  String get completionSpoken {
    final notes = [for (final s in steps) s.note.trim()];
    final said = notes.every((n) => n.isNotEmpty) ? notes.join('\n') : '';
    final short = said.isNotEmpty && said.length <= 320;
    if (over && doneCount == steps.length) {
      return short ? said : PersonalityService.instance.completedReceipt(
          steps.length, baseline: 'All ${steps.length} steps are done.');
    }
    return 'Finished: $count.${short ? '\n$said' : ''}';
  }

  /// Said when the owner asks how it is going.
  String get spokenStatus {
    if (over && doneCount == steps.length) {
      return PersonalityService.instance.completedReceipt(steps.length, baseline: '$count.');
    }
    final parts = <String>[count];
    final r = running, w = waiting;
    if (r != null) parts.add('working on step ${r.id}, ${r.text}');
    if (w != null) parts.add('step ${w.id} needs you: ${w.note}');
    final left = steps.where((s) => s.state == RunState.queued).length;
    if (left > 0) parts.add('$left still to start');
    return '${parts.join('. ')}.';
  }

  void touch() {
    notifyListeners();
    HaleyRuns.instance._changed(this);
  }

  void show() {
    if (shown) return;
    shown = true;
    touch();
  }

  /// Stops everything not yet started. Finished steps stay finished: nothing is undone.
  void cancelRest() {
    if (peer) {
      for (final s in steps) {
        if (!s.state.over) HaleyRuns.instance._stopPeer(this, s);
      }
      return;
    }
    cancelled = true;
    if (!_stop.isCompleted) _stop.complete();
    var useSharedStop = false;
    for (final s in steps) {
      if (s.state == RunState.queued || s.state == RunState.needsYou) {
        s.onCancel?.call();
        s.state = RunState.cancelled;
        s.line = 0;
        s.endedAt = DateTime.now();
        s.note = 'Cancelled before it started.';
      } else if (s.state == RunState.running) {
        // Work in progress is asked to stop; its own ending says whether it did.
        s.stopAsked = true;
        final stop = s.onStop;
        if (stop != null) {
          unawaited(stop());
        } else {
          useSharedStop = true;
        }
      }
    }
    HaleyRuns.instance._answer(this, null);
    if (useSharedStop) HaleyRuns.instance.stopActive?.call();
    touch();
  }

  /// The Cancel or Stop button of one row. A step not yet started is taken out and never
  /// starts; one waiting for an answer is dropped; one running is asked to stop, and its row
  /// says how that ended. The other steps carry on. Finished steps are never undone.
  bool stopStep(int stepId) {
    final s = steps.where((x) => x.id == stepId).firstOrNull;
    if (s == null || s.state.over) return false;
    if (peer) return HaleyRuns.instance._stopPeer(this, s);
    switch (s.state) {
      case RunState.queued:
        return skip(stepId);
      case RunState.needsYou:
        s
          ..state = RunState.cancelled
          ..note = 'You cancelled this one.'
          ..choices = const []
          ..endedAt = DateTime.now();
        HaleyRuns.instance._release(s);
      default:
        s.stopAsked = true;
        final stop = s.onStop;
        if (stop != null) {
          s.stage = 'Stopping';
          unawaited(stop());
        } else {
          HaleyRuns.instance.stopActive?.call();
        }
    }
    touch();
    return true;
  }

  /// Leaves one queued step out; the others still run.
  bool skip(int stepId) {
    final s = steps.where((x) => x.id == stepId).firstOrNull;
    if (s == null || s.state != RunState.queued) return false;
    if (peer) return HaleyRuns.instance._stopPeer(this, s);
    // A job already waiting in line is taken out of it; one that has just started is not
    // called cancelled.
    if (s.onCancel != null && !s.onCancel!()) return false;
    s
      ..line = 0
      ..state = RunState.cancelled
      ..note = 'You cancelled this one before it started.'
      ..endedAt = DateTime.now();
    touch();
    return true;
  }

  Map<String, Object?> toJson() => {
        'id': id, 'said': said, 'at': createdAt.millisecondsSinceEpoch, 'cancelled': cancelled,
        if (owner != null) 'owner': owner,
        'steps': [for (final s in steps) s.toJson()],
      };

  static HaleyRun fromJson(Map<String, Object?> j, {bool live = false}) => HaleyRun._(
        (j['id'] as num).toInt(), '${j['said']}',
        [for (final s in j['steps'] as List) RunStep.fromJson((s as Map).cast<String, Object?>(), live: live)],
        DateTime.fromMillisecondsSinceEpoch((j['at'] as num).toInt()),
      )
        ..shown = true
        ..cancelled = j['cancelled'] == true
        ..owner = j['owner'] is String ? j['owner'] as String : null
        ..peer = live;
}

/// Every run, newest first: the live one and the finished ones (Things Done).
class HaleyRuns extends ChangeNotifier {
  HaleyRuns._();
  static final instance = HaleyRuns._();

  static const _key = 'haley_runs_v1';
  static const keep = 30;

  /// How long a reply may take before it is answered as "working on it" rather than at once.
  static const quick = Duration(seconds: 5);

  /// The queue card rule (owner, Dec 7): a request with several tasks always gets a card, and
  /// so do jobs that overlap across requests; one task alone gets a card only when it is
  /// expected to take this long, or is still working after it.
  static const cardAfter = Duration(seconds: 30);

  final List<HaleyRun> runs = [];

  /// Stops whatever the active step is doing (set by JarvisService).
  VoidCallback? stopActive;

  /// Sends the owner's tap on a step's button as their own words (set by JarvisService).
  void Function(String words)? say;

  HaleyRun? get active => runs.where((r) => !r.over && !r.peer).firstOrNull;

  /// The one job queue both engines share (null where there is no app storage: then the
  /// history is kept as before, without the other engine's liveness).
  @visibleForTesting
  static Future<HaleyJobQueue?> Function() jobs = HaleyJobQueue.shared;

  /// A row of the other engine's run: Cancel and Stop are asked through the shared queue;
  /// that engine's own ending says how it went. False when the row has no shared job.
  bool _stopPeer(HaleyRun run, RunStep s) {
    final id = s.job;
    if (id == null) return false;
    s.stage = 'Requesting stop';
    unawaited(() async {
      try {
        final reply = await (await jobs())?.cancel(id);
        s.stage = reply == null ? 'Could not request stop'
            : reply.state.over ? 'Already finished' : 'Stopping';
        await load();
      } on Object {
        s.stage = 'Could not request stop';
        run.notifyListeners();
        notifyListeners();
      }
    }());
    run.notifyListeners();
    notifyListeners();
    return true;
  }

  /// The newest run whose card should be on the screen.
  HaleyRun? get card => runs.where((r) => r.shown).firstOrNull;

  /// The queue: every run still going that earned a card, oldest first, or the newest
  /// finished one when nothing is going (from this engine: a saved one is history).
  List<HaleyRun> get queue {
    final live = runs.where((r) => r.shown && !r.over).toList().reversed.toList();
    if (live.isNotEmpty) return live;
    final last = runs.where((r) => r.shown && _mine.contains(r.id)).firstOrNull;
    return [if (last != null && last.id > _dismissed) last];
  }

  /// The owner closed the finished card (its X, or "dismiss the queue"). The run stays in
  /// Things Done; a run still going cannot be closed, only cancelled.
  int _dismissed = 0;
  bool dismiss({bool automatic = false}) {
    final shown = queue;
    if (shown.isEmpty || shown.any((r) => !r.over)) return false;
    final previous = _dismissed;
    final id = _dismissed = shown.map((r) => r.id).reduce((a, b) => a > b ? a : b);
    if (!automatic) {
      Future<Undone> flip(bool reopen) async {
        final latest = runs.where((r) => r.shown && _mine.contains(r.id)).firstOrNull;
        if (latest?.id != id || !latest!.over || runs.any((r) => !r.over) ||
            _dismissed != (reopen ? id : previous)) {
          return const Undone.gone('The queue has changed. Open Things Done to see earlier tasks.');
        }
        _dismissed = reopen ? previous : id;
        notifyListeners();
        return Undone.done(reopen ? 'The queue is back.' : 'Queue closed.', redo: () => flip(!reopen));
      }
      HaleyUndo.instance.did(() => flip(true), kind: HaleyUndo.tidied);
    }
    notifyListeners();
    return true;
  }

  static final _dismiss = RegExp(
      r"^(?:please )?(?:dismiss|close|hide|clear|remove|get rid of|put away)(?: the| that| this| my)? "
      r"(?:queue|list|card|box)(?: card| box| list)?(?: please)?$");

  /// Runs begun in this engine: only these are live here. (Haley's screen and the Home card
  /// are two engines over one saved list; each shows the other's runs as saved.)
  final Set<int> _mine = {};

  /// The saved runs as written, so the other engine's are kept exactly as it wrote them.
  static List<Map<String, Object?>> _raw(String? raw) {
    if (raw == null) return [];
    try {
      return [
        for (final r in jsonDecode(raw) as List)
          if (r is Map && r['id'] is num) r.cast<String, Object?>()
      ];
    } on Object {
      return []; // An unreadable history is dropped, never replayed.
    }
  }

  /// Reads the saved runs again, keeping this engine's live ones as they are. A run of the
  /// other engine is settled (never replayed, never called done) only once that engine is gone.
  Future<void> load({bool quiet = false}) async {
    try {
      final q = await jobs();
      final prefs = await SharedPreferences.getInstance();
      await prefs.reload();
      final records = <String, JobRecord>{};
      if (q != null) {
        try {
          for (final r in await q.view()) { records[r.id] = r; }
        } on Object { /* Keep persisted history readable. */ }
      }
      final saved = <HaleyRun>[];
      for (final m in _raw(prefs.getString(_key))) {
        if (_mine.contains((m['id'] as num).toInt())) continue;
        final owner = m['owner'];
        var live = false;
        if (q != null && owner is String && owner != q.owner) {
          try {
            live = await q.alive(owner);
          } on Object {
            live = false;
          }
        }
        try {
          final run = HaleyRun.fromJson(m, live: live);
          for (final step in run.steps) {
            final rec = records[step.job];
            if (rec == null || rec.owner != owner) continue;
            step.state = switch (rec.state) {
              JobState.queued => RunState.queued, JobState.running => RunState.running,
              JobState.done => RunState.done, JobState.failed => RunState.failed,
              JobState.cancelled || JobState.stopped => RunState.cancelled,
              JobState.uncertain => RunState.uncertain,
            };
            step.line = rec.ahead;
            if (rec.note.isNotEmpty) step.note = rec.note;
            if (rec.result != null) step.result = rec.result;
            final p = rec.state == JobState.running ? rec.progress : null;
            step.hasProgress = p != null;
            step.done = p?.done ?? 0;
            step.total = p?.total ?? 0;
            step.stage = rec.stopAsked && rec.state == JobState.running ? 'Stopping' : (p?.stage ?? '');
          }
          if (run.steps.any((s) => s.job != null && !s.state.over)) run.peer = true;
          saved.add(run);
        } on Object {
          // One damaged run is left out; the others still show.
        }
      }
      if (quiet) {
        String snap(Iterable<HaleyRun> list) => jsonEncode([
          for (final r in list) {'run': r.toJson(), 'peer': r.peer},
        ]);
        if (snap(runs.where((r) => !_mine.contains(r.id))) == snap(saved)) return;
      }
      runs
        ..removeWhere((r) => !_mine.contains(r.id))
        ..addAll(saved.where((o) => !_mine.contains(o.id)))
        ..sort((a, b) => b.id.compareTo(a.id));
      notifyListeners();
    } on Object {
      // Shown live either way.
    }
  }

  /// The last picture, song or sound that came out: the request that asked for it, and when.
  ({String request, DateTime at})? get lastMade {
    ({String request, DateTime at})? last;
    for (final run in runs) {
      for (final s in run.steps) {
        final at = s.endedAt;
        if (at == null || s.state != RunState.done || !const {'picture', 'audio'}.contains(s.result?['kind'])) continue;
        if (last == null || at.isAfter(last.at)) last = (request: s.text, at: at);
      }
    }
    return last;
  }

  /// True while a reply is being said out loud (set by the app's voice).
  bool Function()? saying;

  /// All the time spent saying replies so far, in milliseconds (set by the app's voice).
  int Function()? saidMs;

  HaleyRun begin(String said, List<String> steps, {Duration? expected}) {
    // A finished card belongs to the request before: a new request puts it away, so a quick
    // question never sits under an old "Done" card.
    dismiss(automatic: true);
    final run = HaleyRun(HaleyJobQueue.newRunId(), said, steps);
    _mine.add(run.id);
    runs.insert(0, run);
    // Jobs asked for in separate requests that overlap (owner, Dec 7): a new job while an
    // earlier one is still working puts all of them on cards, however short each one is.
    final working = [for (final r in runs) if (r != run && !r.over) r];
    if (steps.length > 1 || working.isNotEmpty || (expected != null && expected >= cardAfter)) {
      run.shown = true;
      for (final r in working) {
        r.show();
      }
    } else {
      // Still going after the quick time: the card shows, unless all that is left is saying
      // the last answer out loud (a clock question read aloud is not a job).
      // The card is gated by time spent WORKING: time spent saying answers out loud is taken
      // off, so a quick question never gets a card however long its answer takes to say.
      final saidAtStart = saidMs?.call() ?? 0;
      var waited = cardAfter;
      void check() {
        if (run.over || run.shown) return;
        final left = run.steps.where((s) => !s.state.over).length;
        final worked = waited - Duration(milliseconds: (saidMs?.call() ?? 0) - saidAtStart);
        if (left <= 1 && (saying?.call() ?? false)) {
          waited += const Duration(seconds: 1);
          Timer(const Duration(seconds: 1), check);
        } else if (worked < cardAfter) {
          final more = cardAfter - worked + const Duration(milliseconds: 100);
          waited += more;
          Timer(more, check);
        } else {
          run.show();
        }
      }

      Timer(cardAfter, check);
    }
    _changed(run);
    return run;
  }

  // ---- a step waiting for the owner ---------------------------------------------------

  final Map<RunStep, Completer<String?>> _waiters = {};

  /// Marks [step] as waiting and returns the owner's answer in their words, or null when
  /// the run was cancelled instead.
  Future<String?> ask(HaleyRun run, RunStep step, String question, List<String> choices) {
    step
      ..state = RunState.needsYou
      ..note = question
      ..choices = choices;
    run.show();
    run.touch();
    final waiter = _waiters[step] = Completer<String?>();
    if (!step.paused.isCompleted) step.paused.complete();
    return waiter.future;
  }

  /// Gives the oldest waiting step of [run] its answer (null: the run was cancelled, so
  /// every waiting step of it is released). One answer resolves one step, once.
  bool _answer(HaleyRun run, String? words) {
    var taken = false;
    for (final step in run.steps) {
      final w = _waiters[step];
      if (w == null) continue;
      _waiters.remove(step);
      if (!w.isCompleted) {
        w.complete(words);
        taken = true;
      }
      if (words != null) break;
    }
    return taken;
  }

  void _release(RunStep step) {
    final w = _waiters.remove(step);
    if (w != null && !w.isCompleted) w.complete(null);
  }

  /// The owner's next words while a step is waiting are the answer to it. True when taken.
  /// Raw application text cannot stand in for an owner response.
  bool answerFromOwner(String words, JarvisTurnOrigin origin) =>
      origin.isOwnerInput && answer(words);

  bool answer(String words) {
    final run = runs.where((r) => r.waiting != null && !r.peer).firstOrNull;
    if (run == null) return false;
    // "Approve it", "deny", "the second one": the same as tapping that button.
    final t = words.toLowerCase().replaceAll(RegExp(r'[.!?,]+'), '').trim();
    final step = run.waiting!;
    final choices = [for (final c in step.choices) if (c != RunStep.neither) c];
    // "Neither": none of the offered choices. That step ends there, said plainly; the rest go on.
    if (step.choices.contains(RunStep.neither) &&
        RegExp(r'^(?:neither|none|none of (?:them|those|these)|not (?:either|any) of (?:them|those)|choose another|someone else|something else)(?: one)?$').hasMatch(t)) {
      step
        ..state = RunState.cancelled
        ..note = 'You chose neither, so I left this one. Ask again with the right name.'
        ..choices = const []
        ..endedAt = DateTime.now();
      final w = _waiters.remove(step);
      if (w != null && !w.isCompleted) w.complete(null);
      run.touch();
      return true;
    }
    var meant = words;
    if (RegExp(r'^(?:approve|approved|allow|go ahead|do it|yes please|yep|yeah|ok|okay|sure)(?: it| that)?$').hasMatch(t)) {
      meant = 'yes';
    } else if (RegExp(r"^(?:deny|denied|dont|do not|nope|no thanks)(?: it| that)?$").hasMatch(t)) {
      meant = 'no';
    } else {
      const nth = {'first': 0, 'second': 1, 'third': 2, 'fourth': 3, 'fifth': 4, 'last': -1};
      final m = RegExp(r'^(?:the )?(first|second|third|fourth|fifth|last)(?: one)?$').firstMatch(t);
      if (m != null && choices.isNotEmpty) {
        final i = nth[m.group(1)]!;
        final at = i < 0 ? choices.length - 1 : i;
        if (at < choices.length) meant = choices[at];
      }
    }
    return _answer(run, meant);
  }

  /// A button on the card: the same as saying the words.
  void tap(HaleyRun run, String words) {
    if (run.waiting == null) return;
    final send = say;
    if (send != null) {
      send(words);
    } else {
      _answer(run, words);
    }
  }

  // ---- by voice -------------------------------------------------------------------------

  static final _queueAsk = RegExp(
      r"^(?:(?:hey )?haley[, ]+)?(?:please )?(?:what (?:is|are) (?:currently )?in|what'?s (?:currently )?in|(?:show|view|open|list)(?: me)?) "
      r"(?:the |my |our )?queue(?: card)?(?: please)?[.!?]*$",
      caseSensitive: false);

  static bool wantsQueue(String said) => _queueAsk.hasMatch(said.trim()) || _making.hasMatch(_bare(said));

  static String _bare(String said) => said.toLowerCase().replaceAll('’', "'").replaceAll(RegExp(r'[.!?,]+'), '').replaceFirst(RegExp(r'^(?:hey |okay |ok |so )?(?:haley )?'), '').trim();

  static const _thing = r'(?:picture|image|drawing|painting|photo|sound|song|music|audio)';

  /// "Are you still making my sound of a goat", "is my picture done yet": read from her own jobs,
  /// never asked of a model (owner's phone, Dec 12: fourteen seconds).
  static final _making = RegExp('^(?:are you (?:still |done |finished |almost done )?(?:making|working on|drawing|painting|creating|generating|with) .*\\b$_thing\\b.*|'
      '(?:is|are) (?:my|the|that) .*?${_thing}s?\\b.* (?:done|ready|finished|made|coming along)(?: yet| now)?|'
      "(?:how is|how's|hows) (?:my|the|that) .*?${_thing}s? (?:of .*)?(?:coming along|coming|doing|going)|"
      'how (?:long|much longer) (?:until|till|before|for) (?:my|the|that) .*?$_thing\\b.*)\$');

  String? _progress(String t) {
    final kind = RegExp(r'\b(?:sound|song|music|audio)\b').hasMatch(t) ? 'audio' : 'picture';
    final live = [
      for (final r in runs)
        if (!r.over)
          for (final s in r.steps)
            if (!s.state.over && const {'audio': {'song', 'sound'}, 'picture': {'picture'}}[kind]!.contains(kindOf(s.text))) s,
    ];
    if (live.isNotEmpty) {
      final s = live.last;
      return s.state == RunState.queued ? 'Not started yet. It is next in line: ${s.text}.' : 'Yes, I am still making it: ${s.text}.';
    }
    final made = lastMade;
    if (made == null || (kindOf(made.request) == 'picture') != (kind == 'picture') || DateTime.now().difference(made.at).inHours >= 12) {
      return 'I am not making a $kind right now.'.replaceFirst('a audio', 'a sound');
    }
    return 'It is done: ${made.request}.';
  }

  static final _status = RegExp(r"^(?:how is it going|how's it going|hows it going|what is left|what's left|whats left|"
      r"(?:show|view|open)(?: me)? (?:the |my )?(?:steps|queue|queue card|list)|where are you(?: on that)?|status|progress)\??$");
  static final _cancel = RegExp(r'^(?:cancel|stop) (?:the rest|everything else|all of (?:it|them)|the (?:queue|run|steps)|remaining(?: steps)?)$');
  static final _skip = RegExp(r'^(?:skip|cancel|drop|stop) (?:step )?(?:number )?(\d|one|two|three|four|five|six|the next one|next)$');

  /// A row's own button on the Home queue card: the step of one named run.
  static final _row = RegExp(r'^(?:cancel|stop) step (\d+) of (\d+)$');

  /// Words about the run itself ("what's left", "cancel the rest", "skip step two"): the
  /// reply, or null when the words are not about a run.
  String? voice(String said) {
    final t = said.toLowerCase().replaceAll(RegExp(r'[.!]+$'), '').trim();
    if (_making.hasMatch(_bare(said))) return _progress(_bare(said));
    if (wantsQueue(said)) {
      final live = runs.where((r) => !r.over).toList().reversed.toList();
      for (final run in live) {
        run.show();
      }
      final visible = live.isNotEmpty ? live : queue;
      if (visible.isEmpty) return 'There is nothing in the queue.';
      if (visible.length == 1) return visible.single.spokenStatus;
      final first = visible.take(3).map((r) => r.spokenStatus).join(' ');
      return '${visible.length} jobs in the queue. $first'
          '${visible.length > 3 ? ' Open the queue card for the rest.' : ''}';
    }
    final run = active ?? card;
    if (_status.hasMatch(t)) {
      if (run == null) return null;
      run.show();
      return run.spokenStatus;
    }
    final row = _row.firstMatch(t);
    if (row != null) {
      final id = int.parse(row.group(2)!);
      final of = runs.where((r) => r.id == id).firstOrNull;
      return of != null && of.stopStep(int.parse(row.group(1)!)) ? 'Okay.' : 'That one has already finished.';
    }
    if (_dismiss.hasMatch(t)) {
      if (queue.isEmpty) return 'There is no queue on the screen.';
      return dismiss() ? 'Okay.' : 'It is still running. Say cancel the rest to stop it first.';
    }
    if (active == null) return null;
    if (_cancel.hasMatch(t)) {
      final left = active!.steps.where((s) => !s.state.over).length;
      active!.cancelRest();
      return left == 0 ? 'Nothing was left to cancel.' : 'Cancelled what was left. Anything already finished stays done.';
    }
    final m = _skip.firstMatch(t);
    if (m != null) {
      const words = {'one': 1, 'two': 2, 'three': 3, 'four': 4, 'five': 5, 'six': 6};
      final g = m.group(1)!;
      final id = g.contains('next')
          ? active!.steps.where((s) => s.state == RunState.queued).firstOrNull?.id
          : int.tryParse(g) ?? words[g];
      final step = id == null ? null : active!.steps.where((s) => s.id == id).firstOrNull;
      if (step == null || step.state.over) return 'There is no step still going there.';
      final was = step.state;
      if (!active!.stopStep(step.id)) return 'That one has just started; say stop step ${step.id} to stop it.';
      return was == RunState.running
          ? 'Stopping step ${step.id}. The others carry on.'
          : 'Cancelled step ${step.id}. The others carry on.';
    }
    return null;
  }

  // ---- how long things take --------------------------------------------------------------

  static const _timesKey = 'haley_step_seconds_v1';
  Map<String, double> _seconds = {};

  /// What kind of work a step is, for timing: the long makers by name, anything else by its first word.
  static String kindOf(String step) {
    final t = step.toLowerCase();
    if (RegExp(r'\b(?:song|music|sing|jingle|tune)\b').hasMatch(t)) return 'song';
    if (RegExp(r'\b(?:sound|noise|audio)\b').hasMatch(t) && RegExp(r'\b(?:make|generate|create)\b').hasMatch(t)) return 'sound';
    if (RegExp(r'\b(?:picture|image|photo|drawing|painting|illustration)s?\b').hasMatch(t) &&
        RegExp(r'\b(?:make|draw|paint|create|generate)\b').hasMatch(t)) {
      return 'picture';
    }
    if (RegExp(r'\b(?:summari[sz]e|translate|document|spreadsheet|report|essay|write (?:a|an|me))\b').hasMatch(t)) return 'writing';
    return 'do:${t.split(RegExp(r'\s+')).first}';
  }

  static const _first = {'song': 150.0, 'picture': 110.0, 'sound': 40.0, 'writing': 20.0};

  Future<void> loadTimes() async {
    try {
      final raw = (await SharedPreferences.getInstance()).getString(_timesKey);
      if (raw != null) _seconds = (jsonDecode(raw) as Map).map((k, v) => MapEntry('$k', (v as num).toDouble()));
    } on Object {
      _seconds = {};
    }
  }

  /// How long these steps usually take together, from what the same kinds took before.
  Duration expected(List<String> steps) {
    var total = 0.0;
    for (final s in steps) {
      final k = kindOf(s);
      total += _seconds[k] ?? _first[k] ?? 1.5;
    }
    return Duration(milliseconds: (total * 1000).round());
  }

  void learned(String step, Duration took) {
    final k = kindOf(step);
    final secs = took.inMilliseconds / 1000.0;
    final old = _seconds[k];
    _seconds[k] = old == null ? secs : old * 0.6 + secs * 0.4;
    unawaited(() async {
      try {
        await (await SharedPreferences.getInstance()).setString(_timesKey, jsonEncode(_seconds));
      } on Object {
        // Timing is a convenience; losing it changes nothing but the next estimate.
      }
    }());
  }

  // ---- keeping --------------------------------------------------------------------------

  /// Called with every change to a run of this engine (the Home card listens here).
  void Function(HaleyRun run)? onChange;

  Future<void> _saving = Future.value();

  void _changed(HaleyRun run) {
    notifyListeners();
    onChange?.call(run);
    // Only runs that showed a card are history; a quick one leaves nothing behind.
    _saving = _saving.then((_) async {
      try {
        final q = await jobs();
        Future<void> write() async {
          final prefs = await SharedPreferences.getInstance();
          await prefs.reload();
          // The other engine's runs go back exactly as it wrote them: never settled from here.
          final others = _raw(prefs.getString(_key)).where((o) => !_mine.contains((o['id'] as num).toInt()));
          final all = [
            for (final r in runs.where((r) => r.shown && _mine.contains(r.id))) (r..owner ??= q?.owner).toJson(),
            ...others,
          ]..sort((a, b) => (b['id'] as num).compareTo(a['id'] as num));
          await prefs.setString(_key, jsonEncode(all.take(keep).toList()));
        }

        // Read, change and write alone, so the two engines never write over each other.
        q == null ? await write() : await q.locked(write);
        _lease(q);
      } on Object {
        // Shown live either way.
      }
    });
  }

  /// While a run of this engine is going, its lease in the shared queue is kept fresh, so
  /// the other engine shows it as live instead of settling it.
  void Function()? _leaseRelease;
  void _lease(HaleyJobQueue? q) {
    if (q == null) return;
    final going = runs.any((r) => _mine.contains(r.id) && !r.over);
    if (going && _leaseRelease == null) {
      _leaseRelease = q.hold();
    } else if (!going && _leaseRelease != null) {
      _leaseRelease!();
      _leaseRelease = null;
    }
  }

  @visibleForTesting
  void resetForTest() {
    _leaseRelease?.call();
    _leaseRelease = null;
    runs.clear();
    _waiters.clear();
    _seconds = {};
    _mine.clear();
    onChange = null;
    stopActive = null;
    say = null;
  }
}

/// How a step ended, read from Haley's own reply to it. She words failures and questions
/// in a small number of honest ways; anything else is a finished step.
RunState stepOutcome(String reply) {
  final t = reply.toLowerCase();
  if (t.trim().isEmpty) return RunState.uncertain;
  if (RegExp(r"\b(?:could not|couldn't|can not|cannot|can't|unable to|did not|didn't|not allowed|is off|are off|failed|"
          r"went wrong|no apps can|not built|do not have|don't have|needs? (?:the|haley|android|your)|is not set up|not available|"
          r"timed out|took too long|i tried to)\b")
      .hasMatch(t)) {
    return RunState.failed;
  }
  if (RegExp(r'\b(?:i will tell you when|still working|still making)\b').hasMatch(t)) return RunState.uncertain;
  return RunState.done;
}

/// A reply that asks the owner something before the step can go on, with the quick answers
/// to offer; null when the reply is not a question to them.
List<String>? stepQuestion(String reply) {
  final t = reply.trim();
  final lower = t.toLowerCase();
  if (RegExp(r'\b(?:do you confirm|shall i|should i|do you want me to|want me to|is that (?:right|ok|okay)|say yes|'
          r'go ahead\?|ok to|okay to|may i|can i go ahead|send it\?|confirm)\b')
      .hasMatch(lower) &&
      t.endsWith('?') &&
      !lower.contains('. which ')) {
    return const ['Yes', 'No'];
  }
  // "I found Sam Lee, Sam Park. Which one should I text?": the names are the quick answers.
  final which = RegExp(r'i found (.+?)\. which (?:one|contact|number)').firstMatch(lower);
  if (which != null) {
    final start = which.start + 'i found '.length;
    final names = t.substring(start, start + which.group(1)!.length).split(RegExp(r',\s*|\s+and\s+|\s+or\s+'));
    final out = [for (final n in names) if (n.trim().isNotEmpty) n.trim()];
    if (out.length >= 2 && out.length <= 5) return [...out, RunStep.neither];
  }
  if (RegExp(r'^(?:what|which|who|where|when|how)\b.*\?$').hasMatch(lower) && t.length < 160) return const [];
  return null;
}
