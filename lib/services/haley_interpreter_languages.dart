// What the interpreter can do in each of its languages on this phone: hear it, translate it and
// say it, each without the internet. Shown as the Languages list under Translation in Model
// Vault (owner, Dec 18: a collapsible list formatted like the other selections, showing each
// language's state). The weakest stage is named, so the owner sees why a language is limited.
import 'package:flutter/services.dart';

import 'haley_model_choices.dart';
import 'haley_translation.dart';
import 'polyglot_diplomat_service.dart';

enum LanguageVoice { haley, phone, none }

final class InterpreterLanguage {
  const InterpreterLanguage({required this.name, required this.hears, required this.translates, required this.voice});

  final String name;
  final bool hears, translates;
  final LanguageVoice voice;

  bool get ready => hears && translates && voice != LanguageVoice.none;

  /// The row's state, like every other vault row.
  String get state => !translates
      ? 'Translation unavailable'
      : !hears
          ? 'Cannot hear it yet'
          : voice == LanguageVoice.none
              ? 'Text only'
              : 'Ready to speak';

  /// Why, in plain words: the stage that limits it, or how it is spoken.
  String get detail => !translates
      ? 'No offline translator for it on this phone yet. A language pack, a translator under Translation above, or an online model adds it.'
      : !hears
          ? 'Haley needs Whisper, under Hearing other languages, to hear anything but English.'
          : switch (voice) {
              LanguageVoice.haley => 'Spoken in Haley\'s own voice.',
              LanguageVoice.phone => 'Spoken by the phone\'s offline $name voice.',
              LanguageVoice.none => 'Translations show as text. Get voice adds an offline $name voice from Android.',
            };
}

final class InterpreterLanguages {
  InterpreterLanguages._();

  static const _channel = MethodChannel('haley/interpreter');

  /// Pure: the list from what this phone has. [phoneCodes] are ISO 639 codes of installed offline voices.
  static List<InterpreterLanguage> of({
    required bool hears,
    required bool translates,
    required Set<String> haleySpeaks,
    required Set<String> phoneCodes,
    Set<String> packs = const {},
  }) =>
      [
        for (final name in PolyglotDiplomatService.supportedLanguages)
          if (name != 'English')
            InterpreterLanguage(
              name: name,
              hears: hears,
              translates: translates || _bothWays(packs, name),
              voice: haleySpeaks.contains(name)
                  ? LanguageVoice.haley
                  : phoneCodes.contains(_code(name))
                      ? LanguageVoice.phone
                      : LanguageVoice.none,
            ),
      ];

  /// A language pack counts only with both directions to and from English in place.
  static bool _bothWays(Set<String> packs, String name) {
    final code = HaleyTranslation.languages[name.toLowerCase()];
    return code != null && packs.contains('en>$code') && packs.contains('$code>en');
  }

  /// ISO 639 language of the interpreter's locale for [name], as Android names it.
  static String _code(String name) {
    final tag = PolyglotDiplomatService.localeFor(name) ?? '';
    final lang = tag.split('-').first;
    // Android reports some languages by their older codes.
    return switch (lang) { 'he' => 'iw', 'id' => 'in', 'fil' => 'fil', _ => lang };
  }

  /// A local model in [job] that is on the phone and can run here.
  static bool usable(List<ModelChoice> choices, String job) =>
      choices.any((c) => c.job == job && !c.online && c.present && c.blocked.isEmpty);

  /// Reads the voices from the phone and builds the list.
  static Future<List<InterpreterLanguage>> read(List<ModelChoice> choices) async {
    var haley = <String>{}, phone = <String>{};
    try {
      final v = await _channel.invokeMapMethod<String, Object?>('voices'); // native answers within 8 seconds
      haley = {for (final x in (v?['haley'] as List?) ?? const []) '$x'};
      phone = {for (final x in (v?['phone'] as List?) ?? const []) '$x'};
      // Android names Filipino "fil" or "tl".
      if (phone.contains('tl')) phone.add('fil');
    } catch (_) {}
    final packs = (await HaleyTranslation.packs()).toSet();
    return of(hears: usable(choices, 'languages'), translates: usable(choices, 'translate'), haleySpeaks: haley, phoneCodes: phone, packs: packs);
  }

  /// Opens Android's own voice installer; false when the phone has none.
  static Future<bool> getVoices() async {
    try {
      return await _channel.invokeMethod<bool>('installVoices') ?? false;
    } catch (_) {
      return false;
    }
  }
}
