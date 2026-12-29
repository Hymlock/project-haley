import 'dart:async';

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:private_agent/services/haley_interpreter_words.dart';
import 'package:private_agent/services/ai_service.dart';
import 'package:private_agent/services/settings_service.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:private_agent/services/haley_translation.dart';
import 'package:private_agent/services/polyglot_diplomat_service.dart';

void main() {
  final messenger = TestWidgetsFlutterBinding.ensureInitialized().defaultBinaryMessenger;

  test('asked for in many ways, with the languages named', () {
    final ask = HaleyInterpreterWords.ask;
    expect(ask('Open the live interpreter.'), isEmpty);
    expect(ask('be my interpreter for Spanish'), ['Spanish']);
    expect(ask('Interpret between English and Japanese'), ['English', 'Japanese']);
    expect(ask('can you translate for me and my Korean friend?'), ['Korean']);
    expect(ask('help me talk to this man in Mandarin'), ['Chinese']);
    expect(ask('start a French interpreter'), ['French']);
    expect(ask('Start interpreter mode. English and Spanish.'), ['English', 'Spanish']);
    expect(ask('turn on interpreter mode for English and Japanese'), ['English', 'Japanese']);
    expect(ask('Haley, start interpreter mode'), isEmpty);
    expect(ask('I need a translator'), isNull);
    for (final s in ['translate good morning to Spanish', 'interpret this dream', 'what is a live interpreter',
      'translate for me good morning to Spanish', 'help me talk to my boss about a raise', 'translate this page']) {
      expect(ask(s), isNull, reason: s);
    }
    expect(HaleyInterpreterWords.ends('Okay, stop interpreting.'), isTrue);
    for (final s in ['Stop interpreting now.', 'Hailey, stop.', "Haley, that's all, thank you.", 'We are done translating.', 'Turn off the translator.', 'Thank you, Haley. Stop translating.', 'Haley, thank you.']) {
      expect(HaleyInterpreterWords.ends(s), isTrue, reason: s);
    }
    for (final s in ['please stop the car', 'Stop!', 'Thank you.', "That's all, thank you.", 'Goodbye.', 'Haley, stop at the corner']) {
      expect(HaleyInterpreterWords.ends(s), isFalse, reason: s);
    }
    expect(HaleyInterpreterWords.change('Haley, switch to French.'), ['French']);
    expect(HaleyInterpreterWords.change('Haley, be my interpreter for Korean'), ['Korean']);
    expect(HaleyInterpreterWords.change('I want to switch to French'), isNull);
    for (final l in PolyglotDiplomatService.supportedLanguages) {
      expect(HaleyTranslation.languages, contains(l.toLowerCase()));
    }
  });

  test('either person talks, each is translated for the other, and "stop interpreting" ends it', () async {
    const ear = MethodChannel('haley/interpreter');
    final turns = [
      {'text': 'Where is the station?', 'lang': 'en'},
      {'text': 'Está a la derecha.', 'lang': 'es'},
      <String, Object?>{}, <String, Object?>{}, <String, Object?>{}, <String, Object?>{}, // a minute of quiet does not end it
      {'text': 'Haley, switch to French.', 'lang': 'en'},
      {'text': 'Good morning.', 'lang': 'en'},
      {'text': 'Stop interpreting.', 'lang': 'en'},
    ];
    messenger.setMockMethodCallHandler(ear, (c) async => switch (c.method) { 'listen' => turns.removeAt(0), 'model' => 'whisper-base', _ => '' });
    addTearDown(() => messenger.setMockMethodCallHandler(ear, null));
    final said = <String>[];
    final s = PolyglotDiplomatService.forTest((t, from, to) async => '$from>$to', (t, l) async => said.add('$l:$t'));
    expect(await s.hasEars(), isTrue);
    var closed = false;
    s.onOver = () => closed = true;
    await s.converse();
    expect(said, ['Spanish:English>Spanish', 'English:Spanish>English', 'English:Now English and French.', 'French:English>French', 'English:I stopped interpreting.']);
    expect(closed, isTrue);
    expect(s.history.map((m) => m.isFromUser), [true, false, true]);
    expect(s.conversing, isFalse);
    expect(turns, isEmpty);
  });

  test('detected language selects each real offline translation call', () async {
    const ear = MethodChannel('haley/interpreter');
    const models = MethodChannel('haley/models');
    const translator = MethodChannel('haley/translate');
    final service = PolyglotDiplomatService.instance;
    await service.endConversation(free: true);
    service.clearHistory();
    SharedPreferences.setMockInitialValues({'haley_online_allowed': true, 'ai_provider': 'ollama'});
    await SettingsService.instance.reloadFlags();
    service.sourceLanguage = 'English';
    service.targetLanguage = 'Spanish';
    service.isAutoSpeakEnabled = false;
    var onlineCalls = 0;
    AiService.instance.onlineForTest = (_) async {
      onlineCalls++;
      return 'not an offline result';
    };
    final heard = [
      {'text': 'Where is the station?', 'lang': 'en'},
      {'text': 'Do you have the map?', 'lang': 'en'},
      {'text': 'Tengo el mapa.', 'lang': 'es'},
      {'text': 'Merci beaucoup.', 'lang': 'fr'},
      {'text': 'Vamos a la plaza.', 'lang': 'es'},
      {'text': 'Stop interpreting.', 'lang': 'en'},
    ];
    final listened = <Map>[];
    final translated = <Map>[];
    final warmed = <Map>[];
    messenger.setMockMethodCallHandler(ear, (call) async {
      if (call.method == 'model') return 'whisper-base';
      if (call.method != 'listen') return null;
      listened.add(Map.of(call.arguments as Map));
      return heard.removeAt(0);
    });
    messenger.setMockMethodCallHandler(models, (_) async => ['online', 'm2m100']);
    messenger.setMockMethodCallHandler(translator, (call) async {
      final args = Map.of(call.arguments as Map);
      if (args['text'] == 'Hello') {
        warmed.add(args);
        return {'ok': true, 'result': 'Hola'};
      }
      translated.add(args);
      return {'ok': true, 'result': ['Donde esta la estacion?', 'Tienes el mapa?',
        'I have the map.', 'Let us go to the plaza.'][translated.length - 1]};
    });
    addTearDown(() async {
      await service.endConversation(free: true);
      service.isAutoSpeakEnabled = true;
      service.clearHistory();
      for (final channel in [ear, models, translator]) {
        messenger.setMockMethodCallHandler(channel, null);
      }
      AiService.instance.onlineForTest = null;
      SharedPreferences.setMockInitialValues({});
      await SettingsService.instance.reloadFlags();
    });

    await service.converse().timeout(const Duration(seconds: 8));
    expect(heard, isEmpty);
    expect(listened, hasLength(6));
    expect(listened, everyElement(allOf(containsPair('one', 'en'), containsPair('two', 'es'))));
    expect(warmed, [{'text': 'Hello', 'from': 'en', 'to': 'es', 'owner': 'interpreter'}]);
    expect(translated, [
      {'text': 'Where is the station?', 'from': 'en', 'to': 'es', 'owner': 'interpreter'},
      {'text': 'Do you have the map?', 'from': 'en', 'to': 'es', 'owner': 'interpreter'},
      {'text': 'Tengo el mapa.', 'from': 'es', 'to': 'en', 'owner': 'interpreter'},
      {'text': 'Vamos a la plaza.', 'from': 'es', 'to': 'en', 'owner': 'interpreter'},
    ]);
    expect(service.history.map((turn) => turn.isFromUser), [true, true, false, false]);
    expect(onlineCalls, 0);
    expect(service.conversing, isFalse);
  });
  test('the hands-free timeout is announced and closes the session', () async {
    const ear = MethodChannel('haley/interpreter');
    final original = PolyglotDiplomatService.longest;
    PolyglotDiplomatService.longest = const Duration(milliseconds: 1);
    addTearDown(() => PolyglotDiplomatService.longest = original);
    messenger.setMockMethodCallHandler(ear, (call) async {
      if (call.method == 'listen') {
        await Future<void>.delayed(const Duration(milliseconds: 5));
        return <String,Object?>{};
      }
      return '';
    });
    addTearDown(() => messenger.setMockMethodCallHandler(ear, null));
    final words = <String>[];
    final service = PolyglotDiplomatService.forTest((_, _, _) async => null, (text, _) async => words.add(text));
    var closed = false;
    service.onOver = () => closed = true;
    await service.converse();
    expect(words, ['I stopped interpreting after half an hour. Say "Haley, be my interpreter" to start a new session.']);
    expect(service.conversing, isFalse);
    expect(closed, isTrue);
  });

  test('the words are there to read before they are said', () async {
    final said = Completer<void>();
    final s = PolyglotDiplomatService.forTest((_, _, _) async => 'gracias', (_, _) => said.future);
    final done = s.translate(text: 'thank you', fromLang: 'English', toLang: 'Spanish');
    await pumpEventQueue();
    expect(s.history.single.translatedText, 'gracias');
    expect(s.speaking, isTrue);
    said.complete();
    await done;
    expect(s.speaking, isFalse);
    expect(s.isTranslating, isFalse);
  });

  test('interpreter text stays local even with an online-first translation preference', () async {
    SharedPreferences.setMockInitialValues({'haley_online_allowed': true, 'ai_provider': 'ollama'});
    await SettingsService.instance.reloadFlags();
    const models = MethodChannel('haley/models');
    const translation = MethodChannel('haley/translate');
    messenger.setMockMethodCallHandler(models, (c) async => c.method == 'line' ? ['online'] : null);
    var onlineCalls = 0;
    var available = true;
    AiService.instance.onlineForTest = (_) async {
      onlineCalls++;
      return 'Una respuesta de la red';
    };
    messenger.setMockMethodCallHandler(translation, (c) async {
      expect((c.arguments as Map)['text'], 'Private synthetic greeting');
      return available ? {'ok': true, 'result': 'Saludos desde el telefono'} : {'ok': false};
    });
    final service = PolyglotDiplomatService.instance;
    service.isAutoSpeakEnabled = false;
    addTearDown(() {
      service.isAutoSpeakEnabled = true;
      service.clearHistory();
      AiService.instance.onlineForTest = null;
      messenger.setMockMethodCallHandler(models, null);
      messenger.setMockMethodCallHandler(translation, null);
    });
    expect(await service.translate(text: 'Private synthetic greeting'), 'Saludos desde el telefono');
    available = false;
    expect(await service.translate(text: 'Private synthetic greeting'), isEmpty);
    expect(onlineCalls, 0);
  });

  test('closing a manual interpreter turn discards a late result', () async {
    const ear = MethodChannel('haley/interpreter');
    messenger.setMockMethodCallHandler(ear, (_) async => null);
    addTearDown(() => messenger.setMockMethodCallHandler(ear, null));
    final entered = Completer<void>();
    final response = Completer<String?>();
    final said = <String>[];
    final service = PolyglotDiplomatService.forTest((_, _, _) {
      entered.complete();
      return response.future;
    }, (s, _) async => said.add(s));
    final pending = service.translate(text: 'Synthetic fixture');
    await entered.future;
    await service.endConversation(free: true);
    response.complete('Respuesta sintetica');
    expect(await pending, isEmpty);
    expect(service.history, isEmpty);
    expect(said, isEmpty);
  });

  test('interpreter preview uses the verified offline device voice or leaves text visible', () async {
    const ear = MethodChannel('haley/interpreter');
    final spoken = <Map>[];
    var status = 'NO_OFFLINE_VOICE';
    messenger.setMockMethodCallHandler(ear, (call) async {
      expect(call.method, 'sayDeviceOffline');
      spoken.add(call.arguments as Map);
      return status;
    });
    addTearDown(() => messenger.setMockMethodCallHandler(ear, null));
    final service = PolyglotDiplomatService.forTest((_, _, _) async => null, (_, _) async {});
    await service.speakText('Prueba local', language: 'Spanish');
    expect(spoken.single, {'text': 'Prueba local', 'locale': 'es-ES'});
    expect(service.translationProblem, contains('No installed offline Spanish voice'));
    status = 'OK';
    service.cancelTranslation();
    await service.speakText('Deux mots', language: 'French');
    expect(spoken.last['locale'], 'fr-FR');
    expect(service.translationProblem, isNull);
  });

  test('an uncertain or third language is never translated as either participant', () async {
    const ear = MethodChannel('haley/interpreter');
    final turns = <Map<String, Object?>>[
      {'unrecognizedLanguage': true},
      {'text': 'Guten Morgen', 'lang': 'de'},
      {'text': 'Synthetic unidentified words'},
      {'text': 'Good morning.', 'lang': 'en'},
      {'text': 'Stop interpreting.', 'lang': 'en'},
    ];
    messenger.setMockMethodCallHandler(ear, (call) async =>
        call.method == 'listen' ? turns.removeAt(0) : null);
    addTearDown(() => messenger.setMockMethodCallHandler(ear, null));
    final spoken = <String>[];
    final translated = <String>[];
    final notices = <String>[];
    final service = PolyglotDiplomatService.forTest(
      (text, from, to) async {
        translated.add('$from>$to:$text');
        return 'Buenos dias';
      },
      (text, _) async => spoken.add(text),
    );
    service.addListener(() {
      final problem = service.translationProblem;
      if (problem != null) notices.add(problem);
    });
    await service.converse();
    expect(turns, isEmpty);
    expect(translated, ['English>Spanish:Good morning.']);
    expect(spoken, ['Buenos dias', 'I stopped interpreting.']);
    expect(service.history.single.originalText, 'Good morning.');
    expect(notices, contains(contains('could not identify that as English or Spanish')));
  });

  test('without its model it says so and stops', () async {
    const ear = MethodChannel('haley/interpreter');
    messenger.setMockMethodCallHandler(ear, (c) async => c.method == 'listen' ? {'problem': 'model'} : '');
    addTearDown(() => messenger.setMockMethodCallHandler(ear, null));
    final s = PolyglotDiplomatService.forTest((_, _, _) async => 'x', (_, _) async {});
    await s.converse();
    expect(s.needsEars, isTrue);
    expect(s.conversing, isFalse);
  });
}
