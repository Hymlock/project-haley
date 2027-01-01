import 'dart:io';
import 'dart:typed_data';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:private_agent/app.dart';
import 'package:private_agent/services/haley_picture_board.dart';
import 'package:private_agent/widgets/haley_picture_board_overlay.dart';
import 'package:private_agent/widgets/haley_picture_viewer.dart';

/// Picture information is never cut off (owner, Dec 18, and again Dec 30: "the picture
/// information options are cut off and truncated"). Guards both the description limits and the
/// card layout, at the RedMagic's screen size and with large text.
void main() {
  final png = Uint8List.fromList(const [
    0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A, 0x00, 0x00, 0x00, 0x0D, 0x49, 0x48, 0x44, 0x52, //
    0x00, 0x00, 0x00, 0x01, 0x00, 0x00, 0x00, 0x01, 0x08, 0x06, 0x00, 0x00, 0x00, 0x1F, 0x15, 0xC4,
    0x89, 0x00, 0x00, 0x00, 0x0D, 0x49, 0x44, 0x41, 0x54, 0x78, 0x9C, 0x63, 0xF8, 0xCF, 0xC0, 0xF0,
    0x1F, 0x00, 0x05, 0x00, 0x01, 0xFF, 0x89, 0x99, 0x3D, 0x1D, 0x00, 0x00, 0x00, 0x00, 0x49, 0x45,
    0x4E, 0x44, 0xAE, 0x42, 0x60, 0x82,
  ]);
  const long = 'A red fox curled up asleep in fresh snow beside a frozen pond at sunset, with pine trees behind it';

  // RedMagic: 1216 × 2688 pixels at 3×, so about 405 × 896 on screen.
  Future<HaleyPictureBoard> layer(WidgetTester tester, {double text = 1}) async {
    tester.view.physicalSize = const Size(1216, 2688);
    tester.view.devicePixelRatio = 3;
    addTearDown(tester.view.reset);
    final board = HaleyPictureBoard(recent: (_) async => const [], keep: (_, _) async => true);
    addTearDown(() {
      HaleyPictureActions.tableItems = null;
      HaleyPictureActions.tableTail = null;
      HaleyPictureActions.allCards = null;
    });
    board.add([(bytes: png, label: long)]);
    await tester.pumpWidget(MaterialApp(
      navigatorKey: PrivateAgentApp.navigatorKey,
      theme: ThemeData.dark(useMaterial3: true),
      builder: (c, child) => MediaQuery(data: MediaQuery.of(c).copyWith(textScaler: TextScaler.linear(text)), child: child!),
      home: Material(type: MaterialType.transparency, child: HaleyPictureBoardOverlay(board: board, attach: false)),
    ));
    await tester.pumpAndSettle();
    return board;
  }

  for (final text in [1.0, 1.6]) {
    testWidgets('a long picture name wraps to two lines on its card, text size $text', (tester) async {
      final board = await layer(tester, text: text);
      final title = tester.widget<Text>(find.byKey(ValueKey('card-title-${board.inOrder.single.id}')));
      expect(title.data, long, reason: 'the whole name is given to the card');
      expect(title.maxLines, greaterThanOrEqualTo(2));
      expect(tester.takeException(), isNull, reason: 'nothing runs off the card');
    });
  }

  testWidgets('opened, the picture shows its whole name', (tester) async {
    final board = await layer(tester, text: 1.6);
    await tester.tap(find.byKey(ValueKey('card-title-${board.inOrder.single.id}')));
    await tester.pumpAndSettle();
    final shown = tester.widget<Text>(find.byKey(const ValueKey('viewer-title')));
    expect(shown.data, long);
    expect(shown.maxLines, isNull, reason: 'it wraps, never "…"');
    expect(tester.takeException(), isNull);
  });

  testWidgets('with large text every option of an open picture is whole: its buttons, its menu, Details', (tester) async {
    final board = await layer(tester, text: 1.6);
    await tester.tap(find.byKey(ValueKey('card-title-${board.inOrder.single.id}')));
    await tester.pumpAndSettle();
    expect(tester.takeException(), isNull, reason: 'the buttons under the picture fit or wrap');
    for (final label in ['Zoom in', 'Zoom out', 'Rotate', 'Save', 'Share', 'More']) {
      expect(find.descendant(of: find.byKey(const ValueKey('viewer-actions')), matching: find.text(label)), findsOneWidget);
    }
    await tester.tap(find.text('More'));
    await tester.pumpAndSettle();
    expect(find.textContaining(long), findsWidgets, reason: 'the menu names the picture in full');
    await tester.ensureVisible(find.text('Details'));
    await tester.pumpAndSettle();
    // Reading the picture's size decodes it for real.
    await tester.runAsync(() async {
      await tester.tap(find.text('Details'));
      await Future<void>.delayed(const Duration(milliseconds: 300));
    });
    await tester.pumpAndSettle();
    expect(find.text('Picture details'), findsOneWidget);
    expect(find.textContaining(long), findsWidgets, reason: 'Details names it in full');
    expect(tester.takeException(), isNull);
  });

  testWidgets('Open full screen from the hold menu keeps the whole name, and so does its Details', (tester) async {
    final board = await layer(tester, text: 1.6);
    await tester.longPress(find.byKey(ValueKey('card-title-${board.inOrder.single.id}')));
    await tester.pumpAndSettle();
    await tester.ensureVisible(find.text('Open full screen'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Open full screen'));
    await tester.pumpAndSettle();
    expect(tester.widget<Text>(find.byKey(const ValueKey('viewer-title'))).data, contains(long));
    expect(tester.takeException(), isNull);
  });

  test('Details names the picture in full, and says Haley made it only when she did', () {
    final camera = HaleyPictureActions.facts(long, 4000, 3000, png: false, kb: '812', made: false);
    expect(camera, startsWith(long));
    expect(camera, isNot(contains('Made by Haley')));
    expect(HaleyPictureActions.facts(long, 1024, 1024, png: true, kb: '900', made: true), contains('Made by Haley'));
  });

  group('the description limits stay off', () {
    String read(String path) => File(path).readAsStringSync();

    test('online picture answers ask for at least 1024 tokens', () {
      expect(read('lib/services/haley_vision_provider.dart'), contains("'max_tokens': settings.maxTokens.clamp(1024, 4096)"));
    });

    test('the on-phone picture model writes up to 16 KB and 1024 tokens', () {
      final h = read('android/native-chat/vision_output.h');
      final bytes = int.parse(RegExp(r'vision_bytes = (\d+);').firstMatch(h)![1]!);
      final tokens = int.parse(RegExp(r'std::clamp\(context - past, 0, (\d+)\)').firstMatch(h)![1]!);
      expect(bytes, greaterThanOrEqualTo(16384));
      expect(tokens, greaterThanOrEqualTo(1024));
    });

    test('screen and picture prompts never ask for a short answer', () {
      for (final f in [
        'android/app/src/main/java/com/local/haley/agent/HaleyScreenVision.java',
        'android/app/src/main/java/com/local/haley/agent/LocalVision.java',
        'lib/services/haley_screenshot.dart',
        'lib/services/haley_vision_provider.dart',
        'lib/services/haley_circle.dart',
      ]) {
        expect(read(f), isNot(matches(RegExp(r'two short sentences|Answer briefly|in one sentence', caseSensitive: false))), reason: f);
      }
      final screen = read('android/app/src/main/java/com/local/haley/agent/HaleyScreenVision.java');
      expect(int.parse(RegExp(r"lastIndexOf\(' ', (\d+)\)").firstMatch(screen)![1]!), greaterThanOrEqualTo(3500));
    });

    test('the wake card keeps a picture\'s whole name: two lines small, all of it large, all of it in Details', () {
      final card = read('android/app/src/main/java/com/local/haley/agent/HaleyAssistantSessionService.java');
      expect(card, contains('title.setMaxLines(TITLE_LINES);'));
      expect(card, contains('int lines = toX - fromX > small ? Integer.MAX_VALUE : TITLE_LINES;'),
          reason: 'every width change (tap, reset, Organize, undo) shows the whole name on a large card');
      expect(card, isNot(contains('if (t.length() > 42)')));
      expect(card, isNot(matches(RegExp(r'label\.length\(\) > \d+ \? .*label\.substring|description\.length\(\) > \d+ \? description\.substring'))));
      expect(card, contains('text.setText(pictureFacts(title,'));
      expect(card, isNot(contains('"Made on this phone by Haley. Also kept in Generated images."')),
          reason: 'online-made pictures are in the same library');
      expect(card, isNot(contains('Made on this phone by Haley')), reason: 'online-made sounds share the audio library too');
    });
  });
}
