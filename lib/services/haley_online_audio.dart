import 'dart:typed_data';

import 'package:flutter/services.dart';
import 'package:http/http.dart' as http;

import 'haley_audio_voice_intent.dart';
import 'haley_ask.dart';
import 'haley_experience.dart';
import 'haley_lyria.dart';
import 'haley_seed_effects.dart';
import 'haley_model_choices.dart';
import 'settings_service.dart';

/// Run this before the local renderer. Without an approved online request or
/// when the service fails, leave the decision to use the phone to the caller.
/// A result the service made but Haley cannot file is a different outcome.
enum OnlineAudioState { usePhone, stopped, notKept, kept }

typedef OnlineAudioResult = ({
  OnlineAudioState state,
  Map<Object?, Object?>? item,
});
typedef OnlineAudioApproval = ({String job, int key, int online});
typedef OnlineAudioCall = Future<Object?> Function(String, [Object?]);
typedef EffectsFetch = Future<Uint8List?> Function(
  http.Client client, {required String key, required String prompt,
  required int seconds, required Future<bool> Function() stillAllowed});


final class HaleyOnlineAudio {
  HaleyOnlineAudio({
    http.Client Function()? client,
    Future<Uint8List?> Function(Uint8List, int)? toWave,
    EffectsFetch? fetchEffects,
  }) : _client = client ?? http.Client.new,
       _toWave = toWave ?? HaleySeedEffects.studioWave,
       _fetchEffects = fetchEffects ?? HaleySeedEffects.fetchMp3;

  // Reuse the exact Model Selection entry and its encrypted key; an address
  // override could be a different service, not this published Gemini endpoint.
  static String _provider(String job) =>
      job == 'song' ? 'gemini' : 'openrouter';
  static const _usePhone = (state: OnlineAudioState.usePhone, item: null);
  static const _stopped = (state: OnlineAudioState.stopped, item: null);
  static const _notKept = (state: OnlineAudioState.notKept, item: null);

  final http.Client Function() _client;
  final Future<Uint8List?> Function(Uint8List, int) _toWave;
  final EffectsFetch _fetchEffects;
  http.Client? _active;
  bool _cancelled = false;
  void stop() {
    _cancelled = true;
    _active?.close();
  }

  /// The model selection is the owner's opt-in. Other sources are never
  /// treated as a direct request, even if a planner produced a valid intent.
  static bool ownerRequested(HaleyAsk? ask) => ask != null && !ask.locked &&
      (ask.source == AskSource.ownerVoice || ask.source == AskSource.ownerTyped ||
          ask.source == AskSource.ownerTap);

  static String maker(String job) =>
      job == 'song' ? 'Google Lyria' : 'Seed Audio via OpenRouter';

  static String rate(String job) => job == 'song'
      ? 'About USD 0.08 per song.'
      : 'About USD 0.15 per minute of generated audio.';

  static Future<bool> selected(String job) async {
    final choices = HaleyModelChoices.instance;
    final picks = await choices.picksNow();
    // Automatic can rank an online model first without an owner pick.
    return picks?['$job.primary'] == 'online' &&
        await choices.first(job) == 'online';
  }

  /// Pin the chosen provider and current key before queued work begins.
  static Future<OnlineAudioApproval?> prepare([String job = 'song']) async {
    if (job != 'song' && job != 'sound') return null;
    final provider = _provider(job);
    final settings = SettingsService.instance;
    await settings.reloadFlags();
    final epoch = settings.onlineTurn;
    if (!settings.onlineAllowed ||
        settings.localFirstPrivacyMode ||
        HaleyExperience.locked ||
        !await selected(job) ||
        !await settings.freshKey(provider))
      return null;
    final pin = (job: job, key: settings.keyTurn(provider), online: epoch);
    return _same(pin) ? pin : null;
  }

  static bool _same(OnlineAudioApproval pin) {
    final provider = _provider(pin.job);
    final settings = SettingsService.instance;
    return settings.onlineAllowed &&
        !settings.localFirstPrivacyMode &&
        !HaleyExperience.locked &&
        settings.onlineTurn == pin.online &&
        !pin.key.isOdd &&
        settings.keyTurn(provider) == pin.key &&
        settings.keyOf(provider).isNotEmpty &&
        settings.choiceFor(provider).baseUrl.trim() ==
            SettingsService.providers[provider]!.baseUrl;
  }

  /// One request pinned to the selected model and key. Never reconstruct it from history.
  Future<OnlineAudioResult> run(
    HaleyAudioVoiceIntent intent,
    OnlineAudioCall audio, {
    required OnlineAudioApproval approved,
    required bool Function() externallyStopped,
  }) async {
    final settings = SettingsService.instance;
    final job = switch (intent) {
      GenerateLocalSong() => 'song',
      GenerateLocalAudio() => 'sound',
      _ => '',
    };
    if (job.isEmpty || job != approved.job) return _usePhone;
    final provider = _provider(job);
    bool stopped() => _cancelled || externallyStopped();
    Future<bool> allowed() async {
      await settings.reloadFlags();
      if (stopped() ||
          !_same(approved) ||
          !await selected(job))
        return false;
      bool ready;
      try {
        ready = await audio('canKeepMade') == true;
      } on PlatformException {
        return false;
      } on MissingPluginException {
        return false;
      }
      return ready && !stopped() && _same(approved);
    }

    if (!await allowed()) return stopped() ? _stopped : _usePhone;
    if (!await settings.freshKey(provider) || !await allowed()) {
      return stopped() ? _stopped : _usePhone;
    }
    final client = _active = _client();
    try {
      final String label;
      Uint8List? wav;
      final key = settings.keyOf(provider);
      if (intent is GenerateLocalSong) {
        label = intent.caption;
        wav = await HaleyLyria.make(
          client,
          key: key,
          caption: label,
          lyrics: intent.lyrics,
          seconds: intent.seconds,
          stillAllowed: allowed,
        );
      } else if (intent is GenerateLocalAudio) {
        label = intent.description;
        final encoded = await _fetchEffects(
          client,
          key: key,
          prompt: label,
          seconds: intent.seconds,
          stillAllowed: allowed,
        );
        if (stopped()) return _stopped;
        if (encoded == null) return _usePhone;
        if (!await allowed()) return stopped() ? _stopped : _notKept;
        wav = await _toWave(encoded, intent.seconds);
        if (wav == null) return stopped() ? _stopped : _notKept;
      } else {
        return _usePhone;
      }
      if (stopped()) return _stopped;
      if (wav == null) return _usePhone;
      if (!await allowed()) return stopped() ? _stopped : _notKept;
      try {
        final kept = await audio('keepMade', {
          'bytes': wav, 'label': label, 'audioKind': intent is GenerateLocalSong ? 'song' : 'sound',
        });
        if (kept is Map && kept['id'] is String && kept['version'] is String) {
          return (
            state: OnlineAudioState.kept,
            item: {...kept, 'by': maker(job)},
          );
        }
      } on PlatformException {
        return stopped() ? _stopped : _notKept;
      } on MissingPluginException {
        return _notKept;
      }
      return _notKept;
    } finally {
      if (identical(_active, client)) _active = null;
      client.close();
    }
  }
}
