import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:private_agent/screens/haley_spirit_level_screen.dart';
import 'package:private_agent/services/haley_app_control.dart';
import 'package:private_agent/services/haley_spirit_level_words.dart';

import 'support/haley_both_ways.dart';

void main() {
  final binding = TestWidgetsFlutterBinding.ensureInitialized();

  test('the level opens only for explicit instrument requests', () {
    for (final request in [
      'turn on the level',
      'open the bubble level',
      'show me the spirit level',
    ]) {
      expect(wantsSpiritLevel(request), isTrue);
      expect(
        HaleyAppControl.match(request),
        isA<OpenPage>().having((p) => p.page, 'page', AppPage.spiritLevel),
      );
    }
    for (final request in [
      'is it level',
      'what level is the battery',
      'turn up the level',
      'turn on the level and send it',
    ]) {
      expect(wantsSpiritLevel(request), isFalse);
    }
  });

  test(
    'the actual wake request stays locked or offers the exact foreground handoff',
    () async {
      final h = await HaleyBothWays.start(binding, standIn: false);
      const request = 'turn on the level';
      await h.card(request, unlocked: false);
      expect(h.spoken, contains('Unlock'));
      expect(h.result['launch'], isNull);
      await h.card(request);
      expect(h.result['launch'], 'haley-app');
      expect(h.result['words'], request);
    },
  );

  test('flat and edge samples move in the correct dimensions', () {
    expect(
      HaleySpiritLevelSample.fromEvent([0, 0, 9.8, 'Flat'])!.offset,
      Alignment.center,
    );
    final flatTilt = HaleySpiritLevelSample.fromEvent([
      1,
      0,
      9.8,
      'Tilts left',
    ])!;
    expect(flatTilt.offset.x, lessThan(0));
    expect(flatTilt.offset.y, 0);
    expect(
      HaleySpiritLevelSample.fromEvent([1, 9.8, 0, 'Short edge'])!.offset.y,
      0,
    );
    expect(
      HaleySpiritLevelSample.fromEvent([9.8, 1, 0, 'Long edge'])!.offset.x,
      0,
    );
    expect(HaleySpiritLevelSample.fromEvent([0, 0, 0.1, 'Invalid']), isNull);
    expect(
      HaleySpiritLevelSample.fromEvent([double.nan, 1, 1, 'Invalid']),
      isNull,
    );
  });

  testWidgets(
    'actual samples show a moving bubble and covering or leaving stops sensor use',
    (tester) async {
      var listening = 0;
      final controller = StreamController<Object?>.broadcast(
        sync: true,
        onListen: () => listening++,
        onCancel: () => listening--,
      );
      addTearDown(controller.close);
      final navigator = GlobalKey<NavigatorState>();
      await tester.pumpWidget(
        MaterialApp(
          navigatorKey: navigator,
          home: HaleySpiritLevelScreen(samples: controller.stream),
        ),
      );
      expect(listening, 1);
      expect(find.byKey(const ValueKey('level-bubble')), findsNothing);
      controller.add([0, 0, 9.8, 'Lying flat, it is level.']);
      await tester.pump();
      expect(find.text('Lying flat, it is level.'), findsOneWidget);
      expect(
        tester
            .widget<Align>(find.byKey(const ValueKey('level-bubble')))
            .alignment,
        Alignment.center,
      );
      controller.add([1, 0, 9.8, 'Tilting left.']);
      await tester.pump();
      expect(
        tester
            .widget<Align>(find.byKey(const ValueKey('level-bubble')))
            .alignment
            .resolve(TextDirection.ltr)
            .x,
        lessThan(0),
      );
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.paused);
      await tester.pump();
      expect(listening, 0);
      // Flutter deliberately suppresses frames while paused. On the first
      // resumed frame, the old measurement must already be gone.
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
      await tester.pump();
      expect(listening, 1);
      expect(find.byKey(const ValueKey('level-bubble')), findsNothing);
      controller.add(null);
      await tester.pump();
      expect(find.byKey(const ValueKey('level-bubble')), findsNothing);
      navigator.currentState!.push(
        MaterialPageRoute<void>(
          builder: (_) => const Scaffold(body: Text('Cover')),
        ),
      );
      await tester.pumpAndSettle();
      expect(listening, 0);
      navigator.currentState!.pop();
      await tester.pumpAndSettle();
      expect(listening, 1);
      controller.addError(StateError('no sensor'));
      await tester.pump();
      expect(find.text('The motion sensor is unavailable.'), findsOneWidget);
      expect(find.byKey(const ValueKey('level-bubble')), findsNothing);
      await tester.pumpWidget(const SizedBox());
      expect(listening, 0);
    },
  );
}
