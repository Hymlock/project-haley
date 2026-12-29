import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:private_agent/services/haley_first_slice.dart';
import 'package:private_agent/services/haley_headless_turn.dart';
import 'package:private_agent/services/haley_media_control.dart';
import 'package:private_agent/services/haley_standard_commands.dart';
import 'package:private_agent/services/haley_volume.dart';

const _asked = [
  ('turn the volume up', 'raise', '', 20), ('volume up', 'raise', '', 20), ('louder', 'raise', '', 20), ('turn it up', 'raise', '', 20),
  ('turn the media volume up a bit', 'raise', 'media', 20), ('turn my volume up', 'raise', '', 20), ('raise the volume by 10 percent', 'raise', '', 10),
  ('crank it up', 'raise', '', 20), ('make it louder', 'raise', '', 20), ('turn the music up a lot', 'raise', 'media', 35), ('turn the volume all the way up', 'raise', '', 100),
  ('turn up the music', 'raise', 'media', 20), ('increase the ringtone volume', 'raise', 'ring', 20), ("it's too quiet", 'raise', '', 20),
  ('turn the volume down', 'lower', '', 20), ('turn the volume down please', 'lower', '', 20), ('quieter', 'lower', '', 20), ('turn down the ringer', 'lower', 'ring', 20),
  ('lower my alarm volume', 'lower', 'alarm', 20), ('bring the sound down by twenty five', 'lower', '', 25), ("it's too loud", 'lower', '', 20),
  ('set the volume to 50 percent', 'set', '', 50), ('volume 50', 'set', '', 50), ('max volume', 'set', '', 100), ('volume to fifty', 'set', '', 50),
  ('set the ring volume to 30', 'set', 'ring', 30), ('turn the volume down to 20', 'set', '', 20), ('half volume', 'set', '', 50), ('set my alarm volume to max', 'set', 'alarm', 100),
  ('turn the music down to 10 percent', 'set', 'media', 10), ('put the volume on full', 'set', '', 100),
  ('mute', 'mute', '', null), ('mute the music', 'mute', 'media', null), ('turn the sound off', 'mute', '', null), ('mute the volume', 'mute', '', null), ('mute it', 'mute', '', null),
  ('unmute', 'unmute', '', null), ('turn the sound back on', 'unmute', '', null), ("what's the ring volume", 'read', 'ring', null),
];

void main() {
  final messenger = TestWidgetsFlutterBinding.ensureInitialized().defaultBinaryMessenger;
  HaleyVolume.settle = Duration.zero;
  const channel = MethodChannel('haley/media');
  late Map<String, int> level;
  late bool stuck, noAccess;
  late String player;
  late List<String> sent;

  setUp(() {
    level = {'': 40, 'media': 40, 'ring': 60, 'alarm': 60, 'notification': 60};
    stuck = noAccess = false;
    player = 'playing';
    sent = [];
    messenger.setMockMethodCallHandler(channel, (c) async {
      final a = (c.arguments as Map?) ?? const {};
      if (c.method == 'volume') {
        final s = '${a['stream'] ?? ''}', n = a['percent'] as int?;
        if (a['action'] == 'read' || stuck) return level[s];
        if (noAccess && s == 'ring') return -3;
        sent.add('${a['action']} $s${n == null ? '' : ' $n'}');
        return level[s] = switch (a['action']) {
          'raise' => level[s]! + n!, 'lower' => level[s]! - n!, 'set' => n!, 'mute' => 0, _ => 40,
        }.clamp(0, 100);
      }
      if (c.method == 'control') {
        sent.add('player ${a['action']}');
        player = a['action'] == 'pause' ? 'paused' : 'playing';
        return {'status': 'OK', 'package': 'p'};
      }
      if (c.method == 'state') {
        return {'status': 'OK', 'sessions': [{'package': 'p', 'app': 'VLC', 'state': player, 'title': 'Private Tape', 'position': 10, 'duration': 90000}]};
      }
      return null;
    });
  });

  test('every ordinary way of saying it is understood', () {
    final bad = <String>[];
    for (final (words, op, stream, percent) in _asked) {
      if (HaleyStandardCommands.volumeAsk(words) != (op: op, stream: stream, percent: percent)) bad.add('$words => ${HaleyStandardCommands.volumeAsk(words)}');
    }
    expect(bad, isEmpty);
  });

  // "Turn it up" was read right and never got there: the audio studio was asked before the volume.
  test('no other skill takes a volume or player request first, on the card or on her screen', () {
    final bad = <String>[];
    for (final card in const [true, false]) {
      final routes = firstSliceAnswerers(withoutScreen: card);
      void first(String words, String owner) {
        final got = routes.where((r) => r.wants(words)).map((r) => r.answerer.name).firstOrNull;
        if (got != owner) bad.add('$words => $got');
      }
      for (final a in _asked) {
        first(a.$1, 'standard_commands');
      }
      for (final words in const ['pause', 'play', 'stop the music', 'resume', 'next song', 'skip this song', 'previous track', 'go back to the previous track', 'play the music', 'pause the video', 'rewind 30 seconds',
        'shuffle', 'turn off shuffle', 'repeat this song', 'turn on repeat', 'like this song', 'thumbs up', 'dislike this song']) {
        first(words, 'media_control');
      }
      for (final words in const ['what are my reminders', 'show my reminders', 'do i have any reminders today', 'whats my next alarm']) {
        first(words, 'standard_commands');
      }
    }
    expect(bad, isEmpty);
  });

  test('what is about something else is left alone', () {
    for (final words in const [
      'mute the call', 'mute the alarm', 'turn on flip to silence', 'turn the brightness up', 'turn up the heat', 'turn down the thermostat', 'set an alarm for 7', 'set the alarm to 7',
      'turn off the alarm', 'turn off the music', 'turn it off', 'play the music', 'turn the tv down', 'open volume settings', 'how loud is it in here', 'make the audio louder in my clip',
      'fifty', 'set it to 50', 'call the phone', 'turn on the phone light', 'volume of a sphere', 'turn on the level', 'what is the sound of a fox', 'turn off my phone', 'read the notification', 'turn it up to eleven hundred',
    ]) {
      expect(HaleyStandardCommands.volumeAsk(words), isNull, reason: words);
    }
  });

  test('a default call volume stays on that stream and never changes media', () async {
    final seen = <String>[];
    var lookups = 0;
    messenger.setMockMethodCallHandler(channel, (c) async {
      if (c.method == 'volumeTarget') {
        lookups++;
        return 'call';
      }
      final args = c.arguments as Map;
      seen.add('${args['action']} ${args['stream']}');
      return 40;
    });
    final shell = <String>[];
    final result = await HaleyVolume.run((op: 'raise', stream: '', percent: 20),
        shell: (command) async {
          shell.add(command);
          return null;
        });
    expect(shell, isEmpty);
    expect(lookups, 1);
    expect(seen, ['read call', 'raise call', 'read call']);
    expect(result, contains('40 percent'));
  });

  test('an explicit media target still uses verified media fallback', () async {
    var volume = 20;
    messenger.setMockMethodCallHandler(channel, (c) async {
      expect(c.method, 'volume');
      expect((c.arguments as Map)['stream'], 'media');
      return volume;
    });
    final result = await HaleyVolume.run((op: 'set', stream: 'media', percent: 80),
        shell: (command) async {
          if (command.contains('--set 8')) volume = 80;
          return 'volume is ${volume ~/ 10} in [0..10]';
        });
    expect(result, 'Volume at 80 percent.');
  });

  test('it says the level the phone reports, and never one it did not reach', () async {
    final c = HaleyStandardCommands(shell: (_) async => null);
    Future<String?> say(String w) async => (await c.answer(w))?.spoken;
    expect(await say('louder'), 'Volume at 60 percent.');
    expect(await say('set the ring volume to 30'), 'Ring volume at 30 percent.');
    expect(await say('mute'), 'Media sound is muted.');
    expect(await say('quieter'), 'Volume is already off.');
    stuck = true;
    expect(await say('set the volume to 90'), 'I asked Android, but it left the volume at 0 percent.');
    stuck = false;
    noAccess = true;
    expect(await say('turn the ringer up'), contains('Do Not Disturb access'));
    messenger.setMockMethodCallHandler(channel, (_) async => null);
    expect(await say('louder'), 'I could not change the volume here.');
  });

  test('locked: volumes and the player work, alone or together, and no title is said', () async {
    final card = HaleyHeadlessTurn(now: () => '9:00 AM', jobs: () async => null, deviceFacts: (m, [a]) async => null, images: (m, [a]) async => null,
        audio: (m, [a]) async => null, announce: (_) {});
    Future<Object?> say(String w) async => (await card.lockedControls(w))?['spoken'];
    expect(await say('turn the volume down'), 'Volume at 20 percent.');
    expect(await say('pause the music'), 'Paused.');
    expect(await say('play some music'), 'Playing.');
    expect(await say('skip this song'), 'Done.');
    expect(await say('turn it up and skip this song'), 'Volume at 40 percent. Done.');
    sent.clear();
    for (final other in ["what's playing", 'play jazz on spotify', 'read my messages', 'turn it up and read my messages', 'open my photos']) {
      expect(await say(other), isNull, reason: other);
    }
    expect(sent, isEmpty);
  });

  test('play carries on with the player that is open, and only then', () async {
    expect(await HaleyMediaControl.carriesOn('play the music'), true);
    expect(await HaleyMediaControl.carriesOn('play jazz on spotify'), false);
    messenger.setMockMethodCallHandler(channel, (_) async => {'status': 'OK', 'sessions': [{'package': 'g', 'app': 'Google', 'state': 'stopped', 'idle': true}]});
    expect(await HaleyMediaControl.carriesOn('play the music'), false);
  });

  test("the player's own buttons: pressed, already so, or not offered, and never more than that", () async {
    final md = HaleyMediaControl(settle: Duration.zero);
    var reply = <String, Object>{'status': 'OK', 'app': 'VLC', 'label': 'Shuffle'};
    final asked = <Object?>[];
    messenger.setMockMethodCallHandler(channel, (c) async {
      asked.add(c.arguments);
      return reply;
    });
    Future<String?> say(String w) async => (await md.answer(w))?.spoken;
    expect(await say('shuffle my music'), 'I sent Shuffle to VLC. The player hasn’t confirmed the change.');
    reply = {'status': 'ALREADY', 'app': 'VLC'};
    expect(await say('turn off repeat'), 'Repeat is already off in VLC.');
    expect(await say('like this song'), 'It is already liked in VLC.');
    reply = {'status': 'UNSUPPORTED', 'app': 'VLC'};
    expect(await say('thumbs down'), 'VLC does not offer dislike to other apps.');
    expect(asked, [{'name': 'shuffle', 'on': true}, {'name': 'repeat', 'on': false}, {'name': 'like', 'on': true}, {'name': 'dislike', 'on': true}]);
  });
}
