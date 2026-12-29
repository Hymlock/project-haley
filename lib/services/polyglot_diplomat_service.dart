import 'dart:async';
import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'haley_model_manager.dart' show ModelBusy;
import 'haley_interpreter_words.dart';
import 'haley_translation.dart';
import 'haley_speech_text.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:volume_controller/volume_controller.dart';
import 'voice_service.dart';

/// A single spoken translation turn in Polyglot Diplomat.
class PolyglotMessage {
  final String originalText;
  final String sourceLanguage;
  final String translatedText;
  final String targetLanguage;
  final DateTime timestamp;
  final bool isFromUser;

  PolyglotMessage({
    required this.originalText,
    required this.sourceLanguage,
    required this.translatedText,
    required this.targetLanguage,
    required this.timestamp,
    required this.isFromUser,
  });
}

/// 🌐 "Polyglot Diplomat" — Live Real-Time Two-Way Voice Translator
///
/// Enables seamless diplomatic conversation between speakers of different languages.
/// Supports instantaneous neural translation, phonetic transliteration, and native
/// accent spoken voice playback.
typedef InterpreterVoice = Future<void> Function(String text, String language);
typedef LocalInterpreter = Future<String?> Function(String text, String from, String to);

class PolyglotDiplomatService extends ChangeNotifier {
  PolyglotDiplomatService._({LocalInterpreter? translate, InterpreterVoice? speak})
      : _own = translate == null, _translate = translate ?? _translateOffline {
    _speak = speak ?? _speakIn;
  }

  @visibleForTesting
  factory PolyglotDiplomatService.forTest(LocalInterpreter translate, InterpreterVoice speak) =>
      PolyglotDiplomatService._(translate: translate, speak: speak);

  final LocalInterpreter _translate;
  final bool _own; // the phone's own translator and voices, not a test's
  late final InterpreterVoice _speak;

  /// Neither a cloud conversation provider nor a network-required speech
  /// voice may receive live conversation text.
  Future<void> _speakIn(String text, String language) async {
    final turn = _talk, ticket = _epoch;
    bool active() => turn == _talk && ticket == _epoch;
    try {
      if (await VolumeController.instance.getVolume() == 0) {
        if (active()) {
          _translationProblem = 'Media volume is muted. Read the translation here, or turn up the volume to hear it.';
          notifyListeners();
        }
        return;
      }
    } catch (_) {}
    if (!active()) return;
    if (language == 'English') {
      await VoiceService.instance.speak(text, preserveWording: true, privateAccount: true);
      return;
    }
    try {
      final hers = await _ear.invokeMethod<bool>('say', {'text': haleySayable(text), 'language': language})
          .timeout(Duration(seconds: 20 + text.length ~/ 4));
      if (hers == true || !active()) return;
    } on TimeoutException {
      if (!active()) return;
      await _ear.invokeMethod<void>('stop').catchError((_) {});
    } catch (_) {}
    if (active()) await _speakDeviceOffline(text, language, active);
  }

  Future<void> _speakDeviceOffline(String text, String language, bool Function() active) async {
    final locale = _languageLocaleMap[language];
    if (!active() || locale == null) return;
    var status = 'FAILED';
    try {
      status = await _ear.invokeMethod<String>('sayDeviceOffline', {
        'text': haleySayable(text), 'locale': locale,
      }).timeout(Duration(seconds: 12 + text.length ~/ 3)) ?? 'FAILED';
    } on TimeoutException {
      if (active()) await _ear.invokeMethod<void>('stop').catchError((_) {});
    } catch (_) {}
    if (!active() || status == 'OK' || status == 'CANCELLED') return;
    _translationProblem = switch (status) {
      'NO_OFFLINE_VOICE' => 'No installed offline $language voice. You can still read the translation here.',
      'LOCKED' => 'Unlock the phone to hear the translation.',
      _ => 'The phone could not speak the $language translation. You can still read it here.',
    };
    notifyListeners();
  }
  Future<void> _warm = Future.value();

  /// The first translation loads the model (18 seconds on the RedMagic, then under one) and the
  /// phone's voice: both are got ready while she starts to listen, using only local engines.
  Future<void> _getReady(String one, String two) async {
    if (!_own) return;
    try {
      final other = one == 'English' ? two : one;
      unawaited(_ear.invokeMethod<bool>('voiceReady', {'language': other}).then<void>((_) {}, onError: (_) {}));
      await _translate('Hello', one, two);
    } catch (_) {
      // The real one says what is wrong.
    }
  }

  static Future<String?> _translateOffline(String text, String from, String to) async {
    final sourceCode = HaleyTranslation.languages[from.toLowerCase()]!;
    final targetCode = HaleyTranslation.languages[to.toLowerCase()]!;
    return HaleyTranslation.translateConversationText(text, sourceCode, targetCode);
  }

  static final PolyglotDiplomatService instance = PolyglotDiplomatService._();

  String _sourceLanguage = 'English';
  String _targetLanguage = 'Spanish';
  bool _isAutoSpeakEnabled = true;
  bool _isTranslating = false;
  bool _speaking = false;

  /// Saying the translation, whose words are already on the screen.
  bool get speaking => _speaking;
  int _epoch = 0;
  String? _translationProblem;
  String? get translationProblem => _translationProblem;
  final List<PolyglotMessage> _history = [];

  static const List<String> supportedLanguages = [
    'English',
    'Spanish',
    'French',
    'German',
    'Hindi',
    'Arabic',
    'Japanese',
    'Chinese',
    'Russian',
    'Portuguese',
    'Italian',
    'Urdu',
    'Turkish',
    'Korean',
    'Vietnamese',
    'Filipino',
    'Thai',
    'Indonesian',
    'Malay',
    'Polish',
    'Ukrainian',
    'Dutch',
    'Swedish',
    'Norwegian',
    'Danish',
    'Finnish',
    'Greek',
    'Czech',
    'Hungarian',
    'Romanian',
    'Hebrew',
    'Persian',
    'Bengali',
    'Tamil',
    'Swahili',
  ];

  /// The speaking locale for an interpreter language, such as es-ES for Spanish.
  static String? localeFor(String language) => _languageLocaleMap[language];

  static const Map<String, String> _languageLocaleMap = {
    'English': 'en-US',
    'Spanish': 'es-ES',
    'French': 'fr-FR',
    'German': 'de-DE',
    'Hindi': 'hi-IN',
    'Arabic': 'ar-SA',
    'Japanese': 'ja-JP',
    'Chinese': 'zh-CN',
    'Russian': 'ru-RU',
    'Portuguese': 'pt-BR',
    'Italian': 'it-IT',
    'Urdu': 'ur-PK',
    'Turkish': 'tr-TR',
    'Korean': 'ko-KR',
    'Vietnamese': 'vi-VN',
    'Filipino': 'fil-PH',
    'Thai': 'th-TH',
    'Indonesian': 'id-ID',
    'Malay': 'ms-MY',
    'Polish': 'pl-PL',
    'Ukrainian': 'uk-UA',
    'Dutch': 'nl-NL',
    'Swedish': 'sv-SE',
    'Norwegian': 'nb-NO',
    'Danish': 'da-DK',
    'Finnish': 'fi-FI',
    'Greek': 'el-GR',
    'Czech': 'cs-CZ',
    'Hungarian': 'hu-HU',
    'Romanian': 'ro-RO',
    'Hebrew': 'he-IL',
    'Persian': 'fa-IR',
    'Bengali': 'bn-BD',
    'Tamil': 'ta-IN',
    'Swahili': 'sw-KE',
  };

  String get sourceLanguage => _sourceLanguage;
  String get targetLanguage => _targetLanguage;
  bool get isAutoSpeakEnabled => _isAutoSpeakEnabled;
  bool get isTranslating => _isTranslating;
  List<PolyglotMessage> get history => List.unmodifiable(_history);

  set sourceLanguage(String val) {
    if (supportedLanguages.contains(val)) {
      if (val == _targetLanguage) _targetLanguage = _sourceLanguage;
      _sourceLanguage = val;
      _keep();
      notifyListeners();
    }
  }

  set targetLanguage(String val) {
    if (supportedLanguages.contains(val)) {
      if (val == _sourceLanguage) _sourceLanguage = _targetLanguage;
      _targetLanguage = val;
      _keep();
      notifyListeners();
    }
  }

  set isAutoSpeakEnabled(bool val) {
    _isAutoSpeakEnabled = val;
    notifyListeners();
  }

  /// The two languages used last, kept for the next time.
  static const keyLanguages = 'haley_interpreter_languages';
  void _keep() => unawaited(SharedPreferences.getInstance()
      .then((p) => p.setStringList(keyLanguages, [_sourceLanguage, _targetLanguage]))
      .then((_) {}, onError: (_) {}));

  /// The languages used last, or the ones [named] in the request: one is the other person's.
  Future<void> prepare([List<String> named = const []]) async {
    try {
      final kept = (await SharedPreferences.getInstance()).getStringList(keyLanguages) ?? const [];
      if (kept.length == 2 && kept.every(supportedLanguages.contains) && kept[0] != kept[1]) {
        _sourceLanguage = kept[0];
        _targetLanguage = kept[1];
      }
    } catch (_) {}
    final known = [for (final n in named) if (supportedLanguages.contains(n)) n];
    if (known.length > 1) {
      _sourceLanguage = known[0];
      _targetLanguage = known[1];
    } else if (known.length == 1 && known[0] != _sourceLanguage) {
      _targetLanguage = known[0];
    }
    final missing = [for (final n in named) if (!supportedLanguages.contains(n)) n];
    _translationProblem = missing.isEmpty ? null : 'The interpreter does not support ${missing.join(' or ')}. Choose a language from the list.';
    if (known.isNotEmpty) _keep();
    notifyListeners();
  }

  // ---------------------------------------------------------------- hands-free, both ways
  static const _ear = MethodChannel('haley/interpreter');
  int _talk = 0;

  /// Ends a conversation with Haley herself that still holds the microphone.
  static Future<void> Function()? takeMicrophone;
  bool _conversing = false;
  String _hearing = '';
  bool _needsEars = false;

  bool get conversing => _conversing;

  /// What the ear is doing: opening, listening, hearing, writing, or ''.
  String get hearing => _hearing;

  /// The phone has no model that hears other languages.
  bool get needsEars => _needsEars;

  Future<bool> hasEars() async {
    try {
      _needsEars = (await _ear.invokeMethod<String>('model') ?? '').isEmpty;
    } catch (_) {
      _needsEars = true;
    }
    notifyListeners();
    return !_needsEars;
  }

  /// Listens, tells which of the two languages was spoken, says it in the other one, and listens
  /// again until somebody ends it, it goes quiet, or the half-hour limit is reached. Nothing in it
  /// needs a button (owner, Dec 14).
  Future<void> converse() {
    if (_conversing || _isTranslating) return Future.value();
    final mine = ++_talk;
    _conversing = true;
    _translationProblem = null;
    notifyListeners();
    // One that was just stopped lets go of the microphone first.
    final before = _loop;
    return _loop = before.then((_) => _converse(mine));
  }

  Future<void> _loop = Future.value();

  Future<void> _converse(int mine) async {
    if (mine != _talk) return;
    final watch = Timer.periodic(const Duration(milliseconds: 300), (_) async {
      String now;
      try {
        now = await _ear.invokeMethod<String>('state') ?? '';
      } catch (_) {
        now = '';
      }
      if (mine != _talk || now == _hearing) return;
      _hearing = now;
      notifyListeners();
    });
    var quiet = 0, trouble = 0;
    var over = false;
    var ending = 'I stopped interpreting.';
    try {
      await _ear.invokeMethod<void>('awake', true).catchError((_) {});
      if (mine != _talk) return;
      await takeMicrophone?.call();
      if (mine != _talk) return;
      unawaited(_warm = _getReady(_sourceLanguage, _targetLanguage));
      final began = DateTime.now();
      while (mine == _talk) {
        // Left open, it would go on translating whatever is said nearby (owner, Dec 14): after half
        // an hour it ends and says so; starting it again is one sentence.
        if (DateTime.now().difference(began) > longest) {
          ending = 'I stopped interpreting after half an hour. Say "Haley, be my interpreter" to start a new session.';
          over = true;
          break;
        }
        final one = _sourceLanguage, two = _targetLanguage;
        final a = HaleyTranslation.languages[one.toLowerCase()]!, b = HaleyTranslation.languages[two.toLowerCase()]!;
        // Only while the interpreter listens: her own voice needs the place back to say the translation.
        final got = await VoiceService.instance.reserveForLocalConversation(_ear);
        final Map<String, Object?>? heard;
        try {
          if (mine != _talk) break;
          heard = !got
              ? const {'problem': 'busy'}
              : await _ear.invokeMapMethod<String, Object?>('listen', {'one': a, 'two': b, 'quietMs': 20000});
        } finally {
          if (got) VoiceService.instance.releaseLocalConversation(_ear);
        }
        if (mine != _talk) break;
        final problem = heard?['problem'];
        if (problem != null) {
          _needsEars = problem == 'model';
          // A call or another app has the microphone for a while: it goes on by itself afterwards.
          if (problem != 'model' && problem != 'permission' &&
              problem != 'locked' && problem != 'cancelled' && ++trouble <= 60) {
            if (trouble > 2) {
              _translationProblem = 'Another app may be using the microphone. I am waiting for it to become available.';
              notifyListeners();
            }
            await Future<void>.delayed(_again);
            continue;
          }
          _translationProblem = switch (problem) {
            'model' || 'cancelled' => null,
            'locked' => 'Listening stopped when the phone locked. Unlock it and start the interpreter again.',
            'permission' => 'The microphone is off for Haley. Allow microphone access in Permissions, or type a phrase here.',
            _ => 'I could not get the microphone. Listening stopped. Close any other recording app before restarting.',
          };
          break;
        }
        if (trouble > 2) {
          _translationProblem = null;
          notifyListeners();
        }
        trouble = 0;
        final text = '${heard?['text'] ?? ''}'.trim();
        final language = heard?['lang'];
        if (heard?['unrecognizedLanguage'] == true ||
            (text.isNotEmpty && language != a && language != b)) {
          if (mine != _talk) break;
          final problem = 'I could not identify that as $one or $two. Try again, or choose a different language.';
          if (_translationProblem != problem) {
            _translationProblem = problem;
            notifyListeners();
          }
          continue;
        }
        if (text.isEmpty) {
          if (++quiet < 30) continue; // twenty seconds each
          _translationProblem = 'I stopped listening after about ten minutes without speech. Tap the microphone to start listening again.';
          break;
        }
        quiet = 0;
        if (HaleyInterpreterWords.ends(text)) {
          over = true;
          break;
        }
        if (HaleyInterpreterWords.swaps(text)) {
          // The same as the swap button on the newest turn. A named language that the turn already
          // has changes nothing.
          final said = HaleyInterpreterWords.swapNames(text);
          final last = _history.isEmpty ? null : _history.last;
          final already = said != null && last != null && last.sourceLanguage.toLowerCase() == said.toLowerCase();
          final swapped = already ? '' : await swapLast();
          if (mine != _talk) break;
          if (swapped.isEmpty) {
            final why = already ? 'That turn was already $said.' : 'There is no turn to swap.';
            await _speak(why, 'English').timeout(const Duration(seconds: 20)).catchError((_) {});
          }
          continue;
        }
        if (HaleyInterpreterWords.change(text) case final List<String> named) {
          await prepare(named);
          if (mine != _talk) break;
          unawaited(_warm = _getReady(_sourceLanguage, _targetLanguage));
          await _speak('Now $_sourceLanguage and $_targetLanguage.', 'English').timeout(const Duration(seconds: 20)).catchError((_) {});
          continue;
        }
        final first = language == a;
        await translate(text: text, fromLang: first ? one : two, toLang: first ? two : one, isFromUser: first);
        await Future<void>.delayed(const Duration(milliseconds: 250)); // the room's echo of her last word
      }
    } catch (_) {
      if (mine == _talk) _translationProblem = 'Listening stopped unexpectedly. Check microphone access, or type a phrase here.';
    } finally {
      watch.cancel();
      if (mine == _talk) {
        _conversing = false;
        _hearing = '';
        unawaited(_ear.invokeMethod<void>('awake', false).catchError((_) {}));
        notifyListeners();
        if (over) {
          await _speak(ending, 'English').timeout(const Duration(seconds: 20)).catchError((_) {});
          if (mine == _talk) onOver?.call();
        }
      }
    }
  }

  static const _again = Duration(seconds: 2);

  /// The longest one conversation runs before it ends by itself.
  static Duration longest = const Duration(minutes: 30);

  /// Somebody ended it by voice: its page closes.
  void Function()? onOver;

  /// Ends the conversation and whatever she is saying for it.
  Future<void> endConversation({bool free = false, bool notify = true}) async {
    final on = _conversing;
    final active = on || _isTranslating || _speaking;
    final ending = ++_talk;
    _conversing = false;
    _hearing = '';
    if (active || free) cancelTranslation(notify: notify);
    final releaseScreen = on
        ? _ear.invokeMethod<void>('awake', false).catchError((_) {})
        : Future<void>.value();
    if (active && ending == _talk) {
      await Future.wait([
        _ear.invokeMethod<void>('stop').catchError((_) {}),
        VoiceService.instance.stopSpeaking().catchError((_) {}),
        releaseScreen,
      ]);
      if (ending == _talk) await _ear.invokeMethod<void>('stop').catchError((_) {});
    } else {
      await releaseScreen;
    }
    if (free && ending == _talk) await _ear.invokeMethod<void>('close').catchError((_) {});
  }

  /// Swaps source and target languages for natural two-way conversation.
  void swapLanguages() {
    final temp = _sourceLanguage;
    _sourceLanguage = _targetLanguage;
    _targetLanguage = temp;
    _keep();
    notifyListeners();
  }

  /// Suppress unfinished replies when the owner closes or clears the interpreter.
  void cancelTranslation({bool notify = true}) {
    // The phone's own translator stops this conversation's turn too, not just its answer.
    if (_own && _isTranslating) unawaited(HaleyTranslation.stop('interpreter'));
    _epoch++;
    _isTranslating = _speaking = false;
    _translationProblem = null;
    if (notify) notifyListeners();
  }

  void clearHistory() {
    _history.clear();
    cancelTranslation();
  }

  /// The last turn was heard in the wrong one of the two languages: it is translated the other
  /// way instead, in place of the wrong one. Its words stay as they were heard.
  Future<String> swapLast() async {
    if (_isTranslating || _history.isEmpty) return '';
    final last = _history.last;
    // The old turn stays on screen until the new one is there; a cleared or replaced list is left alone.
    return translate(
        text: last.originalText, fromLang: last.targetLanguage, toLang: last.sourceLanguage,
        isFromUser: !last.isFromUser, replacing: last);
  }

  /// Translates one turn locally, or returns empty and sets a visible failure.
  Future<String> translate({
    required String text,
    String? fromLang,
    String? toLang,
    bool isFromUser = true,
    PolyglotMessage? replacing,
  }) async {
    if (_isTranslating) return '';
    final src = fromLang ?? _sourceLanguage;
    final tgt = toLang ?? _targetLanguage;
    final phrase = text.trim();
    if (phrase.isEmpty) return '';
    if (!supportedLanguages.contains(src) || !supportedLanguages.contains(tgt) || src == tgt || phrase.length > 500) {
      _translationProblem = phrase.length > 500
          ? 'This phrase is too long. Split it into parts of 500 characters or fewer.'
          : 'Choose two different supported languages.';
      notifyListeners();
      return '';
    }
    final ticket = ++_epoch;
    _translationProblem = null;
    _isTranslating = true;
    notifyListeners();

    try {
      await _warm; // one translator at a time
      if (ticket != _epoch) return '';
      final translated = (await _translate(phrase, src, tgt))?.trim();
      if (ticket != _epoch) return '';
      if (translated == null || translated.isEmpty) throw StateError('Local translation unavailable');
      final turn = PolyglotMessage(
        originalText: phrase,
        sourceLanguage: src,
        translatedText: translated,
        targetLanguage: tgt,
        timestamp: DateTime.now(),
        isFromUser: isFromUser,
      );
      if (replacing == null) {
        _history.add(turn);
      } else {
        // Only the exact turn it was asked for, still the newest; otherwise nothing changes or is said.
        if (_history.isEmpty || !identical(_history.last, replacing)) return '';
        _history[_history.length - 1] = turn;
      }
      _speaking = _isAutoSpeakEnabled;
      notifyListeners(); // the words are there to read before they are said
      if (_isAutoSpeakEnabled && ticket == _epoch) {
        try { await _speak(translated, tgt).timeout(const Duration(seconds: 90)); } catch (_) {}
      }
      return ticket == _epoch ? translated : '';
    } on ModelBusy catch (e) {
      if (ticket == _epoch) _translationProblem = e.message;
      return '';
    } catch (_) {
      if (ticket == _epoch) _translationProblem = 'I could not translate that with the available translators. Your original text is unchanged. Check the selected languages or try a shorter phrase.';
      return '';
    } finally {
      if (ticket == _epoch) {
        _isTranslating = _speaking = false;
        notifyListeners();
      }
    }
  }

  /// Explicit translator preview: use the selected language pronunciation, not Haley reply voice.
  Future<void> speakText(String text, {required String language}) async {
    final turn = _talk, ticket = _epoch;
    await _speakDeviceOffline(text, language, () => turn == _talk && ticket == _epoch);
  }
}

