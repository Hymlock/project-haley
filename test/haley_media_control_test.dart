import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:private_agent/services/haley_media_control.dart';
import 'package:private_agent/services/haley_skill_book.dart';

/// A pretend player behind the real haley/media method calls: it changes state the way a
/// real app's media session would, or refuses to, so the confirmation logic is exercised.
class FakePlayer {
  String status = 'OK';
  String state = 'playing';
  int index = 0;
  int position = 60000;
  bool obeys = true;
  bool hasSession = true;
  final titles = ['Song A', 'Song B', 'Song C'];
  final calls = <MethodCall>[];

  // Pretend installed apps and a second app's player, for "open <app> and play".
  List<Map<String, Object?>> installed = [
    {'package': 'com.audible.application', 'label': 'Audible'},
  ];
  String launch = 'OK';
  String? audible; // null: no player yet; else its state
  int audibleAfterStates = 0; // its player appears after this many state reads
  int audibleSessions = 1;
  String playStatus = 'OK';
  bool audibleObeys = true;
  bool loseAccessAfterLaunch = false;
  bool launched = false;
  bool searchObeys = true;
  bool keyStarts = false;
  void Function()? onState;
  int stateReads = 0;

  Map<String, Object?> book() => {
        'package': 'com.audible.application', 'app': 'Audible', 'state': audible,
        'title': 'Dune', 'artist': 'Frank Herbert', 'position': 1000, 'duration': 900000,
      };

  Map<String, Object?> session() => {
        'package': 'com.pandora.android', 'app': 'Pandora', 'state': state,
        'title': titles[index], 'artist': 'Band', 'position': position, 'duration': 240000,
      };

  Future<Object?> handle(MethodCall c) async {
    calls.add(c);
    // The media key needs no access: it only reports whether sound plays.
    if (c.method == 'mediaKey') {
      final before = state == 'playing';
      final act = (c.arguments as Map)['action'];
      if (act == 'pause') state = 'paused';
      if (act == 'play' && keyStarts) state = 'playing';
      return {'status': 'OK', 'before': before, 'active': state == 'playing'};
    }
    if (status != 'OK') return {'status': status};
    final a = (c.arguments as Map?) ?? const {};
    switch (c.method) {
      case 'state':
        stateReads++;
        onState?.call();
        if (launched && loseAccessAfterLaunch) return {'status': 'NEEDS_ACCESS', 'sessions': []};
        if (launched && audible == null && stateReads > audibleAfterStates && audibleAfterStates > 0) audible = 'paused';
        return {
          'status': 'OK',
          'sessions': [
            if (hasSession) session(),
            if (audible != null) for (var i = 0; i < audibleSessions; i++) book(),
          ]
        };
      case 'appsNamed':
        final want = '${a['app']}'.toLowerCase();
        return {'apps': [for (final i in installed) if ('${i['label']}'.toLowerCase().startsWith(want)) i]};
      case 'launch':
        if (launch == 'OK') launched = true;
        return {'status': launch, 'package': a['package']};
      case 'control':
        if (a['package'] == 'com.audible.application') {
          if (playStatus == 'OK' && audibleObeys) audible = 'playing';
          return {'status': playStatus, 'package': a['package']};
        }
        if (!hasSession) return {'status': 'NO_SESSION'};
        if (obeys) {
          switch (a['action']) {
            case 'play': state = 'playing';
            case 'pause': state = 'paused';
            case 'next': index = (index + 1) % 3; position = 0;
            case 'previous': index = (index + 2) % 3; position = 0;
            case 'replay': position = 0;
            case 'seek_by': position += a['ms'] as int;
          }
        }
        return {'status': 'OK', 'package': 'com.pandora.android'};
      case 'queue':
        return {'status': 'OK', 'package': 'com.pandora.android', 'items': [for (final (i, t) in titles.indexed) {'id': 100 + i, 'title': t}]};
      case 'playQueueItem':
        index = (a['id'] as int) - 100;
        state = 'playing';
        return {'status': 'OK', 'package': 'com.pandora.android'};
      case 'playFromSearch':
        if (a['package'] == 'org.videolan.vlc') return {'status': 'NO_APP'};
        if (searchObeys) {
          titles[0] = 'Rock Radio';
          index = 0;
        }
        state = 'playing';
        return {'status': 'OK', 'package': 'com.pandora.android'};
    }
    return null;
  }
}

void main() {
  test('repeat this track and repeat the queue are distinct requested modes', () {
    expect(HaleyMediaControl.parse('repeat this song')?.query, 'repeat_one');
    expect(HaleyMediaControl.parse('put the track on loop')?.query, 'repeat_one');
    expect(HaleyMediaControl.parse('repeat the album')?.query, 'repeat_all');
    expect(HaleyMediaControl.parse('turn repeat off')?.query, 'repeat');
    expect(HaleyMediaControl.parse('stop repeating this song')?.track, 0);
  });

  TestWidgetsFlutterBinding.ensureInitialized();
  const channel = MethodChannel('test/media');
  late FakePlayer player;

  setUp(() {
    player = FakePlayer();
    HaleyMediaControl.budget = const Duration(milliseconds: 200);
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger.setMockMethodCallHandler(channel, player.handle);
  });

  Future<String?> say(String t) async =>
      (await HaleyMediaControl(channel: channel, settle: Duration.zero).answer(t))?.spoken;

  test('parses the everyday media phrases and leaves the rest alone', () {
    MediaAsk? p(String t) => HaleyMediaControl.parse(t);
    expect(p('Hey Haley, pause the music')?.action, 'pause');
    expect(p('stop playing')?.action, 'pause');
    expect(p('quit playing music')?.action, 'pause');
    expect(p('pause the music in VLC')?.app, 'vlc');
    expect(p('skip this song')?.action, 'next');
    expect(p('go back a track')?.action, 'previous');
    expect(p('start it over')?.action, 'replay');
    expect(p('rewind 30 seconds')?.ms, -30000);
    expect(p('skip ahead two minutes')?.ms, 120000);
    expect(p('what song is this')?.action, 'now');
    expect(p('play track 5')?.track, 5);
    final s = p('play my rock station on Pandora')!;
    expect((s.action, s.query, s.app), ('search', 'rock station', 'pandora'));
    expect(p('play jazz in vlc')?.app, 'vlc');
    for (final t in ['go back', 'next', 'stop', 'play a sound of rain', 'open pandora', 'tell me about music', 'set a timer for 5 minutes']) {
      expect(p(t), isNull, reason: t);
    }
  });

  test('controls are confirmed from the player state', () async {
    expect(await say('pause the music'), 'Paused.');
    expect(player.state, 'paused');
    expect(await say('resume'), 'Playing Song A by Band.');
    expect(await say('next song'), 'Now playing Song B by Band.');
    expect(await say('previous song'), 'Now playing Song A by Band.');
    player.position = 90000;
    expect(await say('rewind 30 seconds'), 'Went back 30 seconds.');
    expect(await say('start over'), 'From the top.');
    expect(await say('whats playing'), 'Playing Song A by Band, in Pandora.');
  });

  test('a named pause never falls back to another app or to global media keys', () async {
    final messenger = TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
    final namedCalls = <MethodCall>[];
    messenger.setMockMethodCallHandler(channel, (call) async {
      if (call.method == 'control') {
        namedCalls.add(call);
        expect((call.arguments as Map)['package'], 'org.videolan.vlc');
        return {'status': 'NO_SESSION'};
      }
      return player.handle(call);
    });
    expect(await say('pause the music in VLC'), contains('VLC has not offered a player'));
    expect(await say('pause the music in an unidentified player'), contains('left the current playback alone'));
    expect(namedCalls, hasLength(1));
    player.status = 'NEEDS_ACCESS';
    messenger.setMockMethodCallHandler(channel, player.handle);
    expect(await say('pause the music in VLC'), contains('notification access'));
    expect(player.calls.where((c) => c.method == 'mediaKey'), isEmpty);
    expect(player.state, 'playing');
  });

  test('a failed state lookup is not reported as silence', () async {
    player.status = 'ERROR';
    expect(await say('whats playing'), 'I could not read the player state.');
  });

  test('never claims success the player does not show', () async {
    player.obeys = false;
    expect(await say('pause'), contains('has not changed yet'));
    expect(await say('skip this song'), contains('has not changed yet'));
  });

  test('queue and search inside the app', () async {
    expect(await say('play track 3'), 'Playing track 3, Song C.');
    expect(await say('play track 9'), 'The list only has 3 tracks.');
    expect(await say('play my rock station on pandora'), 'Playing Rock Radio by Band on Pandora.');
    expect(await say('play jazz in vlc'), 'VLC is not installed.');
  });

  test('says what is missing: access, or nothing playing', () async {
    player.hasSession = false;
    expect(await say('pause the music'), 'Nothing is playing right now.');
    expect(await say('what song is this'), 'Nothing is playing right now.');
    player.status = 'NEEDS_ACCESS';
    expect(await say('next song'), startsWith('I pressed next.'));
    expect(await say('what song is this'), contains('notification access'));
    // Without access the media key still works, and only what is heard is said.
    player.keyStarts = true;
    expect(await say('play some music'), startsWith('Playing.'));
    expect(await say('pause the music'), 'Paused.');
    player.keyStarts = false;
    expect(await say('play some music'), contains('nothing started'));
  });

  test('skill book entries', () {
    for (final (t, id) in [
      ('pause the music', 'phone.media_control'), ('go back a track', 'phone.media_control'),
      ('rewind 30 seconds', 'phone.media_control'), ('play my rock station on Pandora', 'phone.media_in_app'),
      ('play track 5', 'phone.media_in_app'), ('play jazz in VLC', 'phone.media_in_app'),
    ]) {
      expect(HaleySkillBook.match(t)?.id, id, reason: t);
    }
  });

  test('open an app and play goes to that app, any app by name', () {
    for (final (said, app) in [
      ('open Audible and play my book', 'audible'),
      ('open audible and play my audiobook', 'audible'),
      ('start spotify and play', 'spotify'),
      ('launch pocket casts and resume my podcast', 'pocket casts'),
      ('play my audiobook on audible', 'audible'),
      ('resume my book in the libby app', 'libby'),
    ]) {
      final ask = HaleyMediaControl.parse(said);
      expect(ask?.action, 'open_play', reason: said);
      expect(ask?.app, app, reason: said);
    }
    final named = HaleyMediaControl.parse('open audible and play dune');
    expect(named?.action, 'search');
    expect(named?.query, 'dune');
    expect(HaleyMediaControl.parse('open the camera and take a picture'), isNull);
  });

  group('open an app and play (pretend player)', () {
    List<String> sent(String method) => [for (final c in player.calls) if (c.method == method) '${(c.arguments as Map?)?['action'] ?? ''}'];

    test('the named app is opened, its own player is told to play, and the player confirms', () async {
      player.audibleAfterStates = 2; // its player appears a little after launch
      expect(await say('open audible and play my book'), 'Playing Dune by Frank Herbert in Audible.');
      expect(player.state, 'playing', reason: 'the other app that was already playing is not touched');
      expect(sent('control'), ['play']);
    });

    test('an app that is not installed is known before anything is done', () async {
      player.installed = [];
      expect(await say('open audible and play my book'), isNull);
      expect(player.calls.map((c) => c.method), isNot(contains('launch')));
    });

    test('two apps with that name: a question, nothing opened', () async {
      player.installed = [
        {'package': 'a.music', 'label': 'Music'},
        {'package': 'b.music', 'label': 'Music Player'},
      ];
      final said = await say('open music and play');
      expect(said, contains('Did you mean '));
      expect(player.calls.map((c) => c.method), isNot(contains('launch')));
    });

    test('a failed launch is said, and nothing else is tried', () async {
      player.launch = 'LAUNCH_FAILED';
      expect(await say('open audible and play my book'), 'I could not open Audible.');
      expect(sent('control'), isEmpty);
    });

    test('no player appears: said honestly, the other app is never sent play', () async {
      expect(await say('open audible and play my book'), contains('has not offered a player'));
      expect(sent('control'), isEmpty);
    });

    test('access lost during the wait ends as access lost, not as no player', () async {
      player.loseAccessAfterLaunch = true;
      expect(await say('open audible and play my book'), contains('lost access'));
      expect(sent('control'), isEmpty);
    });

    test('a stop or a new request during the wait: play is never sent afterwards', () async {
      player.audibleAfterStates = 4;
      player.onState = () {
        if (player.launched && player.stateReads == 3) HaleyMediaControl.cancelPending();
      };
      expect(await say('open audible and play my book'), contains('stopped waiting'));
      expect(sent('control'), isEmpty);
    });

    test('two players in the app: left alone rather than guessed', () async {
      player.audible = 'paused';
      player.audibleSessions = 2;
      expect(await say('open audible and play my book'), contains('more than one player'));
      expect(sent('control'), isEmpty);
    });

    test('an unknown outcome is said as unknown and not retried', () async {
      player.audible = 'paused';
      player.playStatus = 'UNKNOWN';
      expect(await say('open audible and play my book'), contains('cannot tell whether it took'));
      expect(sent('control'), ['play']);
    });

    test('play was sent but the player never starts: sent, not confirmed', () async {
      player.audible = 'paused';
      player.audibleObeys = false;
      expect(await say('open audible and play my book'), 'I told Audible to play, but it has not started yet.');
    });
  });

  group('a named title', () {
    test('something else still playing is not proof', () async {
      player.searchObeys = false; // the app keeps playing Song A
      final said = await say('play my rock station on pandora');
      expect(said, contains('I asked Pandora to play rock station'));
      expect(said, contains('cannot confirm'));
      expect(said, isNot(startsWith('Playing')));
    });

    test('a different title sharing a substring never confirms playback', () async {
      player.searchObeys = false;
      player.titles[0] = 'Dunes at Twilight';
      final said = await say('play Dune on Pandora');
      expect(said, contains('I asked Pandora to play dune'));
      expect(said, contains('cannot confirm'));
      expect(said, isNot(startsWith('Playing')));
      expect(player.calls.where((call) => call.method == 'playFromSearch'), hasLength(1));
    });

    test('confirms only reads the title the player shows', () {
      MediaSessionInfo now(String? title, {String state = 'playing'}) =>
          MediaSessionInfo(package: 'p', app: 'App', state: state, title: title, artist: 'Frank Herbert');
      expect(HaleyMediaControl.confirms('dune', now('Dune')), isTrue);
      expect(HaleyMediaControl.confirms('dune by frank herbert', now('Dune')), isTrue);
      expect(HaleyMediaControl.confirms('dune', now('Emma')), isFalse);
      expect(HaleyMediaControl.confirms('dune', now('Dunes')), isFalse);
      expect(HaleyMediaControl.confirms('frank herbert dune', now('Dune: Part One')), isTrue);
      expect(HaleyMediaControl.confirms('time after time', now('After the Time')), isFalse);
      expect(HaleyMediaControl.confirms('fire and rain', now('Rain and Fire')), isFalse);
      expect(HaleyMediaControl.confirms('café', now('Café noir')), isTrue);
      expect(HaleyMediaControl.confirms('caf', now('Café noir')), isFalse);
      expect(HaleyMediaControl.confirms('dont stop', now('Don’t Stop')), isTrue);
      expect(HaleyMediaControl.confirms('dune', now(null)), isFalse, reason: 'no title is no proof');
      expect(HaleyMediaControl.confirms('dune', now('Dune', state: 'paused')), isFalse);
      expect(HaleyMediaControl.confirms('my book', now('Dune')), isFalse, reason: 'no telling word');
    });
  });

  test('a player named first plays in it, and "stop VLC" pauses it (owner phone log, Dec 9)', () {
    final a = HaleyMediaControl.parse('VLC Crown of Hell')!;
    expect([a.action, a.query, a.app], ['search', 'crown of hell', 'vlc']);
    final s = HaleyMediaControl.parse('stop vlc')!;
    expect([s.action, s.app], ['pause', 'vlc']);
    expect(HaleyMediaControl.parse('youtube is slow'), isNull);
    expect(HaleyMediaControl.parse('stop the car'), isNull);
  });

  test('a pause looks at the player without starting it again first', () async {
    player.state = 'playing';
    Future<List<Object?>> looks(String said) async {
      player.calls.clear();
      await say(said);
      return [for (final c in player.calls) if (c.method == 'state') (c.arguments as Map?)?['for']];
    }

    expect((await looks('pause the music')).first, 'pause');
    expect(await looks('play the music'), everyElement(isNull));
  });
}
