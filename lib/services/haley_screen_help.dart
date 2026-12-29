import 'dart:async';
import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'haley_experience.dart';
import 'haley_intercepts.dart';
import 'haley_skill_book.dart';
import 'haley_media_control.dart';
import 'haley_phrasing.dart';
import 'haley_screen_move.dart';
import 'haley_own_settings.dart';

/// The card and spoken answer share one short-lived, sanitized snapshot.
/// Follow-ups always ask Android again before describing anything.
abstract final class HaleyScreenHelp {
  static const channel = MethodChannel('com.privateagent/accessibility');
  static final card = ValueNotifier<String>('');
  static Timer? _expiry;
  static int _generation = 0;
  static void close() {
    _generation++;
    _expiry?.cancel();
    card.value = '';
  }

  static bool _more(String s) =>
      card.value.isNotEmpty &&
      const {
        'more',
        'what else',
        'tell me more',
        'more please',
        'what else can i do here',
      }.contains(
        s.trim().toLowerCase().replaceAll('?', '').replaceAll('.', ''),
      );
  static bool wants(String s) => _more(s) || HaleySkillBook.screenQuestion(s);

  static const locked = 'Unlock your phone first so I can check your options.';
  static const changed =
      'I couldn’t get a clear look. Hold the page still and ask me again.';
  static Future<HaleyTurnResult> answer(String text) async {
    final all = _more(text);
    close();
    final mine = _generation;
    if (HaleyExperience.locked) return const HaleyTurnResult(locked);
    try {
      final data = await channel
          .invokeMapMethod<String, dynamic>('screenHelp')
          .timeout(const Duration(milliseconds: 2650));
      if (HaleyExperience.locked || mine != _generation || data == null) {
        return const HaleyTurnResult(changed);
      }
      final result = describe(data, all: all);
      if (result.display != null) {
        card.value = result.display!;
        _expiry = Timer(const Duration(minutes: 1), close);
      }
      return result;
    } on Exception {
      return const HaleyTurnResult(changed);
    }
  }

  static final _skills = {
    for (final s in HaleySkillBook.all)
      if (s.status != SkillStatus.notBuilt) s.id: s.say,
  };

  static HaleyTurnResult describe(Map data, {bool all = false}) {
    switch (data['status']) {
      case 'locked':
        return const HaleyTurnResult(locked);
      case 'secure':
        return const HaleyTurnResult(
          'This screen is private. I’ll leave it to you.',
        );
      case 'permission':
        return const HaleyTurnResult(
          'Android needs you to make this choice yourself.',
        );
      case 'version':
        return const HaleyTurnResult(
          'I need Android 11 or newer to check this window safely.',
        );
      case 'off':
        return const HaleyTurnResult(
          'Screen Control is off, so I can’t see this page or take a picture of it. Turn on Haley Screen Control in Permissions.',
        );
      case 'ok':
        break;
      default:
        return const HaleyTurnResult(changed);
    }
    final groups = <String, Set<String>>{};
    void add(String group, String phrase) => (groups[group] ??= {}).add(phrase);
    final flags = (data['flags'] as List).toSet();
    final own = data['own'] == true;
    void example(String group, String skill, String words) {
      if (skill == 'scroll' && !HaleyScreenMove.wants(words)) return;
      if (skill == 'media_control' && HaleyMediaControl.parse(words) == null) {
        return;
      }
      if (_skills['phone.$skill']?.contains(words) == true) add(group, words);
    }

    if (own && _skills.containsKey('app.own_setting')) {
      for (final node in data['controls'] as List) {
        if (!const {'on', 'off'}.contains(node['role'])) continue;
        final enable = node['role'] == 'off';
        final command = "turn ${enable ? 'on' : 'off'} your ${node['name']}";
        final ask = HaleyOwnSettings.parse(command);
        if (ask != null &&
            ask.value == enable &&
            !ask.unclear &&
            (!enable || ask.setting.needs == null)) {
          add('Settings', command);
        }
      }
    }
    if (!own) {
      for (final e in const {
        'pause': 'pause the music',
        'resume': 'resume the music',
        'next': 'next song',
        'previous': 'go back a track',
      }.entries) {
        if (flags.contains(e.key)) {
          example('Playback', 'media_control', e.value);
        }
      }
      if (flags.contains('volume')) {
        example('Playback', 'settings', 'turn the volume down');
      }
      if (flags.contains('sms')) {
        example('Messages', 'messages', 'read my new messages');
      }
      if (flags.contains('typing') && _skills.containsKey('phone.type_field')) {
        add('Writing', 'Say “type” followed by your words');
      }
      final tap = _skills['phone.do_on_screen']
          ?.where((s) => s.startsWith('tap '))
          .firstOrNull;
      if (tap != null) {
        for (final node in data['controls'] as List) {
          final command = '${tap.split(" ").first} ${node["name"]}';
          final group = switch (node['role']) {
            'on' => 'Turn off',
            'off' => 'Turn on',
            'field' => 'Fields',
            'tab' => 'Tabs',
            'menu' => 'Menus',
            _ => 'Controls',
          };
          add(group, command);
        }
      }
      if (flags.contains('photo')) {
        example('Pictures', 'pick_item', 'tap the first photo');
        if (flags.contains('photos')) {
          example('Pictures', 'pick_item', 'tap the second photo');
        }
      } else if (flags.contains('item')) {
        example('List', 'pick_item', 'tap the first one');
        if (flags.contains('items')) {
          example('List', 'pick_item', 'tap the second one');
        }
      }
    }
    if (flags.contains('down')) example('Move', 'scroll', 'scroll down');
    if (flags.contains('up')) example('Move', 'scroll', 'page up');
    if (flags.contains('readable') &&
        _skills['media.read_aloud']?.contains('read the screen to me') ==
            true) {
      add('Read', 'read the screen to me');
    }
    example('Move', 'navigate', 'go back');
    final entries = groups.entries.toList();
    final full = entries
        .map((g) => '${g.key}\n${g.value.join("\n")}')
        .join('\n\n');
    // Give each kind of action a turn before a crowded toolbar takes
    // the remaining slots. Speak commands of the same kind together.
    final selected = <String, List<String>>{};
    // Full answers are the default; a crowded page still keeps its tail for "more".
    final most = HaleyPhrasing.instance.shortAnswers ? 5 : 12;
    int shown = 0;
    for (int i = 0; shown < most; i++) {
      final before = shown;
      for (final g in entries) {
        if (i < g.value.length && shown < most) {
          final words = g.value.elementAt(i);
          shown++;
          (selected[g.key] ??= []).add(switch (g.key) {
            'Turn on' => 'Say “$words” to turn it on',
            'Turn off' => 'Say “$words” to turn it off',
            _ => words,
          });
        }
      }
      if (before == shown) break;
    }
    final short = selected.values.map((items) {
      if (items.length == 1) return items.single;
      return '${items.take(items.length - 1).join(", ")} or ${items.last}';
    }).toList();
    final count = entries.fold<int>(0, (n, g) => n + g.value.length);
    final note = flags.contains('smsDenied')
        ? ' Reading texts needs SMS permission.'
        : '';
    final spoken = all
        ? entries.map((g) => '${g.key}. ${g.value.join(". ")}.').join(' ')
        : '${count == 1 ? "I can only confirm one option." : "Here’s what you can say."} ${short.join(". ")}.${count > shown ? " Say more for the rest." : ""}';
    return HaleyTurnResult(
      '$spoken$note',
      display: '$full${note.isEmpty ? '' : '\n\n${note.trim()}'}',
      result: const {'privateRead': true},
    );
  }
}
