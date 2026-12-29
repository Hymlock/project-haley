import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:private_agent/widgets/haley_pulse_panel.dart';
import 'dart:math';
import 'package:flutter_test/flutter_test.dart';
import 'package:private_agent/services/haley_pulse.dart';
import 'package:private_agent/services/haley_files_access.dart';

void main() {
  testWidgets('delayed save uses the measurement session, not a new ticket', (
    t,
  ) async {
    const permissions = MethodChannel(
      'flutter.baseflow.com/permissions/methods',
    );
    const record = MethodChannel('haley/sensor_record');
    const camera = EventChannel('haley/pulse');
    final messenger = t.binding.defaultBinaryMessenger;
    final saves = <Map>[];
    var serial = 40;
    messenger.setMockMethodCallHandler(permissions, (call) async => {1: 1});
    messenger.setMockMethodCallHandler(record, (call) async {
      expect(call.method, 'keepPulse');
      saves.add(call.arguments as Map);
      return saves.length == 2;
    });
    messenger.setMockStreamHandler(
      camera,
      MockStreamHandler.inline(
        onListen: (args, events) {
          events.success(++serial);
          for (int i = 0; i <= 220; i++) {
            events.success([i * 40.0, 90 + 3 * sin(2 * pi * i / 20), 175.0]);
          }
        },
      ),
    );
    addTearDown(() {
      messenger.setMockStreamHandler(camera, null);
      messenger.setMockMethodCallHandler(permissions, null);
      messenger.setMockMethodCallHandler(record, null);
    });
    await t.pumpWidget(
      const MaterialApp(home: Scaffold(body: HaleyPulsePanel())),
    );
    for (final id in [41, 42]) {
      await t.tap(find.text('Measure pulse'));
      await t.pumpAndSettle();
      await t.tap(find.text('Save estimate to sensor history'));
      await t.pumpAndSettle();
      expect(saves.last['session'], id);
      expect(saves.last['bpm'], closeTo(75, 1));
      expect(find.text('Save estimate to sensor history'), findsNothing);
      expect(
        find.textContaining(id == 41 ? 'measure again' : 'Saved the'),
        findsOneWidget,
      );
    }
  });

  testWidgets(
    'an unexpectedly closed camera stream leaves measurement retryable',
    (t) async {
      const permissions = MethodChannel(
        'flutter.baseflow.com/permissions/methods',
      );
      const camera = EventChannel('haley/pulse');
      final messenger = t.binding.defaultBinaryMessenger;
      final traces = <String>[];
      final prior = HaleyFilesAccess.diagSink;
      HaleyFilesAccess.diagSink = traces.add;
      messenger.setMockMethodCallHandler(permissions, (_) async => {1: 1});
      var count = 0;
      const port = MethodChannel('haley/pulse');
      messenger.setMockMethodCallHandler(port, (call) async {
        if (call.method == 'listen') {
          count++;
          // A fresh platform stream can close each time, unlike a single mock controller.
          await messenger.handlePlatformMessage(
            camera.name,
            camera.codec.encodeSuccessEnvelope(77),
            null,
          );
          await messenger.handlePlatformMessage(
            camera.name,
            camera.codec.encodeSuccessEnvelope([40.0, 91.234, 174.987]),
            null,
          );
          await messenger.handlePlatformMessage(camera.name, null, null);
        }
        return null;
      });
      addTearDown(() {
        HaleyFilesAccess.diagSink = prior;
        messenger.setMockMethodCallHandler(permissions, null);
        messenger.setMockMethodCallHandler(port, null);
      });
      await t.pumpWidget(
        const MaterialApp(home: Scaffold(body: HaleyPulsePanel())),
      );
      await t.tap(find.text('Measure pulse'));
      await t.pumpAndSettle();
      expect(
        find.textContaining('Camera stopped before an estimate'),
        findsOneWidget,
      );
      expect(find.text('Save estimate to sensor history'), findsNothing);
      expect(find.text('Measure pulse'), findsOneWidget);
      expect(
        traces,
        containsAll(['pulse phase=firstFrame', 'pulse phase=streamEnded']),
      );
      expect(traces.join(' '), isNot(contains('91.234')));
      expect(traces.join(' '), isNot(contains('174.987')));
      expect(traces.join(' '), isNot(contains('77')));
      expect(count, 1);
      await t.tap(find.text('Measure pulse'));
      await t.pumpAndSettle();
      expect(count, 2);
    },
  );

  testWidgets('camera denial never starts capture or offers to save', (
    t,
  ) async {
    const permissions = MethodChannel(
      'flutter.baseflow.com/permissions/methods',
    );
    final m = t.binding.defaultBinaryMessenger;
    bool requested = false;
    m.setMockMethodCallHandler(permissions, (c) async {
      requested = true;
      return {1: 0};
    });
    addTearDown(() => m.setMockMethodCallHandler(permissions, null));
    await t.pumpWidget(
      const MaterialApp(home: Scaffold(body: HaleyPulsePanel())),
    );
    await t.tap(find.text('Measure pulse'));
    await t.pumpAndSettle();
    expect(requested, isTrue);
    expect(find.textContaining('Allow the camera'), findsOneWidget);
    expect(find.textContaining('Save estimate'), findsNothing);
  });
  test(
    'periodic signal, no contact, noise, clipped, stale and flat samples',
    () {
      final w = PulseWindow();
      final random = Random(13);
      int? value;
      for (int i = 0; i <= 225; i++) {
        value = w.add(i * 40, 90 + 3 * sin(2 * pi * i / 20), 175);
      }
      expect(value, closeTo(75, 1));
      expect(w.add(9040, 90, 120), isNull);
      expect(w.trace, isEmpty);
      for (int i = 0; i < 400; i++) {
        expect(w.add(i * 40, 90 + random.nextDouble() * 10, 175), isNull);
      }
      expect(w.add(19000, 91, 175), isNull);
      expect(w.trace.length, 1);
      expect(w.add(19040, 255, 170), isNull);
      for (int i = 0; i < 400; i++) {
        expect(w.add(i * 40, 80, 160), isNull);
      }
      expect(w.trace.length, lessThanOrEqualTo(251));
    },
  );
}
