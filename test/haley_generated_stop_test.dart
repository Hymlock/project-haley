import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:private_agent/screens/settings/haley_generated_audio_screen.dart';
import 'package:private_agent/screens/settings/haley_generated_images_screen.dart';

void main() {
  for (final kind in ['audio', 'images']) {
    testWidgets('$kind holds Stop pending until the maker returns', (tester) async {
      SharedPreferences.setMockInitialValues({});
      final artifact = Completer<Map<Object?, Object?>?>();
      bool Function()? cancelRequested;
      Future<Map<Object?, Object?>?> make(
        String kind, Future<Map<Object?, Object?>?> Function() work, {
        bool Function()? cancelled, Future<void> Function()? stop,
      }) {
        cancelRequested = cancelled;
        return artifact.future;
      }
      final screen = kind == 'audio'
          ? HaleyGeneratedAudioScreen(maker: make)
          : HaleyGeneratedImagesScreen(maker: make);
      final bus = TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
      final channel = MethodChannel('com.local.haley/generated_$kind');
      addTearDown(() => bus.setMockMethodCallHandler(channel, null));
      bus.setMockMethodCallHandler(const MethodChannel('haley/models'), (call) async => null);
      addTearDown(() => bus.setMockMethodCallHandler(const MethodChannel('haley/models'), null));
      bus.setMockMethodCallHandler(channel, (call) async => switch(call.method) {
        'available' => true,
        'list' => <Object?>[],
        _ => null,
      });
      await tester.pumpWidget(MaterialApp(home: screen));
      await tester.pumpAndSettle();
      await tester.enterText(find.byType(TextField).first, 'synthetic test');
      final generateLabel = kind == 'audio' ? 'Generate audio' : 'Generate offline';
      await tester.tap(find.text(generateLabel));
      await tester.pumpAndSettle();
      expect(cancelRequested?.call(), false);
      await tester.tap(find.text('Cancel request'));
      await tester.pump();
      expect(find.text('Stop requested. Waiting for the job to end.'), findsOneWidget);
      expect(cancelRequested?.call(), true);
      final button = find.ancestor(of: find.text('Stop requested'), matching: find.byType(FilledButton));
      expect(tester.widget<FilledButton>(button).onPressed, isNull);
      artifact.complete(kind == 'audio' ? {'id': 'fixture', 'version': 'v1'} : null);
      await tester.pumpAndSettle();
      expect(find.text(kind == 'audio' ? 'The audio finished before it could stop.'
          : 'The request ended without a new image.'), findsOneWidget);
      expect(find.text(generateLabel), findsOneWidget);
    }, variant: TargetPlatformVariant.only(TargetPlatform.android));
  }
}
