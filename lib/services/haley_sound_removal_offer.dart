import 'package:flutter/services.dart';

import 'haley_internet_offer.dart';
import 'haley_questions.dart';

/// Owner, Dec 12: "it would be nice to have it be able to know when it's experiencing
/// interference and recommend it's turned on." Android counts the wakes that came while media
/// played out loud and led to nothing (HaleyPlaybackSound.nothingAsked) and says when a
/// suggestion is due; she adds it to one reply, and a yes turns the switch on.
final class HaleySoundRemovalOffer {
  HaleySoundRemovalOffer({DateTime Function()? clock}) : _clock = clock ?? DateTime.now;
  static final instance = HaleySoundRemovalOffer();
  static const _channel = MethodChannel('haley/sound_removal');
  /// [stays]: from Android 14 the icon does not come and go with the sound.
  static String question({required bool stays}) => 'Sound from the phone is getting in my way. I can turn on sound removal. '
      '${stays ? 'On this phone the casting icon stays while it is on.' : 'The casting icon shows while it is working.'} Want me to?';
  final DateTime Function() _clock;
  DateTime? _until;
  bool _stays = false;

  /// [reply] with the suggestion added when one is due and the reply asks nothing itself.
  Future<String> offer(String reply) async {
    _until = null;
    final r = reply.trimRight();
    if (r.isEmpty || r.endsWith('?') || r.contains('Say yes')) return reply;
    final String? due;
    try {
      due = await _channel.invokeMethod<String>('due');
      if (due == null || due.isEmpty) return reply;
    } on Object {
      return reply; // no such switch here
    }
    _until = _clock().add(const Duration(seconds: 60));
    return HaleyQuestions.instance.ask('sound_removal', '$r ${question(stays: _stays = due == 'stays')}',
        waiting: () => _until != null && _clock().isBefore(_until!), drop: () => _until = null, verbs: const {'please', 'turn it on'});
  }

  /// What to say to a yes or a no; null when [said] is something else, and the offer is dropped.
  Future<String?> answer(String said) async {
    final until = _until;
    _until = null;
    if (until == null || !_clock().isBefore(until)) return null;
    try {
      if (HaleyInternetOffer.isYes(said)) {
        await _channel.invokeMethod<void>('set', true);
        return 'Sound removal is on. Android asks to record the screen now. I take only the sound, and I keep none of it.'
            '${_stays ? ' On this phone the casting icon stays while it is on.' : ''}';
      }
      if (HaleyInternetOffer.isNo(said)) {
        await _channel.invokeMethod<void>('declined');
        return 'Okay, I will leave it off. It is in the wake settings if you want it.';
      }
    } on Object {
      return 'I could not change that. It is in the wake settings.';
    }
    return null;
  }
}
