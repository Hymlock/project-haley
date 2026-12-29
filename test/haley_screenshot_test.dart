import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:private_agent/services/haley_screenshot.dart';
import 'package:private_agent/services/haley_skill_book.dart';

void main() {
  test('parses screenshot requests and chains', () {
    expect(HaleyScreenshot.parse('take a screenshot')!.take, isTrue);
    expect(HaleyScreenshot.parse('Hey Haley, screenshot this.')!.take, isTrue);
    expect(HaleyScreenshot.parse('take a screen shot please')!.take, isTrue);
    final s = HaleyScreenshot.parse('screenshot this and send it to Sam')!;
    expect((s.follow, s.to), (ShotFollow.share, 'sam'));
    expect(HaleyScreenshot.parse('take a screenshot and read it to me')!.follow, ShotFollow.read);
    expect(HaleyScreenshot.parse('take a screenshot and tell me what it says')!.follow, ShotFollow.read);
    expect(HaleyScreenshot.parse('take a screenshot and describe it')!.follow, ShotFollow.describe);
    final a = HaleyScreenshot.parse("what's in this screenshot")!;
    expect((a.take, a.follow), (false, ShotFollow.describe));
    expect(HaleyScreenshot.parse('share the screenshot')!.follow, ShotFollow.share);
    expect(HaleyScreenshot.parse('take a picture'), isNull);
    expect(HaleyScreenshot.parse('screenshots are great because they are fast'), isNull);
    expect(HaleySkillBook.match('take a screenshot')?.id, 'phone.screenshot');
    expect(HaleySkillBook.match('take a photo')?.id, 'phone.camera_shot');
  });

  test('"send it to Sam" from the card goes through her own texting, for someone she knows', () async {
    final asked = <String>[];
    var shared = 0;
    final shot = HaleyScreenshot(
      capture: () async => Uint8List.fromList([1]),
      screenText: () async => '',
      keep: (b, l) async => true,
      share: (b, t) async { shared++; return true; },
      send: (r) async { asked.add(r); return r.endsWith('sam') ? 'Send this picture to Sam? Say yes.' : null; },
    );
    expect((await shot.answer('screenshot this and send it to Sam'))!.spoken, endsWith('Send this picture to Sam? Say yes.'));
    expect(asked, ['send this picture to sam']);
    expect(shared, 0);
    expect((await shot.answer('screenshot this and send it to the printer'))!.spoken, contains('in the share sheet'));
    expect(shared, 1);
  });

  test('describing it looks at the picture, then the words, and is plain when it has neither', () async {
    String? seen = 'A photo of a dog on a beach.';
    Uint8List? given;
    var words = '';
    final shot = HaleyScreenshot(
      capture: () async => Uint8List.fromList([7]),
      screenText: () async => words,
      keep: (b, l) async => true,
      summarize: (t) async => 'A mail inbox.',
      look: (b) async { given = b; return seen; },
    );
    expect((await shot.answer('take a screenshot and describe it'))!.spoken, endsWith('A photo of a dog on a beach.'));
    expect(given, [7]);
    seen = null;
    expect((await shot.answer('take a screenshot and describe it'))!.spoken, contains('vision model'));
    words = 'Inbox';
    expect((await shot.answer('take a screenshot and describe it'))!.spoken, endsWith('A mail inbox.'));
  });

  test('takes, keeps, shares and reads', () async {
    final kept = <String>[];
    var shared = 0;
    var bytes = Uint8List.fromList([1, 2, 3]) as Uint8List?;
    final shot = HaleyScreenshot(
      capture: () async => bytes,
      screenText: () async => 'Inbox. 3 new messages',
      keep: (b, l) async { kept.add(l); return true; },
      share: (b, t) async { shared++; return true; },
      summarize: (t) async => 'A mail inbox.',
      look: (b) async => null,
      clock: () => DateTime(2026, 12, 6, 14, 5),
    );
    expect((await shot.answer('take a screenshot'))!.spoken, contains('kept in your Haley pictures'));
    expect(kept, ['Screenshot 2:05 PM']);
    expect((await shot.answer('read the screenshot'))!.spoken, 'It says: Inbox. 3 new messages');
    expect((await shot.answer('what is on this screenshot'))!.spoken, 'A mail inbox.');
    expect((await shot.answer('screenshot this and send it to Sam'))!.spoken, contains('Pick Sam in the share sheet'));
    expect(shared, 1);
    bytes = null;
    expect((await shot.answer('take a screenshot'))!.spoken, contains('Screen Control'));
  });
}
