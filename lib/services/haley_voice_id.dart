// "Know my voice" (master plan, voice ID): with the switch on Haley learns the owner's voice from
// their own requests, and when somebody else's voice asks for something private, Android checks it
// is the owner first. Off by default. A voice can be copied, so it never opens anything by itself:
// it only adds a question.

import 'package:flutter/services.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'haley_ask.dart';
import 'haley_owner_check.dart';

typedef VoiceIdStatus = ({bool available, bool on, bool model, bool learned, int known, int need, bool storageIssue});

class HaleyVoiceId {
  HaleyVoiceId({HaleyOwnerCheck? check}) : _check = check;
  static HaleyVoiceId instance = HaleyVoiceId();

  static const key = 'haley_voice_id', item = 'voice-id';
  static const _channel = MethodChannel('haley/voice_id');
  final HaleyOwnerCheck? _check;
  HaleyOwnerCheck get _owner => _check ?? HaleyOwnerCheck.instance;

  Future<bool> on() async {
    try {
      final p = await SharedPreferences.getInstance();
      await p.reload();
      return p.getBool(key) ?? false;
    } on Object {
      return false;
    }
  }

  Future<VoiceIdStatus> status() async {
    Map<Object?, Object?>? m;
    try {
      m = await _channel.invokeMethod<Map<Object?, Object?>>('status');
    } on Object {
      m = null;
    }
    return (available: m?['model'] is bool, on: await on(), model: m?['model'] == true, learned: m?['learned'] == true,
        known: m?['known'] as int? ?? 0, need: m?['need'] as int? ?? 6,
        storageIssue: m?['storageIssue'] == true);
  }

  /// Turning it on or off, and forgetting the voice, are the owner's: whoever holds the phone could
  /// otherwise teach her their own voice. Null when done.
  Future<String?> _turnOnIssue() async {
    final previous = await status();
    if (!previous.available) return "This build does not include Know my voice. Nothing was changed.";
    if (!previous.on && previous.storageIssue) {
      return 'Use Forget my voice first. I could not verify that the old voice profile was erased.';
    }
    return null;
  }

  Future<String?> setOn(bool value) async {
    if (value) {
      if (await _turnOnIssue() case final why?) return why;
    }
    // On needs a screen lock: without one there is nothing to ask another voice for.
    final why = value ? await _owner.proves('Let Haley know your voice') : await _owner.ask('Stop knowing your voice');
    if (why != null) return why;
    if (value) {
      if (await _turnOnIssue() case final changed?) return changed;
    }
    try {
      if (!await (await SharedPreferences.getInstance()).setBool(key, value)) {
        return 'I could not change Know my voice.';
      }
    } on Object {
      return 'I could not change Know my voice.';
    }
    if (!value && !await _clearVoice()) {
      return 'Know my voice is off, but I could not verify that the saved voice was erased.';
    }
    return null;
  }

  Future<String?> forget() async {
    if (await _owner.ask('Forget your voice') case final why?) return why;
    return await _clearVoice() ? null : 'I could not verify that the saved voice was erased.';
  }

  Future<bool> _clearVoice() async {
    try {
      return await _channel.invokeMethod<bool>('forget') == true;
    } on Object {
      return false;
    }
  }

  Future<({String verdict, int sample})?> _voiceForCurrentRequest() async {
    if (!await on()) return null;
    try {
      final answer = await _channel.invokeMapMethod<String, Object?>('who').timeout(const Duration(seconds: 3));
      if (answer case {'verdict': final String verdict, 'sample': final int sample} when sample > 0) {
        return (verdict: verdict, sample: sample);
      }
    } on Object {
      // An unavailable or unmeasured voice isn't evidence of anyone's identity.
    }
    return null;
  }

  /// Whether the latest measured spoken request was plainly somebody else's.
  Future<bool> other() async => (await _voiceForCurrentRequest())?.verdict == 'other';

  /// Whether [ask] was said aloud; a typed one goes straight on, with nothing to wait for.
  static bool spokenAsk(HaleyAsk? ask, {bool spoken = false}) => ask != null && (spoken || ask.source == AskSource.ownerVoice);

  /// Null when [ask] may go ahead; otherwise what to say. Only a spoken request for something
  /// [private] in another voice waits for the phone's own check.
  Future<String?> stops(HaleyAsk ask, bool Function(String said) private, {bool spoken = false}) async {
    if (!spokenAsk(ask, spoken: spoken) || !private(ask.words)) return null;
    final measured = await _voiceForCurrentRequest();
    if (measured == null || measured.verdict != 'other') return null;
    if (await _owner.proves('That did not sound like you') case final why?) return 'That did not sound like my owner. $why';
    try {
      // Android's screen check is the authority; a rejected measurement
      // update is not a second denial, and cannot train a different sample.
      await _channel.invokeMethod<bool>('confirm', measured.sample);
    } on Object {
      // The approved request may continue without training the voice model.
    }
    return null;
  }
}
