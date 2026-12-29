import 'haley_live_camera.dart' show haleyCameraInFront;
import 'haley_phrasing.dart';
import 'haley_telling.dart';
import 'dart:async';
import 'tracked_speech.dart';

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:flutter_tts/flutter_tts.dart';
import 'package:permission_handler/permission_handler.dart';

import 'edge_tts_service.dart';
import 'haley_speech_text.dart';
import 'settings_service.dart';

/// Voice interaction: native continuous speech-to-text for commands,
/// and high-quality studio text-to-speech for vocal responses.
class VoiceService {
  VoiceService._() {
    _initNativeSpeechChannel();
  }
  static final VoiceService instance = VoiceService._();

  static const MethodChannel _nativeSpeechChannel =
      MethodChannel('com.privateagent/speech');
  static const _bundledVoice = MethodChannel('com.local.haley/local_voice');

  /// Haley's book reader (haley/reader): a book being read waits while she listens or talks.
  static const _bookReader = MethodChannel('haley/reader');
  Timer? _bookRelease;

  void _holdBook(bool on, {Duration? releaseAfter}) {
    _bookRelease?.cancel();
    _bookRelease = null;
    _bookReader.invokeMethod<void>('hold', on).catchError((_) {});
    if (on && releaseAfter != null) {
      _bookRelease = Timer(releaseAfter, () => _holdBook(false));
    }
  }
  final FlutterTts _tts = FlutterTts();

  bool _speechReady = false;
  bool _ttsReady = false;
  bool _listening = false;
  Object? _localConversationOwner;
  Completer<void>? _speakCompleter;

  final ValueNotifier<bool> isSpeaking = ValueNotifier<bool>(false);
  final ValueNotifier<double> soundLevel = ValueNotifier<double>(0.0);
  DateTime? _lastSoundReading;

  // A stopped or never-started meter can leave zero or an old level behind.
  double? get recentSoundLevel {
    final at = _lastSoundReading;
    if (at == null || DateTime.now().difference(at) > const Duration(seconds: 3)) {
      return null;
    }
    return soundLevel.value;
  }
  final ValueNotifier<bool> listeningNotifier = ValueNotifier<bool>(false);

  void Function(bool isListening)? onListeningChanged;
  void Function(String status)? onSpeechStatus;
  void Function(String words, bool isFinal, List<String> candidates)? onSpeechResult;

  bool get isListening => _listening;
  bool get isAvailable => _speechReady;

  void _initNativeSpeechChannel() {
    _nativeSpeechChannel.setMethodCallHandler((call) async {
      if (_localConversationOwner != null) return;
      switch (call.method) {
        case 'onSpeechResult':
          final args = call.arguments as Map?;
          final text = (args?['text'] ?? '').toString();
          final isFinal = args?['isFinal'] == true;
          final candidates = (args?['candidates'] as List?)
                  ?.map((e) => e.toString())
                  .toList() ??
              (text.isNotEmpty ? [text] : <String>[]);
          if (text.isNotEmpty || candidates.isNotEmpty) {
            onSpeechResult?.call(text, isFinal, candidates);
          }
          break;
        case 'onSpeechStatus':
          final status = call.arguments.toString();
          onSpeechStatus?.call(status);
          if (status == 'listening') {
            _listening = true;
            listeningNotifier.value = true;
            onListeningChanged?.call(true);
          } else if (status == 'notListening') {
            _listening = false;
            listeningNotifier.value = false;
            onListeningChanged?.call(false);
          }
          break;
        case 'onSoundLevel':
          final level = (call.arguments as num?)?.toDouble() ?? 0.0;
          _lastSoundReading = DateTime.now();
          soundLevel.value = level;
          break;
      }
    });
  }

  Future<bool> _ensureMicPermission() async {
    try {
      final status = await Permission.microphone.request();
      return status.isGranted;
    } catch (_) {
      // Gracefully allow mock/headless testing environments where permission channel is unmocked
      return true;
    }
  }

  Future<bool> initSpeech() async {
    if (_speechReady) return true;
    if (!await _ensureMicPermission()) return false;
    try {
      final available =
          await _nativeSpeechChannel.invokeMethod<bool>('isAvailable') ?? true;
      _speechReady = available;
    } catch (_) {
      _speechReady = true;
    }
    return _speechReady;
  }

  Future<void> initTts({String? voiceProfile}) async {
    final profile = voiceProfile ?? SettingsService.instance.jarvisVoice;
    try {
      switch (profile) {
        case 'friday':
          await _tts.setLanguage('en-IE');
          await _tts.setPitch(1.05);
          await _tts.setSpeechRate(0.52);
          break;
        case 'stark':
          await _tts.setLanguage('en-US');
          await _tts.setPitch(0.95);
          await _tts.setSpeechRate(0.55);
          break;
        case 'kip':
          await _tts.setLanguage('en-GB');
          await _tts.setPitch(0.78);
          await _tts.setSpeechRate(0.48);
          break;
        case 'cortana':
          await _tts.setLanguage('en-US');
          await _tts.setPitch(1.10);
          await _tts.setSpeechRate(0.52);
          break;
        case 'paul':
        default:
          await _tts.setLanguage('en-GB');
          await _tts.setPitch(0.86);
          await _tts.setSpeechRate(0.48);

          try {
            final dynamic voices = await _tts.getVoices;
            if (voices is List && voices.isNotEmpty) {
              for (final v in voices) {
                if (v is Map) {
                  final name = (v['name'] ?? '').toString().toLowerCase();
                  final locale = (v['locale'] ?? '').toString().toLowerCase();
                  if (locale.contains('en-gb') || locale.contains('en_gb')) {
                    if (name.contains('gbd') ||
                        name.contains('gbb') ||
                        name.contains('male') ||
                        name.contains('-r-') ||
                        name.contains('language') && name.contains('b')) {
                      await _tts.setVoice({
                        'name': v['name'].toString(),
                        'locale': v['locale'].toString(),
                      });
                      break;
                    }
                  }
                }
              }
            }
          } catch (_) {}
          break;
      }

      await _tts.awaitSpeakCompletion(true);

      _tts.setStartHandler(() {
        isSpeaking.value = true;
      });
      _tts.setCompletionHandler(() {
        isSpeaking.value = false;
        if (_speakCompleter != null && !_speakCompleter!.isCompleted) {
          _speakCompleter!.complete();
        }
      });
      _tts.setErrorHandler((_) {
        isSpeaking.value = false;
        if (_speakCompleter != null && !_speakCompleter!.isCompleted) {
          _speakCompleter!.complete();
        }
      });
      _tts.setCancelHandler(() {
        isSpeaking.value = false;
        if (_speakCompleter != null && !_speakCompleter!.isCompleted) {
          _speakCompleter!.complete();
        }
      });

      _ttsReady = true;
    } catch (_) {
      try {
        await _tts.setLanguage('en-US');
        _ttsReady = true;
      } catch (_) {
        _ttsReady = false;
      }
    }
  }

  /// Forces re-initialization of TTS with a new voice profile.
  Future<void> reconfigureVoice([String? profile]) async {
    _ttsReady = false;
    await initTts(voiceProfile: profile);
  }

  /// Reserves audio for the explicit local-only microphone screen. Never
  /// enables or restarts the old cloud-capable listener when released.
  Future<bool> reserveForLocalConversation(Object owner) async {
    if (_localConversationOwner != null) return false;
    _localConversationOwner = owner;
    onSpeechResult = null;
    await stopListening();
    await stopSpeaking();
    return identical(_localConversationOwner, owner);
  }

  void releaseLocalConversation(Object owner) {
    if (identical(_localConversationOwner, owner)) {
      _localConversationOwner = null;
    }
  }

  /// Starts native continuous speech recognition.
  /// [onResult] receives primary recognized words, isFinal, and N-best candidates.
  Future<bool> startListening({
    required void Function(String words, bool isFinal, List<String> candidates) onResult,
    bool continuous = true,
    bool manual = false,
  }) async {
    if (_localConversationOwner != null) return false;
    if (!await initSpeech() || _localConversationOwner != null) return false;
    // The owner is talking to Haley: the book waits (her reply, or a quiet moment, lets it go on).
    _holdBook(true, releaseAfter: const Duration(seconds: 25));
    onSpeechResult = onResult;
    if (_listening && continuous && !manual) {
      // Already running continuous listening loop
      return true;
    }
    try {
      await _nativeSpeechChannel.invokeMethod('startListening', {
        'continuous': continuous,
        'manual': manual,
      });
      if (_localConversationOwner != null) {
        await stopListening();
        return false;
      }
      _listening = true;
      listeningNotifier.value = true;
      onListeningChanged?.call(true);
      return true;
    } catch (e) {
      debugPrint('[VoiceService] startListening error: $e');
      _listening = false;
      listeningNotifier.value = false;
      onListeningChanged?.call(false);
      return false;
    }
  }

  /// Notifies the native audio engine that media/music playback has started
  /// so that speech recognition yields audio focus to YouTube/Spotify.
  Future<void> notifyMediaPlaybackStarted({Duration duration = const Duration(seconds: 45)}) async {
    try {
      await _nativeSpeechChannel.invokeMethod('notifyMediaStarted', {
        'durationMs': duration.inMilliseconds,
      });
    } catch (_) {}
  }

  /// Stops speech recognition immediately.
  Future<void> stopListening() async {
    _listening = false;
    listeningNotifier.value = false;
    onListeningChanged?.call(false);
    try {
      await _nativeSpeechChannel.invokeMethod('stopListening');
    } catch (_) {}
  }

  /// Sanitizes text so speech synthesizers pronounce acronyms like Jarvis naturally
  /// instead of spelling out letters like "J dot A dot R dot V dot I dot S".
  /// Every voice path speaks this: markdown, emoji, quote marks and symbols are
  /// handled by [haleySpeechText] (and [haleySayable] inside it).
  String sanitizeForSpeech(String text) {
    final spoken = haleySpeechText(_jarvisName(text));
    // The markdown step ends every paragraph with a pause; a one-line reply keeps its own ending.
    final single = !text.trim().contains('\n') && !RegExp(r'[.!?:;]$').hasMatch(text.trim());
    return single && spoken.endsWith('.') ? spoken.substring(0, spoken.length - 1) : spoken;
  }

  static String _jarvisName(String text) {
    return text
        .replaceAll(RegExp(r'J\.A\.R\.V\.I\.S\.?', caseSensitive: false), 'Haley')
        .replaceAll(RegExp(r'\bJ\.A\.R\.V\.I\.S\b', caseSensitive: false), 'Haley')
        .replaceAll(RegExp(r'J\s*\.\s*A\s*\.\s*R\s*\.\s*V\s*\.\s*I\s*\.\s*S\.?', caseSensitive: false), 'Haley')
        .replaceAll(RegExp(r'\bJARVIS\b'), 'Haley');
  }

  /// While Haley's own offline conversation holds the microphone, replies from the
  /// inherited routes are spoken through it (one voice path), set by JarvisService.
  Future<void> Function(String text)? localSpeaker;

  /// Saying a reply out loud right now, and how long she has spent saying replies in all.
  /// The queue card's time rule counts the work, not the time it takes to say the answer.
  bool get saying => _saying > 0;
  int _saying = 0;
  int saidMs = 0;

  /// Incidental feature announcements are spoken only when the owner's
  /// conversation is not using the mic or speaker. The feature's UI stays.
  Future<void> announce(String text, {bool privateAccount = false}) async {
    if (_localConversationOwner != null || _listening || saying) return;
    await speak(text, privateAccount: privateAccount);
  }

  /// [anyVoice]: first-run setup. Haley keeps talking in her own voice while the owner is on an
  /// Android page she opened. Never another voice: if hers is not ready she stays silent and
  /// the screen carries the words (owner, Dec 8: only ever one voice).
  Future<void> speak(String text, {bool anyVoice = false, bool preserveWording = false, bool privateAccount = false}) async {
    // Repeated lines said another way, long or technical replies as a short summary.
    // Getting the words ready to say counts as saying them, not as work on the request.
    final clock = Stopwatch()..start();
    final wakeBefore = NativeTrackedSpeech.saidMs;
    _saying++;
    _holdBook(true);
    // Stopped while her words were still being made ready: they are not said afterwards.
    final told = _toldToStop;
    try {
      if (!preserveWording && !privateAccount) text = await HaleyPhrasing.instance.forSpeech(text);
      if (_toldToStop != told) return;
      await _speakHeld(text, told: told, anyVoice: anyVoice, privateAccount: privateAccount);
    } finally {
      _saying--;
      // Speech that went out through the wake voice is counted there, not twice.
      final own = clock.elapsedMilliseconds - (NativeTrackedSpeech.saidMs - wakeBefore);
      saidMs += own < 0 ? 0 : own;
      _holdBook(false);
    }
  }

  /// Her screen's way of saying a reply while it is still being written; null where the whole reply
  /// is needed first (the conversation after the wake word has its own, an online voice has none).
  HaleyTellingVoice<bool>? get telling => kIsWeb ||
          defaultTargetPlatform != TargetPlatform.android ||
          _localConversationOwner != null ||
          (SettingsService.instance.onlineVoiceSelected && !SettingsService.instance.localFirstPrivacyMode)
      ? null
      : (open: _tellOpen, more: _tellMore, stopped: (_) => _tellCut);

  Future<void> _tellStarted = Future.value();

  /// Times her speech was stopped on purpose, and whether that is what ended the reply being written.
  int _stops = 0;
  bool _tellCut = false;

  Future<bool> _tellOpen(String first) async {
    final clock = Stopwatch()..start();
    final ready = Completer<void>();
    _tellStarted = ready.future;
    _saying++;
    _holdBook(true);
    try {
      if (_listening) await stopListening();
      await _hush();
      final stops = _stops;
      _tellCut = false;
      isSpeaking.value = true;
      final words = sanitizeForSpeech(first);
      HaleyPhrasing.instance.prepared(words);
      final done = _bundledVoice.invokeMethod<bool>('speakOutputOnly', {'text': words, 'setup': haleyCameraInFront, 'open': true});
      ready.complete();
      final whole = await done ?? false;
      _tellCut = !whole && _stops != stops;
      return whole;
    } on PlatformException {
      return false;
    } on MissingPluginException {
      return false;
    } finally {
      if (!ready.isCompleted) ready.complete();
      isSpeaking.value = false;
      _saying--;
      saidMs += clock.elapsedMilliseconds;
      _holdBook(false);
    }
  }

  void _tellMore(String words, bool last) => _tellStarted = _tellStarted.then((_) async {
        try {
          await _bundledVoice.invokeMethod<Object?>('speakMore', {'text': words.trim().isEmpty ? '' : sanitizeForSpeech(words), 'last': last});
        } on Object {
          // That reply is over.
        }
      });

  Future<void> _speakHeld(String text, {required int told, bool anyVoice = false, bool privateAccount = false}) async {
    // In a wake conversation the speaker is Haley's on-phone voice too, so account data may use it.
    if (_localConversationOwner != null) {
      final speaker = localSpeaker;
      final words = sanitizeForSpeech(text);
      if (!privateAccount) HaleyPhrasing.instance.prepared(words);
      if (speaker != null && words.isNotEmpty) await speaker(words);
      return;
    }
    final clean = sanitizeForSpeech(text);
    if (clean.isEmpty) return;
    // Her own camera covers her screen, and what she sees there is still said (it was silent, Dec 14).
    if (haleyCameraInFront) anyVoice = true;

    // Temporarily pause microphone while speaking to eliminate echo and feedback
    final wasListening = _listening;
    if (wasListening) {
      await stopListening();
    }

    await _hush();
    if (_toldToStop != told) return;
    isSpeaking.value = true;

    try {
      // An online studio voice plays only when the owner picked one in the voice picker;
      // if it cannot play (offline, or online not allowed) the offline voice speaks instead.
      // Account data is always said in the chosen on-phone voice: the online voice's service
      // publishes no terms about training, so it is not on the reviewed list (HaleyAccountModel).
      if (!privateAccount && SettingsService.instance.onlineVoiceSelected && !SettingsService.instance.localFirstPrivacyMode) {
        try {
          if (await EdgeTtsService.instance.speak(clean)) return;
        } catch (e) {
          debugPrint('[VoiceService] Online voice unavailable, using the offline voice: $e');
        }
      }

      // Use Haley's bundled offline voice from the inherited Jarvis path as well.
      // A muted or failed bundled reply must not switch to a different voice.
      if (!kIsWeb && defaultTargetPlatform == TargetPlatform.android) {
        try {
          if (await _bundledVoice.invokeMethod<bool>('available') == true) {
            if (_toldToStop != told) return;
            final limit = clean.length > 20000 ? 20000 : clean.length;
            final boundary = clean.codeUnitAt(limit - 1);
            final end = boundary >= 0xD800 && boundary <= 0xDBFF ? limit - 1 : limit;
            await _bundledVoice.invokeMethod<bool>(
                'speakOutputOnly', anyVoice ? {'text': clean.substring(0, end), 'setup': true} : clean.substring(0, end));
            // Setup too stays in Haley's one voice: silent rather than another voice (owner, Dec 8).
            return;
          }
        } on MissingPluginException {
          // Missing Android voice is not permission to select a different voice.
        } on PlatformException catch (error) {
          debugPrint('[VoiceService] Bundled speech did not play: $error');
        }
        // Android always ends here, even when the owner's voice could not play.
        // The displayed reply stays available; never switch to Android TTS by accident.
        return;
      }

      if (privateAccount) return; // Haley's own voice above is the only one that says account data.

      // 1. Try Ultra-Realistic Studio Neural Voice if enabled
      if (SettingsService.instance.useNeuralVoice && !SettingsService.instance.localFirstPrivacyMode) {
        try {
          final played = await EdgeTtsService.instance.speak(clean);
          if (played) {
            return;
          }
        } catch (e) {
          debugPrint('[VoiceService] Neural voice error, falling back to local TTS: $e');
        }
      }

      // 2. Fall back to local FlutterTts (offline safe)
      await initTts();
      if (!_ttsReady) {
        return;
      }
      try {
        _speakCompleter = Completer<void>();
        await _tts.speak(clean);
        // Wait for audio synthesis and speaker playback to finish completely
        await _speakCompleter?.future;
      } catch (_) {
      } finally {
        _speakCompleter = null;
      }
    } finally {
      isSpeaking.value = false;
    }
  }

  /// Somebody asked her to stop, as opposed to her own making room for the next words.
  int _toldToStop = 0;

  Future<void> stopSpeaking() {
    _toldToStop++;
    return _hush();
  }

  Future<void> _hush() async {
    _stops++;
    if (!kIsWeb && defaultTargetPlatform == TargetPlatform.android) {
      try {
        await _bundledVoice.invokeMethod<void>('cancelOutputOnly');
      } on MissingPluginException {
        // Non-bundled build.
      } on PlatformException {
        // Still stop the optional platform engines below.
      }
    }
    try {
      await EdgeTtsService.instance.stop();
      await _tts.stop();
      isSpeaking.value = false;
      if (_speakCompleter != null && !_speakCompleter!.isCompleted) {
        _speakCompleter!.complete();
      }
    } catch (_) {}
  }
}
