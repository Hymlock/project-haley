import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:private_agent/screens/settings/haley_document_screen.dart';

void main() {
  for (final item in [
    (
      'UNAVAILABLE',
      'The offline document camera is not available in this build.',
    ),
    (
      'NOT_READY',
      'Open Haley in the foreground and unlock the device to use the camera.',
    ),
    ('CAMERA_PERMISSION', 'Camera permission is off. Turn it on in Permissions to scan a document.'),
    ('CANCELLED', 'Camera closed without a photo.'),
  ]) {
    testWidgets('capture reports the exact state for ${item.$1}', (
      tester,
    ) async {
      final messenger =
          TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
      messenger.setMockMethodCallHandler(HaleyDocumentScreen.channel, (
        call,
      ) async {
        return call.method == 'camera' ? {'status': item.$1} : null;
      });
      addTearDown(
        () => messenger.setMockMethodCallHandler(
          HaleyDocumentScreen.channel,
          null,
        ),
      );
      await tester.pumpWidget(const MaterialApp(home: HaleyDocumentScreen()));
      await tester.tap(find.text('Open document camera'));
      await tester.pumpAndSettle();
      expect(find.text(item.$2), findsOneWidget);
      expect(find.text('Read table offline'), findsNothing);
    });
  }
}
