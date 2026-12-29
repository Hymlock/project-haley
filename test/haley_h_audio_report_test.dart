import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:private_agent/services/haley_headless_turn.dart';
import 'package:private_agent/services/sound_radar_service.dart';
import 'package:shared_preferences/shared_preferences.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  test('only audio orders reach the audio operation', () {
    expect(
      AcousticRequest.fromWords('Hey Haley, identify this song.'),
      AcousticRequest.song,
    );
    expect(
      AcousticRequest.fromWords('Could you please scan ambient sound?'),
      AcousticRequest.room,
    );
    expect(
      AcousticRequest.fromWords('start sound radar'),
      AcousticRequest.room,
    );
    expect(
      AcousticRequest.fromWords('write down "listen to the room"'),
      isNull,
    );
    expect(AcousticRequest.fromWords('Explain what sound radar is'), isNull);
  });

  test(
    'a missing level is not quiet; level alone never identifies a sound',
    () async {
      expect(
        await AcousticRequest.room.report(recentLevel: () => null),
        contains('recent microphone level'),
      );
      expect(
        await AcousticRequest.room.report(recentLevel: () => 52),
        allOf(
          contains('signal was high'),
          contains('cannot tell what made it'),
        ),
      );
      final opinion = await AcousticRequest.song.report(
        phonePlayer: () async => 'Playing Test Track in Test Player.',
        recentLevel: () => throw StateError('does not identify music by level'),
      );
      expect(opinion, contains("can't identify music from room audio"));
      expect(opinion, contains('Test Track'));
    },
  );

  test(
    'the wake card measures the room with the phone\'s own meter, and not while locked',
    () async {
      SharedPreferences.setMockInitialValues({});
      final old = HaleyHeadlessTurn.cardUnlocked;
      addTearDown(() => HaleyHeadlessTurn.cardUnlocked = old);
      final asked = <Object?>[];
      final messenger = TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
      const facts = MethodChannel('com.local.haley/device_facts');
      messenger.setMockMethodCallHandler(facts, (c) async {
        asked.add(c.arguments);
        return c.arguments == 'how loud is it in here' ? 'It is about 42 decibels, quiet.' : null;
      });
      addTearDown(() => messenger.setMockMethodCallHandler(facts, null));
      HaleyHeadlessTurn.cardUnlocked = false;
      final card = HaleyHeadlessTurn();
      final locked = await card.run('scan ambient sound');
      expect(locked['spoken'], contains('Unlock your phone'));
      expect(locked['launch'], isNull);
      expect(asked, isNot(contains('how loud is it in here')));
      HaleyHeadlessTurn.cardUnlocked = true;
      final open = await card.run('scan ambient sound');
      expect(open['spoken'], contains('42 decibels'));
      expect(open['launch'], isNull);
    },
  );
}
