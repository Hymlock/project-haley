import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:private_agent/screens/settings/haley_generated_images_screen.dart';

void main() {
  testWidgets(
    'choose writable folder without exporting or showing its path',
    (tester) async {
      final d =
          TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
      const images = MethodChannel('com.local.haley/generated_images');
      const folders = MethodChannel('com.local.haley/folder_access');
      final actions = <String>[];
      var chosen = false;
      var writable = false;
      addTearDown(() {
        d.setMockMethodCallHandler(images, null);
        d.setMockMethodCallHandler(folders, null);
      });
      d.setMockMethodCallHandler(images, (call) async {
        actions.add(call.method);
        return switch (call.method) {
          'available' => true,
          'list' => <Object?>[],
          _ => null,
        };
      });
      d.setMockMethodCallHandler(folders, (call) async {
        actions.add(call.method);
        return call.method == 'chooseFolder' ? chosen : writable;
      });
      await tester.pumpWidget(
        const MaterialApp(home: HaleyGeneratedImagesScreen()),
      );
      await tester.pumpAndSettle();
      expect(actions, ['available', 'list']);
      await tester.tap(find.text('Choose export folder'));
      await tester.pumpAndSettle();
      expect(find.text('Folder unchanged.'), findsOneWidget);
      expect(actions.last, 'chooseFolder');
      chosen = true;
      await tester.tap(find.text('Choose export folder'));
      await tester.pumpAndSettle();
      expect(
        find.text('Android did not grant write access to this folder.'),
        findsOneWidget,
      );
      writable = true;
      await tester.tap(find.text('Choose export folder'));
      await tester.pumpAndSettle();
      expect(
        find.text('Export folder set. Select the image to review a copy.'),
        findsOneWidget,
      );
      expect(
        actions.where((a) => a.toLowerCase().contains('export')).toList(),
        ['hasImageExportFolder', 'hasImageExportFolder'],
      );
      expect(tester.takeException(), isNull);
    },
    variant: TargetPlatformVariant.only(TargetPlatform.android),
  );
}
