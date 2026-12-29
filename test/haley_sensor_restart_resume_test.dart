import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:private_agent/screens/haley_sensors_screen.dart';
import 'package:private_agent/services/haley_owner_check.dart';
import 'package:private_agent/services/haley_sensor_catalog.dart';
import 'package:private_agent/services/haley_sensor_desk.dart';
import 'package:private_agent/services/haley_sensor_live.dart';
import 'package:shared_preferences/shared_preferences.dart';

class _OwnerCheck extends HaleyOwnerCheck {
  int attempts = 0;
  VoidCallback? onCheck;
  @override
  Future<String?> stops(String action) async {
    attempts++;
    onCheck?.call();
    return null;
  }
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  testWidgets('backgrounding abandons an open sensor restart review', (t) async {
    SharedPreferences.setMockInitialValues({});
    final oldOwner = HaleyOwnerCheck.instance;
    final oldLive = SensorLive.instance;
    final check = _OwnerCheck();
    HaleyOwnerCheck.instance = check;
    SensorLive.instance = SensorLive(open: (_) => const Stream<Object?>.empty());
    addTearDown(() {
      HaleyOwnerCheck.instance = oldOwner;
      SensorLive.instance = oldLive;
    });
    final writes = <Map>[];
    const channel = MethodChannel('haley/sensor_record');
    final messenger = TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
    messenger.setMockMethodCallHandler(channel, (call) async {
      if (call.method != 'restartSensorReading') return null;
      writes.add(call.arguments as Map);
      return 'erased';
    });
    addTearDown(() => messenger.setMockMethodCallHandler(channel, null));
    final desk = SensorDesk(fetch: (_, _, _, _) async => {},
        erasedStreams: const Stream<String>.empty());
    addTearDown(desk.dispose);
    await t.pumpWidget(MaterialApp(home: SensorPage(SensorCatalog.of('light_lux')!, desk: desk)));
    await t.pumpAndSettle();

    Future<void> openReview() async {
      await t.tap(find.text('Restart this sensor'));
      await t.pumpAndSettle();
      expect(find.text('Restart and erase history'), findsOneWidget);
    }

    void backgroundAndReturn() {
      for (final state in [
        AppLifecycleState.inactive,
        AppLifecycleState.hidden,
        AppLifecycleState.paused,
        AppLifecycleState.hidden,
        AppLifecycleState.inactive,
        AppLifecycleState.resumed,
      ]) {
        t.binding.handleAppLifecycleStateChanged(state);
      }
    }

    await openReview();
    backgroundAndReturn();
    await t.pumpAndSettle();
    final stale = find.text('Restart and erase history');
    if (stale.evaluate().isNotEmpty) {
      await t.tap(stale);
      await t.pumpAndSettle();
    }
    expect(check.attempts, 0, reason: 'the stale review must never reach owner verification');
    expect(writes, isEmpty);
    await openReview();
    t.binding.handleAppLifecycleStateChanged(AppLifecycleState.inactive);
    t.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
    await t.pumpAndSettle();
    // A real owner check may use a separate native activity once explicitly approved.
    check.onCheck = backgroundAndReturn;
    await t.tap(find.text('Restart and erase history'));
    await t.pumpAndSettle();
    expect(check.attempts, 1);
    expect(writes.single, {'key': 'light_lux', 'source': '', 'erase': true});
  });
}
