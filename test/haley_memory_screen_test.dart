// Widget checks for the owner-typed memory page. Synthetic data only.
import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:private_agent/screens/settings/haley_memory_screen.dart';
import 'package:private_agent/services/owner_memory.dart';
import 'package:private_agent/services/typed_memory_controller.dart';

class LockableBackend extends FakeMemoryBackend {
  bool locked = false;
  @override
  Future<BackendSnapshot> load() async =>
      locked ? const BackendSnapshot(BackendStatus.locked, -1) : super.load();
  @override
  Future<BackendSnapshot> commit(int expected, String p) async =>
      locked ? const BackendSnapshot(BackendStatus.locked, -1) : super.commit(expected, p);
}

Future<void> openPage(WidgetTester tester, MemoryBackend store) async {
  await tester.pumpWidget(MaterialApp(
    home: HaleyMemoryScreen(openMemory: () => OwnerMemory.openBackend(store)),
  ));
  await tester.pumpAndSettle();
}

Future<void> request(WidgetTester tester, String text) async {
  await tester.enterText(find.byKey(const Key('memoryRequest')), text);
  await tester.tap(find.byKey(const Key('memoryReview')));
  await tester.pumpAndSettle();
}

bool confirmEnabled(WidgetTester tester) =>
    tester.widget<FilledButton>(find.byKey(const Key('memoryConfirm'))).onPressed != null;

/// Each gated load / commit waits on its own completer, released by the test.
class GatedBackend extends FakeMemoryBackend {
  bool gateLoads = false, gateAfterWrite = false;
  final gates = <Completer<void>>[];
  Future<void> _wait() {
    final g = Completer<void>();
    gates.add(g);
    return g.future;
  }

  @override
  Future<BackendSnapshot> load() async {
    if (gateLoads) await _wait();
    return super.load();
  }

  @override
  Future<BackendSnapshot> commit(int expected, String p) async {
    final r = await super.commit(expected, p);
    if (gateAfterWrite) await _wait();
    return r;
  }
}

Future<void> lifecycle(WidgetTester tester, List<AppLifecycleState> states) async {
  for (final state in states) {
    tester.binding.handleAppLifecycleStateChanged(state);
    await tester.pump();
  }
}

const away = [AppLifecycleState.inactive, AppLifecycleState.hidden, AppLifecycleState.paused];
const back = [AppLifecycleState.hidden, AppLifecycleState.inactive, AppLifecycleState.resumed];

Future<void> startRequest(WidgetTester tester, String text) async {
  await tester.enterText(find.byKey(const Key('memoryRequest')), text);
  await tester.tap(find.byKey(const Key('memoryReview')));
  await tester.pump();
}

String? resultText(WidgetTester tester) {
  final f = find.byKey(const Key('memoryResult'));
  return f.evaluate().isEmpty ? null : tester.widget<Text>(f).data;
}

Future<void> seed(WidgetTester tester, GatedBackend store) async {
  await openPage(tester, store);
  await request(tester, 'remember my race shelf is A1');
  await tester.tap(find.byKey(const Key('memoryConfirm')));
  await tester.pumpAndSettle();
}

void raceTests() {
  testWidgets('race: stale recall finishes first, the newer reviewed proposal survives', (tester) async {
    final store = GatedBackend();
    await seed(tester, store);
    store.gateLoads = true;
    await startRequest(tester, 'what is my race shelf'); // delayed read A
    await lifecycle(tester, [AppLifecycleState.inactive, AppLifecycleState.resumed]);
    await startRequest(tester, 'change my race shelf to B2'); // B, queued behind A
    store.gates[0].complete(); // A completes (stale)
    await tester.pump();
    expect(resultText(tester), isNull, reason: 'the stale recall is never published');
    expect(find.text('Your race shelf is A1.'), findsNothing);
    expect(find.text('change my race shelf to B2'), findsOneWidget, reason: 'newer input is not wiped');
    store.gates[1].complete(); // B completes
    await tester.pumpAndSettle();
    expect(tester.widget<Text>(find.byKey(const Key('memoryProposal'))).data, contains('B2'));
    expect(confirmEnabled(tester), isTrue, reason: 'the newer proposal was not invalidated');
    store.gateLoads = false;
    await tester.tap(find.byKey(const Key('memoryConfirm')));
    await tester.pumpAndSettle();
    expect(store.payload, contains('B2'));
  });

  testWidgets('race: stale proposal finishes while a newer recall waits; only the recall shows', (tester) async {
    final store = GatedBackend();
    await seed(tester, store);
    store.gateLoads = true;
    await startRequest(tester, 'change my race shelf to C3'); // A: a write proposal
    await lifecycle(tester, [AppLifecycleState.inactive, AppLifecycleState.resumed]);
    await startRequest(tester, 'what is my race shelf'); // B
    expect(store.gates.length, 1, reason: 'B can not overtake A');
    store.gates[0].complete();
    await tester.pump();
    expect(find.byKey(const Key('memoryProposal')), findsNothing, reason: 'the stale proposal never appears');
    expect(find.byKey(const Key('memoryConfirm')), findsNothing);
    expect(tester.widget<FilledButton>(find.byKey(const Key('memoryReview'))).onPressed, isNull,
        reason: 'the newer request is still busy');
    store.gates[1].complete();
    await tester.pumpAndSettle();
    expect(resultText(tester), 'Your race shelf is A1.');
    expect(store.payload, isNot(contains('C3')));
  });

  testWidgets('pending confirm, backgrounded after the approved commit landed: note says saved, no value', (tester) async {
    final store = GatedBackend();
    await seed(tester, store);
    await request(tester, 'change my race shelf to E5');
    store.gateAfterWrite = true;
    await tester.tap(find.byKey(const Key('memoryConfirm')));
    await tester.pump();
    expect(store.payload, contains('E5'));
    await lifecycle(tester, away);
    store.gates.last.complete();
    await tester.pump();
    await lifecycle(tester, back);
    await tester.pumpAndSettle();
    final note = tester.widget<Text>(find.byKey(const Key('memoryNotice'))).data!;
    expect(note, TypedMemoryController.savedAway);
    expect(find.textContaining('E5'), findsNothing);
    expect(find.byKey(const Key('memoryProposal')), findsNothing);
  });

  testWidgets('pending confirm, backgrounded before the commit began: nothing written, note says not saved', (tester) async {
    final store = GatedBackend();
    await seed(tester, store);
    await request(tester, 'change my race shelf to D4');
    // Press Confirm and lose focus in the same event-loop turn, before the commit can begin.
    tester.widget<FilledButton>(find.byKey(const Key('memoryConfirm'))).onPressed!();
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.inactive);
    await tester.pump();
    await lifecycle(tester, [AppLifecycleState.resumed]);
    await tester.pumpAndSettle();
    expect(store.payload, isNot(contains('D4')));
    expect(tester.widget<Text>(find.byKey(const Key('memoryNotice'))).data, TypedMemoryController.notSavedAway);
  });
}

void main() {
  testWidgets('reads actual usage from the memory page', (tester) async {
    await openPage(tester, FakeMemoryBackend());
    await lifecycle(tester, [AppLifecycleState.resumed]);
    await tester.tap(find.text('Check memory usage'));
    await tester.pumpAndSettle();
    expect(find.textContaining('0 of 500 fact slots'), findsOneWidget);
  });

  raceTests();
  testWidgets('two-step flow: review the exact change, then confirm separately', (tester) async {
    final store = LockableBackend();
    await openPage(tester, store);
    await request(tester, 'remember my fixture locker is 12');
    expect(find.text('Remember that your fixture locker is 12? Tap Confirm to save it.'), findsOneWidget);
    expect(store.payload, isNull);
    expect(confirmEnabled(tester), isTrue);
    await tester.tap(find.byKey(const Key('memoryConfirm')));
    await tester.pumpAndSettle();
    expect(find.text('Saved.'), findsOneWidget);
    expect(store.payload, contains('fixture locker'));
    await request(tester, 'what is my fixture locker');
    expect(find.text('Your fixture locker is 12.'), findsOneWidget);
  });

  testWidgets('exact cancel changes nothing', (tester) async {
    final store = LockableBackend();
    await openPage(tester, store);
    await request(tester, 'remember my fixture locker is 12');
    await tester.tap(find.byKey(const Key('memoryCancel')));
    await tester.pumpAndSettle();
    expect(find.text(TypedMemoryController.cancelled), findsOneWidget);
    expect(find.byKey(const Key('memoryConfirm')), findsNothing);
    expect(store.payload, isNull);
  });

  testWidgets('focus or lifecycle loss expires the proposal and clears the screen', (tester) async {
    final store = LockableBackend();
    await openPage(tester, store);
    await request(tester, 'remember my fixture locker is 12');
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.inactive);
    await tester.pumpAndSettle();
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
    await tester.pumpAndSettle();
    expect(find.byKey(const Key('memoryProposal')), findsNothing);
    expect(find.byKey(const Key('memoryConfirm')), findsNothing);
    expect(store.payload, isNull);
  });

  testWidgets('a recalled fact is cleared when the app leaves the foreground', (tester) async {
    final store = LockableBackend();
    await openPage(tester, store);
    await request(tester, 'remember my fixture locker is 12');
    await tester.tap(find.byKey(const Key('memoryConfirm')));
    await tester.pumpAndSettle();
    await request(tester, 'what is my fixture locker');
    expect(find.text('Your fixture locker is 12.'), findsOneWidget);
    for (final state in [AppLifecycleState.inactive, AppLifecycleState.hidden, AppLifecycleState.paused,
        AppLifecycleState.hidden, AppLifecycleState.inactive, AppLifecycleState.resumed]) {
      tester.binding.handleAppLifecycleStateChanged(state);
      await tester.pumpAndSettle();
    }
    expect(find.text('Your fixture locker is 12.'), findsNothing);
  });

  testWidgets('locked: no fact shown, nothing proposed or saved', (tester) async {
    final store = LockableBackend();
    await openPage(tester, store);
    await request(tester, 'remember my fixture locker is 12');
    await tester.tap(find.byKey(const Key('memoryConfirm')));
    await tester.pumpAndSettle();
    store.locked = true;
    await request(tester, 'what is my fixture locker');
    final shown = tester.widget<Text>(find.byKey(const Key('memoryResult'))).data!;
    expect(shown, contains('locked'));
    expect(shown, isNot(contains('12')));
    await request(tester, 'change my fixture locker to 14');
    expect(find.byKey(const Key('memoryConfirm')), findsNothing);
    expect(store.payload, isNot(contains('"14"')));
  });

  testWidgets('ordinary text is refused with guidance and never proposes anything', (tester) async {
    await openPage(tester, LockableBackend());
    await request(tester, 'tell me a joke');
    expect(find.text(TypedMemoryController.guidance), findsOneWidget);
    expect(find.byKey(const Key('memoryConfirm')), findsNothing);
  });
}
