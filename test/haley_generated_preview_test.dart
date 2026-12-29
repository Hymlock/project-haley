import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:private_agent/screens/settings/haley_generated_audio_screen.dart';

void main() {
  testWidgets('late preview cannot replace the current receipt or stop another clip', (tester) async {
    const channel = MethodChannel('com.local.haley/generated_audio');
    final bus = TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
    final a = Completer<bool>();
    final b = Completer<bool>();
    var state = 'PLAYING';
    final starts = <String, String>{};
    final queried = <String>[];
    final stopped = <Object?>[];
    bus.setMockMethodCallHandler(channel, (call) async {
      switch (call.method) {
        case 'available': return true;
        case 'list': return [
          {'id': 'a', 'version': 'v1', 'label': 'First clip'},
          {'id': 'b', 'version': 'v2', 'label': 'Second clip'},
        ];
        case 'play':
          final args = (call.arguments as Map).cast<String, String>();
          starts[args['id']!] = args['request']!;
          expect(args['version'], args['id'] == 'a' ? 'v1' : 'v2');
          return args['id'] == 'a' ? a.future : b.future;
        case 'previewStatus':
          queried.add(call.arguments as String);
          return state;
        case 'stopPlayback':
          stopped.add(call.arguments);
          return null;
      }
      return null;
    });
    addTearDown(() => bus.setMockMethodCallHandler(channel, null));
    await tester.pumpWidget(const MaterialApp(home: HaleyGeneratedAudioScreen()));
    await tester.pumpAndSettle();
    await tester.tap(find.text('1. First clip'));
    await tester.pump();
    await tester.tap(find.text('2. Second clip'));
    await tester.pump();
    expect(starts['a'], isNot(starts['b']));
    b.complete(true);
    await tester.pump();
    expect(find.text('Playing preview.'), findsOneWidget);
    a.complete(false);
    await tester.pump();
    expect(queried, [starts['b']]);
    expect(find.text('Playing preview.'), findsOneWidget);
    state = 'FINISHED';
    await tester.pump(const Duration(milliseconds: 350));
    await tester.pump();
    expect(find.text('Preview finished.'), findsOneWidget);
    expect(find.text('Stop preview'), findsNothing);
    expect(stopped, isEmpty);
    await tester.tap(find.text('2. Second clip'));
    await tester.pump();
    state = 'PLAYING';
    // This request may already have observed FINISHED; restart while PLAYING.
    await tester.tap(find.text('2. Second clip'));
    await tester.pump();
    await tester.tap(find.text('Stop preview'));
    await tester.pump();
    expect(stopped.single, starts['b']);
    expect(find.text('Preview stop requested.'), findsOneWidget);
  }, variant: TargetPlatformVariant.only(TargetPlatform.android));
}
