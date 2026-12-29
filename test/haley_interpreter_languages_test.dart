import 'dart:async';

import 'package:flutter_test/flutter_test.dart';
import 'package:private_agent/services/haley_interpreter_languages.dart';
import 'package:private_agent/services/polyglot_diplomat_service.dart';

void main() {
  InterpreterLanguage find(List<InterpreterLanguage> all, String name) => all.firstWhere((l) => l.name == name);

  test('every interpreter language but English is listed once', () {
    final all = InterpreterLanguages.of(hears: true, translates: true, haleySpeaks: const {}, phoneCodes: const {});
    expect(all.length, 34);
    expect(all.map((l) => l.name).toSet().length, 34);
    expect(all.any((l) => l.name == 'English'), isFalse);
  });

  test('Haley speaks hers, the phone its installed voices, the rest are text only', () {
    final all = InterpreterLanguages.of(
        hears: true, translates: true, haleySpeaks: const {'Spanish'}, phoneCodes: const {'es', 'ja', 'iw', 'in', 'fil'});
    expect(find(all, 'Spanish').voice, LanguageVoice.haley);
    expect(find(all, 'Japanese').voice, LanguageVoice.phone);
    expect(find(all, 'Hebrew').voice, LanguageVoice.phone); // Android names Hebrew "iw"
    expect(find(all, 'Indonesian').voice, LanguageVoice.phone); // and Indonesian "in"
    expect(find(all, 'Filipino').voice, LanguageVoice.phone);
    expect(find(all, 'Swahili').voice, LanguageVoice.none);
    expect(find(all, 'Swahili').state, 'Text only');
    expect(find(all, 'Japanese').state, 'Ready to speak');
    expect(find(all, 'Japanese').ready, isTrue);
  });

  test('a language pack makes its language translate only with both directions', () {
    final one = InterpreterLanguages.of(hears: true, translates: false, haleySpeaks: const {}, phoneCodes: const {'es'}, packs: const {'en>es'});
    expect(find(one, 'Spanish').state, 'Translation unavailable');
    final both = InterpreterLanguages.of(
        hears: true, translates: false, haleySpeaks: const {}, phoneCodes: const {'es'}, packs: const {'en>es', 'es>en'});
    expect(find(both, 'Spanish').state, 'Ready to speak');
    expect(find(both, 'French').state, 'Translation unavailable');
  });

  test('the limiting stage is named first: translator, then hearing', () {
    final noTranslator = InterpreterLanguages.of(hears: true, translates: false, haleySpeaks: const {'Spanish'}, phoneCodes: const {});
    expect(find(noTranslator, 'Spanish').state, 'Translation unavailable');
    expect(find(noTranslator, 'Spanish').ready, isFalse);
    final deaf = InterpreterLanguages.of(hears: false, translates: true, haleySpeaks: const {'Spanish'}, phoneCodes: const {});
    expect(find(deaf, 'Spanish').state, 'Cannot hear it yet');
    expect(find(deaf, 'Spanish').detail, contains('Whisper'));
  });

  test('a turn heard in the wrong language is translated the other way in its place', () async {
    final asked = <String>[];
    final spoken = <String>[];
    final s = PolyglotDiplomatService.forTest((t, from, to) async {
      asked.add('$from>$to');
      return '[$to] $t';
    }, (t, l) async => spoken.add(l));
    await s.translate(text: 'Muchas gracias', fromLang: 'English', toLang: 'Spanish');
    expect(s.history.single.targetLanguage, 'Spanish');
    await s.swapLast();
    expect(asked, ['English>Spanish', 'Spanish>English']);
    expect(s.history.length, 1);
    expect(s.history.single.sourceLanguage, 'Spanish');
    expect(s.history.single.translatedText, '[English] Muchas gracias');
    expect(spoken.last, 'English');
  });

  test('a failed swap keeps the old turn', () async {
    var fail = false;
    final s = PolyglotDiplomatService.forTest((t, from, to) async => fail ? null : 'x', (t, l) async {});
    await s.translate(text: 'hola', fromLang: 'English', toLang: 'Spanish');
    fail = true;
    expect(await s.swapLast(), '');
    expect(s.history.single.sourceLanguage, 'English');
  });

  test('a swap cut short by Clear or a newer turn restores nothing and says nothing', () async {
    for (final interrupt in ['clear', 'newer']) {
      final gate = Completer<String?>();
      var swapping = false;
      final spoken = <String>[];
      final s = PolyglotDiplomatService.forTest((t, from, to) async => swapping ? gate.future : '[$to] $t', (t, l) async => spoken.add(t));
      await s.translate(text: 'hola', fromLang: 'English', toLang: 'Spanish');
      spoken.clear();
      swapping = true;
      final swap = s.swapLast();
      expect(s.history.single.sourceLanguage, 'English'); // still shown while it works
      if (interrupt == 'clear') {
        s.clearHistory();
      } else {
        s.cancelTranslation();
      }
      gate.complete('[English] hola');
      expect(await swap, '');
      expect(s.history.where((m) => m.sourceLanguage == 'Spanish'), isEmpty, reason: interrupt);
      if (interrupt == 'clear') expect(s.history, isEmpty);
      expect(spoken, isEmpty, reason: interrupt);
    }
  });
}
