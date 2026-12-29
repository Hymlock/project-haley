import 'dart:async';
import 'dart:io';

import 'package:private_agent/services/haley_wake_phrase.dart';
import 'package:private_agent/services/wake_phrase_selection.dart';

Future<void> main() async {
  var count = 0;
  void check(bool value, String label) {
    if (!value) throw StateError(label);
    count++;
  }

  String? disk;
  var calls = 0;
  var failWrite = false;
  final probe = Completer<bool>();
  final cancelProbe = Completer<bool>();
  final delayedWrite = Completer<void>();
  final writeEntered = Completer<void>();
  final selection = WakePhraseSelection(
    saved: disk,
    probe: (p) {
      calls++;
      if (p.display == 'Hello Juniper') return probe.future;
      if (p.display == 'Hey Aurora') return cancelProbe.future;
      if (p.display == 'Hello Robin') throw StateError('No mic');
      return Future.value(p.display != 'Hello Comet');
    },
    persist: (value) async {
      if (failWrite) throw StateError('Disk unavailable');
      if (value == 'Hello Cedar') {
        writeEntered.complete();
        await delayedWrite.future;
      }
      disk = value;
    },
  );
  check(selection.active.display == HaleyWakePhrase.defaultDisplay, 'default');
  check(
    await selection.tryChange('Hey Haley') == WakePhraseChange.unchanged,
    'unchanged',
  );
  check(calls == 0 && disk == null, 'unchanged not saved or tested');
  check(
    await selection.tryChange('Hello Comet') == WakePhraseChange.notDetected,
    'failed sample refused',
  );
  check(
    selection.active.display == 'Hey Haley' && disk == null,
    'failed sample retained old',
  );
  check(
    await selection.tryChange('Hello Robin') == WakePhraseChange.failed,
    'mic failure retained old',
  );
  final later = selection.tryChange('Hello Juniper');
  check(
    selection.active.extract('Hey Haley open notes') == 'open notes',
    'old matcher during probe',
  );
  check(
    selection.active.extract('Hello Juniper open notes') == null,
    'candidate inactive during probe',
  );
  check(
    await selection.tryChange('Hello Oak') == WakePhraseChange.busy,
    'parallel test refused',
  );
  probe.complete(true);
  check(
    await later == WakePhraseChange.activated,
    'successful probe activated',
  );
  check(selection.active.display == disk, 'label matches committed setting');
  final restored = WakePhraseSelection(
    saved: disk,
    persist: (_) async {},
    probe: (_) async => false,
  );
  check(
    restored.active.extract('Hello Juniper open notes') == 'open notes',
    'new phrase survives restart',
  );
  check(
    restored.active.extract('Hey Haley open notes') == null,
    'old phrase does not launch',
  );
  final cancelled = selection.tryChange('Hey Aurora');
  check(selection.cancelProbe(), 'cancel requested');
  cancelProbe.complete(true);
  check(
    await cancelled == WakePhraseChange.cancelled,
    'late acceptance cannot switch',
  );
  check(disk == 'Hello Juniper', 'cancelled phrase not persisted');
  failWrite = true;
  check(
    await selection.tryChange('Hello Oak') == WakePhraseChange.failed,
    'write failure',
  );
  check(
    disk == selection.active.display &&
        selection.active.display == 'Hello Juniper',
    'write failure retained old',
  );
  failWrite = false;
  final saving = selection.tryChange('Hello Cedar');
  await writeEntered.future;
  check(
    selection.busy && !selection.cancelProbe(),
    'durable commit cannot be cancelled',
  );
  check(
    selection.active.display == 'Hello Juniper' && disk == 'Hello Juniper',
    'old phrase live until commit',
  );
  delayedWrite.complete();
  check(
    await saving == WakePhraseChange.activated &&
        selection.active.display == disk,
    'commit and label aligned',
  );
  final corrupt = WakePhraseSelection(
    saved: '/not valid',
    persist: (_) async {},
    probe: (_) async => false,
  );
  check(corrupt.active.display == 'Hey Haley', 'bad stored value falls back');
  stdout.writeln('PASS: $count active wake phrase checks');
}
