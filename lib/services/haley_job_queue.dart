import 'dart:async';
import 'dart:convert';
import 'dart:developer' show Timeline;
import 'dart:io';
import 'dart:math';

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:path_provider/path_provider.dart';

// One job queue for Haley's long jobs (pictures, sounds, songs), shared by her own screen and
// the windowless engine that answers from Home (audit, finding 4). Each engine used to
// keep its own line, so a picture asked in the app and a song asked from Home could run at
// once on the one model slot, and each engine called the other's live jobs "cancelled".
//
// The queue is one small file both engines change only inside a transaction: an exclusive
// OS-backed lock (a process registry also covers both Android engines), read, change, write to a
// temporary file, rename. A job keeps the id it was given when it was asked for until its
// result is shown. Only the engine that asked runs a job, and only when it is the oldest
// unfinished job on its resource with nothing else running there. Either side may cancel.
// An engine that stops renewing its lease is gone: its waiting jobs become cancelled and its
// running ones uncertain. A live engine's jobs are never rewritten by the other.

/// A job's state in the shared queue.
enum JobState { queued, running, done, failed, cancelled, stopped, uncertain }

extension JobStateOver on JobState {
  bool get over => this != JobState.queued && this != JobState.running;
}

/// A snapshot of a progress bar the producer already exposes.
/// Null on the record means no bar; zero total means an actual unknown-total bar.
/// Saving a progress snapshot never changes a job's lifecycle.
@immutable
class JobProgress {
  const JobProgress(this.done, this.total, this.stage);
  final int done, total;
  final String stage;

  bool get isValid => done >= 0 && total >= 0 && (total == 0 || done <= total);

  Map<String, Object?> toJson() => {'done': done, 'total': total, 'stage': stage};

  static JobProgress? fromJson(Object? value) {
    if (value is! Map) return null;
    final done = value['done'], total = value['total'], stage = value['stage'];
    if (done is! int || total is! int || done < 0 || total < 0 ||
        (total > 0 && done > total) || stage is! String) return null;
    return JobProgress(done, total, stage);
  }
}

/// One job as the queue keeps it. Read-only for screens: change it through [HaleyJobQueue].
@immutable
class JobRecord {
  const JobRecord({
    required this.id,
    required this.owner,
    required this.kind,
    required this.resource,
    required this.title,
    required this.seq,
    required this.state,
    required this.createdAt,
    this.startedAt,
    this.endedAt,
    this.stopAsked = false,
    this.result,
    this.note = '',
    this.ahead = 0,
    this.progress,
    this.request = '',
    this.again = false,
    this.here = false,
  });

  final String id, owner, kind, resource, title, note;
  final int seq, createdAt;
  final int? startedAt, endedAt;
  final JobState state;

  /// Someone asked the running job to stop; its owner stops it and records how it ended.
  final bool stopAsked;

  /// What can be opened when it is done: {'kind': 'picture'|'audio', 'id': ..., 'version': ...}.
  final Map<String, Object?>? result;

  /// Unfinished jobs on the same resource before this one (0 while it runs or once over).
  final int ahead;
  final JobProgress? progress;

  /// The owner's words, kept only until the job has an ending of its own, so one cut off by
  /// Haley closing can be started again ([HaleyJobQueue.takeCutOff]).
  final String request;

  /// Already a second try: cut off once more, it is told, not started a third time.
  final bool again;

  /// Known to be made by this phone itself, written before it begins. Without it a started job
  /// may have gone to a connected service, and is never sent there again unasked.
  final bool here;

  /// Cut off with nothing sent anywhere: safe to start again.
  bool get onlyHere => here || startedAt == null;

  JobRecord copyWith({
    JobState? state,
    int? startedAt,
    int? endedAt,
    bool? stopAsked,
    Map<String, Object?>? result,
    String? note,
    int? ahead,
    JobProgress? progress,
    String? request,
    bool? here,
  }) =>
      JobRecord(
        id: id, owner: owner, kind: kind, resource: resource, title: title, seq: seq, createdAt: createdAt,
        state: state ?? this.state,
        startedAt: startedAt ?? this.startedAt,
        endedAt: endedAt ?? this.endedAt,
        stopAsked: stopAsked ?? this.stopAsked,
        result: result ?? this.result,
        note: note ?? this.note,
        ahead: ahead ?? this.ahead,
        progress: (state ?? this.state) == JobState.running ? (progress ?? this.progress) : null,
        request: request ?? this.request,
        again: again,
        here: here ?? this.here,
      );

  Map<String, Object?> toJson() => {
        'id': id, 'owner': owner, 'kind': kind, 'resource': resource, 'title': title, 'seq': seq,
        'state': state.name, 'createdAt': createdAt,
        if (startedAt != null) 'startedAt': startedAt,
        if (endedAt != null) 'endedAt': endedAt,
        if (stopAsked) 'stopAsked': true,
        if (result != null) 'result': result,
        if (note.isNotEmpty) 'note': note,
        if (request.isNotEmpty) 'request': request,
        if (again) 'again': true,
        if (here) 'here': true,
        if (progress != null && state == JobState.running) 'progress': progress!.toJson(),
      };

  static JobRecord? fromJson(Object? raw) {
    if (raw is! Map) return null;
    final j = raw.cast<String, Object?>();
    final state = JobState.values.where((s) => s.name == j['state']).firstOrNull;
    if (j['id'] is! String || j['owner'] is! String || j['seq'] is! num || state == null) return null;
    return JobRecord(
      id: j['id'] as String,
      owner: j['owner'] as String,
      kind: '${j['kind'] ?? ''}',
      resource: '${j['resource'] ?? HaleyJobQueue.modelSlot}',
      title: '${j['title'] ?? ''}',
      seq: (j['seq'] as num).toInt(),
      state: state,
      createdAt: (j['createdAt'] as num?)?.toInt() ?? 0,
      startedAt: (j['startedAt'] as num?)?.toInt(),
      endedAt: (j['endedAt'] as num?)?.toInt(),
      stopAsked: j['stopAsked'] == true,
      progress: state == JobState.running ? JobProgress.fromJson(j['progress']) : null,
      result: (j['result'] as Map?)?.cast<String, Object?>(),
      note: '${j['note'] ?? ''}',
      request: '${j['request'] ?? ''}',
      again: j['again'] == true,
      here: j['here'] == true,
    );
  }
}

class _Book {
  _Book(this.seq, this.owners, this.jobs);
  int seq;
  final Map<String, int> owners;
  final List<JobRecord> jobs;
}

typedef HaleyForegroundMaker = Future<Map<Object?, Object?>?> Function(
  String kind,
  Future<Map<Object?, Object?>?> Function() work, {
  bool Function()? cancelled,
  Future<void> Function()? stop,
});

class HaleyJobQueue {
  HaleyJobQueue(this.dir, {String? owner, int Function()? now, this.lease = const Duration(seconds: 30), this.incarnation})
      : owner = owner ?? newId('e'),
        _now = now ?? (() => DateTime.now().millisecondsSinceEpoch);

  /// The one heavy resource today: the on-phone model slot every long job needs.
  static const modelSlot = 'model';

  /// Finished jobs kept for the screens (newest first); older ones are dropped.
  static const keep = 200;

  final Directory dir;

  /// This engine's name in the queue. Each engine has its own.
  final String owner;
  final Duration lease;
  final String? incarnation;
  int get _leaseTime => incarnation == null ? _now() : Timeline.now ~/ 1000;
  final int Function() _now;

  static final _random = Random.secure();
  static int _lastRunId = 0;
  static int newRunId() {
    final next = (DateTime.now().millisecondsSinceEpoch << 20) | _random.nextInt(1 << 20);
    return _lastRunId = max(next, _lastRunId + 1);
  }
  static String newId(String prefix) =>
      '$prefix${DateTime.now().microsecondsSinceEpoch.toRadixString(36)}${_random.nextInt(1 << 30).toRadixString(36)}';

  static Future<HaleyJobQueue?>? _shared;

  /// This engine's queue on the one shared file, or null where there is no app storage.
  static Future<HaleyJobQueue?> shared() async {
    final lookup = _shared ??= _openShared();
    final ready = await lookup;
    if (ready == null && identical(_shared, lookup)) _shared = null;
    return ready;
  }

  static Future<HaleyJobQueue?> _openShared() async {
        var phase = 'folder';
        try {
          // On Android the folder comes from the same native side that holds the queue's locks
          // (registered on both engines before Dart starts): filesDir/haley-jobs, with no plugin
          // in between, so the windowless engine finds it as Haley's screen does.
          final Directory d;
          if (Platform.isAndroid) {
            final path = await _locks.invokeMethod<String>('directory');
            if (path == null || path.isEmpty) return _unavailable(phase, 'none');
            d = Directory(path);
          } else {
            final base = await getApplicationSupportDirectory();
            d = Directory('${base.path}${Platform.pathSeparator}haley-jobs');
          }
          phase = 'create';
          await d.create(recursive: true);
          phase = 'incarnation';
          final process = Platform.isAndroid ? await _locks.invokeMethod<String>('incarnation') : null;
          if (Platform.isAndroid && process == null) return _unavailable(phase, 'none');
          phase = 'start';
          final queue = HaleyJobQueue(d, incarnation: process);
          lastOpenError = null;
          return queue;
        } on PlatformException catch (e) {
          return _unavailable(phase, 'PlatformException ${e.code}');
        } on FileSystemException catch (e) {
          return _unavailable(phase, 'FileSystemException ${e.osError?.errorCode ?? ''}');
        } on Object catch (e) {
          return _unavailable(phase, e.runtimeType.toString());
        }
      }

  /// Why this engine has no queue: the step that failed and the kind of error, never its text
  /// or a path. Logged only, for the diagnostics; what Haley says stays plain. Cleared whenever
  /// the queue opens, so a later failure of another kind is never put down to the queue.
  static String? lastOpenError;

  /// What Haley says when a job could not start because the queue did not open.
  static const unavailableLine = 'I could not start that job. Please try again.';

  /// Added after a picture, sound or song that could not start because there was no queue.
  static String get unavailableNote => lastOpenError == null ? '' : ' $unavailableLine';
  static HaleyJobQueue? _unavailable(String phase, String kind) {
    lastOpenError = '$phase: $kind';
    debugPrint('[HaleyJobQueue] shared queue unavailable at $lastOpenError');
    return null;
  }

  @visibleForTesting
  static set sharedForTest(HaleyJobQueue? q) => _shared = q == null ? null : Future.value(q);

  File get _file => File('${dir.path}${Platform.pathSeparator}jobs.json');
  static const _locks = MethodChannel('haley/queue_locks');
  static final _hostLocks = <String>{};

  // Lock files are never removed: inode identity is required for OS locking.
  Future<Future<void> Function()?> _tryLock(String name) async {
    if (Platform.isAndroid) {
      final token = await _locks.invokeMethod<String>('acquire', {'name': name});
      if (token == null) return null;
      return () async { await _locks.invokeMethod<bool>('release', {'name': name, 'token': token}); };
    }
    final path = '${dir.absolute.path}${Platform.pathSeparator}$name.oslock';
    if (!_hostLocks.add(path)) return null;
    RandomAccessFile? file;
    var got = false;
    try {
      file = await File(path).open(mode: FileMode.append);
      try {
        await file.lock(FileLock.exclusive);
      } on FileSystemException catch (e) {
        // EACCES/EAGAIN or a Windows lock/sharing violation means busy.
        if (const [11, 13, 32, 33, 35].contains(e.osError?.errorCode)) return null;
        rethrow;
      }
      got = true;
      final acquired = file;
      return () async {
        try { await acquired.unlock(); } finally {
          _hostLocks.remove(path);
          await acquired.close();
        }
      };
    } finally {
      if (!got) {
        _hostLocks.remove(path);
        await file?.close();
      }
    }
  }

  // ---- transactions -----------------------------------------------------------------------

  Future<void> _mine = Future.value();

  /// Runs [change] alone: no other engine (or call in this one) changes the file meanwhile.
  Future<T> locked<T>(FutureOr<T> Function() change) {
    final done = Completer<T>();
    _mine = _mine.then((_) async {
      try {
        done.complete(await _underLock(change));
      } catch (e, st) {
        done.completeError(e, st);
      }
    });
    return done.future;
  }

  Future<T> _underLock<T>(FutureOr<T> Function() change) async {
    final waited = Stopwatch()..start();
    Future<void> Function()? unlock;
    while ((unlock = await _tryLock('transaction')) == null) {
      if (waited.elapsed >= const Duration(seconds: 10)) throw TimeoutException('The job queue stayed busy.');
      await Future<void>.delayed(const Duration(milliseconds: 8));
    }
    try {
      return await change();
    } finally {
      await unlock!();
    }
  }

  Future<_Book> _read() async {
    late final String raw;
    // Windows (the PC checks) refuses to open a file that is being replaced at that moment.
    for (var go = 0; ; go++) {
      try {
        raw = await _file.readAsString();
        break;
      } on PathNotFoundException {
        return _Book(0, {}, []);
      } on PathAccessException {
        if (!Platform.isWindows || go == 50) rethrow;
        await Future<void>.delayed(const Duration(milliseconds: 4));
      }
    }
    final j = jsonDecode(raw);
    if (j is! Map || j['v'] != 1 || j['seq'] is! int || j['owners'] is! Map || j['jobs'] is! List) {
      throw const FormatException('Invalid job queue.');
    }
    final jobs = [
      for (final r in j['jobs'] as List)
        JobRecord.fromJson(r) ?? (throw const FormatException('Invalid queue row.')),
    ];
    if (jobs.map((r) => r.id).toSet().length != jobs.length) {
      throw const FormatException('Duplicate queue row.');
    }
    return _Book(j['seq'] as int, {
      if (j['incarnation'] == incarnation)
        for (final e in (j['owners'] as Map).entries) e.key as String: e.value as int,
    }, jobs);
  }

  Future<void> _write(_Book b) async {
    final tmp = File('${_file.path}.$owner.tmp');
    await tmp.writeAsString(jsonEncode({
      'v': 1,
      'seq': b.seq,
      if (incarnation != null) 'incarnation': incarnation,
      'owners': b.owners,
      'jobs': [for (final j in b.jobs) j.toJson()],
    }), flush: true);
    // Windows (the PC checks) refuses to replace a file someone is reading at that moment.
    for (var go = 0; ; go++) {
      try {
        await tmp.rename(_file.path);
        break;
      } on PathAccessException {
        if (!Platform.isWindows || go == 50) rethrow;
        await Future<void>.delayed(const Duration(milliseconds: 4));
      }
    }
  }

  /// One change: read, settle the jobs of engines that are gone, renew this engine, change, write.
  Future<T> _change<T>(T Function(_Book b, int now) change) => locked(() async {
        final b = await _read();
        final now = _now();
        await _settle(b, now);
        b.owners[owner] = _leaseTime + lease.inMilliseconds;
        final out = change(b, now);
        _prune(b);
        await _write(b);
        return out;
      });

  /// Jobs of an engine whose lease ran out: waiting ones never start, running ones are uncertain.
  Future<void> _settle(_Book b, int now) async {
    final leaseTime = _leaseTime;
    b.owners.removeWhere((_, until) => until < leaseTime);
    final protected = <String>{};
    for (final j in b.jobs) {
      if (j.state != JobState.running || b.owners.containsKey(j.owner)) continue;
      final probe = await _tryLock('maker-${j.resource}');
      if (probe == null) { protected.add(j.owner); } else { await probe(); }
    }
    for (var i = 0; i < b.jobs.length; i++) {
      final j = b.jobs[i];
      if (j.state.over || b.owners.containsKey(j.owner) || protected.contains(j.owner)) continue;
      b.jobs[i] = j.state == JobState.queued
          ? j.copyWith(state: JobState.cancelled, endedAt: now, note: 'Not started: Haley was closed first.')
          : j.copyWith(state: JobState.uncertain, endedAt: now, note: 'Haley was closed while this was running.');
    }
  }

  static void _prune(_Book b) {
    final over = [for (final j in b.jobs) if (j.state.over) j]..sort((a, c) => c.seq.compareTo(a.seq));
    if (over.length <= keep) return;
    final drop = over.skip(keep).map((j) => j.id).toSet();
    b.jobs.removeWhere((j) => drop.contains(j.id));
  }

  static int _at(_Book b, String id) => b.jobs.indexWhere((j) => j.id == id);

  static JobRecord _withAhead(_Book b, JobRecord j) {
    if (j.state != JobState.queued) return j.copyWith(ahead: 0);
    final n = b.jobs.where((o) => o.resource == j.resource && !o.state.over && o.seq < j.seq).length;
    return j.copyWith(ahead: n);
  }

  /// Direct foreground and planner makers use the same persistent FIFO as voice.
  static Future<Map<Object?, Object?>?> foregroundMaker(
      String kind, Future<Map<Object?, Object?>?> Function() work,
      {bool Function()? cancelled, Future<void> Function()? stop}) async {
    final q = await shared();
    if (q == null) return null;
    final id = newId('j');
    final wanted = kind == 'picture' ? 'picture' : 'audio';
    Timer? beat;
    var makerReturned = false;
    Future<void>? stopping;
    // Stopped only when the owner engine's cancel finished; a stop that threw is not a stop (Dec 29).
    var stopDone = false;
    var state = JobState.failed;
    Map<Object?, Object?>? artifact;
    try {
      final row = await q.submit(id: id, kind: kind, title: kind);
      if (row.owner != q.owner || row.state != JobState.queued) return null;
      final turn = await q.waitTurn(id, cancelled: cancelled);
      if (turn?.state != JobState.running || turn?.owner != q.owner) return null;
      if (cancelled?.call() == true) { state = JobState.cancelled; return null; }
      beat = Timer.periodic(const Duration(seconds: 1), (_) async {
        try {
          final requested = await q.heartbeat();
          if (!makerReturned && stop != null && (requested.contains(id) || cancelled?.call() == true)) {
            await (stopping ??= Future<void>.sync(stop).then<void>((_) { stopDone = true; }, onError: (_) {}));
          }
        } on Object { /* The maker fence still protects this request. */ }
      });
      artifact = await work();
      if (artifact?['id'] is String) state = JobState.done;
      return artifact;
    } on Object {
      return null;
    } finally {
      makerReturned = true;
      beat?.cancel();
      await stopping;
      // A stop asked for whose cancel threw: not known to have stopped.
      if (state != JobState.done && stopping != null) state = stopDone ? JobState.stopped : JobState.uncertain;
      try {
        await q.finish(id, state,
            result: state == JobState.done ? {'kind': wanted, 'id': artifact?['id'], 'version': artifact?['version']} : null);
      } on Object {
        // The queue is unavailable: no unclaimed generator may run.
      } finally {
        await q.releaseMaker(id);
      }
    }
  }

  // ---- what engines do --------------------------------------------------------------------

  /// Puts a job in line for [resource]. [id] is kept from the request to its result.
  Future<JobRecord> submit({required String id, required String kind, String title = '', String resource = modelSlot, String request = '', bool again = false, bool here = false}) =>
      _change((b, now) {
        if (!RegExp(r'^[a-z][a-z0-9_-]{0,31}$').hasMatch(resource)) throw ArgumentError.value(resource);
        final at = _at(b, id);
        if (at >= 0) return _withAhead(b, b.jobs[at]);
        final j = JobRecord(
          id: id, owner: owner, kind: kind, resource: resource, title: title,
          seq: ++b.seq, state: JobState.queued, createdAt: now, request: request, again: again, here: here,
        );
        b.jobs.add(j);
        return _withAhead(b, j);
      });

  /// Starts this engine's job [id] if it is its turn. Returns the job: running when it may
  /// start now, queued (with [JobRecord.ahead]) when not yet, over when it was cancelled or
  /// lost meanwhile; null when the queue does not know it.
  final _heldMakers = <String, Future<void> Function()>{};

  Future<void> releaseMaker(String id) async {
    await _heldMakers.remove(id)?.call();
  }

  Future<JobRecord?> claim(String id, {bool fence = false}) async {
    Future<void> Function()? hold;
    try {
      // Acquire the fence within the same transaction that checks FIFO and publishes the claim.
      return await locked(() async {
        final b = await _read();
        final now = _now();
        await _settle(b, now);
        b.owners[owner] = _leaseTime + lease.inMilliseconds;
        final at = _at(b, id);
        if (at < 0) return null;
        final j = b.jobs[at];
        if (j.owner != owner) throw StateError('Only the engine that asked for a job runs it.');
        if (j.state != JobState.queued) return fence && j.state == JobState.running ? null : j;
        final busy = b.jobs.any((o) => o.resource == j.resource && o.state == JobState.running);
        final before = b.jobs.any((o) => o.resource == j.resource && o.state == JobState.queued && o.seq < j.seq);
        if (busy || before || (fence && (hold = await _tryLock('maker-${j.resource}')) == null)) {
          await _write(b); // Keep waiting jobs alive even without a separate heartbeat.
          return _withAhead(b, j);
        }
        final running = b.jobs[at] = j.copyWith(state: JobState.running, startedAt: now, ahead: 0);
        await _write(b);
        final acquired = hold;
        if (acquired != null) _heldMakers[id] = acquired;
        return running;
      });
    } on Object {
      if (hold != null) await hold!();
      rethrow;
    }
  }

  /// Waits for this engine's job [id] to start or to end without starting. Gives up (and
  /// cancels it) when [cancelled] says so.
  Future<JobRecord?> waitTurn(String id,
      {bool Function()? cancelled, void Function(JobRecord waiting)? onWait, Duration poll = const Duration(milliseconds: 250)}) async {
    while (true) {
      if (cancelled?.call() ?? false) {
        await cancel(id);
        return (await view()).where((j) => j.id == id).firstOrNull;
      }
      final j = await claim(id, fence: true);
      if (j == null || j.state != JobState.queued) return j;
      onWait?.call(j);
      await Future<void>.delayed(poll);
    }
  }

  /// From either engine: a waiting job never starts; a running one is asked to stop (its
  /// owner stops it and records how it ended). Returns the job, or null when unknown.
  Future<JobRecord?> cancel(String id) => _change((b, now) {
        final at = _at(b, id);
        if (at < 0) return null;
        final j = b.jobs[at];
        if (j.state == JobState.queued) {
          return b.jobs[at] = j.copyWith(state: JobState.cancelled, endedAt: now, note: 'Cancelled before it started.', request: '');
        }
        if (j.state == JobState.running && !j.stopAsked) return b.jobs[at] = j.copyWith(stopAsked: true);
        return j;
      });

  /// The owner records how its job ended. A job settled as uncertain while this engine was
  /// unreachable gets its real ending back.
  Future<JobRecord?> finish(String id, JobState state, {Map<String, Object?>? result, String note = ''}) =>
      _change((b, now) {
        assert(state.over, 'finish needs an ending');
        final at = _at(b, id);
        if (at < 0) return null;
        final j = b.jobs[at];
        if (j.owner != owner) return j;
        if (j.state == JobState.queued && state != JobState.failed && state != JobState.cancelled) return j;
        if (j.state != JobState.queued && j.state != JobState.running && j.state != JobState.uncertain) return j;
        return b.jobs[at] = j.copyWith(state: state, endedAt: now, result: result, note: note, request: '');
      });

  /// The jobs cut off because Haley closed (or was closed) under them, oldest first, each handed
  /// out once and to one engine. One the owner had asked to stop, or asked for too long ago to
  /// still be waited for, is not among them.
  Future<List<JobRecord>> takeCutOff({Duration within = const Duration(hours: 1)}) async {
    // Looked at first without writing: there is almost never one.
    if (!(await view()).any((j) => j.state.over && j.request.isNotEmpty)) return const [];
    return _change((b, now) {
      final out = <JobRecord>[];
      for (var i = 0; i < b.jobs.length; i++) {
        final j = b.jobs[i];
        if (!j.state.over || j.request.isEmpty) continue;
        b.jobs[i] = j.copyWith(request: '');
        if (!j.stopAsked && now - j.createdAt <= within.inMilliseconds) out.add(j);
      }
      return out..sort((a, c) => a.seq.compareTo(c.seq));
    });
  }

  /// This phone itself is about to make job [id] (see [JobRecord.here]).
  Future<void> madeHere(String id) => _change((b, now) {
        final at = _at(b, id);
        if (at >= 0 && b.jobs[at].owner == owner) b.jobs[at] = b.jobs[at].copyWith(here: true);
      });

  /// Records progress for this exact running job, not the most recent job overall.
  /// A stopped or terminal job cannot receive delayed snapshots.
  Future<bool> reportProgress(String id, JobProgress progress) =>
      _change((b, now) {
        final at = _at(b, id);
        if (at < 0 || !progress.isValid) return false;
        final job = b.jobs[at];
        if (job.owner != owner || job.state != JobState.running || job.stopAsked) return false;
        b.jobs[at] = job.copyWith(progress: progress);
        return true;
      });

  /// Keeps this engine and its jobs alive. Returns the ids of its running jobs someone asked to stop.
  Future<Set<String>> heartbeat() => _change((b, now) => {
        for (final j in b.jobs)
          if (j.owner == owner && j.state == JobState.running && j.stopAsked) j.id
      });

  /// Read-only: every job as a screen should show it now (newest first), with the jobs of
  /// engines that are gone shown as they will be settled. Writes nothing.
  Future<List<JobRecord>> view() async {
    final b = await _read();
    await _settle(b, _now());
    return [for (final j in b.jobs) _withAhead(b, j)]..sort((a, c) => c.seq.compareTo(a.seq));
  }

  /// True while [engine] (an owner name) has renewed its lease.
  Future<bool> alive(String engine) async {
    if (engine == owner) return true;
    final b = await _read();
    return (b.owners[engine] ?? -1) >= _leaseTime;
  }

  /// Read-only, for a screen: the jobs now and every [every] after.
  Stream<List<JobRecord>> watch({Duration every = const Duration(seconds: 1)}) async* {
    yield await view();
    yield* Stream.periodic(every).asyncMap((_) => view());
  }

  Timer? _holdTimer;
  int _holds = 0;

  /// Keeps this engine's lease while something of it is live (a run on a card). Call the
  /// returned function once when that ends.
  void Function() hold({Duration every = const Duration(seconds: 5)}) {
    _holds++;
    _holdTimer ??= Timer.periodic(every, (_) => unawaited(heartbeat().then<void>((_) {}, onError: (_) {})));
    unawaited(heartbeat().then<void>((_) {}, onError: (_) {}));
    var released = false;
    return () {
      if (released) return;
      released = true;
      if (--_holds == 0) {
        _holdTimer?.cancel();
        _holdTimer = null;
      }
    };
  }
}