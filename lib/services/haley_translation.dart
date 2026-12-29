// Offline translation by voice or typing ("translate good morning to Spanish",
// "how do you say thank you in Japanese"). Ported from Studio LocalTranslation
// (M2M100 418M); runs on the phone through haley/translate. A phone too small for the
// translator asks the owner's online model instead (the model screen's order decides).
import 'package:flutter/services.dart';

import 'ai_service.dart';
import 'haley_model_choices.dart';
import 'haley_model_manager.dart' show HaleyModelManager, ModelBusy, ModelKind;
import 'haley_voice_runtime.dart';

typedef TranslateCall = Future<Map<String, Object?>> Function(String text, String from, String to);

final class TranslationRequest {
  const TranslationRequest(this.text, this.from, this.to);
  final String text;
  final String from;
  final String to;
}

final class HaleyTranslation {
  HaleyTranslation([TranslateCall? call]) : _call = call ?? _channelCall;
  final TranslateCall _call;

  /// Private input never enters the general, potentially online lineup.
  factory HaleyTranslation.offline() => HaleyTranslation(
    (text, from, to) => _channelCall(text, from, to, allowOnline: false),
  );

  /// The one call every translation goes through: {ok, result}.
  static Future<Map<String, Object?>> run(String text, String from, String to) => _channelCall(text, from, to);

  static const _channel = MethodChannel('haley/translate');
  static String? guessLanguage(String text, {bool confident = false}) {
    int count(RegExp r) => r.allMatches(text).length;
    final letters = count(RegExp(r'\p{L}', unicode: true));
    if (letters == 0) return confident ? null : 'en';
    final scripts = <String, int>{
      'ja': count(RegExp(r'[぀-ヿ]')),
      'ko': count(RegExp(r'[가-힯]')),
      'zh': count(RegExp(r'[一-鿿]')),
      'ru': count(RegExp(r'[Ѐ-ӿ]')),
      'ar': count(RegExp(r'[؀-ۿ]')),
      'he': count(RegExp(r'[֐-׿]')),
      'el': count(RegExp(r'[Ͱ-Ͽ]')),
      'bn': count(RegExp(r'[\u0980-\u09ff]')),
      'pa': count(RegExp(r'[\u0a00-\u0a7f]')),
      'ta': count(RegExp(r'[\u0b80-\u0bff]')),
      'te': count(RegExp(r'[\u0c00-\u0c7f]')),
      'hi': count(RegExp(r'[ऀ-ॿ]')),
      'th': count(RegExp(r'[฀-๿]')),
    };
    // Kana marks Japanese even beside Chinese characters.
    if (scripts['ja']! > 0) return 'ja';
    final top = scripts.entries.reduce((a, b) => a.value >= b.value ? a : b);
    if (top.value * 3 >= letters) return top.key;
    const words = _commonWords;
    final tokens = text.toLowerCase().split(RegExp(r'[^\p{L}]+', unicode: true)).where((w) => w.isNotEmpty).toList();
    var best = 'en';
    var bestScore = 0.0;
    for (final e in words.entries) {
      final set = e.value.toSet();
      final score = tokens.where(set.contains).length + (e.key == 'en' ? 0.5 : 0.0);
      if (score > bestScore) {
        best = e.key;
        bestScore = score;
      }
    }
    if (RegExp('[ñ¿¡]').hasMatch(text)) return 'es';
    if (RegExp('[ß]').hasMatch(text)) return 'de';
    return confident && bestScore < 2 ? null : best;
  }

  static const _commonWords = {
    'en': ['the', 'and', 'of', 'to', 'is', 'in', 'for', 'with', 'you', 'this'],
    'es': ['el', 'la', 'de', 'que', 'y', 'los', 'las', 'por', 'para', 'con', 'del', 'una'],
    'fr': ['le', 'la', 'les', 'de', 'des', 'et', 'est', 'pour', 'avec', 'une', 'du', 'vous'],
    'de': ['der', 'die', 'das', 'und', 'ist', 'nicht', 'mit', 'für', 'ein', 'eine', 'zu', 'bitte'],
    'it': ['il', 'la', 'di', 'che', 'e', 'per', 'con', 'una', 'del', 'non', 'sono', 'gli'],
    'pt': ['o', 'a', 'de', 'que', 'e', 'do', 'da', 'para', 'com', 'não', 'uma', 'os'],
    'nl': ['de', 'het', 'een', 'en', 'van', 'is', 'niet', 'met', 'voor', 'op', 'zijn', 'dat'],
  };

  /// Reject visible failures before moving to the next translator. Short Latin
  /// answers often have no distinct language markers. Do not assume English.
  static bool plausible(String source, String target, Object? result) {
    if (result is! String || result.trim().isEmpty) return false;
    String bare(String s) => s.toLowerCase().replaceAll(RegExp(r'[^\p{L}\p{N}]', unicode:true),'');
    // "No", "Taxi", "Hotel" are the same in both: only more than one word handed back unchanged is a failure.
    final echo = bare(source)==bare(result) && source.trim().split(RegExp(r'\s+')).length > 1;
    if (echo || !RegExp(r'\p{L}',unicode:true).hasMatch(result)) return false;
    final lang=guessLanguage(result,confident:true);
    const scripts={'ru':'ru uk bg sr','ar':'ar fa ur','zh':'zh ja','ja':'ja','ko':'ko','hi':'hi','el':'el','he':'he','th':'th','bn':'bn','pa':'pa','ta':'ta','te':'te'};
    if (scripts.containsKey(lang)) return scripts[lang]!.split(' ').contains(target);
    if (scripts.values.any((codes)=>codes.split(' ').contains(target)) && target!='sr') return false;
    if (lang==null || lang==target || !const {'en','es','de','fr','it','pt','nl'}.contains(target)) return true;
    // Neighbours share small words ("la", "de"): wrong only when none of the target's own are there.
    final own = (_commonWords[target] ?? const <String>[]).toSet();
    return result.toLowerCase().split(RegExp(r'[^\p{L}]+', unicode: true)).any(own.contains);
  }

    /// Stops the phone's translator for [owner]'s turns only (the interpreter's Stop, Close or Clear).
  static Future<void> stop(String owner) async {
    _stops[owner] = (_stops[owner] ?? 0) + 1; // nothing of this owner's starts after this
    try {
      await _channel.invokeMethod<Object?>('cancel', {'owner': owner});
    } catch (_) {}
  }

  static Future<Map<String, Object?>> _channelCall(String text, String from, String to,
      {bool allowOnline = true, String? owner}) async {
    // Taken before the first wait: a Stop from this owner at any point after ends the whole turn,
    // with no other translator started.
    final stops = owner == null ? 0 : _stops[owner] ?? 0;
    bool stopped() => owner != null && (_stops[owner] ?? 0) != stops;
    const halted = {'ok': false, 'result': 'Translation stopped.', 'cancelled': true};
    // Each translator in the owner's order until one answers: the online model, the phone's
    // conversation model, the small translator.
    final chosen = await HaleyModelChoices.instance.line('translate');
    if (stopped()) return halted;
    // A language pack for this direction is the phone's own translator for it (owner, Dec 18:
    // opt-in packs): it stays in the line after the owner's choices even where the big one is not.
    // A pack is far smaller than the big small translator: it is asked for its own memory, so a
    // phone with room only for the pack still translates (review sweep, Dec 19: the Motorola).
    final pack = (await packs()).contains('$from>$to');
    if (stopped()) return halted;
    final line = allowOnline ? [...chosen, if (pack && !chosen.contains('m2m100')) 'm2m100'] : [
      for (final id in chosen) if (id != 'online') id,
      if (!chosen.contains('m2m100')) 'm2m100',
    ];
    final name = languageName(from) ?? from, into = languageName(to) ?? to;
    Map<String, Object?>? online;
    String? full;
    var rejected = false, smallTried = false;
    bool accept(Map<String,Object?>? out) {
      if (out?['ok'] != true) return false;
      if (plausible(text,to,out?['result'])) return true;
      rejected = true;
      return false;
    }
    var asked = false; // every phone model in the line is the one conversation model: one try
    // A model on the phone takes the one place for big models and needs free memory. The online one
    // needs neither, so a phone that is full or too small still translates with it.
    Future<Map<String, Object?>?> here(Future<Map<String, Object?>?> Function() job, {int? need}) async {
      try {
        // Memory may take a while to free: a Stop meanwhile means the job never starts.
        return await HaleyVoiceRuntime.instance.models
            .run(ModelKind.translation, () async => stopped() ? halted : await job(), voice: true, needBytes: need);
      } on ModelBusy catch (e) {
        full = e.message;
        return null;
      }
    }

    // The interpreter can run before the model catalog is connected.
    // Preserve its local bridge and apply the same checks to its answer.
    for (final id in line.isEmpty ? const ['m2m100'] : line) {
      if (stopped()) return halted;
      if (id == 'online') {
        if (!allowOnline) continue;
        online = await AiService.instance.translateOnline(text, name, into);
        if (accept(online)) return online;
      } else if (id == 'm2m100') {
        if (smallTried) continue;
        smallTried = true;
        var r = await here(() => _small(text, from, to, owner: owner, packOnly: pack), need: pack ? HaleyModelManager.packBytes : null);
        if (r?['cancelled'] == true || stopped()) return halted; // a stop is the end, never a reason to try another
        if (pack && r?['code'] == 'UNAVAILABLE') {
          // The pack went missing or failed its check: the big translator asks for its own room.
          r = await here(() => _small(text, from, to, owner: owner));
          if (r?['cancelled'] == true || stopped()) return halted;
        }
        if (accept(r)) return r!;
      } else if (!asked) {
        asked = true;
        Future<Map<String, Object?>> chat() async =>
            stopped() ? halted : {'result': await AiService.instance.translateHere(text, name, into)};
        // Already in memory, it needs no more of it; busy with something else, it says so itself.
        final loaded = await AiService.instance.phoneModelLoaded();
        if (stopped()) return halted; // A stop while asking about the resident model
        final said = loaded ? await chat() : await here(chat);
        if (said?['cancelled'] == true || stopped()) return halted;
        if (said != null && accept({'ok': true, ...said})) return {'ok': true, ...said};
      }
    }
    if (rejected) return const {'ok':false,'result':'No translator returned a reliable translation.'};
    if (online != null) return online;
    if (full == null) return const {'ok':false,'result':'No translator is available.'};
    return {'ok': false, 'result': full, 'busy': true};
  }

  static final Map<String, int> _stops = {};

  /// The installed language-pack directions, as "en>es".
  static Future<List<String>> packs() async {
    try {
      return [for (final d in await _channel.invokeListMethod<Object?>('packs') ?? const []) '$d'];
    } catch (_) {
      return const [];
    }
  }

  static Future<Map<String, Object?>> _small(String text, String from, String to, {String? owner, bool packOnly = false}) async {
    const none = {'ok': false, 'result': 'Translation did not answer.'};
    try {
      return await _channel.invokeMapMethod<String, Object?>(
              'translate', {'text': text, 'from': from, 'to': to, if (owner != null) 'owner': owner, if (packOnly) 'packOnly': true}) ??
          none;
    } on PlatformException {
      return none;
    } on MissingPluginException {
      return const {'ok': false, 'result': 'Translation is not in this build.'};
    }
  }

  /// Spoken language names to M2M100 codes (the common ones; all 100 codes work by code).
  static const languages = {
    'english': 'en', 'spanish': 'es', 'french': 'fr', 'german': 'de', 'italian': 'it', 'portuguese': 'pt',
    'dutch': 'nl', 'russian': 'ru', 'ukrainian': 'uk', 'polish': 'pl', 'czech': 'cs', 'greek': 'el',
    'turkish': 'tr', 'arabic': 'ar', 'hebrew': 'he', 'persian': 'fa', 'hindi': 'hi', 'bengali': 'bn',
    'urdu': 'ur', 'punjabi': 'pa', 'tamil': 'ta', 'telugu': 'te', 'chinese': 'zh', 'mandarin': 'zh',
    'japanese': 'ja', 'korean': 'ko', 'vietnamese': 'vi', 'thai': 'th', 'indonesian': 'id', 'malay': 'ms',
    'filipino': 'tl', 'tagalog': 'tl', 'swahili': 'sw', 'swedish': 'sv', 'norwegian': 'no', 'danish': 'da',
    'finnish': 'fi', 'hungarian': 'hu', 'romanian': 'ro', 'bulgarian': 'bg', 'serbian': 'sr', 'croatian': 'hr',
    'irish': 'ga', 'welsh': 'cy', 'afrikaans': 'af', 'zulu': 'zu', 'yoruba': 'yo', 'somali': 'so',
  };

  static final _translate = RegExp(
      r"^(?:haley[, ]+)?(?:please )?translate (.+?)(?: from (\w+))? (?:to|into) (\w+)[.!?]?$",
      caseSensitive: false);
  // "How do you say X in French", "say X in Japanese", "what is X in Spanish" (the language
  // must be a known one, so "what is the weather in London" is not a translation).
  static final _sayIn = RegExp(
      r"^(?:haley[, ]+)?(?:how (?:do|would|can) (?:you|i) say|say|what(?:'s| is)) (.+?) in (\w+)[.!?]?$",
      caseSensitive: false);

  /// Parses an owner request, or null when it is not a translation request.
  static TranslationRequest? parse(String transcript) {
    final t = transcript.trim();
    final m = _translate.firstMatch(t);
    if (m != null) {
      final to = languages[m.group(3)!.toLowerCase()];
      final from = m.group(2) == null ? 'en' : languages[m.group(2)!.toLowerCase()];
      if (to == null || from == null || to == from) return null;
      return TranslationRequest(_unquote(m.group(1)!), from, to);
    }
    final s = _sayIn.firstMatch(t);
    if (s != null) {
      final to = languages[s.group(2)!.toLowerCase()];
      if (to == null || to == 'en') return null;
      return TranslationRequest(_unquote(s.group(1)!), 'en', to);
    }
    return null;
  }

  static String _unquote(String s) => s.trim().replaceAll(RegExp(r'''^["'“‘]+|["'”’]+$'''), '');

  /// Spoken reply for [transcript], or null when it is not a translation request.
  Future<String?> answer(String transcript) async {
    final r = parse(transcript);
    if (r == null) return null;
    if (r.text.isEmpty || r.text.length > 500) return 'Say up to 500 characters to translate.';
    return translateText(r.text, r.from, r.to);
  }

  /// The one translation call behind both the voice request and the manual
  /// Haley Tools card. Always returns a speakable sentence.
  Future<String> translateText(String text, String from, String to) async {
    final s = text.trim();
    if (s.isEmpty || s.length > 500) return 'Say up to 500 characters to translate.';
    if (from == to) return 'Choose two different languages.';
    final out = await _call(s, from, to);
    if (out['ok'] == true) return '${out['result']}';
    final instead = await HaleyModelChoices.instance.offer('translate');
    return 'I could not translate that: ${out['result']}${instead.isEmpty ? '' : ' $instead'}';
  }

  /// Camera and circle text is private live input. It never enters the general
  /// translator lineup, which can send explicitly typed text to an online model.
  static Future<String> translateCameraText(String text, String from, String to) async {
    final s = text.trim();
    try {
      final pack = (await packs()).contains('$from>$to');
      var out = await HaleyVoiceRuntime.instance.models.run(ModelKind.translation, () => _small(s, from, to, packOnly: pack),
          voice: true, needBytes: pack ? HaleyModelManager.packBytes : null);
      if (pack && out['code'] == 'UNAVAILABLE') {
        out = await HaleyVoiceRuntime.instance.models.run(ModelKind.translation, () => _small(s, from, to), voice: true);
      }
      final result = out['result'];
      if (out['ok'] == true && plausible(s, to, result)) {
        return (result as String).trim();
      }
      throw StateError('I could not translate that on this phone. The text was not sent online.');
    } on ModelBusy catch (e) {
      throw StateError(e.message);
    }
  }

  /// Live conversations may include another speaker. Even an online-first
  /// translation preference must not send their words to a provider.
  static Future<String?> translateConversationText(String text, String from, String to) =>
      HaleyTranslation((s, f, t) => _channelCall(s, f, t, allowOnline: false, owner: 'interpreter'))
          .translateRaw(text, from, to);

  /// One piece of a reviewed document: the translated text, or null on any
  /// failure (the caller then keeps the original text unchanged). Throws [ModelBusy], with its
  /// reason in words, when there was no room for a translator.
  Future<String?> translateRaw(String text, String from, String to) async {
    final s = text.trim();
    if (s.isEmpty || s.length > 500 || from == to) return null;
    try {
      final out = await _call(s, from, to);
      final r = out['result'];
      if (out['busy'] == true) throw ModelBusy('$r');
      return out['ok'] == true && r is String && r.trim().isNotEmpty ? r.trim() : null;
    } on ModelBusy {
      rethrow;
    } catch (_) {
      return null;
    }
  }

  /// "Spanish" for "es"; null for a code Haley does not name.
  static String? languageName(String code) {
    for (final e in languages.entries) {
      if (e.value == code) return e.key[0].toUpperCase() + e.key.substring(1);
    }
    return null;
  }
}
