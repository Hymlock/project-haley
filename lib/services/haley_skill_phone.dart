import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';

import '../models/screen_node.dart';
import 'app_launcher_service.dart';
import 'haley_own_settings.dart';
import 'haley_live_camera.dart';
import 'haley_picture_board.dart';
import 'haley_experience.dart';
import 'haley_document_tools.dart';
import 'haley_document_voice.dart' show matchApprovedDocumentName;
import 'haley_app_control.dart';
import 'haley_calendar.dart';
import 'haley_file_actions.dart';
import 'haley_learned_meaning.dart';
import 'haley_media_control.dart';
import 'haley_media_studio.dart' show HaleyMediaStudio;
import 'haley_app_match.dart';
import 'haley_name_match.dart';
import 'haley_output_history.dart';
import 'haley_photo_search.dart';
import 'haley_setting_bridge.dart';
import 'haley_setting_routes.dart';
import 'haley_shell.dart';
import 'haley_standard_commands.dart';
import 'haley_switch_watch.dart';
import 'haley_taught_skill.dart';
import 'screen_automation_service.dart';
import 'system_control_service.dart';
import 'haley_undo.dart';

/// Taught skills on the real phone: what a demonstration looked like before and after, the
/// ways a skill may act, and the one place a spoken request is turned into a skill run.
class HaleySkillPhone {
  const HaleySkillPhone._();

  static const _screen = MethodChannel('com.privateagent/accessibility');
  static const _media = MethodChannel('haley/media');

  /// The owner's switch for the shell route (Shizuku). Off until they turn it on.
  static const shellKey = 'haley_skill_shell';

  static Future<bool> shellOn() => HaleyShell.on();

  static Future<String?> front() async {
    try {
      return await _screen.invokeMethod<String>('frontPackage');
    } on Object {
      return null;
    }
  }

  static Future<Set<String>> launchers() async {
    try {
      return {...?await _screen.invokeListMethod<String>('homePackages')};
    } on Object {
      return const {};
    }
  }

  /// The media session in front, or null when none (or no access to read them).
  static Future<Map<String, Object?>?> media() async {
    try {
      final state = await _media.invokeMapMethod<String, Object?>('state');
      final sessions = state?['sessions'];
      if (sessions is! List || sessions.isEmpty) return null;
      final s = (sessions.first as Map).cast<String, Object?>();
      return {...s, 'playing': s['state'] == 'playing' || s['state'] == 'buffering'};
    } on Object {
      return null;
    }
  }

  static Future<SkillSnapshot> snapshot() async {
    final system = SystemControlService.instance;
    Object? brightness, volume;
    try {
      brightness = await system.getBrightness();
      volume = await system.getVolume();
    } on Object {
      // Left out of the snapshot: an unread setting is never called changed.
    }
    final routes = await _routes();
    _routeLabels = routes.labels;
    return SkillSnapshot(front: await front(), media: await media(), settings: {
      if (brightness != null) 'brightness': brightness,
      if (volume != null) 'volume': volume,
      ...routes.values,
    });
  }

  /// The direct setting routes proven on this phone, through her shell when it is connected.
  static final HaleySettingBridge settingBridge = HaleySettingBridge(send: HaleyShell.send);
  static Map<String, String> _routeLabels = const {};

  static Future<bool> shellUp() async => await shellOn() && await HaleyShell.backend() != null;

  /// For the goal loop: what the direct setting routes read now ({} with no shell or none
  /// proven), and setting one by its route name.
  static Future<Map<String, Object>> routeReadings() async {
    final routes = await _routes();
    _routeLabels = routes.labels;
    return routes.values;
  }

  /// What the owner calls each route read last.
  static Map<String, String> get routeLabels => _routeLabels;

  static Future<Object?> routeRead(String name) async {
    try {
      return await shellOn() && await HaleyShell.backend() != null ? await settingBridge.read(name) : null;
    } on Object {
      return null;
    }
  }

  /// The wake card's own lock check for the turn that is running (live: it follows a lock in
  /// the middle of the turn). On Haley's own open screen there is none, and nothing is locked.
  static bool Function() lockedNow() {
    final v = Zone.current[HaleyExperience.lockedZoneKey];
    return () => v == true || (v is bool Function() && v());
  }

  static Future<SettingSet> routeSet(String name, Object value) async {
    try {
      final locked = lockedNow();
      return await shellOn() && await HaleyShell.backend() != null
          ? await settingBridge.set(name, value, locked: locked)
          : SettingSet.notSent;
    } on Object {
      return SettingSet.unknown;
    }
  }

  static Future<({Map<String, Object> values, Map<String, String> labels})> _routes() async {
    try {
      if (await shellOn() && await HaleyShell.backend() != null) return await settingBridge.readings();
    } on Object {
      // Left out: an unread setting is never called changed.
    }
    return (values: const <String, Object>{}, labels: const <String, String>{});
  }

  /// App names both ways, for lifting a tap on the home screen into "open that app".
  static Future<({Map<String, String> labels, Map<String, String> byLabel})> apps() async {
    final labels = <String, String>{}, byLabel = <String, String>{};
    try {
      for (final a in await AppLauncherService.instance.installedApps()) {
        labels[a.packageName] = a.name;
        byLabel.putIfAbsent(a.name.toLowerCase(), () => a.packageName);
      }
    } on Object {
      // Without the list a home-screen tap stays a screen step.
    }
    return (labels: labels, byLabel: byLabel);
  }

  /// Looked for on the screen as it is now, for a few seconds: the page before it may still be opening.
  static Future<StepSeen> _pressRecorded(ScreenAutomationService screen, String text) async {
    ScreenNode? found;
    await _soon(() async => (found = ScreenAutomationService.recorded(text, await screen.dumpScreen())) != null);
    // Further down the page, or back up it.
    for (final way in const ['down', 'down', 'down', 'up', 'up', 'up', 'up', 'up', 'up']) {
      if (found != null || !await screen.scroll(way)) break;
      await Future<void>.delayed(const Duration(milliseconds: 600));
      found = ScreenAutomationService.recorded(text, await screen.dumpScreen());
    }
    final node = found;
    if (node == null) return StepSeen(false, why: await screen.handsOff() ?? 'I did not find "$text" on the screen');
    final out = await screen.pressAndSee(node);
    // A row recorded with all its words is called by its title.
    if (!out.pressed) return StepSeen(false, why: await screen.handsOff());
    return StepSeen(true, label: node.label.isEmpty ? text : node.label, changed: out.changed);
  }

  static Future<bool> _soon(Future<bool> Function() there) async {
    for (var i = 0; i < 6; i++) {
      if (i > 0) await Future<void>.delayed(const Duration(milliseconds: 700));
      if (await there()) return true;
    }
    return false;
  }

  static Future<SkillPorts> ports() async {
    final screen = ScreenAutomationService.instance;
    final system = SystemControlService.instance;
    // Asked once per run and without any notification: is a shell really connected now? When
    // it is not, the shell ways are simply absent for this run and the next ones are used;
    // the next run asks again, so the strongest way is first again as soon as it is back.
    final shell = await shellOn() && await HaleyShell.backend() != null;
    SkillSent sent(({bool? started, bool unknown}) r) => r.unknown
        ? SkillSent.unknown
        : r.started == null
            ? SkillSent.unavailable
            : r.started!
                ? SkillSent.done
                : SkillSent.rejected;
    Future<bool> launch(String package, {bool fresh = false}) async {
      try {
        final out = await _media.invokeMapMethod<String, Object?>('launch', {'package': package, 'fresh': fresh});
        return out?['status'] == 'OK';
      } on Object {
        return false;
      }
    }

    return SkillPorts(
      launch: launch,
      launchFresh: (package) => launch(package, fresh: true),
      front: front,
      media: media,
      playFromSearch: (package, query) async {
        try {
          final out = await _media.invokeMapMethod<String, Object?>('playFromSearch', {'package': package, 'query': query});
          return out?['status'] == 'OK' || out?['status'] == 'LAUNCHED';
        } on Object {
          return false;
        }
      },
      screenStep: (step) async {
        Future<StepSeen> told(Future<bool> act) async =>
            await act ? const StepSeen(true) : StepSeen(false, why: await screen.handsOff());
        try {
          if (!await screen.isServiceEnabled()) return const StepSeen(false, why: 'Haley Screen Control is off');
          return switch ('${step['action']}') {
            'click_text' => await _pressRecorded(screen, '${step['text']}'),
            'click_at' => await told(screen.clickAt((step['x'] as num).toInt(), (step['y'] as num).toInt())),
            'type_text' => await told(_soon(() => screen.typeText('${step['text']}'))),
            'scroll' => await told(screen.scroll('${step['direction'] ?? 'down'}')),
            _ => const StepSeen(false),
          };
        } on Object {
          return const StepSeen(false);
        }
      },
      pressKey: (key) async {
        try {
          return await screen.isServiceEnabled() && await screen.pressKey(key);
        } on Object {
          return false;
        }
      },
      setSetting: (name, value) async {
        if (value is! num) return false;
        try {
          if (name == 'brightness') return await system.setBrightness(value.toDouble());
          if (name == 'volume') {
            await system.setVolume(value.toDouble());
            return true;
          }
        } on Object {
          return false;
        }
        return false;
      },
      readSetting: (name) async {
        try {
          if (directSetting(name)) return shell ? await settingBridge.read(name) : null;
          return switch (name) {
            'brightness' => await system.getBrightness(),
            'volume' => await system.getVolume(),
            _ => null,
          };
        } on Object {
          return null;
        }
      },
      // Only with the owner's switch on: Haley's built-in shell, or Shizuku when it is running.
      // Through send, which tells "nothing ran" from "ran, no answer" and shows no notice.
      send: shell ? HaleyShell.send : null,
      settingRoute: shell
          ? (name, value) async => switch (await settingBridge.set(name, value, locked: lockedNow())) {
                SettingSet.notSent => SkillSent.unavailable,
                SettingSet.done => SkillSent.done,
                SettingSet.refused => SkillSent.rejected,
                SettingSet.unknown => SkillSent.unknown,
              }
          : null,
      shortcutSent: shell ? (label, package) async => sent(await HaleyShell.startShortcutSent(label, package: package)) : null,
      startSent: shell ? (start) async => sent(await HaleyShell.startStoredSent(start)) : null,
    );
  }

  /// Lifts what the recorder saw into a skill and keeps it.
  static Future<TaughtSkill?> learn(String goal, List<Map<Object?, Object?>> events, SkillSnapshot before) async {
    final after = await snapshot();
    final names = await apps();
    final skill = HaleySkillLift.lift(goal, events,
        before: before,
        after: after,
        launchers: await launchers(),
        labels: names.labels,
        byLabel: names.byLabel,
        settingLabels: _routeLabels);
    if (skill.acts.isEmpty) return null;
    await HaleySwitchWatch.instance.recorded(events, skill);
    final home = await launchers();
    final taps = [
      for (final e in events)
        if (e['type'] == 'click' && home.contains('${e['package'] ?? ''}') && '${e['label'] ?? ''}'.trim().isNotEmpty) '${e['label']}'.trim()
    ];
    if (taps.isNotEmpty && await HaleyShell.on()) command(skill, taps, await HaleyShell.shortcuts(again: true));
    // Recorded from the button with no name given: named after what it does ("Play Hymlock
    // Groves in VLC"), never left as "Custom Task". A second one of the same name gets a number.
    if (RegExp(r'^(?:custom task|macro|skill|untitled)?$', caseSensitive: false).hasMatch(skill.name.trim())) {
      await HaleyTaughtSkills.instance.load();
      final base = skill.acts.map((a) => a.words.replaceFirst(' (direct command)', '')).take(2).join(', then ');
      var name = base;
      for (var n = 2; HaleyTaughtSkills.instance.skills.any((s) => s.name.toLowerCase() == name.toLowerCase()); n++) {
        name = '$base $n';
      }
      skill.name = name;
      _naming = (id: skill.id, until: DateTime.now().add(const Duration(seconds: 90)));
    }
    await HaleyTaughtSkills.instance.load();
    await HaleyTaughtSkills.instance.keep(skill);
    return skill;
  }

  /// Turns what was tapped on the home screen into the command it really runs. [taps] are
  /// the names tapped, in order; [all] the phone's own shortcut list. The shortcut that
  /// started the app is the last tap that is a real shortcut (a folder tapped on the way is
  /// not one), and its command is kept in the skill so a replay needs no taps at all.
  static void command(TaughtSkill skill, List<String> taps, List<HaleyShortcut> all) {
    for (final a in skill.acts) {
      final p = a.params;
      if (a.kind == 'shortcut') {
        final s = HaleyShell.exact(all, '${p['label']}');
        final start = s == null ? null : HaleyShell.stored(s);
        if (start != null) p['start'] = start;
      } else if (a.kind == 'play_media' && skill.blanks.isEmpty) {
        final real = [
          for (final t in taps.reversed)
            if (HaleyShell.exact(all, t) case final s? when s.package == p['package']) s
        ].firstOrNull;
        final start = real == null ? null : HaleyShell.stored(real);
        if (real == null || start == null) continue;
        p['start'] = start;
        p['shortcut'] = real.label;
        p['query'] = real.label;
        p['shown'] = real.label;
      }
    }
  }

  /// What she says after learning one.
  static String learned(TaughtSkill s) {
    // As it was shown: "look up volume", never "look up {words}".
    String shown(String t) => t.replaceAllMapped(RegExp(r'\{(\w+)\}'), (m) => s.blanks[m[1]] ?? m[0]!);
    final steps = shown([for (final a in s.acts) a.words].join('; '));
    final blanks = s.blanks.isEmpty
        ? ''
        : ' You can change ${s.blanks.entries.map((b) => '"${b.value}"').join(' and ')} when you ask.';
    if (_naming?.id == s.id) return 'I learned how to do that: $steps. What should I call it?';
    return 'I learned "${shown(s.name)}": $steps.$blanks Say it to use it.';
  }

  /// A skill just recorded without a name: the owner's next words (for a short while) name it.
  static ({String id, DateTime until})? _naming;
  static final _keep = RegExp(r"^(?:keep it|keep that|leave it|thats fine|that is fine|no|no thanks|never mind|nothing|cancel|skip)$");
  static final _callIt = RegExp(r'^(?:please )?(?:call it|call that|name it|name that|rename it to|rename it|let.?s call it|it.?s called|it is called) ');

  static Future<String?> _nameAnswer(String said) async {
    final asked = _naming;
    if (asked == null) return null;
    _naming = null;
    if (DateTime.now().isAfter(asked.until)) return null;
    final store = HaleyTaughtSkills.instance;
    final skill = store.skills.where((s) => s.id == asked.id).firstOrNull;
    if (skill == null) return null;
    final plain = said.toLowerCase().replaceAll(RegExp(r"[’']"), '').replaceAll(RegExp(r'[^a-z0-9 ]+'), ' ').replaceAll(RegExp(r' +'), ' ').trim();
    if (plain.isEmpty || _keep.hasMatch(plain)) return 'Okay, it stays "${skill.name}". Say that to use it.';
    // Words that already ask for something she knows are a request, not a name.
    if (HaleyTaughtSkills.named(said) || store.matching(said).isNotEmpty) return null;
    final name = said.trim().replaceAll(RegExp(r'[.!?]+$'), '').replaceFirst(RegExp(_callIt.pattern, caseSensitive: false), '').trim();
    if (name.isEmpty || name.split(' ').length > 8) return null;
    if (!await store.rename(asked.id, name)) return 'I could not use that name, so it stays "${skill.name}".';
    return 'Saved as "$name". Say "$name" to use it.';
  }

  /// The reply for words that ask for a taught skill, after running it; null when the words
  /// are not a skill request (so the caller carries on as usual).
  static int _stops = 0;

  /// "Stop": a skill that is running does no further step.
  static void stop() => _stops++;

  /// True when the words name a skill outright ("run macro x") and none is saved by that name.
  static Future<String?> unknown(String said) async {
    if (!HaleyTaughtSkills.named(said)) return null;
    await HaleyTaughtSkills.instance.load(again: true);
    return HaleyTaughtSkills.instance.match(said) == null ? 'I do not have a skill by that name. Say "record macro" and its name to teach me.' : null;
  }

  static final _calledShortcut = RegExp(
      r'^(?:please )?(?:open|start|play|launch|run)\s+(?:my |the )?(?:(.+?) )?shortcut (?:called|named|for) (.+)$',
      caseSensitive: false);

  static final _openWords =
      RegExp(r'^(?:please )?(?:open|start|play|launch|run|go to|show(?: me)?|take me to|put on|pull up|bring up|fire up|load|resume)\s+(?:my |the )?(.+?)(\s+shortcut)?$', caseSensitive: false);

  /// "Dark hemlock growth shortcut" (heard for "start Hymlock Groves shortcut", Dec 9): with the
  /// word "shortcut" a misheard first word is still the verb, and the rest is the name.
  static final _anyVerbShortcut = RegExp(
      r'^(?:please )?(?!(?:what|how|why|where|when|who|which|can|could|do|does|is|are|make|create|add|delete|remove|rename|pin|edit|close|stop)\b)(?:[a-z]+\s+)?(?:my |the )?(.+?)(\s+shortcut)$',
      caseSensitive: false);

  /// Any home-screen shortcut, for any app, started by its name ("open Eldritch inquiry",
  /// "start the gym shortcut"). Without the word "shortcut" only a whole-name match counts,
  /// so asking for an app is never taken over. Null when this is not a shortcut request.
  /// The name asked for, and whether the word "shortcut" was said; null when not a start request.
  static ({String heard, bool named})? shortcutAsk(String said) {
    // Explicit Haley surfaces are not approximate Android app names.
    if (HaleyLiveCamera.requestsLiveCamera(said) || HaleyPictureBoard.requestsTable(said)) return null;
    final clean = said.trim().replaceAll(RegExp(r'[.!?]+$'), '').replaceAll(RegExp(r'\bshort cut\b', caseSensitive: false), 'shortcut');
    // "open the VLC shortcut called Hemlock Groves": the name after "called", in that app.
    final called = _calledShortcut.firstMatch(clean);
    final m = called ?? _openWords.firstMatch(clean) ?? _anyVerbShortcut.firstMatch(clean);
    if (m == null) return null;
    final named = called != null || m.group(2) != null;
    // A title plus a recognized player is not an approximate launcher label.
    // Explicit shortcut requests and taught exact aliases keep their own paths.
    final media = HaleyMediaControl.parse(clean);
    if (!named && media?.action == 'search' && HaleyMediaControl.apps.containsKey(media?.app)) {
      return null;
    }
    return (heard: called != null ? called.group(2)! : m.group(1)!, named: named);
  }

  static Future<String?> shortcutAnswer(String said) async {
    final ask = shortcutAsk(said);
    if (ask == null) return null;
    final named = ask.named, heard = ask.heard;
    // Off, or on but not connected (owner's phone, Dec 9: the switch was on, Wireless
    // debugging was off after a restart, so no shortcut was read and she never asked).
    final all = await HaleyShell.on() ? await HaleyShell.shortcuts() : const <HaleyShortcut>[];
    if (all.isEmpty) {
      if (!named) return null;
      // Without the shell the names on the home screen are matched by sound: a sure one is
      // tapped, a close one is asked about ("Did you mean Hymlock Groves?"), as with the shell
      // (owner, Dec 9: with the shell off she never asked and never started it).
      // The names last read through the shell first (reading the home screen closes the card).
      // Reading the home screen itself would close the card before she could ask, so only the
      // names read through the shell earlier are matched here.
      final labels = await HaleyShell.knownLabels();
      if (labels.isEmpty) {
        return "My shell isn't connected, so I can't see your home-screen shortcuts to find $heard. Connect it in Permissions with one tap, and I'll remember their names after that.";
      }
      final r = await HaleyNameMatch.instance.resolve('shortcut', heard, labels);
      Future<String> tap(String label) async =>
          await _tapOnHome(label) != null ? 'Started $label.' : 'I found $label but could not start it.';
      if (r.sure != null) return tap(r.sure!);
      final close = [for (final o in r.options) if (HaleyNameMatch.score(heard, o) >= HaleyNameMatch.closeScore) o];
      if (close.isNotEmpty) return HaleyNameMatch.instance.ask('shortcut', heard, close, tap);
      return 'I could not find anything called $heard on your home screen.';
    }
    final s = named ? HaleyShell.pick(all, heard) : HaleyShell.exact(all, heard);
    if (s != null) return _startShortcut(s, named);
    // Not word for word: the name as it sounds, among the phone's own shortcuts (owner, Dec 8).
    // Without the word "shortcut" an app of that name always wins, and only a very close
    // shortcut is offered, so "open YouTube" or Haley's own pages are never taken over.
    if (!named && await _anApp(heard)) return null;
    final labels = [for (final x in all) x.label];
    final r = await HaleyNameMatch.instance.resolve('shortcut', heard, labels);
    final bar = named ? HaleyNameMatch.closeScore : 0.8;
    HaleyShortcut byLabel(String label) => all.firstWhere((x) => x.label == label);
    // Without the word "shortcut" a near name is only ever offered, never started.
    if (r.sure != null && named) return _startShortcut(byLabel(r.sure!), true);
    final close = r.sure != null ? [r.sure!] : [for (final o in r.options) if (HaleyNameMatch.score(heard, o) >= bar) o];
    if (close.isNotEmpty) {
      return HaleyNameMatch.instance.ask('shortcut', heard, close, (label) async => await _startShortcut(byLabel(label), true) ?? 'I could not start $label.');
    }
    // One word of the name heard right and the rest not ("hemlock bro" for Hymlock Groves,
    // owner's phone, Dec 11 7:25 AM): when exactly one shortcut has a word that sounds like a
    // word she heard, that is the one; with two or three she asks which.
    if (named) {
      final near = wordNear(heard, labels);
      if (near.length == 1) return _startShortcut(byLabel(near.single), true);
      if (near.length > 1 && near.length <= 3) {
        return HaleyNameMatch.instance.ask('shortcut', heard, near, (label) async => await _startShortcut(byLabel(label), true) ?? 'I could not start $label.');
      }
    }
    return named ? 'I could not find a home-screen shortcut called $heard.' : null;
  }

  /// The [labels] with a word (four letters or more) that sounds like a word of [heard].
  static List<String> wordNear(String heard, List<String> labels) {
    List<String> words(String s) => [for (final w in HaleyNameMatch.plain(s).split(' ')) if (w.length >= 4) w];
    final said = words(heard);
    return [
      for (final l in labels)
        if (words(l).any((w) => said.any((h) => HaleyNameMatch.soundKey(w) == HaleyNameMatch.soundKey(h) || HaleyNameMatch.score(h, w) >= HaleyNameMatch.sureScore)))
          l,
    ];
  }

  /// "Open gmale": no app has that name, so the installed apps are matched by how they sound;
  /// a sure one opens, close ones are asked about ("Did you mean Gmail?") and the answer opens
  /// it and is remembered (owner, Dec 9: every name lookup asks rather than failing).
  /// Null when nothing sounds close.
  static Future<String?> appAnswer(String said) async {
    final ask = shortcutAsk(said);
    if (ask == null || ask.named) return null;
    final all = await _launcherApps();
    final heard = ask.heard;
    // "Open my clock" is the one that holds the owner's alarms, never a question between two.
    if (HaleyStandardCommands.opensClock(said)) return null;
    // "Play the music" carries on with the player in use. With none, the music app opens as before.
    if (await HaleyMediaControl.carriesOn(said)) return null;
    final name = HaleyNameMatch.plain(heard).replaceFirst(RegExp(r' app$'), '');
    final exact = [for (final a in all) if (HaleyNameMatch.plain(a.label) == name) a];
    // Every weather app or calculator fits those words, whatever it is called.
    final fits = const {'weather', 'calculator'}.contains(name)
        ? [for (final a in all) if (HaleyNameMatch.plain(a.label).split(' ').contains(name)) a]
        : exact;
    fits.sort((a, b) => a.package.compareTo(b.package)); // always numbered the same
    if (fits.length > 1) {
      final labels = AppLauncherService.labelsOf([for (final a in fits) (label: a.label, package: a.package)]);
      // The phone's own app for that job ("clock", "camera") is used without a question, unless the
      // owner picked another for these words; "no, I meant the other one" still puts it right.
      final own = await AppLauncherService.phoneDefault(name);
      final mine = [for (var i = 0; i < fits.length; i++) if (fits[i].package == own) labels[i]];
      if (mine.length == 1) {
        return HaleyNameMatch.instance.choose('app', heard, labels, (pick) => _openApp(fits[labels.indexOf(pick)]), sure: mine.single);
      }
      return HaleyNameMatch.instance.choose('app', heard, labels, (pick) => _openApp(fits[labels.indexOf(pick)]));
    }
    if (all.isEmpty) return null;
    if (exact.isNotEmpty) {
      // Words that also mean something of hers ("my photos", "files", her settings) are asked about or
      // read by that route. Any other app of exactly that name opens here, on both surfaces.
      final hers = HaleyLearnedMeaning.instance.wants(said) || FileRequest.parse(said) != null || HaleyCalendar.opensApp(said) || HaleyAppControl.match(said) is OpenPage;
      return hers ? null : _openApp(exact.single);
    }
    // "Open YouTube and search for pasta" is a job in an app, not the name of one.
    if (heard.toLowerCase().contains(' and ')) return null;
    // "Open Picnic slides.pptx" names a document, not a misheard app (Motorola, Dec 27).
    if (matchApprovedDocumentName('open $heard') != null) return null;
    // "Open Garden photos.zip" names a file with a known ending: Haley's file tools open it.
    if (FileRequest.namesFile(heard)) return null;
    // What the owner taught her ("that is Gmail") comes before any guess.
    final taught = (await HaleyNameMatch.instance.resolve('app', heard, [for (final a in all) a.label])).sure;
    final known = [for (final a in all) if (a.label == taught) a];
    if (known.length == 1) return _openApp(known.single);
    // One of Haley's own pages ("open voice check") is not a misheard app.
    // Nor are photos: Sentry's, and "show my newest photos" from the phone's own.
    if (HaleyAppControl.match(said) is OpenPage || HaleyOutputHistory.wantsSentry(said) || HaleyPhotoSearch.instance.wants(said)) return null;
    // "Start recording" is her own recorder, not a guess at an app ("Recorder" on the Motorola,
    // Dec 29). An app named in full ("open Recorder") opened above.
    if (const {'record', 'stop_recording'}.contains(HaleyMediaStudio.parse(said)?.action)) return null;
    final r = HaleyAppMatch.find(heard, all);
    if (r.app != null) return _openApp(r.app!);
    if (r.near.isEmpty) return null;
    final close = {for (final a in r.near) a.label}.toList();
    if (close.length < r.near.length && close.length == 1) {
      final labels = HaleyNameMatch.unique([for (final a in r.near) a.label]);
      return HaleyNameMatch.instance.choose('app', heard, labels, (pick) => _openApp(r.near[labels.indexOf(pick)]));
    }
    Future<String> open(String label) => _openApp(r.near.firstWhere((a) => a.label == label));
    if (r.tie) return HaleyNameMatch.instance.ask('app', heard, close, open);
    // Say first that no app has the name asked for (owner's phone, Dec 10: "open spotify", which
    // is not installed, got only "Did you mean SpotHero?"), then offer what sounds close.
    return "I don't see an app called $heard on this phone. ${HaleyNameMatch.instance.ask('app', heard, close, open)}";
  }

  /// A fuzzy route may propose an installed label; it never supplies the launch target on its own.
  static Future<String?> routedOpenApp(String owner, String rewritten, {required bool Function() active}) async {
    if (!RegExp(r'\b(?:open(?:ed)?|launch(?:ed)?)\b', caseSensitive: false).hasMatch(owner) ||
        RegExp(r'\b(?:and|or|then)\b', caseSensitive: false).hasMatch(owner)) return null;
    final words = RegExp(r'^(?:open|launch)\s+(?:the\s+)?(.+?)[.!?]*$', caseSensitive: false).firstMatch(rewritten.trim())?[1];
    if (words == null) return null;
    String name(String text) => HaleyNameMatch.plain(text).replaceFirst(RegExp(r' app$'), '');
    final matching = (await _launcherApps()).where((a) => name(a.label) == name(words)).toList();
    if (matching.length != 1 || !active()) return null;
    final choice = matching.single;
    final said = ' '+HaleyNameMatch.plain(owner)+' ';
    if (said.contains(' '+name(choice.label)+' ') &&
        RegExp(r'^(?:please )?(?:(?:could|can|would) you )?(?:open|launch)\b', caseSensitive: false).hasMatch(owner.trim())) {
      return _openApp(choice);
    }
    // A model-supplied label that wasn't literally in the owner’s words requires a fresh pick.
    final session = HaleyDocumentTools.sessionGeneration;
    return HaleyNameMatch.instance.ask('app', owner, [choice.label], (_) async {
      if (session != HaleyDocumentTools.sessionGeneration || HaleyExperience.locked) return 'Nothing was opened.';
      final current = (await _launcherApps()).where((a) => a.package == choice.package && a.label == choice.label);
      if (current.length != 1 || session != HaleyDocumentTools.sessionGeneration || HaleyExperience.locked) {
        return 'I could not verify that app. Nothing was opened.';
      }
      return _openApp(current.single);
    }, keep: false, nextOnly: true);
  }

  static Future<List<String>> launcherLabels() async =>
      [for (final app in await _launcherApps()) app.label];

  /// The launcher's apps, without Haley herself. Empty when Android could not be asked.
  static Future<List<HaleyApp>> _launcherApps() async {
    try {
      return [
        for (final a in await const MethodChannel('haley/voice_apps').invokeListMethod<Object?>('apps') ?? const [])
          if (a is Map) (label: '${a['label']}', package: '${a['package']}'),
      ];
    } on Object {
      return const [];
    }
  }

  static Future<String> _openApp(HaleyApp app) async {
    try {
      return await AppLauncherService.instance.launchFromCard(app.package, label: app.label);
    } on Object {
      return 'I could not open ${app.label}.';
    }
  }

  /// [said] is nothing but the name of an installed app: it is opened. Null otherwise.
  static Future<String?> bareApp(String said) async {
    final want = HaleyNameMatch.plain(said).replaceFirst(RegExp(r'^(?:no |i meant |i mean |open |the )+'), '');
    if (want.isEmpty || want.split(' ').length > 3) return null;
    final app = HaleyAppMatch.find(want, await _launcherApps()).app;
    return app == null ? null : _openApp(app);
  }

  /// An installed app goes by about this name: "open" then means the app.
  static Future<bool> _anApp(String heard) async {
    try {
      final apps = await AppLauncherService.instance.installedApps();
      return AppLauncherService.known(apps).any((a) => HaleyAppMatch.score(heard, a) >= HaleyAppMatch.sure);
    } on Object {
      return false;
    }
  }

  static Future<String?> _startShortcut(HaleyShortcut s, bool named) async {
    final ok = await HaleyShell.startShortcut(s.label, package: s.package);
    if (ok == true) {
      lastStarted = s.package;
      return 'Started ${s.label}.';
    }
    if (ok == false) return 'The phone would not start the ${s.label} shortcut.';
    // A shortcut that carries its own data (a VLC folder or playlist) cannot be started by a
    // command: Haley taps it on the home screen instead (owner, Dec 9: HYMLOCK-GROVES never
    // started by voice).
    final tapped = await _tapOnHome(s.label, package: s.package);
    if (tapped != null) {
      lastStarted = s.package;
      return 'Started ${s.label}.';
    }
    return named
        ? "I found the ${s.label} shortcut, but I can only start it by tapping it. Put it on your first home screen page and turn on Screen Control in Permissions."
        : null;
  }

  /// Taps the home-screen icon whose name sounds like [name] through Screen Control, and checks
  /// that the app it belongs to came up. The label tapped, or null when nothing was started.
  static Future<String?> _tapOnHome(String name, {String? package}) async {
    final screen = ScreenAutomationService.instance;
    try {
      if (!await screen.isServiceEnabled()) return null;
      await screen.pressHome();
      await Future<void>.delayed(const Duration(milliseconds: 900));
      final nodes = await screen.dumpScreen();
      String label(ScreenNode n) => n.text.trim().isNotEmpty ? n.text.trim() : n.contentDescription.trim();
      final names = [for (final n in nodes) if (label(n).isNotEmpty) label(n)];
      final ranked = HaleyNameMatch.rank(name, names);
      // The very same name, or one clearly ahead of any other that sounds alike.
      if (ranked.isEmpty || ranked.first.$2 < HaleyNameMatch.sureScore ||
          (ranked.length > 1 && ranked[1].$1 != ranked.first.$1 && ranked[1].$2 >= ranked.first.$2 - 0.05)) {
        return null;
      }
      final pick = ranked.first.$1;
      final node = nodes.firstWhere((n) => label(n) == pick);
      if (!await screen.clickNode(node)) return null;
      await Future<void>.delayed(const Duration(milliseconds: 1500));
      final now = await front();
      if (package != null ? now != package : (now == null || (await launchers()).contains(now))) return null;
      return pick;
    } on Object catch (e) {
      debugPrint('[HaleyShortcut] tap on home failed: ${e is PlatformException ? '${e.code} ${e.message}' : e.runtimeType}');
      return null;
    }
  }

  /// The app the last skill or shortcut started: what "close it" means right after one.
  static String? lastStarted;

  static Future<void> _noteStarted([String? package]) async {
    var pkg = package;
    if (pkg == null) {
      final now = await front();
      final home = await launchers();
      pkg = now != null && !home.contains(now) && !now.startsWith('com.local.haley') ? now : '${(await media())?['package'] ?? ''}';
    }
    if (pkg.isNotEmpty) lastStarted = pkg;
  }

  /// Set when the words named an installed app that this route left alone (see closeAnswer).
  static String? namedApp;

  static final _closeWords = RegExp(
      r'^(?:please )?(close|exit|quit|leave|shut down|shut|kill|end|stop|get out of)(?: out of)? (?:the |my )?(.+?)(?: app| application)?(?: please)?$');
  static final _closeThat = RegExp(r'^(?:it|that|this|that one|this one|what you (?:just )?(?:opened|started|played))$');

  /// The owner's switch for really closing apps; null when it cannot be read or used here.
  static Future<bool?> _really() async {
    try {
      final m = await const MethodChannel('com.local.haley/local_voice').invokeMapMethod<String, Object?>('closeApps');
      return m == null || m['available'] == false || m['allowed'] == false ? null : m['on'] == true;
    } on Object {
      return null;
    }
  }

  /// "close VLC", "quit Pandora", and "close it" right after a skill or shortcut started
  /// something. Its sound is stopped; with the skill shell on the app is ended, otherwise it
  /// is put away. Null when the words name no app (other close commands are left alone).
  static Future<String?> closeAnswer(String said, {bool inApp = false}) async {
    final t = said.toLowerCase().replaceAll(RegExp(r"[’']"), '').replaceAll(RegExp(r'[^a-z0-9 ]+'), ' ').replaceAll(RegExp(r' +'), ' ').trim();
    if (HaleyLiveCamera.closesCamera(t)) return null;
    final m = _closeWords.firstMatch(t);
    if (m == null) return null;
    if (RegExp(r'^(?:all |all of )?(?:my |the )?(?:open |running |background |recent )?(?:apps|applications)$').hasMatch(m[2]!)) return null;
    // Use the same Activity-free launcher catalog as opening an app. The
    // installed-apps plugin may be absent on the card or have a stale list.
    final launcher = await _launcherApps();
    final names = launcher.isEmpty ? await apps() : (
      labels: {for (final app in launcher) app.package:app.label},
      byLabel: {for (final app in launcher) app.label.toLowerCase():app.package},
    );
    String? pkg;
    if (_closeThat.hasMatch(m.group(2)!)) {
      pkg = lastStarted;
      if (pkg == null) return null;
      // "stop it" means the thing just started only while it is still there.
      final playing = await media();
      if (m.group(1) == 'stop' && await front() != pkg && !(playing?['package'] == pkg && playing?['playing'] == true)) return null;
    } else {
      // Only a name that is really the app's ("close Google Drive"), never a part of one: "stop
      // the music" is not YouTube Music.
      final fits = HaleyAppMatch.rank(m.group(2)!, [for (final e in names.labels.entries) (label: e.value, package: e.key)]);
      final exact = names.labels.entries.where((e) => e.value.toLowerCase() == m[2]).toList();
      if (exact.length > 1) return 'Several installed apps have that name. I did not close any of them.';
      pkg = names.byLabel[m.group(2)!] ??
          (fits.isNotEmpty && fits.first.$2 >= HaleyAppMatch.byName && (fits.length == 1 || fits[1].$2 < HaleyAppMatch.byName) ? fits.first.$1.package : null);
    }
    if (pkg == null || pkg.startsWith('com.local.haley') || !RegExp(r'^[A-Za-z0-9_.]+$').hasMatch(pkg)) return null;
    final locked = lockedNow();
    if (locked()) return 'Unlock the phone first to close apps.';
    final label = names.labels[pkg] ?? m.group(2)!;
    final playing = await media();
    // Only something of that app that is really there is closed: what was just started, what
    // is playing, or (when the shell can tell) what is running. Otherwise the words are left
    // for Haley's own close commands (her camera, her cards).
    if (pkg != lastStarted && playing?['package'] != pkg && await front() != pkg) {
      final running = await HaleyShell.on() ? await HaleyShell.run('pidof $pkg', timeout: const Duration(seconds: 5)) : null;
      if (running == null || !RegExp(r'^\d+(?:\s+\d+)*$').hasMatch(running.trim())) {
        // An installed app was named, but nothing of it can be seen from here: the words are
        // understood, so no rewording can help. Haley's own close (the panel's put-away and
        // end) takes it at once (HaleyHeadlessTurn reads this).
        if (locked()) return 'Unlock the phone first to close apps.';
        final really = await _really();
        if (really == null || !really && !inApp) {
          namedApp = pkg;
          return inApp ? 'I cannot see $label running. Allow Screen Control or connect the shell to close it.' : null;
        }
        if (really) {
          return await ScreenAutomationService.instance.closeRecent(package: pkg, label: label)
              ? 'I closed $label.'
              : 'I could not find $label among your recent apps, so there was nothing to close.';
        }
        return HaleyOwnSettings.offer('closeApps', '$label is not in front, and I take an app off your recent apps only when Really closing apps is on. '
            'Shall I turn it on and close $label?', then: () => closeAnswer(said, inApp: true));
      }
    }
    if (locked()) return 'Unlock the phone first to close apps.';
    _stops++; // a skill still running on it stops too
    var paused = false;
    if (playing?['package'] == pkg && playing?['playing'] == true) {
      try {
        final out = await _media.invokeMapMethod<String, Object?>('control', {'action': 'pause', 'package': pkg});
        paused = out?['status'] == 'OK';
      } on Object {
        // Told below as not paused.
      }
    }
    if (await HaleyShell.on() && !locked() && await HaleyShell.run(HaleyShell.endApp(pkg), timeout: const Duration(seconds: 8)) != null) {
      if ((await HaleyShell.run(HaleyShell.goneApp(pkg), timeout: const Duration(seconds: 5)))?.contains('HALEY_GONE') == true) {
        if (lastStarted == pkg) lastStarted = null;
        return 'I closed $label.';
      }
    }
    // The owner's switch: off the recent apps page, as they would do it with a finger.
    try {
      if (await _really() == true && await ScreenAutomationService.instance.closeRecent(package: pkg, label: label)) {
        if (lastStarted == pkg) lastStarted = null;
        return 'I closed $label.';
      }
    } on Object {
      // Put away below.
    }
    var away = false;
    if (await front() == pkg) {
      try {
        final screen = ScreenAutomationService.instance;
        away = await screen.isServiceEnabled() && await screen.pressKey('home');
      } on Object {
        away = false;
      }
    }
    if (paused && away) return 'I paused $label and put it away. It is still in your recent apps.';
    if (paused) return 'I paused $label. It is still open in the background.';
    if (away) return 'I put $label away. It is still in your recent apps.';
    return 'I could not close $label from here.';
  }

  /// One "undo" takes back the whole skill; what it did in other apps has no way back, and says so.
  static Future<SkillRunResult> _runAsOne(TaughtSkill skill, Map<String, String> blanks, bool Function() cancelled, {int? from}) => HaleyUndo.asOne(() async {
        final marks = HaleyUndo.instance.marks;
        final r = await HaleySkillRunner(await ports()).run(skill, blanks, cancelled: cancelled, from: from ?? 0);
        final tapped = r.steps.any((s) => s.way == SkillWay.screen);
        if (tapped && HaleyUndo.instance.marks != marks) HaleyUndo.instance.cannot('What I tapped in other apps stays as it is.');
        if (HaleyUndo.instance.marks == marks) HaleyUndo.instance.cannot('That skill worked in other apps, so I have no way to undo it.');
        return r;
      });

  /// [inApp] is true when the words were said to Haley's own open screen (not the wake card
  /// or the engine that runs with Haley closed).
  static Future<String?> answer(String said, {bool inApp = true}) async {
    // The owner's pick after "Did you mean …?" (a shortcut, a contact, a file).
    // She asked which app, and the answer is an app she did not offer ("Did you mean ...?",
    // "Outlook", owner's phone, Dec 11 6:39 AM: it went to the chat model): a bare app name
    // said to that question opens that app.
    if (HaleyNameMatch.instance.waitingKind == 'app') {
      final opened = await bareApp(said);
      if (opened != null) {
        final all = await HaleyNameMatch.instance.carryOnWith(opened);
        HaleyNameMatch.instance.clear();
        return all;
      }
    }
    final picked = await HaleyNameMatch.instance.reply(said);
    if (picked != null) return picked;
    // "That didn't work", right after a switch was set the fast way.
    final wrong = await HaleySwitchWatch.instance.didNotWork(said, inApp: inApp);
    if (wrong != null) return wrong;
    final store = HaleyTaughtSkills.instance;
    await store.load(again: true);
    final named = await _nameAnswer(said);
    if (named != null) return named;
    final hits = store.matching(said);
    if (hits.length > 1) {
      return 'More than one taught skill matches. Nothing ran. Say a unique name or rename the skills in Taught skills.';
    }
    if (hits.isEmpty) {
      if (HaleyTaughtSkills.named(said)) {
        return 'I do not have a skill by that name. Say "record macro" and its name to teach me.';
      }
      return await HaleySwitchWatch.instance.answer(said, inApp: inApp) ?? await shortcutAnswer(said) ?? await appAnswer(said) ?? await closeAnswer(said, inApp: inApp);
    }
    final hit = hits.single;
    final mine = _stops;
    var result = await _runAsOne(hit.skill, hit.blanks, () => _stops != mine);
    // Every other way was tried first. Only when the skill truly needs the shell, the route
    // is on and the shell is down (Android switches Wireless debugging off at a restart) is
    // the owner asked for the one tap that brings it back; the skill then carries on.
    // Never after a command that went out unanswered (it may still land), and never from the
    // start: the steps already done are not done again.
    final at = result.stoppedAt;
    if (!result.ok && result.resumable && at != null && _stops == mine && await HaleyShell.on() && await HaleyShell.backend() == null) {
      final was = await HaleyShell.status();
      if (was['paired'] == true) {
        await HaleyShell.tellOff();
        for (var i = 0; i < 30 && _stops == mine; i++) {
          await Future<void>.delayed(const Duration(seconds: 3));
          if ((await HaleyShell.status())['connected'] == true) {
            result = await _runAsOne(hit.skill, hit.blanks, () => _stops != mine, from: at);
            await store.noteRun(hit.skill, result.ok && result.seen);
            if (result.ok) await _noteStarted();
            return result.spoken;
          }
        }
        await store.noteRun(hit.skill, false);
        return '${result.spoken} My skill shell is off, and this needs it. Tap Restart on my notification and ask again.';
      }
    }
    await store.noteRun(hit.skill, result.ok && result.seen);
    if (result.ok) await _noteStarted();
    // A skill that goes to one switch becomes that one command once its direct way is proven.
    if (await HaleySwitchWatch.instance.condense(hit.skill)) await store.keep(hit.skill);
    final news = settingBridge.learned.takeNews();
    return news == null ? result.spoken : '${result.spoken} $news';
  }
}
