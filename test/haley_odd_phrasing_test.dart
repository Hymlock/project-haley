import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:private_agent/services/ai_service.dart';
import 'package:private_agent/services/haley_audio_voice_intent.dart';
import 'package:private_agent/services/haley_headless_turn.dart';
import 'package:private_agent/services/haley_local_clock.dart';
import 'package:private_agent/services/haley_image_voice_intent.dart';
import 'package:private_agent/services/haley_notification_digest.dart';
import 'package:private_agent/services/haley_standard_commands.dart';
import 'package:private_agent/services/haley_translation.dart';
import 'package:private_agent/services/jarvis_service.dart';
import 'package:private_agent/services/jarvis_tools_service.dart';

/// Gap-finder: ways the owner may say things that the first parsers missed or got wrong.
/// Each case here was wrong before (Dec 6 overnight pass).
void main() {
  test('only the phone clock is answered as the time', () {
    for (final t in ['tell me the time', 'could you please tell me the local date', 'do you know the time?', 'what time is it', "what's the date", 'what day is it', 'what is the time?', 'time', 'Haley, what time is it now']) {
      expect(HaleyHeadlessTurn.plainClock(t), isTrue, reason: t);
      expect(JarvisIntent.clockAsked(t), isTrue, reason: t);
    }
    for (final t in ['what time is it in London', 'what time is sunset', 'what time does walmart close',
        'what date is easter', 'set a timer for what time it is', 'what time is my meeting', 'make a song about what time it is']) {
      expect(HaleyHeadlessTurn.plainClock(t), isFalse, reason: t);
      expect(JarvisIntent.clockAsked(t), isFalse, reason: t);
    }
  });

  test('the shared clock preserves the requested local time, date, or both', () {
    final at = DateTime(2026, 12, 12, 9);
    String clock(String request) =>
        JarvisToolsService.instance.clockFor(request, at: at);
    expect(HaleyLocalClock.reply('tell me the time', clock), 'It is 9:00 AM.');
    expect(HaleyLocalClock.reply("what's today's date?", clock),
        'It is Saturday, December 12, 2026.');
    expect(HaleyLocalClock.reply('what is the time and date', clock),
        'It is Saturday, December 12, 2026 at 9:00 AM.');
  });

  test('"save macro" is heard while a macro is being recorded', () {
    // The pattern once held a stray control byte where \b belonged, so it never matched.
    expect(RegExp(r'^(?:save macro|stop recording|finish recording)\b').hasMatch('save macro'), isTrue);
    for (final said in ['save macro', 'save that', 'done', 'Okay, done.', 'stop recording', "that's it", 'thats it', 'I am finished',
        'save it as play my album', 'finished', 'Haley, save it', 'cancel the recording', 'never mind']) {
      expect(HaleyHeadlessTurn.macroWants(said), isTrue, reason: said);
    }
    for (final said in ['save the document', 'stop the music', 'done with the dishes yet', 'cancel my alarm']) {
      expect(HaleyHeadlessTurn.macroWants(said), isFalse, reason: said);
    }
  });

  test('more ways to ask for a translation, never for a place', () {
    expect(HaleyTranslation.parse('say hello in Japanese')?.to, 'ja');
    expect(HaleyTranslation.parse('what is thank you in Spanish')?.text, 'thank you');
    expect(HaleyTranslation.parse("what's good morning in French")?.to, 'fr');
    expect(HaleyTranslation.parse('what is the weather in London'), isNull);
    expect(HaleyTranslation.parse('what is 5 dollars in euros'), isNull);
    expect(HaleyTranslation.parse('say goodbye in English'), isNull);
  });

  test('more ways to ask what came in', () {
    for (final t in ['any messages', 'do I have any new texts', 'anything new']) {
      expect(HaleyNotificationDigest.wants(t), isTrue, reason: t);
    }
    expect(HaleyNotificationDigest.wants('send a message'), isFalse);
    expect(HaleyNotificationDigest.wants('read my notifications'), isTrue, reason: 'one reader, on her screen and on the card');
  });

  test('drawing and composing without the word picture or song', () {
    expect(HaleyImageVoiceIntent.fromOwnerTranscript('draw me a cat'), isA<GenerateLocalImage>());
    expect(HaleyImageVoiceIntent.fromOwnerTranscript('paint a sunset over the lake'), isA<GenerateLocalImage>());
    for (final t in ['paint the fence', 'draw a bath', 'draw a conclusion']) {
      expect(HaleyImageVoiceIntent.fromOwnerTranscript(t), isNull, reason: t);
    }
    expect(HaleyAudioVoiceIntent.fromOwnerTranscript('compose a piano piece about the sea'), isA<GenerateLocalSong>());
  });

  test('honesty: terse confirmations and promises are caught, plain facts are not', () {
    const cannot = 'I could not do that. Nothing was changed.';
    for (final r in ['Okay, flashlight on.', 'Lights off.', 'Volume up!', 'Got it, calling Mom.',
        "I'll remind you at 5.", 'Alright, the alarm will ring at 7.']) {
      expect(JarvisService.honestChatReply(r, question: 'x'), cannot, reason: r);
    }
    for (final r in ['Music is playing a big role in culture.', 'The light is on the table.', 'Turn the volume up in Settings.']) {
      expect(JarvisService.honestChatReply(r, question: 'x'), r, reason: r);
    }
  });

  test('timers and alarms said the short way', () async {
    TestWidgetsFlutterBinding.ensureInitialized();
    final launched = <IntentSpec>[];
    final c = HaleyStandardCommands(
      launch: (s) async {
        launched.add(s);
        return true;
      },
      phone: const MethodChannel('t/p'),
      lastReply: () => '',
      online: () => false,
      screenKey: (k) async => true,
      setBrightness: (v) async => true,
      clock: () => DateTime(2026, 12, 6, 15, 12),
    );
    Future<String?> say(String t) async => (await c.answer(t))?.spoken;
    expect(await say('timer 10 minutes'), 'I asked Clock to set a timer for 10 minutes.');
    expect(await say('set a 10 minute timer'), 'I asked Clock to set a timer for 10 minutes.');
    expect(await say('set a timer for 1 hour 30 minutes'), 'I asked Clock to set a timer for 1 hour and 30 minutes.');
    expect(await say('start a 5 minute timer for the eggs'), 'I asked Clock to set a timer for 5 minutes.');
    expect(launched.last.extras['android.intent.extra.alarm.MESSAGE'], contains('the eggs'));
    expect(await say('set alarm 7am'), matches(RegExp(r'^I asked the Clock app to set an alarm for 7 AM (?:today|tomorrow)(?:, \w+)?\.$')));
    expect(await say('set an alarm for 0700'), matches(RegExp(r'^I asked the Clock app to set an alarm for 7 AM (?:today|tomorrow)(?:, \w+)?\.$')));
    expect(await say('alarm at 6'), matches(RegExp(r'^I asked the Clock app to set an alarm for 6 AM (?:today|tomorrow)(?:, \w+)?\.$')));
    expect(await say('wake me up at 6:45 tomorrow'), matches(RegExp(r'^I asked the Clock app to set an alarm for 6:45 AM (?:today|tomorrow)(?:, \w+)?\.$')));
    expect(await say('set an alarm for tomorrow morning at 8'), matches(RegExp(r'^I asked the Clock app to set an alarm for 8 AM (?:today|tomorrow)(?:, \w+)?\.$')));
    launched.clear();
    // At 3:12 PM the next 7 PM is today, and here Haley has no ring of her own: said plainly, nothing set.
    expect(await say('set an alarm for tomorrow at 7 pm'), contains('that is today'));
    expect(launched.single.action, 'android.intent.action.SHOW_ALARMS');
    expect(await say('how long until christmas'), '19 days, on December 25.');
    expect(await say('brightness 30 percent'), 'Brightness at 30 percent.');
    expect(await say('dim the screen'), 'Brightness at 20 percent.');
    final find = await say('find my phone');
    expect(find, startsWith('I cannot find a phone yet'));
    expect(JarvisService.honestChatReply(find!, question: 'find my phone'), find, reason: 'claims nothing');
  });

  test('the fallback reads the phone battery and the weather only when asked for them', () {
    JarvisIntentType kind(String t) => JarvisIntent.fallback(t).type;
    for (final t in ['battery', 'is my battery low', 'how much battery do I have']) {
      expect(kind(t), JarvisIntentType.battery, reason: t);
    }
    for (final t in ['battery acid safety', 'how much does charging a tesla cost', 'is my car charging']) {
      expect(kind(t), isNot(JarvisIntentType.battery), reason: t);
    }
    for (final t in ['is it raining', 'will it rain tomorrow', 'whats the temperature outside', 'temperature in London']) {
      expect(kind(t), JarvisIntentType.weather, reason: t);
    }
    expect(kind('what temperature should I cook chicken to'), isNot(JarvisIntentType.weather));
    expect(JarvisIntent.fallback("how's my commute").systemCommand, isNot('mute'));
    expect(JarvisIntent.fallback('unmute the tv').systemCommand, 'unmute');
  });
}
