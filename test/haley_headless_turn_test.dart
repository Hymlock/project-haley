import 'dart:async';

import 'dart:io';

import 'package:flutter/services.dart';
import 'package:private_agent/services/haley_job_queue.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:private_agent/services/haley_first_slice.dart';
import 'package:private_agent/services/haley_headless_turn.dart';
import 'package:private_agent/pipeline_studio/studio_session.dart';
import 'package:private_agent/services/haley_router.dart';
import 'package:private_agent/services/notes_knowledge_service.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:private_agent/services/haley_app_control.dart';
import 'package:private_agent/services/haley_pictures.dart';
import 'package:private_agent/services/haley_skill_book.dart';
import 'package:private_agent/services/haley_skill_phone.dart';

void main() {
  late Directory queueDir;
  late HaleyJobQueue queue;
  late List<String> calls;
  late List<Map<String, Object?>> news;
  Object? songResult;
  late Map<String, Object?> songAvailability;

  HaleyHeadlessTurn make() => HaleyHeadlessTurn(
        now: () => '3:12 PM',
        jobs: () async => queue,
        deviceFacts: (m, [a]) async {
          calls.add('facts $a');
          return '$a'.contains('storage') ? 'You have 41 GB free of 256 GB.' : null;
        },
        images: (m, [a]) async {
          calls.add('img $m $a');
          if (m == 'available') return true;
          return {'id': 'p1', 'version': 'v1', 'preview': Uint8List(4)};
        },
        audio: (m, [a]) async {
          calls.add('aud $m');
          if (m == 'songAvailable') return songAvailability;
          if (m == 'available') return true;
          if (m == 'song') {
            // A real song takes minutes; long enough here for a second request to arrive.
            await Future<void>.delayed(const Duration(milliseconds: 150));
            return songResult;
          }
          if (m == 'generate') return {'id': 'a2', 'version': 'v2'};
          return null;
        },
        announce: news.add,
        quick: [(wants: (t) => t.startsWith('translate'), answer: (t) async => 'Hola.')],
      );

  setUp(() async {
    queueDir = await Directory.systemTemp.createTemp('haley-headless-queue');
    queue = HaleyJobQueue(queueDir);
    calls = [];
    news = [];
    songAvailability = {'engine': true, 'models': true};
    songResult = {'id': 's1', 'version': 'v3'};
  });

  tearDown(() async { await queueDir.delete(recursive: true); });

  test('missing picture maker prevents app and wake from accepting a job', () async {
    final previous = HaleyHeadlessTurn.cardUnlocked;
    HaleyHeadlessTurn.cardUnlocked = true;
    addTearDown(() => HaleyHeadlessTurn.cardUnlocked = previous);
    for (final wake in [false, true]) {
      final turn = HaleyHeadlessTurn(
        jobs: () async => queue,
        now: () => '3:12 PM',
        images: (m, [a]) async {
          calls.add('img $m');
          return m == 'available' ? false : null;
        },
      );
      const words = 'make a picture of a green rabbit';
      final out = wake ? await turn.run(words) : (await turn.startLongJob(words))!;
      await turn.job;
      expect(out['spoken'], contains('Model selection'));
      expect(out['working'], isNot(true));
    }
    expect(await queue.view(), isEmpty);
    expect(calls, ['img available', 'img available']);
  });

  test('an unavailable sound generator cannot enter the app or wake queue', () async {
    final previous = HaleyHeadlessTurn.cardUnlocked;
    HaleyHeadlessTurn.cardUnlocked = true;
    addTearDown(() => HaleyHeadlessTurn.cardUnlocked = previous);
    for (final wake in [false, true]) {
      final turn = HaleyHeadlessTurn(
        jobs: () async => queue,
        now: () => '3:12 PM',
        audio: (m, [a]) async {
          calls.add('aud $m');
          return m == 'available' ? false : null;
        },
      );
      const words = 'make the sound of rain';
      final out = wake ? await turn.run(words) : (await turn.startLongJob(words))!;
      await turn.job;
      expect(out['spoken'], contains('Model selection'));
      expect(out['working'], isNot(true));
    }
    expect(await queue.view(), isEmpty);
    expect(calls, ['aud available', 'aud available']);
  });

  test('missing local song files prevent both app and wake from accepting a job', () async {
    final previous = HaleyHeadlessTurn.cardUnlocked;
    HaleyHeadlessTurn.cardUnlocked = true;
    addTearDown(() => HaleyHeadlessTurn.cardUnlocked = previous);
    songAvailability = {'engine': true, 'models': false, 'missing': 'vae-BF16.gguf'};
    final outcomes = <Map<String, Object?>>[];
    for (final wake in [false, true]) {
      final h = make();
      const words = 'make thirty seconds of calm piano music';
      final out = wake ? await h.run(words) : (await h.startLongJob(words))!;
      outcomes.add(out);
      await h.job;
    }
    for (final out in outcomes) {
      expect(out['spoken'], contains('song models are not complete'));
      expect(out['working'], isNot(true));
    }
    expect(await queue.view(), isEmpty);
    expect(calls, ['aud songAvailable', 'aud songAvailable']);
  });

  test('quick answers come back in the turn, from real readings and services only', () async {
    final h = make();
    expect(await h.run('what time is it'), {'handled': true, 'spoken': 'It is 3:12 PM.'});
    expect((await h.run('how much storage do I have'))['spoken'], 'You have 41 GB free of 256 GB.');
    expect((await h.run('translate hello to Spanish'))['spoken'], 'Hola.');
    expect(await h.run('write me a poem'), {'handled': false}, reason: 'not a headless tool: the panel carries on');
  });

  test('wake card opens only fixed Calendar permissions for an unlocked direct request', () async {
    final previous = HaleyHeadlessTurn.cardUnlocked;
    addTearDown(() => HaleyHeadlessTurn.cardUnlocked = previous);
    final turn = make();
    HaleyHeadlessTurn.cardUnlocked = false;
    final locked = await turn.run('turn on my calendar');
    expect(locked['launch'], isNull);
    expect(locked['spoken'], contains('Unlock your phone'));
    HaleyHeadlessTurn.cardUnlocked = true;
    final allowed = await turn.run('activate my calendar');
    expect(allowed['launch'], 'calendar-permissions');
    expect(allowed['spoken'], contains('tap Permissions, then Calendar'));
  });

  test('wake-card backup keeps the passphrase and review on screen', () async {
    TestWidgetsFlutterBinding.ensureInitialized();
    HaleyHeadlessTurn.cardUnlocked = true;
    addTearDown(() => HaleyHeadlessTurn.cardUnlocked = false);
    final turn = HaleyHeadlessTurn(
      documentReply: (_) async => null,
      documentGoal: (_) async => null,
    );
    for (final words in ['back up my Haley', 'make a backup of my settings', 'restore Haley from a backup file']) {
      expect(HaleyHeadlessTurn.backupScreenRequired(words), isTrue);
      final reply = await turn.run(words);
      expect(reply['handled'], isTrue);
      expect(reply['spoken'], contains('passphrase is typed'), reason: 'it does not say it backed anything up');
      expect(reply['spoken'], endsWith('Opening Backup and restore.'));
      expect((reply['launch'], reply['words']), ('haley-app', 'open backup and restore'));
      final page = HaleyAppControl.match('${reply['words']}');
      expect(page is OpenPage && page.page == AppPage.backup, isTrue, reason: 'her screen knows those words');
    }
    // On her own screen and on the card, every phrase the skill book promises for these pages works.
    for (final (id, want) in [('backup.make', AppPage.backup), ('backup.restore', AppPage.backup), ('backup.move', AppPage.move)]) {
      final said = HaleySkillBook.all.firstWhere((s) => s.id == id).say;
      for (final words in [...said, 'can you ${said.first} please', 'Haley, ${said.first}.']) {
        final page = HaleyAppControl.match(words);
        expect(page is OpenPage && page.page == want, isTrue, reason: words);
        final reply = await turn.run(words);
        expect(reply['spoken'], endsWith('Opening ${want.title}.'), reason: words);
        final again = HaleyAppControl.match('${reply['words']}');
        expect(again is OpenPage && again.page == want, isTrue, reason: '${reply['words']}');
      }
    }
    for (final other in ['bring my pictures over', 'move haley to the left', 'back up my photos', 'restore the picture', 'import my contacts']) {
      expect(HaleyAppControl.match(other), isNull, reason: other);
    }
    expect(HaleyHeadlessTurn.backupScreenRequired('show my backup photos'), isFalse);
    expect(HaleyHeadlessTurn.backupScreenRequired('make a backup copy of report.pdf'), isFalse);
  });


  test('Home voice reads Vault inventory without opening or advancing transfers', () async {
    TestWidgetsFlutterBinding.ensureInitialized();
    final previous = HaleyHeadlessTurn.cardUnlocked;
    HaleyHeadlessTurn.cardUnlocked = true;
    addTearDown(() => HaleyHeadlessTurn.cardUnlocked = previous);
    const vault = MethodChannel('com.local.haley/model_vault');
    final messenger = TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
    final calls = <String>[];
    messenger.setMockMethodCallHandler(vault, (call) async {
      calls.add(call.method);
      if (call.method != 'inventory') throw StateError('Unexpected Vault operation');
      return {
        'items': [
          {'id': 'gemma', 'title': 'Gemma', 'present': true, 'verified': true},
          {'id': 'vision', 'title': 'Vision', 'present': true, 'verified': false},
          {'id': 'missing', 'title': 'Not on phone', 'present': false, 'verified': false},
        ],
      };
    });
    addTearDown(() => messenger.setMockMethodCallHandler(vault, null));
    final turn = HaleyHeadlessTurn(documentReply: (_) async => null);
    final result = await turn.run('Which models are installed?');
    expect(result['spoken'], 'Verified files: Gemma. Present but not verified: Vision. Missing: Not on phone (0 MB). Open Model Vault to get it.');
    for (final request in ['open the model manager', 'download the chat model', 'import model files', 'open model selection', 'show me the model settings']) {
      final r = await turn.run(request);
      expect((r['launch'], r['words']), ('haley-app', request));
    }
    expect(calls, ['inventory']);
    messenger.setMockMethodCallHandler(vault, (_) async => throw PlatformException(code: 'vault'));
    expect((await turn.run('check model status'))['spoken'], 'I could not read the Model Vault inventory.');
  });


  test('Home model selection uses only direct owner words and reports a candidate, not a loaded model', () async {
    TestWidgetsFlutterBinding.ensureInitialized();
    const channel = MethodChannel('haley/app_control');
    final messenger = TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
    final requested = <String>[];
    bool locked = false;
    messenger.setMockMethodCallHandler(channel, (call) async {
      switch (call.method) {
        case 'models':
          return {
            'models': [
              {'id': 'gemma', 'present': true},
              {'id': 'nemotron', 'present': false},
            ],
            'preferred': 'auto',
            'chat': 'gemma',
          };
        case 'setModel':
          requested.add(call.arguments['id'] as String);
          return locked ? 'LOCKED' : 'OK';
      }
      throw StateError('Unexpected app-control operation');
    });
    addTearDown(() => messenger.setMockMethodCallHandler(channel, null));
    final turn = HaleyHeadlessTurn(documentReply: (_) async => null);
    expect((await turn.run('What model are you using?'))['spoken'], contains('Next offline chat candidate: Gemma.'));
    expect((await turn.run('Use Nemotron'))['spoken'], contains('not on this phone'));
    expect((await turn.run('Switch to Gemma'))['spoken'], contains('if it passes verification'));
    locked = true;
    expect((await turn.run('Use the automatic model'))['spoken'], contains('Unlock your phone'));
    expect(requested, ['gemma', 'auto']);
    expect(HaleyAppControl.matchHomeModel('How do I use Gemma?'), isNull);
    expect(HaleyAppControl.matchHomeModel('Switch to Gemma and tell me the time'), isNull);
    final derived = await HaleyAppControl.instance.answerHomeModel('use Gemma', direct: false);
    expect(derived!.spoken, contains('on its own'));
    expect(requested, ['gemma', 'auto']);
  });

  test('Home calendar reads only while unlocked and never sets repeat text', () async {
    TestWidgetsFlutterBinding.ensureInitialized();
    const calendar = MethodChannel('haley/calendar');
    final messenger = TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
    final calls = <String>[];
    messenger.setMockMethodCallHandler(calendar, (call) async {
      calls.add(call.method);
      if (call.method == 'granted') return true;
      return [{'title': 'Private appointment', 'begin': DateTime(2026, 12, 9, 9).millisecondsSinceEpoch}];
    });
    addTearDown(() {
      messenger.setMockMethodCallHandler(calendar, null);
      HaleyHeadlessTurn.cardUnlocked = false;
    });
    final turn = HaleyHeadlessTurn(documentReply: (_) async => null, documentGoal: (_) async => null);
    HaleyHeadlessTurn.cardUnlocked = false;
    expect((await turn.run('what is on my calendar tomorrow'))['spoken'], contains('Unlock your phone'));
    expect(calls, isEmpty);
    HaleyHeadlessTurn.cardUnlocked = true;
    final answer = await turn.run('what is on my calendar tomorrow');
    expect(answer['spoken'], contains('Private appointment'));
    expect(answer['privateRead'], isTrue);
    expect(HaleyHeadlessTurn.lastSpoken, isEmpty);
    expect(calls, ['granted', 'events']);
  });

  test('Home runs one exact saved text workflow without invoking an editor', () async {
    TestWidgetsFlutterBinding.ensureInitialized();
    SharedPreferences.setMockInitialValues({});
    final studio = StudioSession.instance;
    await studio.load();
    studio.newWorkflow();
    final start = studio.addNode('trigger.manual')!;
    final uppercase = studio.addNode('text.upper')!;
    final output = studio.addNode('out.show')!;
    studio.connect(start, uppercase);
    studio.connect(uppercase, output);
    studio.putSaved('Test title', studio.encode());
    addTearDown(() { HaleyHeadlessTurn.cardUnlocked = false; });
    final turn = HaleyHeadlessTurn(documentReply: (_) async => null, documentGoal: (_) async => null);
    HaleyHeadlessTurn.cardUnlocked = false;
    expect((await turn.run('run workflow Test title with input hello'))['spoken'], contains('Unlock your phone'));
    expect(studio.history, isEmpty);
    HaleyHeadlessTurn.cardUnlocked = true;
    final actual = await turn.run('run workflow Test title with input hello');
    expect(actual['spoken'], 'HELLO');
    expect(actual['privateRead'], isTrue);
    expect(studio.history.single.name, 'Test title');
  });

  test('Home voice can undo its exact recent note, but not after the wake session ends', () async {
    TestWidgetsFlutterBinding.ensureInitialized();
    SharedPreferences.setMockInitialValues({});
    HaleyRouter.endNoteUndo();
    HaleyHeadlessTurn.cardUnlocked = true;
    addTearDown(() {
      HaleyRouter.endNoteUndo();
      HaleyHeadlessTurn.cardUnlocked = false;
    });
    final turn = HaleyHeadlessTurn(documentReply: (_) async => null, documentGoal: (_) async => null);
    expect((await turn.run('take a note that the spare cable is blue'))['spoken'], contains('Note saved'));
    expect((await turn.run("don't save that note"))['spoken'], 'I took back the note I just added.');
    expect(NotesKnowledgeService.instance.notes, isEmpty);
    expect((await turn.run('take a note that the spare cable is green'))['spoken'], contains('Note saved'));
    HaleyRouter.endNoteUndo();
    expect((await turn.run("don't save that note"))['spoken'], contains('Nothing changed'));
    expect(NotesKnowledgeService.instance.notes.single.content, 'the spare cable is green');
  });

  test('no Home device reading does not hand the question to chat', () async {
    final h = make();
    for (final words in ['Is my phone online?', 'What is my battery temperature?', 'What is my media volume?']) {
      final r = await h.run(words);
      expect(r['handled'], isTrue, reason: words);
      expect(r['spoken'], contains('could not read'), reason: words);
    }
  });

  test('a song runs without the screen and reports when it is done', () async {
    final h = make();
    final r = await h.run('make a two minute country song about trucks');
    expect(r['handled'], isTrue);
    expect(r['working'], isTrue);
    expect(r['spoken'], startsWith('Making your music now'));
    // A second one asked for meanwhile waits in line; it is never dropped.
    expect((await h.run('sing me a song about rain'))['spoken'], contains('number 2 in line'));
    await h.job;
    await Future<void>.delayed(Duration.zero);
    // The queue card's own updates ('run') go to the Home card too; these are the results.
    final made = news.where((n) => n['kind'] != 'run').toList();
    expect(made, hasLength(2));
    expect(made.first['spoken'], 'Your 2 minute instrumental is ready. Tap to listen.');
    expect(made.first['kind'], 'audio');
    expect(made.first['id'], 's1');
    expect(h.job, isNull);
  });

  test('a failed song is reported honestly; pictures and sounds work the same way', () async {
    final h = make();
    songResult = PlatformException(code: 'AUDIO_UNAVAILABLE');
    // A thrown error from the bridge reads as a plain failure.
    final failing = HaleyHeadlessTurn(
      jobs: () async => queue,
      audio: (m, [a]) async {
        if (m == 'songAvailable') return {'engine': true, 'models': true};
        throw songResult as PlatformException;
      },
      announce: news.add,
      quick: const [],
    );
    await failing.run('sing me a song about rain');
    await failing.job;
    expect(news.last['spoken'], contains('could not be made'));
    expect(news.last.containsKey('id'), isFalse);

    expect((await h.run('make a picture of a red fox'))['spoken'], startsWith('Making your picture'));
    await h.job;
    expect(news.last['spoken'], 'Your picture is ready. Tap to see it.');
    expect(calls.any((c) => c.startsWith('img generate') && c.contains('a red fox')), isTrue);
    expect((await h.run('make a sound of rain for 5 seconds'))['spoken'], startsWith('Making that sound'));
    await h.job;
    expect(news.last['spoken'], 'Your sound is ready. Tap to listen.');
    // Named the other way round, or asked to be played, it is still a sound for Haley to make,
    // never a home speaker (Dec 27: "I could not reach Home Assistant").
    for (final said in ['play a door knock sound effect', 'make a door knock sound effect', 'play me some rain noise']) {
      expect((await h.run(said))['spoken'], startsWith('Making that sound'), reason: said);
      await h.job;
    }
  });

  test('macros are recorded and saved without the screen; plain "start recording" is not a macro', () async {
    TestWidgetsFlutterBinding.ensureInitialized();
    expect(HaleyHeadlessTurn.macroWants('record macro order my coffee'), isTrue);
    expect(HaleyHeadlessTurn.macroWants('start recording'), isFalse);
    expect(await HaleyHeadlessTurn.macroAnswer('done'), isNull, reason: 'nothing is being recorded: the word goes on');
    expect(await HaleyHeadlessTurn.macroAnswer('save macro'), 'I am not watching anything right now.');
    // No screen control in a host test: said plainly, never claimed.
    expect(await HaleyHeadlessTurn.macroAnswer('record macro order my coffee'), contains('Screen control needs to be on'));
  });

  test('a skill the owner named comes before every other answer about a word in its name', () async {
    TestWidgetsFlutterBinding.ensureInitialized();
    SharedPreferences.setMockInitialValues({
      'haley_taught_skills_v1': '[{"id":"s1","name":"battery look","acts":[{"kind":"pause_for_owner","params":{},"ways":["screen"]}]}]',
    });
    HaleyHeadlessTurn.cardUnlocked = true;
    addTearDown(() {
      HaleyHeadlessTurn.cardUnlocked = false;
      SharedPreferences.setMockInitialValues({});
    });
    final r = await make().run('battery look');
    expect(r['spoken'], contains('private field'), reason: 'the skill ran and stopped where it was taught to');
    expect('${(await make().run('record macro battery look'))['spoken']}', contains('Screen control'));
  });

  test('words no route knows are said again by the model in the skill own wording, then done', () async {
    final asked = <String>[];
    HaleyHeadlessTurn.restateForTest = (system, prompt) async {
      asked.add(prompt);
      return 'REQUEST: make a picture of a unicorn';
    };
    addTearDown(() => HaleyHeadlessTurn.restateForTest = null);
    final h = make();
    final r = await h.run('could I maybe get an image of a unicorn');
    expect(r['handled'], isTrue);
    expect(r['spoken'], startsWith('Making your picture now'));
    expect(asked.single, contains('Make a picture'));
    await h.job;
    // A model that gives nothing usable changes nothing: the card carries on as before.
    HaleyHeadlessTurn.restateForTest = (system, prompt) async => 'I am not sure.';
    expect(await h.run('some image of a cow maybe'), {'handled': false});
  });

  test('a near miss always reaches the model, loaded for it if need be, and is then done (phone, Dec 12)', () async {
    const chat = MethodChannel('com.local.haley/embedded_chat');
    final messenger = TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
    final calls = <String>[];
    final prompts = <String>[];
    var reply = '';
    messenger.setMockMethodCallHandler(chat, (call) async {
      calls.add(call.method);
      if (call.method == 'resident') return false;
      if (call.method == 'warmed') return true;
      prompts.add('${call.arguments}');
      return reply;
    });
    HaleyHeadlessTurn.cardUnlocked = true;
    addTearDown(() {
      HaleyHeadlessTurn.cardUnlocked = false;
      messenger.setMockMethodCallHandler(chat, null);
    });
    for (final (said, skill, request) in [
      ('set it up one minute on that timer thing', 'plan.timer', 'how much storage do I have'),
      ('opened up calculate her app', 'phone.open_app', 'how much storage do I have'),
      ('massage for my mom that I am late', 'phone.messages', 'how much storage do I have'),
      ('whether outside to day is it', 'online.weather', 'how much storage do I have'),
    ]) {
      calls.clear();
      prompts.clear();
      reply = 'SKILL: $skill\nREQUEST: $request';
      await make().run(said);
      expect(calls, contains('warmed'), reason: '$said stays on the legacy action route');
      expect(prompts.where((p) => p.contains(said)), isNotEmpty, reason: 'the whole sentence goes to the model: $said');
    }
    // Read as talk: the card is told so, and answers instead of refusing.
    reply = 'SKILL: chat';
    expect((await make().run('some image of a cow maybe'))['talk'], isTrue);
  });

  test('no model to choose: the nearest skills come as buttons, and a pick never runs on an example', () async {
    HaleyHeadlessTurn.cardUnlocked = true;
    addTearDown(() => HaleyHeadlessTurn.cardUnlocked = false);
    HaleyHeadlessTurn.restateForTest = (system, prompt) async => throw TimeoutException('slow');
    addTearDown(() => HaleyHeadlessTurn.restateForTest = null);
    final h = make();
    final asked = await h.run('some image of a cow maybe');
    final picks = asked['choices'] as List;
    expect(picks.first, 'Make a picture');
    expect(picks.length, inInclusiveRange(1, 3));
    final picked = await h.run('Make a picture');
    // A phrase only if the answerers here take it (they do not in this stand-in list): never a circle.
    expect(picked['spoken'], anyOf(contains('ask me like this'), contains("can't do that from here")));
    expect(h.job, isNull, reason: 'nothing was made from the example');
    await h.run('some image of a cow maybe');
    expect((await h.run('none of them'))['spoken'], 'Okay, I left it.');
    // Locked, or plain talk: no buttons.
    expect((await h.run('I feel lonely tonight'))['choices'], isNull);
    HaleyHeadlessTurn.cardUnlocked = false;
    expect((await h.run('some image of a cow maybe'))['choices'], isNull);
  });

  test('a folder of hers asked for on the card really comes up, asked or picked (phone, Dec 12)', () async {
    SharedPreferences.setMockInitialValues({});
    HaleyHeadlessTurn.cardUnlocked = true;
    addTearDown(() => HaleyHeadlessTurn.cardUnlocked = false);
    final turn = HaleyHeadlessTurn();
    final folder = await turn.run('show my downloads');
    expect(folder['launch'], isNull, reason: '$folder');
    expect(haleyPictureBoard.front?.filesPath, 'Download');
    for (final entry in {'open my trash':'Documents/Haley/.trash','show my private files':'@private'}.entries) {
      final opened = await turn.run(entry.key);
      expect(opened['launch'], isNull, reason: '$opened');
      expect(haleyPictureBoard.front?.filesPath, entry.value, reason: '$opened');
    }
    final asked = await turn.run('open my pictures');
    expect(asked['spoken'], contains("Haley's pictures"));
    expect(asked['choices'], ["the phone's gallery", "Haley's pictures"], reason: 'shown on the card as well as said');
    final picked = await turn.run("Haley's pictures");
    expect(picked['launch'], 'last-pictures', reason: '$picked');
    // Remembered from then on, and it opens again.
    final again = await turn.run('open my pictures');
    expect(again['launch'], 'last-pictures', reason: '$again');
    // The phone's calendar, unasked.
    final calendar = await turn.run('open my calendar');
    expect(calendar['launch'], 'calendar-app', reason: '$calendar');
    for (final (ask, pick, launch) in [
      ('open my notes', "Haley's notes", 'haley-app'),
      ('open my music', "Haley's songs", null),
    ]) {
      await turn.run(ask);
      final out = await turn.run(pick);
      if (launch == null) expect(haleyPictureBoard.front?.filesPath, 'Documents/Haley/Music');
      expect(out['launch'], launch, reason: '$ask, $pick: $out');
    }
  });

  test('the router is told only the installed apps the request names', () async {
    final asked = <String>[];
    HaleyHeadlessTurn.appNamesForTest = () async => ['Edge Gallery', 'Chase Mobile', 'Clock'];
    HaleyHeadlessTurn.restateForTest = (system, prompt) async { asked.add(prompt); return 'SKILL: chat'; };
    addTearDown(() { HaleyHeadlessTurn.restateForTest = null; HaleyHeadlessTurn.appNamesForTest = null; });
    await make().run('is there something in that gallery thing for me');
    expect(asked.single, contains('INSTALLED APPS: Edge Gallery\n'));
    expect(asked.single, contains('- phone.open_app:'));
  });

  test('what only looks or opens, and only the screen has, opens there at once; a change is asked first', () async {
    HaleyHeadlessTurn.restateForTest = (system, prompt) async => 'SKILL: online.drive\nREQUEST: find the budget in my drive';
    addTearDown(() => HaleyHeadlessTurn.restateForTest = null);
    final turn = make();
    HaleyHeadlessTurn.cardUnlocked = true;
    addTearDown(() => HaleyHeadlessTurn.cardUnlocked = false);
    final opened = await turn.run('pull up whatever budget thing is in my drive');
    expect(opened['launch'], 'haley-app');
    expect(opened['words'], 'find the budget in my drive');
    HaleyHeadlessTurn.restateForTest = (system, prompt) async => 'SKILL: phone.bubble\nREQUEST: turn on the floating bubble';
    final offer = await turn.run('I would like that little bubble thing floating about');
    expect(offer['launch'], isNull);
    expect(offer['spoken'], contains('Want me to open it? Say yes.'));
    final r = await turn.run('yes');
    expect(r['launch'], 'haley-app');
    expect(r['words'], 'turn on the floating bubble');
    expect(r['spoken'], 'Opening Haley for that.');
  });

  test('a missing action does not claim a page opened or reuse a message', () async {
    SharedPreferences.setMockInitialValues({});
    HaleyHeadlessTurn.cardUnlocked = true;
    addTearDown(() => HaleyHeadlessTurn.cardUnlocked = false);
    for (final words in ['list the templates', 'learn this routine', 'undo last evolve',
        'pairing code 123456', 'email this chart to sam@example.com']) {
      final result = await HaleyHeadlessTurn().run(words);
      expect(result['launch'], isNull, reason: '$words: $result');
      expect(result['spoken'], isNotEmpty, reason: words);
      expect(result['spoken'], isNot(contains('123456')));
    }
  });

  test('a page of hers opens with no yes, however it was said, and a title never replaces the words', () async {
    HaleyHeadlessTurn.cardUnlocked = true;
    addTearDown(() { HaleyHeadlessTurn.cardUnlocked = false; HaleyHeadlessTurn.restateForTest = null; });
    HaleyHeadlessTurn.restateForTest = (system, prompt) async => fail('a page named is not a question for a model');
    final page = await make().run('pull up my models page');
    expect((page['launch'], page['spoken']), ('haley-app', 'Opening that now.'));
    // Said so that only the router knows it: still no yes.
    HaleyHeadlessTurn.restateForTest = (system, prompt) async => 'SKILL: app.open_page\nREQUEST: open my memory';
    final routed = await make().run('whereabouts is my memory stuff kept, put it in front of me');
    expect((routed['launch'], routed['words']), ('haley-app', 'open Memory'));
    // A router that only gives the skill's title back: her screen gets what the owner said.
    final title = HaleySkillBook.all.firstWhere((s) => s.id == 'studio.manage').title;
    HaleyHeadlessTurn.restateForTest = (system, prompt) async => 'SKILL: studio.manage\nREQUEST: $title';
    final turn = make();
    final offered = await turn.run('make my posters workflow into a second one');
    expect(offered['spoken'], contains('Say yes.'));
    expect((await turn.run('yes'))['words'], 'make my posters workflow into a second one');
  });

  test('an app named but not seen from here goes straight back to the panel: no rewording, no lookup', () async {
    final asked = <String>[];
    HaleyHeadlessTurn.restateForTest = (system, prompt) async { asked.add(prompt); return 'REQUEST: close the calculator app'; };
    HaleyHeadlessTurn.lookUpForTest = (said) async { asked.add('lookup'); return null; };
    addTearDown(() { HaleyHeadlessTurn.restateForTest = null; HaleyHeadlessTurn.lookUpForTest = null; });
    final h = HaleyHeadlessTurn(
      now: () => '3:12 PM',
      deviceFacts: (m, [a]) async => null,
      announce: news.add,
      // As HaleySkillPhone.closeAnswer does when the named app is installed but not open here.
      quick: [(wants: (t) => t.startsWith('close'), answer: (t) async { HaleySkillPhone.namedApp = 'com.example.calc'; return null; })],
    );
    final clock = Stopwatch()..start();
    expect(await h.run('close the calculator'), {'handled': false, 'understood': true});
    expect(asked, isEmpty);
    expect(clock.elapsed, lessThan(const Duration(seconds: 2)));
    // The next turn starts clean.
    expect((await h.run('write me a poem'))['understood'], isNull);
  });

  test('a lookup asked outside the screen is answered there, not handed to the screen', () async {
    HaleyHeadlessTurn.lookUpForTest = (said) async => said.contains('walmart') ? 'Walmart is open until 11 PM.' : null;
    addTearDown(() => HaleyHeadlessTurn.lookUpForTest = null);
    final h = make();
    expect(await h.run('is the local walmart open'), {'handled': true, 'spoken': 'Walmart is open until 11 PM.'});
    expect(await h.run('write me a poem'), {'handled': false});
  });

  test("the card answers from the screen's own list, cut down to what needs no window", () {
    final names = [for (final a in firstSliceAnswerers(withoutScreen: true)) a.answerer.name];
    expect(names.toSet(), worksWithoutScreen);
    final all = [for (final a in firstSliceAnswerers()) a.answerer.name];
    // The card-only adapters hand off to existing foreground handlers.
    expect(names.where((n) => !const {'call', 'personality_review', 'scratchpad_open'}.contains(n)), [for (final n in all) if (worksWithoutScreen.contains(n)) n], reason: 'same order as the screen');
    expect(names, contains('live_camera'));
    // A new answerer is on the card, or is named here: a silent gap was how "scan the QR code" passed
    // every test and did nothing on the card (emulator, Dec 12).
    expect(all.toSet().difference(worksWithoutScreen), {
      'message_files', 'shared_files', 'otp_type', 'calendar permissions', 'app control', // the card's turn has its own step for each
      'picture_board', // the card's own layer answers it before a turn begins (answerInPlace)
    });
  });

  test('photos, the sensor record, screenshots and transcripts are answered on the card, unlocked only', () async {
    final was = HaleyHeadlessTurn.cardUnlocked;
    addTearDown(() => HaleyHeadlessTurn.cardUnlocked = was);
    for (final said in ['find the photo of the red car', 'take a screenshot', 'what sensors are you recording', 'transcribe my last recording']) {
      HaleyHeadlessTurn.cardUnlocked = false;
      expect((await HaleyHeadlessTurn().run(said))['spoken'], contains('Unlock your phone'), reason: said);
      HaleyHeadlessTurn.cardUnlocked = true;
      final r = await HaleyHeadlessTurn().run(said);
      expect((r['handled'], '${r['spoken']}'.isEmpty), (true, false), reason: '$said: $r');
    }
  });

  test('"open my camera and take a picture" is the camera, not a picture she made', () {
    for (final said in ['open my camera and take a picture', 'open the camera and start recording video']) {
      for (final card in [true, false]) {
        expect(firstSliceAnswerers(withoutScreen: card).firstWhere((a) => a.wants(said)).answerer.name, 'live_camera', reason: said);
      }
    }
  });

  test('a spoken edit changes the front card on the wake layer, as inside Haley, and is kept in the library', () async {
    TestWidgetsFlutterBinding.ensureInitialized();
    final messenger = TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
    const edit = MethodChannel('haley/picture_edit');
    const library = MethodChannel('com.local.haley/generated_images');
    final asked = <String>[];
    final edited = Uint8List.fromList([9, 9, 9]);
    messenger.setMockMethodCallHandler(edit, (call) async {
      final ops = (call.arguments as Map)['ops'] as List;
      asked.add('edit ${ops.map((o) => (o as Map)['op']).join(',')}');
      return {'status': 'OK', 'bytes': edited};
    });
    messenger.setMockMethodCallHandler(library, (call) async {
      asked.add('library ${call.method}');
      return call.method == 'registerEdit' ? {'id': 'g1733650000000-0a1b2c3d', 'version': 'a' * 64, 'label': 'Fox'} : null;
    });
    final previousUnlock = HaleyHeadlessTurn.cardUnlocked;
    addTearDown(() {
      HaleyHeadlessTurn.cardUnlocked = previousUnlock;
      messenger.setMockMethodCallHandler(edit, null);
      messenger.setMockMethodCallHandler(library, null);
      haleyPictureBoard.closeAll();
      pictureCardEngine = false;
    });
    pictureCardEngine = true; // as HaleyCardHost.serve sets it in the wake engine
    final h = HaleyHeadlessTurn(deviceFacts: (m, [a]) async => null);
    // No picture card on the layer: the words are not an edit, and nothing is touched.
    expect(await h.run('make it black and white'), {'handled': false});
    expect(asked, isEmpty);
    haleyPictureBoard.show(Uint8List.fromList([1, 2, 3]), 'Fox');
    HaleyHeadlessTurn.cardUnlocked = false;
    expect((await h.run('make it black and white'))['spoken'], contains('Unlock'));
    expect(asked, isEmpty);
    HaleyHeadlessTurn.cardUnlocked = true;
    final r = await h.run('make it black and white');
    expect(r['handled'], isTrue);
    expect('${r['spoken']}', startsWith('Done: '));
    expect('${r['spoken']}', contains('The original is kept too.'));
    expect(asked, ['edit grayscale', 'library registerEdit']);
    expect(haleyPictureBoard.front!.bytes, edited, reason: 'the card on the layer shows the edit');
    expect((await h.run('undo'))['spoken'], startsWith('Undone.'));
    expect(haleyPictureBoard.front!.bytes, [1, 2, 3]);
  });

  test('companion commands answer on the card, and "copy that" copies the card own last reply', () async {
    TestWidgetsFlutterBinding.ensureInitialized();
    const companion = MethodChannel('haley/companion');
    final asked = <String>[];
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger.setMockMethodCallHandler(companion, (call) async {
      asked.add('${call.method} ${call.arguments ?? ''}'.trim());
      return switch (call.method) {
        'whoIsCalling' => {'status': 'OK', 'caller': 'Sam Lee'},
        'prepareNotificationClear' => {'status': 'CONFIRM', 'count': 2, 'token': 'test-window'},
        'clearNotifications' => {'status': 'OK', 'count': 2},
        'copy' => {'status': 'OK'},
        _ => {'status': 'FAILED'},
      };
    });
    addTearDown(() => TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger.setMockMethodCallHandler(companion, null));
    final h = HaleyHeadlessTurn(deviceFacts: (m, [a]) async => null);
    final prior = HaleyHeadlessTurn.cardUnlocked;
    addTearDown(() => HaleyHeadlessTurn.cardUnlocked = prior);
    HaleyHeadlessTurn.cardUnlocked = false;
    expect((await h.run("who's calling"))['needsUnlock'], isTrue);
    expect(asked, isEmpty);
    HaleyHeadlessTurn.cardUnlocked = true;
    expect(await h.run("who's calling"), {
      'handled': true, 'spoken': 'Sam Lee is calling.',
      'privateRead': true, 'privateKind': 'notifications',
    });
    expect((await h.run('clear my notifications'))['spoken'], contains('Clear these 2 notifications'));
    expect(asked, ['whoIsCalling', 'prepareNotificationClear']);
    expect((await h.run('yes'))['spoken'], 'Cleared 2 notifications.');
    expect(await h.run('copy that'), {'handled': true, 'spoken': 'Copied.'});
    expect(asked, ['whoIsCalling', 'prepareNotificationClear', 'clearNotifications {token: test-window}', 'copy Cleared 2 notifications.']);
  });

  test('everyday commands on the card: sums are answered, what needs the screen is handed on untouched', () async {
    final h = HaleyHeadlessTurn(deviceFacts: (m, [a]) async => null);
    final sum = await h.run('what is 12 times 9');
    expect(sum['handled'], isTrue);
    expect('${sum['spoken']}', contains('108'));
    expect((await h.run('set the volume to 50 percent'))['spoken'], 'I could not change the volume here.', reason: 'no phone here: said, never claimed');
  });
}
