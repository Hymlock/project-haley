import 'dart:async';
import 'dart:convert';

import 'haley_continuation.dart';
import 'package:flutter/material.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'haley_secrets.dart';
import 'haley_sensor_gate.dart';

/// Interaction mode of the home screen.
///
/// - [agent]: agent mode — tasks are executed on the device via the
///   observe → think → act loop (accessibility service required).
/// - [chat]: plain chatbot mode — messages get a conversational LLM reply,
///   no screen reading and no device actions.
/// - [jarvis]: JARVIS mode — hands-free voice-first autonomous agent & assistant
///   with live holographic Iron Man HUD animation, intelligent action/chat routing,
///   and full device control.
enum AppMode { agent, chat, jarvis }

/// Visual HUD display style for JARVIS mode.
///
/// - [arcReactor]: Arc Reactor (3D spherical consciousness core with gyroscopic armillary rings).
/// - [jarvis]: Jarvis (3D Iron Man hologram suit avatar with reactive telemetry).
enum JarvisScreenStyle { arcReactor }

/// Central, observable store for all user-configurable settings.
///
/// Backed by SharedPreferences. Access via [SettingsService.instance] after
/// calling [init] once at app start.
class SettingsService extends ChangeNotifier {
  SettingsService._();
  static final SettingsService instance = SettingsService._();

  SharedPreferences? _prefs;

  bool get isReady => _prefs != null;

  // An OS-killed process should not replay the same automatic briefing on return.
  // Keep this local; it is not a synced owner preference.
  static const _autoGreetingDay = 'haley_auto_greeting_local_day';

  Future<bool> claimAutomaticGreeting(DateTime now) async {
    final prefs = _prefs;
    if (prefs == null) return false;
    final today = now.year * 10000 + now.month * 100 + now.day;
    if ((prefs.getInt(_autoGreetingDay) ?? 0) == today) return false;
    try {
      return await prefs.setInt(_autoGreetingDay, today);
    } on Exception {
      return false; // Do not repeat the briefing if its local marker cannot be saved.
    }
  }

  Future<void> init() async {
    _prefs ??= await SharedPreferences.getInstance();
    await HaleyOpenTurn.migrate(_prefs!);
    // Not awaited: start-up must not wait on the secrets channel (it never answers in a widget
    // test or before the Android side is up). Smart home loads the token itself on first use.
    unawaited(loadHomeAssistantToken().then((_) {}, onError: (Object _) {}));
    unawaited(loadTelegramToken().then((_) {}, onError: (Object _) {}));
    unawaited(keysLoaded.then((_) => _syncHearing(start: true)).then((_) {}, onError: (Object _) {}));
    // Ensure system prompt is enabled so models always receive the agent action grammar
    if (_prefs?.getBool('ai_use_system_prompt') != true) {
      await _prefs?.setBool('ai_use_system_prompt', true);
    }
  }

  /// A stored value was put back by "undo": everything that shows it looks again.
  Future<void> putBack() async {
    if (!onlineAllowed || localFirstPrivacyMode) await _prefs?.setInt('haley_online_turn', onlineTurn + 1);
    await syncOnlineReady();
    notifyListeners();
  }

  // ------------------------------------------------------------------
  // AI provider
  // ------------------------------------------------------------------

  /// Well-known OpenAI-compatible providers.
  static const Map<String, ({String label, String baseUrl, String model})>
  providers = {
    'deepseek': (
      label: 'DeepSeek',
      baseUrl: 'https://api.deepseek.com/v1',
      model: 'deepseek-chat',
    ),
    'openai': (
      label: 'OpenAI',
      baseUrl: 'https://api.openai.com/v1',
      model: 'gpt-4o-mini',
    ),
    'gemini': (
      label: 'Google Gemini',
      baseUrl: 'https://generativelanguage.googleapis.com/v1beta/openai',
      model: 'gemini-2.0-flash',
    ),
    'xai': (
      label: 'xAI (Grok)',
      baseUrl: 'https://api.x.ai/v1',
      model: '',
    ),
    'openrouter': (
      label: 'OpenRouter',
      baseUrl: 'https://openrouter.ai/api/v1',
      model: 'openai/gpt-4o-mini',
    ),
    'nvidia': (
      label: 'NVIDIA NIM',
      baseUrl: 'https://integrate.api.nvidia.com/v1',
      model: 'meta/llama-3.3-70b-instruct',
    ),
    'ollama': (
      label: 'Ollama (local)',
      baseUrl: 'http://127.0.0.1:11434/v1',
      model: 'llama3.2',
    ),
    'custom': (label: 'Custom (OpenAI-compatible)', baseUrl: '', model: ''),
  };

  String get provider => _prefs?.getString('ai_provider') ?? 'deepseek';
  /// What the owner agreed to for account content (HaleyAccountModel): gone as soon as the
  /// provider or its address changes, so the new one is asked about.
  static const accountConsentKey = 'haley_google_online_consent';

  /// The main online model provider. Each one keeps its own address and model, so changing
  /// over and back loses neither, and one service's key never goes to another's address.
  Future<void> setProvider(String value) async {
    final was = provider;
    if (value != was) {
      await _prefs?.remove(accountConsentKey);
      await _prefs?.setStringList('ai_choice_$was', [baseUrl, model]);
      final now = choiceFor(value);
      await _prefs?.setString('ai_base_url', now.baseUrl);
      await _prefs?.setString('ai_model', now.model);
      await _prefs?.remove('ai_choice_$value');
    }
    await _prefs?.setString('ai_provider', value);
    await syncOnlineReady(); // the model selection's label and ready flag follow at once
    notifyListeners();
  }

  /// The address and model used with [p]: the live ones for the main provider, else what was
  /// kept for it, else its usual ones.
  ({String baseUrl, String model}) choiceFor(String p) {
    if (p == provider) return (baseUrl: baseUrl, model: model);
    if (_prefs?.getStringList('ai_choice_$p') case [final b, final m]) return (baseUrl: b, model: m);
    final preset = providers[p];
    return (baseUrl: preset?.baseUrl ?? '', model: preset?.model ?? '');
  }

  /// Whether the owner has chosen an address or model for [p] while another is the main one.
  bool hasChoice(String p) => _prefs?.containsKey('ai_choice_$p') ?? false;

  Future<void> setChoice(String p, {required String baseUrl, required String model}) async {
    if (p == provider) {
      await setBaseUrl(baseUrl);
      await setModel(model);
      return;
    }
    await _prefs?.setStringList('ai_choice_$p', [baseUrl.trim(), model.trim()]);
    notifyListeners();
  }

  /// Back to the usual address and model of [p].
  Future<void> forgetChoice(String p) async {
    await _prefs?.remove('ai_choice_$p');
    if (p != provider) return notifyListeners();
    final preset = providers[p];
    await setBaseUrl(preset?.baseUrl ?? '');
    await setModel(preset?.model ?? '');
  }

  String get baseUrl =>
      _prefs?.getString('ai_base_url') ??
      providers[provider]?.baseUrl ??
      providers['deepseek']!.baseUrl;
  Future<void> setBaseUrl(String value) async {
    if (value.trim() != baseUrl) await _prefs?.remove(accountConsentKey);
    await _prefs?.setString('ai_base_url', value.trim());
    await syncOnlineReady(); // the model selection's label and ready flag follow at once
    notifyListeners();
  }

  /// One key per provider, sealed by an Android Keystore key (HaleySecrets) and held here in
  /// memory only. Never in plain preferences: a plain key left by an older build is moved to
  /// the provider it was entered for, and removed once it is sealed.
  final Map<String, String> _keys = {};
  Future<void>? _keysLoading;

  /// Completes when the sealed keys have been read. Awaited before an online request.
  Future<void> get keysLoaded => _keysLoading ??= loadProviderKeys();

  Future<void> loadProviderKeys() async {
    final legacy = _prefs?.getString('ai_api_key');
    if (legacy != null && legacy.isNotEmpty) {
      final p = provider;
      await _inTurn(p, () async {
        // A key typed meanwhile has replaced it.
        if (_prefs?.getString('ai_api_key') == legacy) await _saveKey(p, legacy, old: true);
      });
    }
    final turns = {for (final p in providers.keys) p: keyTurn(p)}; // before reading, so a change meanwhile is seen
    await Future.wait([
      for (final p in providers.keys)
        HaleySecrets.get(HaleySecrets.modelKey(p)).then((v) {
          if (v != null && v.isNotEmpty) {
            _keys[p] = v;
          } else if (p != provider || legacy == null || legacy.isEmpty) {
            _keys.remove(p);
          }
          _keyReadAt[p] = turns[p]!;
        }),
    ]);
    notifyListeners();
  }

  /// Keeps the flag the model selection reads on the phone side: a provider, key and model are
  /// set. The key itself is not written anywhere new.
  Future<void> syncOnlineReady() async {
    final ready = connected(provider) && model.trim().isNotEmpty && baseUrl.trim().isNotEmpty;
    final label = '${providers[provider]?.label ?? provider}, ${model.trim()}';
    await _syncHearing();
    if (_prefs?.getBool('haley_online_ready') != ready) await _prefs?.setBool('haley_online_ready', ready);
    if (_prefs?.getString('haley_online_label') != label) await _prefs?.setString('haley_online_label', label);
  }

  /// Which connected service can also write down speech (HaleyOnlineEars): the main one if it can.
  /// At the [start] a key that could not be read just then takes nothing away.
  Future<void> _syncHearing({bool start = false}) async {
    final ears = [for (final p in {provider, 'xai', 'openai'}) if ((p == 'xai' || p == 'openai') && connected(p)) p].firstOrNull;
    await _syncMakers(start: start);
    if (ears == null && start) return;
    final hearing = ears == null ? '' : '$ears|${choiceFor(ears).baseUrl.trim()}|${providers[ears]!.label}';
    if ((_prefs?.getString('haley_online_hearing') ?? '') != hearing) await _prefs?.setString('haley_online_hearing', hearing);
  }

  /// Services with a picture address. The others have none.
  static const pictureMakers = ['xai', 'openai', 'gemini', 'openrouter'];

  /// What only some services can make, and which ones Haley can ask for it. A new maker of sounds or
  /// songs is added here, and its job taken out of HaleyModelCatalog.NO_MAKER_YET.
  static const makers = <String, List<String>>{
    'haley_online_pictures': pictureMakers,
    'haley_online_sounds': ['openrouter'],
    'haley_online_songs': ['gemini'],
  };

  /// Which connected service makes each, by name, for the model order: the main one if it can.
  Future<void> _syncMakers({required bool start}) async {
    for (final MapEntry(key: name, value: able) in makers.entries) {
      final by = [for (final p in {provider, ...able}) if (able.contains(p) && connected(p)) p].firstOrNull;
      if (by == null && start) continue;
      final label = by == null ? '' : providers[by]!.label;
      if ((_prefs?.getString(name) ?? '') != label) await _prefs?.setString(name, label);
    }
  }

  /// Whether a key is held for this provider (the local one needs none).
  bool connected(String p) => p == 'ollama' || (_keys[p] ?? '').isNotEmpty;

  String get apiKey => _keys[provider] ?? '';
  String keyOf(String p) => _keys[p] ?? '';
  Future<void> setApiKey(String value) => setProviderKey(provider, value);

  /// Which key is held for [p]: another number for each different key, so what the owner said about
  /// one (a paid plan) is not carried over to the next. Odd while a key is being changed, when
  /// nothing may be agreed or sent on the strength of it. Says nothing about the key itself.
  int keyTurn(String p) => _prefs?.getInt('ai_key_turn_$p') ?? 0;
  final Map<String, int> _keyReadAt = {};

  /// The connected services as last written down (HaleyConnectors), for matching their names.
  String? get connectors => _prefs?.getString('haley_connectors');

  /// The screen and the card each hold the keys in memory. Reads [p]'s again when the other one
  /// changed it, so an old key is never used under what was agreed for the new one. False: the key
  /// is being changed right now.
  Future<bool> freshKey(String p) async {
    for (var go = 0; go < 3; go++) {
      await reloadFlags();
      final turn = keyTurn(p);
      if (turn.isOdd) return false;
      if ((_keyReadAt[p] ?? 0) == turn) return true;
      final v = await HaleySecrets.get(HaleySecrets.modelKey(p));
      await reloadFlags();
      if (keyTurn(p) != turn) continue; // changed while it was read: not known which key this is
      if (v == null || v.isEmpty) {
        _keys.remove(p);
      } else {
        _keys[p] = v;
      }
      _keyReadAt[p] = turn;
      return true;
    }
    return false;
  }

  /// At the app's start, before any key can be changed: a change cut off by a crash is over. It
  /// leaves a new number, so whatever was agreed before is asked about again.
  Future<void> settleKeys() async {
    await reloadFlags();
    for (final p in providers.keys) {
      if (keyTurn(p).isOdd) await _prefs?.setInt('ai_key_turn_$p', keyTurn(p) + 1);
    }
  }

  /// True when the key is sealed in the Keystore (false: kept in memory only, gone on restart).
  /// An empty value disconnects the provider.
  Future<bool> setProviderKey(String p, String value) => _inTurn(p, () => _saveKey(p, value));

  /// One save at a time for a provider, in the order asked for: a page that saves on every letter
  /// does not wait, and an older save finishing last would leave the older key in place.
  Future<T> _inTurn<T>(String p, Future<T> Function() save) {
    final mine = (_keySaves[p] ?? Future.value()).then((_) => save());
    _keySaves[p] = mine.then((_) {}, onError: (Object _) {});
    return mine;
  }
  final Map<String, Future<void>> _keySaves = {};

  /// [old]: the plain key of an older build, which stays where it was until it is sealed.
  Future<bool> _saveKey(String p, String value, {bool old = false}) async {
    final v = value.trim();
    await reloadFlags();
    final at = keyTurn(p); // before reading, so a change meanwhile is seen
    final changed = v != (await HaleySecrets.get(HaleySecrets.modelKey(p)) ?? _keys[p] ?? '');
    var turn = 0;
    if (changed) {
      await reloadFlags();
      turn = keyTurn(p) + (keyTurn(p).isOdd ? 2 : 1);
      await _prefs?.setInt('ai_key_turn_$p', turn);
    }
    final sealed = await HaleySecrets.put(HaleySecrets.modelKey(p), v);
    if (v.isEmpty) {
      _keys.remove(p);
    } else {
      _keys[p] = v;
    }
    if (changed) {
      await reloadFlags();
      await _prefs?.setInt('ai_key_turn_$p', turn + 1);
      _keyReadAt[p] = turn + 1;
    } else {
      _keyReadAt[p] = at;
    }
    if (old ? sealed : p == provider) await _prefs?.remove('ai_api_key');
    await syncOnlineReady(); // any service may be the one that listens
    notifyListeners();
    return sealed;
  }

  String get model =>
      _prefs?.getString('ai_model') ??
      providers[provider]?.model ??
      'deepseek-chat';
  Future<void> setModel(String value) async {
    await _prefs?.setString('ai_model', value.trim());
    await syncOnlineReady(); // the model selection's label and ready flag follow at once
    notifyListeners();
  }

  /// Defaults to 2048 so reasoning models (which burn completion tokens on
  /// hidden thinking before answering) still have budget left for the reply.
  int get maxTokens => _prefs?.getInt('ai_max_tokens') ?? 2048;
  Future<void> setMaxTokens(int value) async {
    await _prefs?.setInt('ai_max_tokens', value.clamp(128, 16384));
    notifyListeners();
  }

  double get temperature => _prefs?.getDouble('ai_temperature') ?? 0.2;
  Future<void> setTemperature(double value) async {
    await _prefs?.setDouble('ai_temperature', value.clamp(0.0, 2.0));
    notifyListeners();
  }

  bool get useSystemPrompt => _prefs?.getBool('ai_use_system_prompt') ?? true;
  Future<void> setUseSystemPrompt(bool value) async {
    await _prefs?.setBool('ai_use_system_prompt', value);
    notifyListeners();
  }

  // ------------------------------------------------------------------
  // Agent loop
  // ------------------------------------------------------------------

  int get maxSteps => _prefs?.getInt('agent_max_steps') ?? 15;
  Future<void> setMaxSteps(int value) async {
    await _prefs?.setInt('agent_max_steps', value.clamp(3, 40));
    notifyListeners();
  }

  /// Delay between loop iterations, lets the UI settle after each action.
  int get stepDelayMs => _prefs?.getInt('agent_step_delay_ms') ?? 1200;
  Future<void> setStepDelayMs(int value) async {
    await _prefs?.setInt('agent_step_delay_ms', value.clamp(200, 10000));
    notifyListeners();
  }

  bool get skillsEnabled => _prefs?.getBool('agent_skills_enabled') ?? true;
  Future<void> setSkillsEnabled(bool value) async {
    await _prefs?.setBool('agent_skills_enabled', value);
    notifyListeners();
  }

  // ------------------------------------------------------------------
  // Telegram
  // ------------------------------------------------------------------

  bool get telegramEnabled => _prefs?.getBool('telegram_enabled') ?? false;
  Future<void> setTelegramEnabled(bool value) async {
    await _prefs?.setBool('telegram_enabled', value);
    notifyListeners();
  }

  /// The Telegram bot token, sealed by the Keystore like the model keys (security sweep S-8,
  /// Dec 9). A plain token left by an older build is moved on the next load.
  String _telegramToken = '';
  String get telegramToken => _telegramToken.isNotEmpty ? _telegramToken : (_prefs?.getString('telegram_token') ?? '');

  Future<String> loadTelegramToken() async {
    final legacy = _prefs?.getString('telegram_token');
    if (legacy != null && legacy.isNotEmpty) {
      _telegramToken = legacy;
      if (await HaleySecrets.put(HaleySecrets.telegramToken, legacy)) await _prefs?.remove('telegram_token');
      return _telegramToken;
    }
    _telegramToken = await HaleySecrets.get(HaleySecrets.telegramToken) ?? _telegramToken;
    notifyListeners();
    return _telegramToken;
  }

  /// True when the token is sealed in the Keystore (false: kept in memory only).
  Future<bool> setTelegramToken(String value) async {
    _telegramToken = value.trim();
    final sealed = await HaleySecrets.put(HaleySecrets.telegramToken, _telegramToken);
    await _prefs?.remove('telegram_token');
    notifyListeners();
    return sealed;
  }

  /// Chat ids allowed to control the device. Empty = the first chat that
  /// messages the bot becomes the owner (and is remembered).
  List<String> get telegramAllowedChats =>
      _prefs?.getStringList('telegram_allowed_chats') ?? const [];
  Future<void> setTelegramAllowedChats(List<String> value) async {
    await _prefs?.setStringList('telegram_allowed_chats', value);
    telegramPairing++;
    notifyListeners();
  }

  /// Goes up each time who may ask by Telegram changes: work asked for under the old answer is not
  /// reported to the new one.
  int telegramPairing = 0;

  String get telegramOwnerChatId =>
      _prefs?.getString('telegram_owner_chat') ?? '';
  Future<void> setTelegramOwnerChatId(String value) async {
    await _prefs?.setString('telegram_owner_chat', value.trim());
    telegramPairing++;
    notifyListeners();
  }

  /// The paired chat is known to be the owner's: paired with a code, or confirmed by the owner. A chat
  /// from the time when the first one to write was paired is not, until the owner says so.
  bool get telegramOwnerChecked => telegramOwnerChatId.isNotEmpty && _prefs?.getString('telegram_owner_checked') == telegramOwnerChatId;
  Future<void> setTelegramOwnerChecked() async {
    await _prefs?.setString('telegram_owner_checked', telegramOwnerChatId);
    notifyListeners();
  }

  /// A picture of the screen goes with each finished task. Asked when pairing; null: never asked, and
  /// chats paired before it was asked keep getting it.
  bool? get telegramScreenAfter => _prefs?.getBool('telegram_screen_after');
  Future<void> setTelegramScreenAfter(bool value) async {
    await _prefs?.setBool('telegram_screen_after', value);
    notifyListeners();
  }

  int get telegramUpdateOffset => _prefs?.getInt('telegram_offset') ?? 0;
  Future<void> setTelegramUpdateOffset(int value) async {
    await _prefs?.setInt('telegram_offset', value);
  }

  // ------------------------------------------------------------------
  // ------------------------------------------------------------------
  // Interaction mode
  // ------------------------------------------------------------------

  /// Whether the home screen sends messages to the agent loop
  /// ([AppMode.agent]), treats them as plain conversation
  /// ([AppMode.chat]), or enters voice-first hands-free ([AppMode.jarvis]).
  AppMode get appMode {
    final raw = _prefs?.getString('ui_app_mode') ?? 'agent';
    if (raw == 'genie') return AppMode.agent;
    return AppMode.values.firstWhere(
      (m) => m.name == raw,
      orElse: () => AppMode.agent,
    );
  }

  Future<void> setAppMode(AppMode mode) async {
    await _prefs?.setString('ui_app_mode', mode.name);
    notifyListeners();
  }

  // Appearance, voice & onboarding
  // ------------------------------------------------------------------

  /// Visual HUD display style for JARVIS mode.
  /// Options: [JarvisScreenStyle.arcReactor] ("Arc Reactor"), [JarvisScreenStyle.jarvis] ("Jarvis").
  JarvisScreenStyle get jarvisScreenStyle {
    final raw = _prefs?.getString('jarvis_screen_style') ?? 'arcReactor';
    return JarvisScreenStyle.values.firstWhere(
      (s) => s.name == raw,
      orElse: () => JarvisScreenStyle.arcReactor,
    );
  }

  Future<void> setJarvisScreenStyle(JarvisScreenStyle value) async {
    await _prefs?.setString('jarvis_screen_style', value.name);
    notifyListeners();
  }

  /// Whether JARVIS listens continuously like Google Home without tapping.
  bool get jarvisAlwaysOn => _prefs?.getBool('jarvis_always_on') ?? true;
  Future<void> setJarvisAlwaysOn(bool value) async {
    await _prefs?.setBool('jarvis_always_on', value);
    notifyListeners();
  }

  /// Voice profile: 'paul' (British Jarvis), 'friday' (Irish), 'stark' (US), 'kip' (Deep), 'cortana' (Smooth).
  String get jarvisVoice => _prefs?.getString('jarvis_voice') ?? 'paul';
  Future<void> setJarvisVoice(String value) async {
    await _prefs?.setString('jarvis_voice', value);
    notifyListeners();
  }

  /// Studio Neural Voice (Edge-TTS) for ultra-realistic human speech.
  /// Defaults to en-GB-RyanNeural (Paul Bettany British JARVIS style).
  String get jarvisNeuralVoice =>
      _prefs?.getString('jarvis_neural_voice') ?? 'en-GB-RyanNeural';
  Future<void> setJarvisNeuralVoice(String value) async {
    await _prefs?.setString('jarvis_neural_voice', value);
    notifyListeners();
  }

  /// Whether to prioritize ultra-realistic neural human voices over offline TTS.
  bool get useNeuralVoice =>
      _prefs?.getBool('jarvis_use_neural_voice') ?? true;
  Future<void> setUseNeuralVoice(bool value) async {
    await _prefs?.setBool('jarvis_use_neural_voice', value);
    notifyListeners();
  }

  /// The owner's master switch for anything that uses the internet (off by default; Haley is
  /// offline first). Enforced for all Dart networking by HaleyOnlineGate.
  bool get onlineAllowed => _prefs?.getBool('haley_online_allowed') ?? false;

  /// Reads the switches again from storage. The engine without a screen calls this before a
  /// turn, because the owner changes them on Haley's screen, which is another engine.
  /// The switches only, read again from storage (no key store): cheap enough for every request.
  Future<void> reloadFlags() async {
    _prefs ??= await SharedPreferences.getInstance();
    await _prefs?.reload();
  }

  /// The saved switches as the other engine left them; no keys are read.
  Future<void> reread() async => _prefs?.reload();

  Future<void> refresh() async {
    _prefs ??= await SharedPreferences.getInstance();
    await _prefs?.reload();
    // The screen may have connected or disconnected a provider since this engine last looked.
    try {
      await (_keysLoading = loadProviderKeys()).timeout(const Duration(seconds: 3));
    } on Object {
      // secrets not reachable: the keys already held stay
    }
  }

  /// Goes up each time online features are turned off, on her screen or the card: an answer asked for
  /// before that is not used, even if they are on again when it comes.
  int get onlineTurn => _prefs?.getInt('haley_online_turn') ?? 0;

  Future<void> setOnlineAllowed(bool value) async {
    if (!value) await _prefs?.setInt('haley_online_turn', onlineTurn + 1);
    await _prefs?.setBool('haley_online_allowed', value);
    notifyListeners();
  }

  /// Owner switch (off by default): lets Haley set a generated sound as the phone's ringtone,
  /// alarm or notification sound. Each change still asks first and needs Android's
  /// "Modify system settings" grant.
  bool sensorAllowed(HaleySensorGroup group) =>
      _prefs?.getBool(group.preferenceKey) ?? false;

  Future<bool> setSensorAllowed(HaleySensorGroup group, bool allowed) async {
    final prefs = _prefs;
    if (prefs == null) return false;
    final saved = await prefs.setBool(group.preferenceKey, allowed);
    if (saved) notifyListeners();
    return saved;
  }

  /// The daily "I noticed" offer over the sensor record (brief step 2): off until
  /// the owner turns it on; when on, at most one offer a day, kept in the desk.
  bool get sensorNoticeAllowed => _prefs?.getBool('haley_sensor_notice') ?? false;
  Future<void> setSensorNoticeAllowed(bool value) async {
    await _prefs?.setBool('haley_sensor_notice', value);
    notifyListeners();
  }

  /// The online chat model sees the last few turns of this conversation (owner, Dec 16: memory goes
  /// wherever she thinks, after one yes, then automatically; off in Settings). Null: not asked yet.
  bool? get onlineSeesConversation => _prefs?.getBool('haley_online_sees_turns');
  /// Moves on every change of [onlineSeesConversation]: a request that sent earlier turns under an
  /// older choice, even one turned off and on again, is dropped.
  int onlineSeesTurn = 0;
  Future<void> setOnlineSeesConversation(bool? value) async {
    onlineSeesTurn++;
    value == null ? await _prefs?.remove('haley_online_sees_turns') : await _prefs?.setBool('haley_online_sees_turns', value);
    notifyListeners();
  }

  bool get phoneSoundsAllowed => _prefs?.getBool('haley_phone_sounds_allowed') ?? false;
  Future<void> setPhoneSoundsAllowed(bool value) async {
    await _prefs?.setBool('haley_phone_sounds_allowed', value);
    notifyListeners();
  }

  /// The services with no account that the owner turned off in Connected accounts (HaleyLookups).
  List<String> get servicesOff => _prefs?.getStringList('haley_services_off') ?? const [];
  Future<void> setServiceOn(String id, bool on) async {
    await _prefs?.setStringList('haley_services_off', [for (final x in servicesOff) if (x != id) x, if (!on) id]);
    notifyListeners();
  }

  /// The owner's default service for a kind of job (HaleyDefaultServices); empty: none chosen.
  String defaultService(String kind) => _prefs?.getString('haley_default_$kind') ?? '';
  Future<void> setDefaultService(String kind, String id) async {
    id.isEmpty ? await _prefs?.remove('haley_default_$kind') : await _prefs?.setString('haley_default_$kind', id);
    notifyListeners();
  }

  /// True when the owner picked an online studio voice in the single voice picker. Offline
  /// voices are used whenever this is false or the online voice cannot play.
  bool get onlineVoiceSelected => _prefs?.getBool('haley_online_voice_selected') ?? false;
  Future<void> setOnlineVoiceSelected(bool value) async {
    await _prefs?.setBool('haley_online_voice_selected', value);
    notifyListeners();
  }

  /// Self-evolving skills & workflows like Hermes Agent.
  bool get jarvisWorkflowsEnabled =>
      _prefs?.getBool('jarvis_workflows_enabled') ?? true;
  Future<void> setJarvisWorkflowsEnabled(bool value) async {
    await _prefs?.setBool('jarvis_workflows_enabled', value);
    notifyListeners();
  }

  /// Privacy mode: nothing goes to a connected service while it is on; each service checks this
  /// itself. The owner's choice of service and voice is left alone, so turning it off brings back
  /// exactly what was there (Dec 12: it used to swap the service to Ollama and leave it there).
  bool get localFirstPrivacyMode =>
      _prefs?.getBool('local_first_privacy_mode') ?? false;
  Future<void> setLocalFirstPrivacyMode(bool value) async {
    if (value) await _prefs?.setInt('haley_online_turn', onlineTurn + 1); // privacy mode ends what is under way too
    await _prefs?.setBool('local_first_privacy_mode', value);
    notifyListeners();
  }

  /// Permission system: prompts for explicit confirmation before high-risk operations
  /// (e.g. sending messages, placing calls, deleting data, purchases).
  bool get confirmRiskyActions =>
      _prefs?.getBool('confirm_risky_actions') ?? true;
  Future<void> setConfirmRiskyActions(bool value) async {
    await _prefs?.setBool('confirm_risky_actions', value);
    notifyListeners();
  }

  ThemeMode get themeMode {
    final raw = _prefs?.getString('ui_theme_mode') ?? 'system';
    return ThemeMode.values.firstWhere(
      (m) => m.name == raw,
      orElse: () => ThemeMode.system,
    );
  }

  Future<void> setThemeMode(ThemeMode mode) async {
    await _prefs?.setString('ui_theme_mode', mode.name);
    notifyListeners();
  }

  bool get onboardingComplete =>
      _prefs?.getBool('onboarding_complete') ?? false;
  Future<void> setOnboardingComplete(bool value) async {
    await _prefs?.setBool('onboarding_complete', value);
    notifyListeners();
  }

  /// Whether the assistant should speak results aloud via TTS.
  bool get voiceFeedback => _prefs?.getBool('voice_feedback') ?? false;
  Future<void> setVoiceFeedback(bool value) async {
    await _prefs?.setBool('voice_feedback', value);
    notifyListeners();
  }

  // ------------------------------------------------------------------
  // Advanced Features: Smart Home, Commute, Jarvis Eye, Macro Recorder
  // ------------------------------------------------------------------

  /// Smart Home / Home Assistant URL (e.g. http://192.168.1.100:8123)
  String get homeAssistantUrl =>
      _prefs?.getString('smart_home_ha_url') ?? 'http://homeassistant.local:8123';
  static String cleanHomeAssistantBase(String value) {
    var base = value.trim();
    if (base.isEmpty) return '';
    if (!base.startsWith('http://') && !base.startsWith('https://')) base = 'http://$base';
    return base.replaceAll(RegExp(r'/+$'), '');
  }

  static const _haBinding = 'haley_home_token_bound_v1';
  static const _haRecordPrefix = 'haley-home-v1:';
  int _haMutation = 0;
  String _haToken = '', _haBase = '';
  String get homeAssistantToken =>
      _haBase == cleanHomeAssistantBase(homeAssistantUrl) ? _haToken : '';

  Future<bool> setHomeAssistantUrl(String value) async {
    final p = _prefs;
    if (p == null) return false;
    final next = cleanHomeAssistantBase(value);
    final previous = cleanHomeAssistantBase(homeAssistantUrl);
    if (next != previous) {
      // Give an older credential its old address before changing it. Mark
      // legacy migration closed even if that read or write was unavailable.
      await loadHomeAssistantToken();
      if (!await p.setBool(_haBinding, true)) return false;
      _haMutation++;
    }
    final kept = await p.setString('smart_home_ha_url', value.trim());
    notifyListeners();
    return kept;
  }

  static String _homeRecord(String base, String token) =>
      '$_haRecordPrefix${jsonEncode({'base': base, 'token': token})}';

  Future<String> loadHomeAssistantToken() async {
    final p = _prefs;
    if (p == null) return '';
    // Callers that dispatch to a hub refresh its address first. Do not reload
    // every unrelated setting from this asynchronous startup secret read.
    final base = cleanHomeAssistantBase(homeAssistantUrl);
    final request = _haMutation;
    bool current() => request == _haMutation && base == cleanHomeAssistantBase(homeAssistantUrl);
    final wrapped = await HaleySecrets.get(HaleySecrets.homeAssistantToken);
    if (!current()) return '';
    if (wrapped?.startsWith(_haRecordPrefix) == true) {
      try {
        final record = jsonDecode(wrapped!.substring(_haRecordPrefix.length));
        if (record is Map && record['base'] == base && record['token'] is String) {
          _haBase = base;
          return _haToken = (record['token'] as String).trim();
        }
      } on FormatException {
        // No fallback from a damaged bound record.
      }
    } else if (base.isNotEmpty && p.getBool(_haBinding) != true) {
      final old = (wrapped ?? p.getString('smart_home_ha_token') ?? '').trim();
      if (old.isNotEmpty &&
          await HaleySecrets.writeHomeAccess(_homeRecord(base, old), checked: true, expected: wrapped) && current()) {
        await p.setBool(_haBinding, true);
        await p.remove('smart_home_ha_token');
        if (!current()) return '';
        _haBase = base;
        return _haToken = old;
      }
    }
    _haBase = base;
    return _haToken = '';
  }

  /// The only reusable token is the one sealed with its exact address.
  Future<bool> setHomeAssistantToken(String value) async {
    final p = _prefs;
    if (p == null) return false;
    final base = cleanHomeAssistantBase(homeAssistantUrl), next = value.trim();
    if (next.isNotEmpty && base.isEmpty) return false;
    final revision = ++_haMutation;
    if (!await p.setBool(_haBinding, true)) return false;
    final sealed = await HaleySecrets.writeHomeAccess(next.isEmpty ? '' : _homeRecord(base, next));
    await p.remove('smart_home_ha_token');
    if (revision != _haMutation || base != cleanHomeAssistantBase(homeAssistantUrl)) return false;
    _haBase = base;
    _haToken = sealed ? next : '';
    notifyListeners();
    return sealed;
  }

  /// Live Home Assistant state over its WebSocket while Haley runs.
  bool get smartHomeLive => _prefs?.getBool('smart_home_live') ?? false;
  Future<void> setSmartHomeLive(bool value) async {
    await _prefs?.setBool('smart_home_live', value);
    notifyListeners();
  }

  /// Whether Smart Home integration is enabled
  bool get smartHomeEnabled =>
      _prefs?.getBool('smart_home_enabled') ?? true;
  Future<void> setSmartHomeEnabled(bool value) async {
    await _prefs?.setBool('smart_home_enabled', value);
    notifyListeners();
  }

  /// Default Smart Home entity ID (e.g. light.living_room)
  String get smartHomeDefaultEntity =>
      _prefs?.getString('smart_home_default_entity') ?? 'light.living_room';
  Future<void> setSmartHomeDefaultEntity(String value) async {
    await _prefs?.setString('smart_home_default_entity', value.trim());
    notifyListeners();
  }

  /// Commute: Home address / origin
  String get commuteHomeAddress =>
      _prefs?.getString('commute_home_address') ?? '';
  Future<void> setCommuteHomeAddress(String value) async {
    await _prefs?.setString('commute_home_address', value.trim());
    notifyListeners();
  }

  /// Commute: Work / standard destination address
  String get commuteWorkAddress =>
      _prefs?.getString('commute_work_address') ?? '';
  Future<void> setCommuteWorkAddress(String value) async {
    await _prefs?.setString('commute_work_address', value.trim());
    notifyListeners();
  }

  /// Proactive Commute & Traffic warnings before meetings
  bool get proactiveCommuteEnabled =>
      _prefs?.getBool('proactive_commute_enabled') ?? false;
  Future<void> setProactiveCommuteEnabled(bool value) async {
    await _prompt('proactive_commute_enabled', value);
    notifyListeners();
  }

  // ------------------------------------------------------------------
  // Autonomous Proactive Vocalization & Scheduled Nudges
  // ------------------------------------------------------------------

  /// Master switch: whether JARVIS can speak up proactively on its own
  bool get jarvisAutoSpeakEnabled =>
      _prefs?.getBool('jarvis_auto_speak_enabled') ?? false;
  Future<void> setJarvisAutoSpeakEnabled(bool value) async {
    await _prefs?.setBool('jarvis_auto_speak_enabled', value);
    notifyListeners();
  }

  /// Everything she may say unasked is off until it is turned on by itself (owner, Dec 13). Turning
  /// one on also turns on speaking up, which all of them need.
  Future<void> _prompt(String key, bool value) async {
    await _prefs?.setBool(key, value);
    if (value) await _prefs?.setBool('jarvis_auto_speak_enabled', true);
  }

  /// "Power connected", when the charger goes in or out.
  bool get proactiveCharging => _prefs?.getBool('proactive_charging') ?? false;
  Future<void> setProactiveCharging(bool value) async {
    await _prompt('proactive_charging', value);
    notifyListeners();
  }

  /// The day's greeting, the first time Haley is opened.
  bool get proactiveGreeting => _prefs?.getBool('proactive_greeting') ?? false;
  Future<void> setProactiveGreeting(bool value) async {
    await _prompt('proactive_greeting', value);
    notifyListeners();
  }

  /// Whether JARVIS automatically opens a hands-free confirmation window
  /// ("Yes" or "No") after asking a proactive question
  bool get proactiveVoiceConfirmationEnabled =>
      _prefs?.getBool('proactive_voice_confirmation_enabled') ?? true;
  Future<void> setProactiveVoiceConfirmationEnabled(bool value) async {
    await _prefs?.setBool('proactive_voice_confirmation_enabled', value);
    notifyListeners();
  }

  /// Proactive Bedtime / Night Mode prompt (around 9:30 PM - 11 PM)
  bool get proactiveNightModePrompt =>
      _prefs?.getBool('proactive_night_mode_prompt') ?? false;
  Future<void> setProactiveNightModePrompt(bool value) async {
    await _prompt('proactive_night_mode_prompt', value);
    notifyListeners();
  }

  /// Proactive Morning Briefing prompt (around 7:30 AM - 9 AM)
  bool get proactiveMorningBriefingPrompt =>
      _prefs?.getBool('proactive_morning_briefing_prompt') ?? false;
  Future<void> setProactiveMorningBriefingPrompt(bool value) async {
    await _prompt('proactive_morning_briefing_prompt', value);
    notifyListeners();
  }

  /// Proactive Study & Focus Protocol prompt (afternoon study session)
  bool get proactiveStudyPrompt =>
      _prefs?.getBool('proactive_study_prompt') ?? false;
  Future<void> setProactiveStudyPrompt(bool value) async {
    await _prompt('proactive_study_prompt', value);
    notifyListeners();
  }

  /// Proactive Remaining Tasks Review (late afternoon agenda check)
  bool get proactiveTaskReminderPrompt =>
      _prefs?.getBool('proactive_task_reminder_prompt') ?? false;
  Future<void> setProactiveTaskReminderPrompt(bool value) async {
    await _prompt('proactive_task_reminder_prompt', value);
    notifyListeners();
  }

  /// Proactive Upcoming Meeting Reminders (15-30m before calendar events)
  bool get proactiveMeetingReminders =>
      _prefs?.getBool('proactive_meeting_reminders') ?? false;
  Future<void> setProactiveMeetingReminders(bool value) async {
    await _prompt('proactive_meeting_reminders', value);
    notifyListeners();
  }

  /// Proactive Low Battery Warning (< 20%)
  bool get proactiveBatteryAlert =>
      _prefs?.getBool('proactive_battery_alert') ?? false;
  Future<void> setProactiveBatteryAlert(bool value) async {
    await _prompt('proactive_battery_alert', value);
    notifyListeners();
  }
}
