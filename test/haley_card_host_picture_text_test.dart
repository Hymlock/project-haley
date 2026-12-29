// The wake panel's own words path (haley/card_host "words"): reading the text in the picture
// card in front uses the on-phone text reader, never the picture model or an online review.
// Found on a 32-bit build, Dec 27: it answered "needs a 64-bit Haley build".
import 'dart:async';

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:private_agent/services/haley_document_tools.dart';
import 'package:private_agent/services/haley_headless_turn.dart';
import 'package:private_agent/services/haley_pictures.dart';
import 'package:private_agent/widgets/haley_card_host.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  final messenger = TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
  const document = MethodChannel('haley/document');
  const vision = MethodChannel('com.local.haley/vision');
  final selected = Uint8List.fromList([5, 3, 7, 1]);
  final other = Uint8List.fromList([4, 4, 4, 4]);
  var reads = <Uint8List>[];
  var visionCalls = 0;
  Completer<Map<String, Object?>>? hold;

  Future<Object?> words(String said) => HaleyCardHost.handle(MethodCall('words', {'words': said}));

  setUp(() {
    reads = [];
    visionCalls = 0;
    hold = null;
    HaleyHeadlessTurn.cardUnlocked = true;
    haleyPictureBoard.closeAll();
    haleyPictureBoard.add([(bytes: other, label: 'Other fixture'), (bytes: selected, label: 'Selected fixture')]);
    messenger.setMockMethodCallHandler(document, (call) async {
      if (call.method != 'readPictureText') return null;
      reads.add((call.arguments as Map)['bytes'] as Uint8List);
      final wait = hold;
      if (wait != null) return wait.future;
      return {'status': 'OK', 'text': 'OPEN 9 TO 5'};
    });
    messenger.setMockMethodCallHandler(vision, (call) async {
      visionCalls++;
      return call.method == 'available' ? 'The local picture reader needs a 64-bit Haley build.' : 'vision answer';
    });
  });

  tearDown(() {
    messenger.setMockMethodCallHandler(document, null);
    messenger.setMockMethodCallHandler(vision, null);
    haleyPictureBoard.closeAll();
    HaleyHeadlessTurn.cardUnlocked = false;
  });

  test('read the text in this picture reads the selected card with the text reader only', () async {
    for (final said in ['read the text in this picture', 'what does this say', 'read the words on this sign']) {
      expect(await words(said), 'OPEN 9 TO 5', reason: said);
    }
    expect(reads, hasLength(3));
    expect(reads.every((b) => identical(b, selected) || b.toString() == selected.toString()), isTrue);
    expect(visionCalls, 0, reason: 'no picture model and no online review for a text read');
  });

  test('a locked phone is told to unlock and nothing is read', () async {
    HaleyHeadlessTurn.cardUnlocked = false;
    expect(await words('read the text in this picture'), contains('Unlock'));
    expect(reads, isEmpty);
    expect(visionCalls, 0);
  });

  test('closing or changing the card, or locking, during the read hides the late words', () async {
    for (final change in <void Function()>[
      () => haleyPictureBoard.closeAll(),
      () => haleyPictureBoard.add([(bytes: Uint8List.fromList([9, 9]), label: 'New fixture')]),
      () => HaleyHeadlessTurn.cardUnlocked = false,
      // Locked and unlocked again before the reader answers: the same card, a new lock epoch.
      () => HaleyHeadlessTurn.lockedForTest(),
      // The panel session ended and a new one opened on the same card.
      () => HaleyDocumentTools.endSession(),
    ]) {
      haleyPictureBoard.closeAll();
      haleyPictureBoard.add([(bytes: selected, label: 'Selected fixture')]);
      HaleyHeadlessTurn.cardUnlocked = true;
      hold = Completer();
      final pending = words('read the text in this picture');
      await Future<void>.delayed(Duration.zero);
      change();
      hold!.complete({'status': 'OK', 'text': 'Late private words'});
      final said = await pending;
      expect(said, isNot(contains('Late private words')));
    }
    expect(visionCalls, 0);
  });

  test('no picture card in front: asked to choose one, nothing read, no picture model', () async {
    haleyPictureBoard.closeAll();
    expect(await words('read the text in this picture'), contains('Choose a picture'));
    expect(reads, isEmpty);
    expect(visionCalls, 0);
  });
}
