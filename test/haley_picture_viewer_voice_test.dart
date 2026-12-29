import 'dart:typed_data';

import 'package:flutter/foundation.dart' show debugDefaultTargetPlatformOverride;
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:photo_view/photo_view_gallery.dart';
import 'package:private_agent/widgets/haley_card_host.dart';
import 'package:private_agent/widgets/haley_picture_viewer.dart';

import 'support/haley_both_ways.dart';

void main() {
  test('every way of asking the open picture', () {
    const asks = {
      ViewerAct.close: [
        'Exit full screen', 'Exit picture editor', 'Close picture three', 'close it', 'Haley, close the picture please', 'get out of full screen',
        'leave fullscreen mode', 'close the editor', 'close', 'go back', 'back to my cards', "I'm done", 'close the third picture', 'can you exit out of full screen',
      ],
      ViewerAct.card: ['show it as a card', 'make it a card', 'minimize it', 'card view', 'put it back on a card'],
      ViewerAct.zoomIn: ['zoom in', 'zoom in a little more', 'make it bigger', 'zoom in on the picture'],
      ViewerAct.zoomOut: ['zoom out please', 'make the picture smaller', 'zoom out a bit'],
      ViewerAct.right: ['rotate it', 'rotate the picture to the right', 'turn it clockwise'],
      ViewerAct.left: ['rotate left', 'turn the photo to the left'],
      ViewerAct.flip: ['turn it upside down'],
      ViewerAct.reset: ['fit it to the screen', 'show me the whole picture', 'normal size', 'reset the zoom'],
      ViewerAct.next: ['next', 'next picture', 'show me the next one'],
      ViewerAct.previous: ['previous picture', 'go back one', 'go to the previous one'],
      ViewerAct.save: ['save it', 'save this picture to my phone', 'download it', 'save a copy'],
      ViewerAct.share: ['share it', 'share this picture', 'send it'],
      ViewerAct.details: ['show me the details', 'picture info', 'how big is it'],
      ViewerAct.menu: ['more options', 'show the menu', 'what can I do with this picture'],
    };
    asks.forEach((act, said) {
      for (final w in said) {
        expect(viewerAsk(w)?.act, act, reason: w);
      }
    });
    for (final (w, n) in [('show picture two', 2), ('full screen picture 3', 3), ('go to the first one', 1), ('the last picture', -1), ('open the second photo', 2)]) {
      expect(viewerAsk(w)?.act, ViewerAct.page, reason: w);
      expect(viewerAsk(w)?.number, n, reason: w);
    }
  });

  test('other requests pass the picture by', () {
    for (final w in [
      'send a text to Mom', 'close Spotify', 'close all the cards', 'save this phone number', 'next song', 'what time is it', 'share my location with Dana',
      'turn it up', 'turn off the lights', 'go back to sleep in ten minutes', 'make a picture of a dog', 'zoom meeting at five', 'stop listening',
      'rotate my screen', 'organize the cards', 'make it look like a cartoon', 'exit the app', 'send it to Dana',
    ]) {
      expect(viewerAsk(w), isNull, reason: w);
    }
  });

  registerMountedViewerVoiceTest();
}

/// Also used by the register, which needs a real mounted viewer for this row.
void registerMountedViewerVoiceTest() {
  testWidgets('typed and wake zoom reach the same mounted viewer', (t) async {
    // Complete 1x1 RGBA PNG, including the IDAT checksum and IEND.
    final png = Uint8List.fromList(const [
      137, 80, 78, 71, 13, 10, 26, 10, 0, 0, 0, 13, 73, 72, 68, 82, 0, 0, 0, 1, 0, 0, 0, 1, 8, 6, 0, 0, 0, 31, 21, 196, 137, 0, 0, 0, 16, 73, 68, 65, 84, 120, 1, 1, 5, 0, 250, 255, 0, 105, 154, 220, 255, 6, 46, 2, 223, 13, 210, 119, 142, 0, 0, 0, 0, 73, 69, 78, 68, 174, 66, 96, 130,
    ]);
    Future<Object?> say(String w) => HaleyCardHost.handle(MethodCall('words', {'words': w}));
    await t.pumpWidget(MaterialApp(
      home: Builder(builder: (c) => TextButton(onPressed: () => HaleyPictureViewer.open(c, [png, png, png], 2), child: const Text('go'))),
    ));
    await t.tap(find.text('go'));
    await t.pump(const Duration(milliseconds: 400));
    expect(HaleyPictureViewer.showing.value, isTrue);
    expect(await say('picture one'), 'Picture 1.');
    await t.pump();
    await t.pump(const Duration(milliseconds: 400));
    expect(find.text('1 of 3'), findsOneWidget);
    final galleryFinder = find.byType(PhotoViewGallery);
    final gallery = t.widget<PhotoViewGallery>(galleryFinder);
    final scale = gallery.builder!(t.element(galleryFinder), 0).controller!;
    scale.scale = 1;
    expect(HaleyPictureViewer.handleVoice('zoom in'), 'Zooming in.');
    expect(scale.scale, closeTo(1.5, 0.001), reason: 'the screen voice handler changes the mounted viewer');
    scale.scale = 1;
    expect(await say('zoom in'), 'Zooming in.');
    expect(scale.scale, closeTo(1.5, 0.001), reason: 'native wake words change the same mounted viewer');
    scale.scale = 1;
    await t.runAsync(() async {
      final platform = debugDefaultTargetPlatformOverride;
      try {
        final h = await HaleyBothWays.start(t.binding, standIn: false);
        await h.screen('zoom in');
        expect(h.spoken, 'Zooming in.');
      } finally {
        debugDefaultTargetPlatformOverride = platform;
      }
    });
    expect(scale.scale, closeTo(1.5, 0.001), reason: 'typed Haley changes the mounted viewer');
    expect(await say('picture five'), 'There are 3 pictures open.');
    expect(await say('what time is it'), isNull);
    expect(await say('more options'), 'Here are the choices.');
    await t.pump();
    await t.pump(const Duration(milliseconds: 400));
    expect(find.text('Save to device'), findsOneWidget);
    expect(await say('exit full screen'), 'Closed full screen.');
    await t.pump();
    await t.pump(const Duration(milliseconds: 600));
    await t.pump(const Duration(milliseconds: 600));
    expect(find.text('Save to device'), findsNothing);
    expect(HaleyPictureViewer.isOpen, isFalse);
    expect(HaleyPictureViewer.showing.value, isFalse);
    expect(find.text('go'), findsOneWidget);
  });
}
