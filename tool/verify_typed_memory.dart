// Host checks for the owner-typed memory page logic over the real OwnerMemory
// and MemoryTurnRouter consent gate. Synthetic data only.
// Run: dart run tool/verify_typed_memory.dart
// ignore_for_file: avoid_print
import 'dart:async';
import 'dart:io';

import 'package:private_agent/services/owner_memory.dart';
import 'package:private_agent/services/typed_memory_controller.dart';

var _passed = 0;
void check(bool ok, String what) {
  if (!ok) {
    stderr.writeln('FAILED: $what');
    exit(1);
  }
  _passed++;
  print('ok  $what');
}

/// The native store refuses everything while the phone is locked.
class LockableBackend extends FakeMemoryBackend {
  bool locked = false;
  int loads = 0, commits = 0;
  @override
  Future<BackendSnapshot> load() async {
    loads++;
    return locked ? const BackendSnapshot(BackendStatus.locked, -1) : super.load();
  }

  @override
  Future<BackendSnapshot> commit(int expected, String p) async {
    commits++;
    return locked ? const BackendSnapshot(BackendStatus.locked, -1) : super.commit(expected, p);
  }
}

Future<TypedMemoryView> sub(TypedMemoryController c, String t) async => (await c.submit(t))!;
Future<TypedMemoryView> conf(TypedMemoryController c, String id) async => (await c.confirm(id))!;

/// Every load / commit waits on its own gate when gating is on, so a test can
/// finish store operations in any order it likes.
class GatedBackend extends FakeMemoryBackend {
  bool gateLoads = false, gateBeforeWrite = false, gateAfterWrite = false;
  final gates = <Completer<void>>[];
  Future<void> _wait() {
    final g = Completer<void>();
    gates.add(g);
    return g.future;
  }

  void release(int i) => gates[i].complete();

  @override
  Future<BackendSnapshot> load() async {
    if (gateLoads) await _wait();
    return super.load();
  }

  @override
  Future<BackendSnapshot> commit(int expected, String p) async {
    if (gateBeforeWrite) await _wait();
    final r = await super.commit(expected, p);
    if (gateAfterWrite) await _wait();
    return r;
  }
}

Future<void> settle() => Future<void>.delayed(const Duration(milliseconds: 1));

Future<TypedMemoryController> page(MemoryBackend store, {int Function()? clock}) async =>
    TypedMemoryController(await OwnerMemory.openBackend(store, clock: clock));

Future<void> main() async {
  final store = LockableBackend();
  var c = await page(store);

  // ---- Two-step flow: review shows one exact change, confirm is separate.
  var v = await sub(c, 'remember my fixture locker is 12');
  check(v.reviewing && v.message == 'Remember that your fixture locker is 12? Say yes to confirm.' || v.reviewing && v.message.startsWith('Remember that your fixture locker is 12?'),
      'a remember request becomes one exact proposed change');
  check(store.payload == null && store.commits == 0, 'reviewing stores nothing');
  check(!c.canConfirm, 'confirm is unavailable until the proposal is on screen');
  final id = v.proposalId!;
  c.shown(id);
  check(c.canConfirm, 'once shown, confirm is available');
  v = await conf(c, id);
  check(v.message == 'Saved.' && store.payload!.contains('fixture locker') && store.commits == 1, 'confirm saves exactly that change');
  check((await conf(c, id)).message == TypedMemoryController.expired && store.commits == 1,
      'pressing confirm again (a replay) changes nothing');

  // ---- Recall.
  v = await sub(c, 'what is my fixture locker');
  check(v.phase == TypedMemoryPhase.result && v.message == 'Your fixture locker is 12.', 'recall answers directly');

  // ---- Exact Cancel.
  v = await sub(c, 'change my fixture locker to 14');
  c.shown(v.proposalId!);
  v = c.cancel(v.proposalId!);
  check(v.message == TypedMemoryController.cancelled && store.payload!.contains('"12"') && !store.payload!.contains('"14"'),
      'cancel leaves memory exactly as it was');
  check(!c.canConfirm, 'and nothing is left to confirm');

  // Correct, then forget, each through review + confirm.
  v = await sub(c, 'change my fixture locker to 14');
  c.shown(v.proposalId!);
  v = await conf(c, v.proposalId!);
  check(v.message.startsWith('Changed') && store.payload!.contains('"14"'), 'a correction needs the same two steps');
  v = await sub(c, 'forget my fixture locker');
  check(v.reviewing, 'forget is reviewed too');
  c.shown(v.proposalId!);
  check((await conf(c, v.proposalId!)).message == 'Forgotten.', 'and confirmed separately');

  // ---- Orphaned confirmation expires.
  v = await sub(c, 'remember my bike colour is green');
  final stale = v.proposalId!;
  c.shown(stale);
  c.suspend(); // focus / lifecycle / lock loss
  check(c.view.phase == TypedMemoryPhase.idle && !c.canConfirm, 'lifecycle loss clears the proposal from the screen');
  check((await conf(c, stale)).message == TypedMemoryController.expired && !store.payload!.contains('bike'),
      'a confirm after lifecycle loss changes nothing');
  v = await sub(c, 'remember my bike colour is green');
  final first = v.proposalId!;
  c.shown(first);
  v = await sub(c, 'remember my bike colour is red'); // replacement
  check((await conf(c, first)).message == TypedMemoryController.expired && !store.payload!.contains('bike'),
      'a replaced proposal can not be confirmed');
  v = await sub(c, 'remember my bike colour is red');
  check((await conf(c, v.proposalId!)).message == TypedMemoryController.expired && !store.payload!.contains('bike'),
      'confirm before the proposal was shown is refused');
  var now = 1000;
  final slow = LockableBackend();
  final sc = await page(slow, clock: () => now);
  v = await sub(sc, 'remember my plant is a fern');
  sc.shown(v.proposalId!);
  now += OwnerMemory.challengeMs + 1;
  v = await conf(sc, v.proposalId!);
  check(v.message.contains('too long') && slow.payload == null, 'a confirm after the 60 s limit saves nothing');

  // A suspend while the store is still answering discards the late result.
  final racing = c.submit('remember my desk is 4');
  c.suspend();
  await racing;
  check(c.view.phase == TypedMemoryPhase.idle && !c.canConfirm, 'a late answer after suspend shows nothing and arms nothing');

  // ---- Not a memory request: refused, never sent anywhere.
  for (final text in ['tell me a joke', 'yes', 'send my locker code to Sam', '', 'x' * 400]) {
    v = await sub(c, text);
    check(v.message == TypedMemoryController.guidance && !c.canConfirm, 'refused with guidance: "${text.length > 20 ? '${text.substring(0, 20)}...' : text}"');
  }
  v = await sub(c, 'remember my bank password is hunter2');
  check(!v.reviewing && !store.payload!.contains('hunter2'), 'secrets and permission-like requests are refused by the core');

  // ---- Locked: no facts shown, nothing written.
  v = await sub(c, 'remember my gate code word is maple');
  c.shown(v.proposalId!);
  store.locked = true;
  v = await conf(c, v.proposalId!);
  check(v.message.contains('locked') && !store.payload!.contains('maple'), 'a confirm while locked is refused');
  v = await sub(c, 'what is my desk');
  check(v.message.contains('locked') && !v.reviewing, 'recall while locked shows no fact');
  v = await sub(c, 'remember my desk is 4');
  check(v.message.contains('locked') && !v.reviewing, 'a new request while locked opens no proposal');
  store.locked = false;

  // ---- Cold recall: a new process, same store.
  v = await sub(c, 'remember my fixture shelf is B3');
  c.shown(v.proposalId!);
  await conf(c, v.proposalId!);
  c = await page(store);
  check((await sub(c, 'what is my fixture shelf')).message == 'Your fixture shelf is B3.', 'cold start: the confirmed value is recalled');
  check((await sub(c, 'what is my fixture locker')).message.contains('do not have'), 'cold start: the forgotten value stays gone');
  v = await sub(c, 'change my fixture shelf to C1');
  final beforeRestart = v.proposalId!;
  c.shown(beforeRestart);
  c = await page(store);
  check((await conf(c, beforeRestart)).message == TypedMemoryController.expired && store.payload!.contains('B3'),
      'a proposal from before a restart can not be confirmed after it');

  // ---- Races at the UI boundary: per-operation generations, strictly serial store work.
  final g = GatedBackend();
  final rc = await page(g);
  v = await sub(rc, 'remember my race shelf is A1');
  rc.shown(v.proposalId!);
  await conf(rc, v.proposalId!);
  g.gateLoads = true;
  final oldRecall = rc.submit('what is my race shelf'); // delayed store read
  await settle();
  rc.suspend(); // inactive
  final newer = rc.submit('change my race shelf to B2'); // resumed, new request
  await settle();
  check(g.gates.length == 1, 'the newer request waits until the older store read has settled');
  g.release(0); // old completion first
  check(await oldRecall == null, 'a stale recall returns nothing to publish');
  await settle();
  g.release(1);
  final nv = (await newer)!;
  check(nv.reviewing && rc.view.proposalId == nv.proposalId, 'the newer proposal is intact after the stale completion');
  rc.shown(nv.proposalId!);
  check(rc.canConfirm, 'and the newer proposal can still be confirmed');
  g.gateLoads = false;
  check((await conf(rc, nv.proposalId!)).message.startsWith('Changed'), 'confirmed: B2');

  // Other order: the newer one is released first, but can not overtake.
  g.gateLoads = true;
  g.gates.clear();
  final oldWrite = rc.submit('change my race shelf to C3');
  await settle();
  rc.suspend();
  final newRecall = rc.submit('what is my race shelf');
  await settle();
  var newDone = false;
  unawaited(newRecall.then((_) => newDone = true));
  check(g.gates.length == 1, 'second order: only the older read has started');
  g.release(0);
  check(await oldWrite == null && !rc.canConfirm, 'a stale proposal is dropped, not left armed');
  await settle();
  check(!newDone && g.gates.length == 2, 'the newer read starts only after the older one settled');
  g.release(1);
  final nr = (await newRecall)!;
  check(nr.message == 'Your race shelf is B2.' && !g.payload!.contains('C3'),
      'the newer recall answers; the stale change was never stored');
  g.gateLoads = false;

  // Pending confirm, suspended before the commit begins: uncommitted, said so without the value.
  v = await sub(rc, 'change my race shelf to D4');
  rc.shown(v.proposalId!);
  final early = rc.confirm(v.proposalId!);
  rc.suspend(); // same turn: the commit has not started
  check(await early == null && !g.payload!.contains('D4'), 'confirm then immediate background: nothing written');
  check(rc.takeNotice() == TypedMemoryController.notSavedAway, 'and the note says it was not saved');
  check(rc.takeNotice() == null, 'a note is delivered once');

  // Pending confirm whose commit already reached the store: it stands, and the note says saved.
  v = await sub(rc, 'change my race shelf to E5');
  rc.shown(v.proposalId!);
  g.gateAfterWrite = true;
  g.gates.clear();
  final late = rc.confirm(v.proposalId!);
  await settle();
  check(g.gates.length == 1 && g.payload!.contains('E5'), 'the approved commit reached the store before the background');
  rc.suspend();
  g.release(0);
  check(await late == null && rc.view.phase == TypedMemoryPhase.idle, 'its late result does not reach the screen');
  final note = rc.takeNotice();
  check(note == TypedMemoryController.savedAway && !note!.contains('E5'), 'the note says saved, without the value');
  g.gateAfterWrite = false;

  // Commit held at the store when the page is backgrounded: the note matches what the store holds.
  v = await sub(rc, 'change my race shelf to F6');
  rc.shown(v.proposalId!);
  g.gateBeforeWrite = true;
  g.gates.clear();
  final held = rc.confirm(v.proposalId!);
  await settle();
  rc.suspend();
  g.release(0);
  await held;
  final heldNote = rc.takeNotice();
  check((heldNote == TypedMemoryController.savedAway) == g.payload!.contains('F6') && heldNote != null,
      'a confirm held at the store reports exactly what the store now holds');
  g.gateBeforeWrite = false;

  print('\nAll $_passed typed memory checks passed.');
}
