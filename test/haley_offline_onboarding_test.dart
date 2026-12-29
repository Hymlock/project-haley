import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:private_agent/screens/onboarding/onboarding_screen.dart';
import 'package:private_agent/services/settings_service.dart';
import 'package:shared_preferences/shared_preferences.dart';

void main() {
  testWidgets(
    'offline setup is branded and can finish without permission or account',
    (tester) async {
      SharedPreferences.setMockInitialValues({});
      await SettingsService.instance.init();
      final finishCalls = ValueNotifier<int>(0);
      await tester.pumpWidget(
        MaterialApp(
          home: OnboardingScreen(onFinished: () => finishCalls.value++),
        ),
      );
      expect(find.text('Meet Haley'), findsOneWidget);
      // One page, then the setup walkthrough (permissions are asked there, once).
      expect(find.text('Optional permissions'), findsNothing);
      expect(find.byType(TextField), findsNothing);
      await tester.tap(find.text('Get Started'));
      await tester.pumpAndSettle();
      expect(find.text('Set up permissions'), findsWidgets);
      expect(finishCalls.value, 0, reason: 'finished only after setup and models');
    },
  );
}
