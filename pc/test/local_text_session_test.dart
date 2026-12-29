import 'dart:async';

import 'package:flutter_test/flutter_test.dart';
import 'package:haley_pc/local_text_session.dart';

final class _Backend implements LocalTextBackend {
  final List<_Job> jobs = [];
  bool failStart = false;
  @override
  _Job start(String prompt) {
    if (failStart) throw StateError('internal path and prompt');
    final job = _Job(prompt);
    jobs.add(job);
    return job;
  }
}

final class _Job implements LocalTextJob {
  _Job(this.prompt);
  final String prompt;
  final future = Completer<String>();
  int cancellations = 0;
  @override
  Future<String> get answer => future.future;
  @override
  void cancel() => cancellations++;
}

void main() {
  test('passes only trimmed synthetic text and displays the answer', () async {
    final fake = _Backend();
    final session = LocalTextSession(fake);
    final response = session.ask('  What is 2 + 2?  ');
    expect(fake.jobs.single.prompt, 'What is 2 + 2?');
    fake.jobs.single.future.complete(' 4 ');
    expect(await response, (status: LocalTextStatus.answered, text: '4'));
  });

  test(
    'blocks empty and over-limit UTF-8 without reaching inference',
    () async {
      final fake = _Backend();
      final session = LocalTextSession(fake);
      expect((await session.ask(' ')).status, LocalTextStatus.invalidInput);
      expect(
        (await session.ask('😀' * 1025)).status,
        LocalTextStatus.invalidInput,
      );
      expect(fake.jobs, isEmpty);
    },
  );

  test(
    'cancel cannot publish a late answer or start overlapping work',
    () async {
      final fake = _Backend();
      final session = LocalTextSession(fake);
      final first = session.ask('old synthetic request');
      expect((await session.ask('overlap')).status, LocalTextStatus.busy);
      session.cancel();
      session.cancel();
      expect((await first).status, LocalTextStatus.cancelled);
      expect(fake.jobs.single.cancellations, 1);
      expect(
        (await session.ask('unsettled overlap')).status,
        LocalTextStatus.busy,
      );
      fake.jobs.single.future.complete('stale');
      await Future<void>.delayed(Duration.zero);
      final next = session.ask('new synthetic request');
      fake.jobs.last.future.complete('fresh');
      expect(await next, (status: LocalTextStatus.answered, text: 'fresh'));
    },
  );

  test('deadline cancels once and hides a late engine error', () async {
    final fake = _Backend();
    final session = LocalTextSession(fake, deadline: Duration.zero);
    final response = await session.ask('slow');
    expect(response, (status: LocalTextStatus.timedOut, text: null));
    expect(fake.jobs.single.cancellations, 1);
    fake.jobs.single.future.completeError(StateError('private error detail'));
    await Future<void>.delayed(Duration.zero);
    session.close();
  });

  test(
    'startup failure, oversize answer and closed session stay honest',
    () async {
      final fake = _Backend()..failStart = true;
      final session = LocalTextSession(fake);
      expect(await session.ask('fixture'), (
        status: LocalTextStatus.unavailable,
        text: null,
      ));
      fake.failStart = false;
      final response = session.ask('fixture');
      fake.jobs.single.future.complete(
        'a' * (LocalTextSession.maxReplyBytes + 1),
      );
      expect(await response, (status: LocalTextStatus.unavailable, text: null));
      final pending = session.ask('closing');
      session.close();
      expect((await pending).status, LocalTextStatus.cancelled);
      fake.jobs.last.future.complete('unused');
      expect(
        (await session.ask('never run')).status,
        LocalTextStatus.unavailable,
      );
    },
  );
}
