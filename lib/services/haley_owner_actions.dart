import 'dart:async';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import '../app.dart';
import '../screens/settings/haley_generated_audio_screen.dart';
import 'haley_memory.dart';
import 'haley_slides.dart';
import 'haley_report_copies.dart';
import 'haley_name_match.dart';
import 'haley_phone_sounds.dart';
import 'haley_place_hours.dart';
import 'settings_service.dart';

abstract final class HaleyOwnerActions {
  static String clean(String s) => s
      .toLowerCase()
      .trim()
      .replaceFirst(RegExp(r'^(?:please |can you |could you )'), '')
      .replaceFirst(RegExp(r'[.?!]+$'), '')
      .trim();
  static final _voice = RegExp(
    r'^(?:(?:change|switch|set) your voice(?: to (.+))?|(?:use|pick|try) (?:a |the )?(.+?) voice|(?:use|pick) (.+?) as your voice)$',
  );
  static final _tone = RegExp(
    r'^(?:set|change|make) (?:my |the )?(ringtone|alarm sound|notification sound) (?:to )(.+)$',
  );
  static final _as = RegExp(
    r'^(?:use|make|set) (.+?) (?:as )?(?:my |the )(ringtone|alarm sound|notification sound)$',
  );
  static final _far = RegExp(
    r'^how far (?:away )?is (?:it to )?(.+?)(?: from (?:me|here))?$',
  );
  static final _near = RegExp(
    r'^(?:(?:find|show|where is|locate) (?:me )?)?(?:the |my )?(?:nearest|closest) (.+?)(?: near me)?$',
  );
  static bool sound(String s) =>
      _tone.hasMatch(clean(s)) || _as.hasMatch(clean(s));
  static bool wants(String s) {
    final t = clean(s);
    return HaleySlides.match(s) != null ||
        HaleyReportCopies.match(s) != null ||
        sound(t) ||
        _voice.hasMatch(t) ||
        _near.hasMatch(t) ||
        (_far.hasMatch(t) &&
            !RegExp(
              r'\b(?:wall|object|car|parking spot|away from my|along|in front of me)\b',
            ).hasMatch(t));
  }

  static Future<String> answer(String s, bool Function() unlocked) async {
    final t = clean(s);
    try {
      final slide = HaleySlides.match(s);
      if (slide != null) return await HaleySlides.save(slide, unlocked);
      final report = HaleyReportCopies.match(s);
      if (report != null) return await HaleyReportCopies.save(report, unlocked);
      final voice = _voice.firstMatch(t);
      if (voice != null)
        return await _pick(voice[1] ?? voice[2] ?? voice[3] ?? '', unlocked);
      if (sound(t)) return await _review(t, unlocked);
      final settings = SettingsService.instance;
      await settings.refresh();
      if (!settings.onlineAllowed || settings.localFirstPrivacyMode)
        return 'Turn on online access for map lookups first.';
      final here = await HaleyPlaceHours.phoneFix();
      if (here == null || !unlocked())
        return 'I need location permission and a current phone location to measure that.';
      final far = _far.firstMatch(t);
      final place = (far ?? _near.firstMatch(t)!)[1]!;
      if (!settings.onlineAllowed || settings.localFirstPrivacyMode)
        return 'Online map lookups are off.';
      final found = await HaleyPlaceHours.instance.answerFor(
        (place: place, town: null, want: far == null ? 'address' : 'distance'),
        locate: () async => here,
        metric: HaleyMemory.instance.preferredUnits() == 'metric',
      );
      return unlocked()
          ? found ?? 'I could not find $place on the map.'
          : 'Unlock your phone first.';
    } on PlatformException {
      return 'I could not complete that on this phone.';
    } on MissingPluginException {
      return 'That control is unavailable here.';
    }
  }

  static Future<String> _pick(String target, bool Function() unlocked) async {
    const channel = MethodChannel('com.local.haley/local_voice');
    final rows = await channel.invokeListMethod<Object?>('voices') ?? [];
    final voices = {
      for (final row in rows.whereType<Map>())
        if (row['available'] == true)
          row['label'].toString().split(' (').first: row,
    };
    if (voices.isEmpty) return 'No installed voice is ready.';
    Future<String> select(String name) async {
      if (!unlocked()) return 'Unlock your phone first.';
      if (await channel.invokeMethod<bool>('setVoice', voices[name]!['id']) !=
          true)
        return 'I could not select $name.';
      await SettingsService.instance.setOnlineVoiceSelected(false);
      return 'I am using $name now.';
    }

    final wanted = switch (target) {
      'deep' || 'deeper' || 'lower' => 'male',
      'softer' => 'soft',
      'warmer' => 'warm',
      'different' => '',
      _ => target,
    };
    final matches = voices.keys
        .where(
          (name) =>
              wanted.isNotEmpty &&
              voices[name]!['label']
                  .toString()
                  .toLowerCase()
                  .split(RegExp('[^a-z]+'))
                  .contains(wanted),
        )
        .toList();
    if (matches.length == 1) return select(matches.single);
    return HaleyNameMatch.instance.ask(
      'voice',
      target,
      matches.isEmpty ? voices.keys.toList() : matches,
      select,
      keep: false,
    );
  }

  static Future<String> _review(String t, bool Function() unlocked) async {
    await SettingsService.instance.refresh();
    if (!SettingsService.instance.phoneSoundsAllowed)
      return 'Turn on Ringtone and alarm sounds in Permissions first.';
    final direct = _tone.firstMatch(t), other = _as.firstMatch(t);
    final kind = PhoneSound.values.byName(
      (direct?[1] ?? other![2]!).split(' ').first,
    );
    final wanted = direct?[2] ?? other![1]!;
    final rows = await const MethodChannel(
      'com.local.haley/generated_audio',
    ).invokeListMethod<Object?>('list', HaleyPhoneSounds.reviewWindow);
    final choices = <String, Map>{};
    for (final row in (rows ?? []).whereType<Map>()) {
      final label = row['label'].toString();
      final recent = RegExp(
        r'^(?:it|that|this|(?:that|this|the last|my last) (?:sound|song))$',
      ).hasMatch(wanted);
      if (recent || label.toLowerCase().contains(wanted))
        choices['$label number ${choices.length + 1}'] = row;
      if (recent) break;
    }
    if (choices.isEmpty) return 'I could not find that in my generated sounds.';
    Future<String> review(String name) async {
      final row = choices[name]!;
      final nav = PrivateAgentApp.navigatorKey.currentState;
      if (!unlocked() || nav == null || row['version'] is! String)
        return 'Unlock Haley to review the sound.';
      unawaited(
        nav.push<void>(
          MaterialPageRoute(
            builder: (_) => HaleyGeneratedAudioScreen(
              initialId: row['id'] as String,
              initialVersion: row['version'] as String,
              reviewSound: kind,
            ),
          ),
        ),
      );
      return 'Tap Review to confirm ${row['label']} as your ${HaleyPhoneSounds.label(kind)}.';
    }

    if (choices.length == 1) return review(choices.keys.single);
    return HaleyNameMatch.instance.ask(
      'sound',
      wanted,
      choices.keys.take(5).toList(),
      review,
      keep: false,
    );
  }
}
