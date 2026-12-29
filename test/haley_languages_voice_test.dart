import 'package:flutter_test/flutter_test.dart';
import 'package:private_agent/services/haley_interpreter_languages.dart';
import 'package:private_agent/services/haley_interpreter_words.dart';
import 'package:private_agent/services/haley_model_vault_voice.dart';

// Review sweep, Dec 19: the swap and the Languages list are reachable by voice.
void main() {
  test('a spoken swap needs her name', () {
    for (final s in ['Haley, wrong language.', 'Haley that was Spanish', "Hey Haley, swap that", 'Haley, flip the last one around please']) {
      expect(HaleyInterpreterWords.swaps(s), isTrue, reason: s);
    }
    expect(HaleyInterpreterWords.swapNames('Haley, that was Spanish.'), 'Spanish');
    expect(HaleyInterpreterWords.swapNames('Haley, wrong language'), isNull);
    for (final s in ['Wrong language.', 'That was Spanish.', 'swap that', 'Haley, stop interpreting']) {
      expect(HaleyInterpreterWords.swaps(s), isFalse, reason: s);
    }
  });

  const spanish = InterpreterLanguage(name: 'Spanish', hears: true, translates: true, voice: LanguageVoice.none);
  const french = InterpreterLanguage(name: 'French', hears: true, translates: true, voice: LanguageVoice.haley);

  test('the Languages list opens by voice, at a named language, with its state', () async {
    final opened = <String?>[];
    var installer = 0;
    final voice = ModelVaultVoice(
        openLanguages: opened.add, languages: () async => const [spanish, french], getVoices: () async => ++installer > 0);
    expect(await voice.handle('Open languages'), 'Opening Languages in Model Vault. 1 of 2 languages are ready to speak.');
    expect(await voice.handle('Which languages can you speak?'), contains('1 of 2'));
    expect(await voice.handle('Get a Spanish voice'), allOf(startsWith('Spanish: Text only.'), contains('voice installer')));
    expect(installer, 1);
    expect(await voice.handle('Show the language list for French'), startsWith('French: Ready to speak.'));
    expect(installer, 1);
    expect(opened, [null, null, 'Spanish', 'French']);
    expect(ModelVaultVoice.parse('what language is this'), isNull);
    for (final other in ['what are the most spoken languages in the world', 'which programming languages should I learn',
        'add a voice note', 'add a voice memo', 'install voice access', 'show me languages of India']) {
      expect(ModelVaultVoice.parse(other), isNull, reason: other);
    }
    expect(ModelVaultVoice.parse('Haley, which languages can you translate?'), ModelVaultAsk.languages);
    expect(ModelVaultVoice.parse('download the French voice'), ModelVaultAsk.languages);
    expect(ModelVaultVoice.parse('open model vault'), ModelVaultAsk.open);
  });
}
