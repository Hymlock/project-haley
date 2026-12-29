import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:private_agent/screens/settings/haley_generated_audio_screen.dart';

void main() {
  testWidgets(
    'choose writable folder without exporting or showing its path',
    (tester) async {
      final d =
          TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
      const audio = MethodChannel('com.local.haley/generated_audio');
      const folders = MethodChannel('com.local.haley/folder_access');
      final actions = <String>[];
      var chosen = false;
      var writable = false;
      var unavailable = false;
      addTearDown(() {
        d.setMockMethodCallHandler(audio, null);
        d.setMockMethodCallHandler(folders, null);
      });
      d.setMockMethodCallHandler(audio, (call) async {
        actions.add(call.method);
        return switch (call.method) {
          'available' => true,
          'list' => <Object?>[],
          _ => null,
        };
      });
      d.setMockMethodCallHandler(folders, (call) async {
        actions.add(call.method);
        if (unavailable) throw MissingPluginException();
        return call.method == 'chooseFolder' ? chosen : writable;
      });
      await tester.pumpWidget(
        const MaterialApp(home: HaleyGeneratedAudioScreen()),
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
        find.text('Export folder set. Select audio to review a copy.'),
        findsOneWidget,
      );
      expect(
        actions.where((a) => a.toLowerCase().contains('export')).toList(),
        ['hasImageExportFolder', 'hasImageExportFolder'],
      );
      unavailable = true;
      await tester.tap(find.text('Choose export folder'));
      await tester.pumpAndSettle();
      expect(find.text('Folder picker unavailable in this build.'), findsOneWidget);
      expect(actions.where((a) => a == 'prepareExport' || a == 'confirmExport'), isEmpty);
      expect(tester.takeException(), isNull);
    },
    variant: TargetPlatformVariant.only(TargetPlatform.android),
  );
}
