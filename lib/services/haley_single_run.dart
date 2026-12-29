import 'dart:async';

import 'haley_headless_turn.dart' show HaleyLongJob;
import 'haley_run.dart';

/// A long job (picture, sound or song) asked for by itself on the Home card gets the same
/// run record as a request with several steps (#1005 item 1). That way the HaleyRuns card
/// rule applies to it as well: the card shows when the job is expected to take
/// [HaleyRuns.cardAfter] or is still working after it, and at once when it overlaps another
/// live run, on either engine.
///
/// The row follows the job that was already submitted, so there is never a second job.
/// The long job still announces its own news, so the run only records how it ended.
class HaleySingleRun {
  HaleySingleRun._();

  /// Puts [job] on a run of one step called [said], and returns that run when the job ends.
  /// [push] sends a shown run to the Home card. It is used only when no one else listens to
  /// [HaleyRuns.onChange] yet. Never throws: the job goes on whether or not a run exists.
  static Future<HaleyRun?> track(String said, HaleyLongJob job,
      {required void Function(HaleyRun run) push, HaleyRuns? runs}) async {
    final all = runs ?? HaleyRuns.instance;
    try {
      await all.load(quiet: true);
      await all.loadTimes();
    } on Object {
      // The run is still shown live without the saved history.
    }
    all.onChange ??= (run) {
      if (run.shown) push(run);
    };
    final run = all.begin(said, [said], expected: all.expected([said]));
    final step = run.steps.single
      ..state = RunState.running
      ..startedAt = DateTime.now();
    run.touch();
    Map<String, Object?> made;
    try {
      made = await job.follow(run, step);
    } on Object {
      made = const {};
    }
    // Taken out of the line: follow() has already put that on the row.
    if (made['cancelled'] == true) {
      step.endedAt ??= DateTime.now();
      if (!step.state.over) step.state = RunState.cancelled;
      run.touch();
      return run;
    }
    step
      ..note = '${made['spoken'] ?? ''}'.trim()
      ..state = made['kind'] is String
          ? RunState.done
          : (made['stopped'] == true ? RunState.cancelled : RunState.failed)
      ..endedAt = DateTime.now();
    if (made['kind'] is String) {
      step.result = {
        'kind': made['kind'],
        'id': made['id'],
        'version': made['version'],
        if (made['job'] != null) 'job': made['job'],
      };
    }
    if (step.state == RunState.done && step.startedAt != null) {
      all.learned(step.text, step.endedAt!.difference(step.startedAt!));
    }
    run.touch();
    return run;
  }
}