// Read-only voice readiness panel over an injected port. Synthetic values only.
import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:private_agent/screens/settings/haley_voice_readiness_screen.dart';
import 'package:private_agent/services/voice_readiness.dart';

class FakePort implements VoiceReadinessPort {
  FakePort(this.state);
  Map<Object?, Object?>? state;
  bool throws = false;
  bool openResult = true;
  final opened = <SettingsTarget>[];
  int reads = 0;
  Completer<void>? gate;

  @override
  Future<Map<Object?, Object?>?> status() async {
    reads++;
    final g = gate;
    if (g != null) await g.future;
    if (throws) throw Exception('channel down');
    return state == null ? null : Map.of(state!);
  }

  @override
  Future<bool> openSettings(SettingsTarget target) async {
    opened.add(target);
    return openResult;
  }
}

Map<Object?, Object?> ready() => {
  'schema': '1',
  'assistantRole': 'selected',
  'micPermission': 'granted',
  'micHardware': 'present',
  'micMute': 'notMuted',
  'micPrivacyToggle': 'stateNotReadable',
  'voiceBundle': 'present',
  'wakePhrase': 'Hey Haley',
  'locked': 'unlocked',
};

ReadinessItem item(List<ReadinessItem> items, String id) => items.firstWhere((i) => i.id == id);

Future<void> show(WidgetTester tester, FakePort port) async {
  // Tall surface so every card is built (the list is lazy).
  tester.view.physicalSize = const Size(800, 4000);
  tester.view.devicePixelRatio = 1;
  addTearDown(tester.view.reset);
  await tester.pumpWidget(MaterialApp(home: HaleyVoiceReadinessScreen(port: port)));
  await tester.pumpAndSettle();
}

String subtitle(WidgetTester tester, String id) => (tester
        .widget<ListTile>(find.descendant(of: find.byKey(Key('readiness-$id')), matching: find.byType(ListTile)))
        .subtitle! as Text)
    .data!;

Future<void> lifecycle(WidgetTester tester, List<AppLifecycleState> states) async {
  for (final s in states) {
    tester.binding.handleAppLifecycleStateChanged(s);
    await tester.pump();
  }
}

const away = [AppLifecycleState.inactive, AppLifecycleState.hidden, AppLifecycleState.paused];
const back = [AppLifecycleState.hidden, AppLifecycleState.inactive, AppLifecycleState.resumed];

void main() {
  group('mapping', () {
    test('all reported ready, and the unverifiable items are always listed as such', () {
      final items = VoiceReadiness.fromStatus(ready());
      for (final id in ['assistant', 'micPermission', 'micAvailable', 'voiceBundle', 'wakePhrase']) {
        expect(item(items, id).state, ReadinessState.ready, reason: id);
      }
      for (final id in ['audibility', 'alwaysOn', 'lockedWake', 'soundTrigger']) {
        expect(item(items, id).state, ReadinessState.notVerifiable, reason: id);
      }
      expect(item(items, 'wakePhrase').detail, contains('nothing was recorded'));
      expect(item(items, 'micAvailable').detail, contains('does not tell apps'));
    });

    test('unavailable: no port answer means "can not tell" everywhere, never ready', () {
      for (final raw in <Map<Object?, Object?>?>[null, {}, {'schema': '2', 'assistantRole': 'selected'}]) {
        final items = VoiceReadiness.fromStatus(raw);
        expect(items.where((i) => i.state == ReadinessState.ready), isEmpty);
        expect(item(items, 'assistant').state, ReadinessState.unknown);
        expect(items.where((i) => i.state == ReadinessState.notVerifiable).length, 4);
      }
    });

    test('malformed values are "can not tell", not ready', () {
      final raw = ready()
        ..['assistantRole'] = 'SELECTED'
        ..['micPermission'] = true
        ..['micMute'] = 'maybe'
        ..['wakePhrase'] = 42;
      final items = VoiceReadiness.fromStatus(raw);
      expect(item(items, 'assistant').state, ReadinessState.unknown);
      expect(item(items, 'micPermission').state, ReadinessState.unknown);
      expect(item(items, 'micAvailable').state, ReadinessState.unknown);
      expect(item(items, 'wakePhrase').state, ReadinessState.unknown);
    });

    test('default-role mismatch and not selected offer the assistant settings', () {
      for (final role in ['mismatch', 'notSelected']) {
        final a = item(VoiceReadiness.fromStatus(ready()..['assistantRole'] = role), 'assistant');
        expect(a.state, ReadinessState.needsAction);
        expect(a.settings, SettingsTarget.assistant);
      }
    });

    test('permission denied offers app settings; muted, absent and stock builds are honest', () {
      final items = VoiceReadiness.fromStatus(ready()
        ..['micPermission'] = 'denied'
        ..['micMute'] = 'muted'
        ..['voiceBundle'] = 'absent');
      expect(item(items, 'micPermission').settings, SettingsTarget.appDetails);
      expect(item(items, 'micAvailable').state, ReadinessState.needsAction);
      expect(item(items, 'voiceBundle').state, ReadinessState.unsupported);
      expect(item(items, 'wakePhrase').state, ReadinessState.unsupported);
      expect(item(VoiceReadiness.fromStatus(ready()..['micHardware'] = 'absent'), 'micAvailable').state,
          ReadinessState.unsupported);
    });
  });

  testWidgets('unavailable channel: the panel says it can not tell', (tester) async {
    final port = FakePort(null)..throws = true;
    await show(tester, port);
    expect(subtitle(tester, 'assistant'), startsWith('Can not tell'));
    expect(find.textContaining('Ready.'), findsNothing);
    expect(subtitle(tester, 'soundTrigger'), startsWith('Can not be checked yet'));
  });

  testWidgets('locked: nothing but the unlock message is shown', (tester) async {
    await show(tester, FakePort(ready()..['locked'] = 'locked'));
    expect(find.byKey(const Key('readinessLocked')), findsOneWidget);
    expect(find.textContaining('Hey Haley'), findsNothing);
  });

  testWidgets('settings round trip: owner taps, returns, and the status is read again', (tester) async {
    final port = FakePort(ready()..['micPermission'] = 'denied'..['assistantRole'] = 'mismatch');
    await show(tester, port);
    expect(port.opened, isEmpty, reason: 'nothing opens without a tap');
    await tester.tap(find.byKey(const Key('open-micPermission')));
    await tester.pumpAndSettle();
    expect(port.opened, [SettingsTarget.appDetails]);
    // The owner grants it in Android Settings, then comes back.
    port.state = ready()..['assistantRole'] = 'mismatch';
    final before = port.reads;
    await lifecycle(tester, [...away, ...back]);
    await tester.pumpAndSettle();
    expect(port.reads, before + 1);
    expect(subtitle(tester, 'micPermission'), startsWith('Ready'));
    expect(find.byKey(const Key('open-micPermission')), findsNothing);
    await tester.tap(find.byKey(const Key('open-assistant')));
    await tester.pumpAndSettle();
    expect(port.opened.last, SettingsTarget.assistant);
  });

  testWidgets('a refused settings screen is reported, not hidden', (tester) async {
    final port = FakePort(ready()..['assistantRole'] = 'notSelected')..openResult = false;
    await show(tester, port);
    await tester.tap(find.byKey(const Key('open-assistant')));
    await tester.pumpAndSettle();
    expect(find.byKey(const Key('readinessNote')), findsOneWidget);
  });

  testWidgets('ready items and unverifiable items never offer a settings button', (tester) async {
    await show(tester, FakePort(ready()));
    expect(find.text('Open settings'), findsNothing);
    expect(subtitle(tester, 'audibility'), contains('not whether you heard it'));
  });

  testWidgets('delayed read, then Haley goes to the background: the late answer is never shown', (tester) async {
    final port = FakePort(ready())..gate = Completer<void>();
    await tester.pumpWidget(MaterialApp(home: HaleyVoiceReadinessScreen(port: port)));
    await tester.pump();
    expect(port.reads, 1);
    await lifecycle(tester, [AppLifecycleState.inactive, AppLifecycleState.hidden]);
    port.gate!.complete();
    await tester.pumpAndSettle();
    expect(find.textContaining('Hey Haley'), findsNothing);
    expect(find.byType(Card), findsNothing);
    port.gate = null;
    await lifecycle(tester, [AppLifecycleState.inactive, AppLifecycleState.resumed]);
    await tester.pumpAndSettle();
    expect(port.reads, 2);
    expect(subtitle(tester, 'wakePhrase'), contains('Hey Haley'));
  });

  testWidgets('losing focus clears the rows, the phrase and the note at once', (tester) async {
    final port = FakePort(ready()..['assistantRole'] = 'notSelected')..openResult = false;
    await show(tester, port);
    await tester.tap(find.byKey(const Key('open-assistant')));
    await tester.pumpAndSettle();
    expect(find.byKey(const Key('readinessNote')), findsOneWidget);
    await lifecycle(tester, [AppLifecycleState.inactive]);
    expect(find.byType(Card), findsNothing);
    expect(find.textContaining('Hey Haley'), findsNothing);
    expect(find.byKey(const Key('readinessNote')), findsNothing);
  });

  testWidgets('native reports focus lost at delivery: nothing is shown', (tester) async {
    await show(tester, FakePort({'schema': '1', 'locked': 'unlocked', 'focus': 'lost', 'wakePhrase': 'Hey Haley'}));
    expect(find.byKey(const Key('readinessHidden')), findsOneWidget);
    expect(find.byType(Card), findsNothing);
    expect(find.textContaining('Hey Haley'), findsNothing);
  });

  testWidgets('locked after a read began: the late answer shows only the unlock message', (tester) async {
    final port = FakePort(ready())..gate = Completer<void>();
    await tester.pumpWidget(MaterialApp(home: HaleyVoiceReadinessScreen(port: port)));
    await tester.pump();
    port.state = {'schema': '1', 'locked': 'locked'};
    port.gate!.complete();
    await tester.pumpAndSettle();
    expect(find.byKey(const Key('readinessLocked')), findsOneWidget);
    expect(find.textContaining('Hey Haley'), findsNothing);
  });

  testWidgets('a role/service mismatch is never shown as ready', (tester) async {
    await show(tester, FakePort(ready()..['assistantRole'] = 'mismatch'));
    expect(subtitle(tester, 'assistant'), startsWith('Needs your action'));
    expect(find.byKey(const Key('open-assistant')), findsOneWidget);
  });
}
