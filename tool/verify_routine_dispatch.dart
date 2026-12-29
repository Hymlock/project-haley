// Host verifier: synthetic spoken-transcript fixture through the routine
// conversation. Commands are given already wake-stripped (the wake phrase is
// configurable and handled upstream). Fake Android only in this test.
// Run: dart run tool/verify_routine_dispatch.dart
import 'dart:io';

import 'package:private_agent/services/routine_dispatch.dart';
import 'package:private_agent/services/routine_memory.dart';

var _passed = 0;
void check(bool ok, String what) {
  if (!ok) throw StateError('FAILED: $what');
  _passed++;
  stdout.writeln('ok  $what');
}

/// Media stream with 15 hardware steps, like many Android phones.
final class FakeAndroid implements RoutineActuator {
  var available = true; // e.g. audio service temporarily unavailable
  var fixedVolume = false;
  Set<String> extraGrants = const {};
  var smsAttempts = 0;
  int index = 12; // of 15
  final performed = <double>[];
  Future<void> Function()? duringStep;

  double get volume => index / 15;

  @override
  Future<Set<String>> androidGrants() async => available ? {'device.audio', ...extraGrants} : {};

  @override
  Future<StepEffect> perform(RoutineStep step) async {
    if (step.kind == 'send_sms') smsAttempts++;
    if (step.kind != 'set_volume') return const StepEffect(ok: false);
    final want = step.params['level'] as double;
    if (!fixedVolume) index = (want * 15).round().clamp(0, 15);
    performed.add(want);
    await duringStep?.call();
    return StepEffect(ok: true, observed: {'level': volume}, receipt: 'idx=$index');
  }
}

Future<void> main() async {
  final dir = Directory.systemTemp.createTempSync('haley-dispatch-');
  var now = 0;
  int clock() => now;
  late RoutineConversation conv;
  final android = FakeAndroid();
  void boot() => conv = RoutineConversation(
        RoutineMemory.open('${dir.path}/routines.json', clock: clock),
        RoutineConsents.open('${dir.path}/consents.json'),
        android,
        clock,
      );
  Future<String> say(String t) async => (await conv.handle(t)) ?? '<not a routine command>';
  Future<String> answer(String t) => conv.answer(t, ConfirmationSource.dedicatedConfirmTurn);

  try {
    boot();

    // Consent first: teach refuses while volume consent is off.
    check((await say('teach routine reading: set volume to 20 percent'))
        .contains('permission that is off: volume'), 'teach blocked until owner consents');
    check(conv.pending == null, 'nothing pending after refusal');
    check((await say('what is the weather')) == '<not a routine command>',
        'ordinary chat is not captured');
    check((await say('run a five minute timer')) == '<not a routine command>',
        'a run command with no matching routine falls through to Jarvis');
    final askConsent = await say('allow routines to change volume');
    check(askConsent.contains('Yes or no'), 'consent is read back');
    check((await answer('yes')).contains('may now change volume'), 'consent granted by a fresh yes');

    // Teach from a real executed step; text in the same turn cannot approve.
    final rb = await say('teach routine reading: set volume to 20 percent');
    check(rb.contains('20 percent') && android.performed.isEmpty, 'teach read back, nothing ran');
    check(await conv.confirm(conv.pending!, ConfirmationSource.sameTurnTranscript) is Refused,
        'same-turn text cannot approve');
    check(await conv.confirm(conv.pending!, ConfirmationSource.modelOrContent) is Refused,
        'model output cannot approve');
    check((await answer('maybe')) == 'Please answer yes or no.', 'non yes/no answer asks again');
    check((await answer('yes')).contains('remember it as "reading"') &&
        (android.volume - 0.2).abs() < 0.05, 'teach ran the real step and saved it');

    // Correct, then restart.
    await say('change routine reading to volume 40 percent');
    check((await answer('yes')).contains('Changed'), 'correction confirmed');
    boot();
    check(!conv.awaitingAnswer, 'restart starts with nothing pending');
    android.index = 15;
    final runRb = await say('run reading');
    check(runRb.contains('40 percent'), 'after restart, replay uses corrected revision');
    check((await answer('yes')) == 'Done.' && (android.volume - 0.4).abs() < 0.05,
        'replay applied 40 percent');

    // Stale / replayed confirmation.
    await say('run reading');
    final first = conv.pending!;
    await say('run reading');
    check((await conv.confirm(first, ConfirmationSource.dedicatedConfirmTurn) as Refused).reason ==
        'stale_confirmation', 'superseded read-back cannot be approved');
    final second = conv.pending!;
    await conv.confirm(second, ConfirmationSource.dedicatedConfirmTurn);
    check((await conv.confirm(second, ConfirmationSource.dedicatedConfirmTurn) as Refused).reason ==
        'stale_confirmation', 'a used confirmation cannot be replayed');
    check((await answer('yes')).contains('nothing waiting'), 'a stray yes does nothing');

    // Expiry.
    await say('run reading');
    now += RoutineConversation.confirmLifetimeMs;
    check((await answer('yes')).contains('timed out'), 'expired confirmation refused');

    // Revoked consent and temporarily unavailable Android.
    await say('stop routines from changing volume');
    await answer('yes');
    check((await say('run reading')).contains('permission that is off'), 'revoked consent blocks replay');
    await say('allow routines to change volume');
    await answer('yes');
    android.available = false;
    check((await say('run reading')).contains('permission that is off'),
        'temporarily unavailable Android capability blocks replay');
    android.available = true;

    // Two-step routine: interruption before the second action, and
    // revocation between steps.
    await say('teach routine wind down: set volume to 60 percent then volume 10 percent');
    await answer('yes');
    android.performed.clear();
    await say('run wind down');
    android.duringStep = () async {
      conv.cancel(); // owner says "stop" (barge-in) while step 1 is running
    };
    final cancelled = await answer('yes');
    check(cancelled.contains('cancelled') && cancelled.contains('1 step had already run'),
        'stop during step 1 prevents step 2 and says what ran');
    check(android.performed.length == 1, 'second action never reached Android');

    android.performed.clear();
    await say('run wind down');
    android.duringStep = () async {
      conv.consents.set('device.audio', false); // owner revokes mid-run
    };
    final revoked = await answer('yes');
    check(revoked.contains('permission was turned off') && android.performed.length == 1,
        'revocation between steps stops the rest');
    android.duringStep = null;
    conv.consents.set('device.audio', true);

    // Honest failure when Android does not report the expected value.
    android.fixedVolume = true;
    android.index = 15;
    await say('run reading');
    final fixed = await answer('yes');
    check(fixed.contains('did not report the expected result'),
        'fixed volume reported as failure, not success');
    android.fixedVolume = false;

    // Correction between read-back and yes.
    await say('run reading');
    final p = conv.pending!;
    conv.memory.correct(conv.memory.routines.firstWhere((r) => r.name == 'reading').id,
        steps: [RoutineStep('set_volume', {'level': 0.3})], note: 'x');
    check((await conv.confirm(p, ConfirmationSource.dedicatedConfirmTurn) as Refused).reason ==
        'routine_changed', 'yes to an old revision does not run the new one');

    // Ambiguity by voice.
    await say('teach routine evening calm: set volume to 15 percent');
    await answer('yes');
    await say('teach routine evening music: set volume to 70 percent');
    await answer('yes');
    final which = await say('run evening');
    check(which.startsWith('Which one?') && conv.pending == null, 'ambiguous request asks which one');
    check((await answer('purple')).contains('number'), 'unclear choice asks again');
    final idx = which.contains('1, evening calm') ? 'the first one' : 'the second one';
    check((await answer(idx)).contains('15 percent'), 'spoken ordinal picks the exact routine');
    await answer('no');

    // Persisted SMS routines must not use model/file consent or a stale contact grant.
    const contact = 'contact:sample';
    const smsGrants = {'sms.send', contact};
    android.extraGrants = smsGrants;
    conv.consents.set('sms.send', true);
    conv.consents.set(contact, true);
    conv.memory.teach(
      name: 'sample followup',
      phrases: ['sample followup'],
      observed: [
        ObservedStep('send_sms', {'contactGrant': 'sample', 'body': 'Synthetic sample'}, succeeded: true),
      ],
      grantedNow: smsGrants,
      ownerApproved: true,
    );
    await say('run sample followup');
    check(conv.pending != null, 'the exact routine is offered with both grants');
    check(await conv.confirm(conv.pending!, ConfirmationSource.modelOrContent) is Refused &&
          android.smsAttempts == 0, 'routine SMS cannot be approved by non-owner content');
    await say('run sample followup');
    check(conv.pending != null, 'explicit owner request can reopen the offer');
    conv.consents.set(contact, false);
    check((await answer('yes')).contains('permission was turned off') &&
          android.smsAttempts == 0, 'revoked contact consent blocks SMS before dispatch');

    // Forget, restart, prove no replay.
    await say('forget routine evening calm');
    check((await answer('yes')) == 'Forgotten.', 'forget confirmed');
    boot();
    final after = await say('run evening calm');
    check(!after.contains('15 percent'), 'forgotten routine cannot be planned after restart');
    check(!File('${dir.path}/routines.json').readAsStringSync().contains('evening calm'),
        'forgotten routine purged from disk');

    stdout.writeln('\nAll $_passed dispatch checks passed.');
  } finally {
    dir.deleteSync(recursive: true);
  }
}
