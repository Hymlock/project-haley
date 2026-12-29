import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:private_agent/screens/security/code_black_screen.dart';

void main() {
  testWidgets(
    'Code Black identifies its scope without claiming device status',
    (tester) async {
      await tester.pumpWidget(
        const MaterialApp(home: Scaffold(body: CodeBlackScopeNotice())),
      );
      expect(
        find.textContaining('only shows Code Black in Haley'),
        findsOneWidget,
      );
      expect(
        find.textContaining(
          'does not report Android security, camera, or network status',
        ),
        findsOneWidget,
      );
    },
  );
}
