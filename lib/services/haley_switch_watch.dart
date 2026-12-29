import 'package:flutter/services.dart';

import '../models/screen_node.dart';
import 'haley_learned_settings.dart';
import 'haley_setting_bridge.dart';
import 'haley_setting_routes.dart';
import 'haley_skill_phone.dart';
import 'haley_taught_skill.dart' show TaughtSkill, SkillAct, settingNamed;
import 'screen_automation_service.dart';
import 'task_executor.dart';
import '../models/task_history_entry.dart' show TaskStatus;

// Faster setting routes learned by themselves (the owner, Dec 12: "Just the switch is all I
// wanted"). Every tap Haley makes goes through [HaleySwitchWatch.tap]. When the tap lands on an
// on/off switch in the phone's Settings she does not know a direct way for yet:
//   1st time  she taps as usual and notes which stored values moved with it;
//   2nd time  with one such value left she writes it in place of the tap and looks whether the
//             switch on the screen follows. If it does, that is the way from then on. If it does
//             not, the value goes back, she taps, and that value is never tried again;
//   after     "turn on reading mode" is one command, checked by the phone's own reading.
// The owner is never asked to teach, test or confirm any of it.

/// An on/off control as the screen shows it.
typedef SwitchSeen = ({String label, String screen, bool checked});

class HaleySwitchWatch {
  HaleySwitchWatch({
    HaleySettingBridge? bridge,
    Future<List<ScreenNode>> Function()? nodes,
    Future<String?> Function()? front,
    bool Function() Function()? locked,
    Future<bool> Function()? shellUp,
    Future<bool> Function(String goal)? byScreen,
    this.pause = const Duration(milliseconds: 400),
  })  : _bridge = bridge,
        _nodes = nodes ?? ScreenAutomationService.instance.readScreen,
        _front = front ?? HaleySkillPhone.front,
        _locked = locked ?? HaleySkillPhone.lockedNow,
        _shellUp = shellUp ?? HaleySkillPhone.shellUp,
        _byScreen = byScreen ?? ((goal) async => await TaskExecutor.instance.executeTask(goal) == TaskStatus.success);

  static HaleySwitchWatch instance = HaleySwitchWatch();

  final HaleySettingBridge? _bridge;
  HaleySettingBridge get bridge => _bridge ?? HaleySkillPhone.settingBridge;
  HaleyLearnedSettings get _learned => bridge.learned;
  final Future<List<ScreenNode>> Function() _nodes;
  final Future<String?> Function() _front;
  final bool Function() Function() _locked;
  final Future<bool> Function() _shellUp;
  final Future<bool> Function(String goal) _byScreen;

  /// Between looks at the screen; five looks are the two seconds a switch gets to follow.
  final Duration pause;

  static final _settings = RegExp('settings', caseSensitive: false);

  // ---- what is under the finger ----

  static const _notAName = {'on', 'off', 'use service', 'enable', 'enabled', 'disabled', 'allowed', 'not allowed', 'toggle', 'switch'};

  /// The one on/off control a tap at [x],[y] works: the control itself, or the only one inside
  /// the row that takes the tap. Null for anything else, and for a switch with no name.
  static SwitchSeen? seen(List<ScreenNode> nodes, int x, int y) {
    bool inside(ScreenNode n) => x >= n.left && x < n.right && y >= n.top && y < n.bottom;
    int size(ScreenNode n) => (n.right - n.left) * (n.bottom - n.top);
    final under = [for (final n in nodes) if ((n.isClickable || n.isCheckable) && inside(n)) n]..sort((a, b) => size(a).compareTo(size(b)));
    if (under.isEmpty) return null;
    final row = under.first;
    bool within(ScreenNode n, ScreenNode of) => n.left >= of.left && n.right <= of.right && n.top >= of.top && n.bottom <= of.bottom;
    final ScreenNode control;
    if (row.isCheckable) {
      control = row;
    } else {
      final switches = [for (final n in nodes) if (n.isCheckable && within(n, row)) n];
      if (switches.length != 1) return null;
      control = switches.single;
    }
    final checked = control.isChecked;
    if (checked == null || !control.isEnabled) return null;
    bool named(String s) => s.trim().isNotEmpty && !_notAName.contains(s.trim().toLowerCase());
    final title = [
      for (final n in nodes)
        if (n.hasLabel && RegExp(r'(?:toolbar|action_bar)').hasMatch(n.viewId)) n.label.trim(),
    ].firstOrNull ?? '';
    // A switch tapped itself is named by the row it sits in.
    final around = under.where((n) => n != control && n.isClickable && n.bottom - n.top <= 3 * (control.bottom - control.top)).firstOrNull ?? row;
    final words = [
      for (final n in [control, ...nodes.where((n) => n != control && !n.isCheckable && within(n, around))])
        if (named(n.label)) n.label.trim(),
      if (named(title)) title,
    ];
    if (words.isEmpty) return null;
    // "Use Extra dim" at the top of its own page is the switch "Extra dim".
    final label = words.first.replaceFirst(RegExp(r'^use (?=\S)', caseSensitive: false), '');
    return label.length > 60 ? null : (label: label, screen: title, checked: checked);
  }

  static bool _builtIn(String label) => HaleySettingRoutes.rows.any((r) => settingNamed(r.label, '', [label]));

  // ---- every tap ----

  bool _busy = false;

  /// Switches whose flip moved nothing she may learn, so the tables are not read every time.
  final _nothing = <String, int>{};

  /// Makes the tap [press] at [x],[y], learning from it or doing it the faster way where it can.
  /// Whatever goes wrong here, the tap itself is made, and made once.
  Future<bool> tap(int x, int y, Future<bool> Function() press) async {
    if (_busy) return press();
    _busy = true;
    try {
      SwitchSeen? sw;
      List<LearnedSetting>? rows;
      try {
        // With the switch off, or outside the phone's Settings, nothing is looked at.
        if (await HaleySettingBridge.open() && await HaleyLearnedSettings.on() && !_locked()() && _settings.hasMatch(await _front() ?? '') && await _shellUp()) {
          sw = seen(await _nodes(), x, y);
          if (sw != null && !_builtIn(sw.label)) rows = await _learned.forSwitch(sw.label, sw.screen);
        }
      } on Object {
        rows = null;
      }
      if (sw == null || rows == null || rows.any((r) => r.proven)) return await press();
      final open = [for (final r in rows) if (!r.screenOnly) r];
      if (open.length == 1) return await _try(open.single, sw, press);
      if (open.isEmpty && (rows.isNotEmpty || (_nothing[_key(sw)] ?? 0) > 1)) return await press();
      return await _note(open, sw, press);
    } finally {
      _busy = false;
    }
  }

  static String _key(SwitchSeen s) => '${s.screen}|${s.label}'.toLowerCase();

  /// What the switch shows now, found again by its name; null when it is not on the screen.
  Future<bool?> _now(SwitchSeen sw) async {
    try {
      final nodes = await _nodes();
      for (final n in nodes) {
        if (!n.isCheckable) continue;
        final s = seen(nodes, n.centerX, n.centerY);
        if (s != null && s.label == sw.label) return s.checked;
      }
    } on Object {
      // Not readable now.
    }
    return null;
  }

  /// Whether the switch shows [on] within two seconds.
  Future<bool> _shows(SwitchSeen sw, bool on) async {
    for (var i = 0; i < 5; i++) {
      await Future<void>.delayed(pause);
      if (await _now(sw) == on) return true;
    }
    return false;
  }

  /// The usual tap, with the stored values read before and after it.
  Future<bool> _note(List<LearnedSetting> open, SwitchSeen sw, Future<bool> Function() press) async {
    Map<String, String>? before;
    try {
      before = await _learned.look();
    } on Object {
      // The tap is made all the same.
    }
    final ok = await press();
    if (!ok || before == null) return ok;
    try {
      if (!await _shows(sw, !sw.checked)) return ok;
      await Future<void>.delayed(pause);
      final after = await _learned.look();
      if (after == null) return ok;
      final kept = open.isEmpty
          ? await _learned.note(sw.label, sw.screen, before, after, wasOn: sw.checked)
          : await _learned.narrow(open, before, after);
      if (kept == 0) _nothing.update(_key(sw), (n) => n + 1, ifAbsent: () => 1);
    } on Object {
      // Nothing is learned this time; the tap was made.
    }
    return ok;
  }

  /// The stored value in place of the tap, proven by the switch on the screen following it.
  Future<bool> _try(LearnedSetting row, SwitchSeen sw, Future<bool> Function() press) async {
    String? now;
    try {
      now = await _learned.stored(row);
      // Not where the switch stands now: it is not this switch's value, and nothing is written.
      if (now != null && ((now != row.a && now != row.b) || (row.on != null && (now == row.on) != sw.checked))) {
        await _learned.drop(row);
        now = null;
      }
    } on Object {
      now = null;
    }
    if (now == null) return press();
    final other = now == row.a ? row.b : row.a;
    var got = SettingSet.unknown;
    try {
      got = await bridge.trial(row, other,
          shows: () => _shows(sw, !sw.checked), onValue: sw.checked ? now : other, label: sw.label, screen: sw.screen, locked: _locked());
    } on Object {
      // It may have gone out: looked at below, not tapped on top.
    }
    return switch (got) {
      SettingSet.done => true,
      SettingSet.notSent => await press(),
      // Put back. A switch that followed late after all is not tapped the wrong way.
      SettingSet.refused => await _now(sw) == !sw.checked || await press(),
      // Never answered: it may still land, so there is no tap on top, only a look.
      SettingSet.unknown => await _shows(sw, !sw.checked),
    };
  }

  // ---- switches the owner flips by hand ----

  /// The stored values as they were when the page came up, or after the last flip on it.
  Map<String, String>? _was;
  DateTime _wasAt = DateTime(0);

  /// The phone tells when the owner opens a page of Android's Settings and taps on it.
  void follow() {
    try {
      const MethodChannel('haley/settings_taps').setMethodCallHandler((call) async {
        if (call.method == 'page') await paged();
        if (call.method == 'tap' && call.arguments is Map) await handTapped(call.arguments['x'] as int, call.arguments['y'] as int);
      });
    } on Object {
      // No phone side here.
    }
  }

  Future<bool> _mayWatch() async => !_busy && await HaleySettingBridge.open() && await HaleyLearnedSettings.on() && !_locked()() && await _shellUp();

  Future<void> paged() async {
    // A demonstration reads for itself, and a page turned quickly needs no second reading.
    if (_shown != null || _was != null && DateTime.now().difference(_wasAt) < const Duration(seconds: 2)) return;
    try {
      if (!await _mayWatch()) return;
      _was = await _learned.look();
      _wasAt = DateTime.now();
    } on Object {
      _was = null;
    }
  }

  /// The owner's own flip teaches as hers does: what moved with it is noted, and nothing is said
  /// or written. Whether a value really is the way is proven later, when she is asked for it.
  Future<void> handTapped(int x, int y) async {
    final before = _was;
    if (before == null || _shown != null || _busy) return;
    _busy = true;
    try {
      // The switch gets a moment to move before it is looked at.
      await Future<void>.delayed(pause * 2);
      if (!_settings.hasMatch(await _front() ?? '')) return;
      final sw = seen(await _nodes(), x, y);
      if (sw == null || _builtIn(sw.label) || (_nothing[_key(sw)] ?? 0) > 1) return;
      final rows = await _learned.forSwitch(sw.label, sw.screen);
      if (rows == null || rows.any((r) => r.proven)) return;
      final open = [for (final r in rows) if (!r.screenOnly) r];
      if (open.length == 1 || open.isEmpty && rows.isNotEmpty) return;
      final after = await _learned.look();
      if (after == null) return;
      _was = after;
      _wasAt = DateTime.now();
      // A question came up instead, or the flip was refused.
      if (open.isNotEmpty && open.every((r) => before[r.id] == after[r.id])) return;
      final kept = open.isEmpty
          ? await _learned.note(sw.label, sw.screen, before, after, wasOn: !sw.checked)
          : await _learned.narrow(open, before, after);
      if (kept == 0) _nothing.update(_key(sw), (n) => n + 1, ifAbsent: () => 1);
    } on Object {
      // Nothing is learned this time.
    } finally {
      _busy = false;
    }
  }

  // ---- a demonstration the owner is giving ----

  Map<String, String>? _shown;

  /// A demonstration begins: the owner's own flip teaches as well as hers does.
  Future<void> recording() async {
    _shown = null;
    try {
      if (await HaleySettingBridge.open() && await HaleyLearnedSettings.on() && await _shellUp()) _shown = await _learned.look();
    } on Object {
      // The demonstration is watched all the same.
    }
  }

  /// It ended with a tap in Settings: what moved is noted, and the skill keeps what it moved to,
  /// so that it becomes one command once the way is proven.
  Future<void> recorded(List<Map<Object?, Object?>> events, TaughtSkill skill) async {
    final before = _shown;
    _shown = null;
    final last = events.lastOrNull, act = skill.acts.lastOrNull;
    final label = '${last?['label'] ?? ''}'.trim();
    if (before == null || act == null || act.kind != 'screen' || last?['type'] != 'click' || label.isEmpty || _builtIn(label)) return;
    if (!_settings.hasMatch('${last?['package']}')) return;
    try {
      final after = await _learned.look();
      if (after == null) return;
      if ((await _learned.forSwitch(label, '') ?? const []).isEmpty) await _learned.note(label, '', before, after);
      final rows = [for (final r in await _learned.forSwitch(label, '') ?? const <LearnedSetting>[]) if (!r.screenOnly) r];
      final moved = {for (final r in rows) if (after[r.id] case final v? when v != before[r.id]) r.id: v};
      if (moved.isNotEmpty) act.params['moved'] = moved;
    } on Object {
      // The skill keeps its taps.
    }
  }

  /// [skill], when all it does is go to a switch whose direct way is proven by now, as that one
  /// act with its taps as the backup. True when it was changed.
  Future<bool> condense(TaughtSkill skill) async {
    final moved = skill.acts.lastOrNull?.params['moved'];
    if (moved is! Map || skill.acts.any((a) => a.kind != 'screen' && a.kind != 'open_app')) return false;
    if (skill.acts.any((a) => !_settings.hasMatch('${a.params['package']}'))) return false;
    for (final r in await _learned.all()) {
      final value = moved[r.id];
      if (value is! String || !r.proven || (value != r.a && value != r.b) || await _learned.read(r.id) == null) continue;
      final steps = [
        for (final a in skill.acts)
          if (a.kind == 'open_app')
            {'action': 'open', 'package': a.params['package'], 'label': a.params['label']}
          else
            ...a.params['steps'] as List,
      ];
      skill.acts
        ..clear()
        ..add(SkillAct('setting', {'name': 'learned:${r.id}', 'value': value, 'label': r.label, 'steps': steps}));
      return true;
    }
    return false;
  }

  // ---- what is said ----

  static String _plain(String s) =>
      s.toLowerCase().replaceAll(RegExp(r"[’']"), '').replaceAll(RegExp(r'[^a-z0-9 ]+'), ' ').replaceAll(RegExp(r' +'), ' ').trim();

  static final _ask = RegExp(r'^(?:haley )?(?:please )?(?:can you |could you )?(?:'
      r'(?:turn|switch) (on|off) (.+?)|(?:turn|switch|set) (.+?) (?:to )?(on|off)|(enable|activate|disable|deactivate) (.+?)'
      r')(?: now| please| for me)*$');

  static final _didNot = RegExp(r'^(?:no |haley )*(?:'
      r'(?:that|it|this) (?:didnt|did not|doesnt|does not|hasnt|has not) (?:work|worked|change|changed|do anything|do it|happen|switch|turn on|turn off|go on|go off)|'
      r'nothing (?:happened|changed)|(?:thats|that is|its|it is) (?:still (?:on|off)|not (?:on|off|working)))$');

  /// The proven way that [said] asks for by name, or null.
  Future<({LearnedSetting row, String value, bool on})?> asked(String said) async {
    final m = _ask.firstMatch(_plain(said));
    if (m == null) return null;
    final on = const {'on', 'enable', 'activate'}.contains(m[1] ?? m[4] ?? m[5]);
    final name = (m[2] ?? m[3] ?? m[6])!.replaceFirst(RegExp(r'^(?:the|my) '), '');
    final rows = await _learned.named((label) => _plain(label) == name);
    if (rows.length != 1) return null;
    return (row: rows.single, value: on ? rows.single.on! : rows.single.off!, on: on);
  }

  /// "Turn on reading mode" by its proven way. Null when the words are something else, or when
  /// the usual way has to do it.
  Future<String?> answer(String said, {bool inApp = true}) async {
    final a = await asked(said);
    if (a == null) return null;
    final name = a.row.label, word = a.on ? 'on' : 'off', route = 'learned:${a.row.id}';
    if (_locked()()) return 'Unlock the phone and ask me again. I only change $name when it is unlocked.';
    final now = await bridge.read(route);
    if (now == null) return null;
    if (now == a.value) return '$name is already $word.';
    switch (await bridge.set(route, a.value, locked: _locked())) {
      case SettingSet.done:
        return '$name is $word.';
      case SettingSet.unknown:
        return 'I sent the change for $name and never heard back, so I do not know whether it changed. Please check it.';
      case SettingSet.notSent:
        return null;
      case SettingSet.refused:
        // In her app the screen does it now and the news is said with that.
        if (inApp) return null;
        _learned.takeNews();
        return 'The fast way for ${name.toLowerCase()} stopped working, so it was not changed. I will use the screen for it from now on.';
    }
  }

  /// "That didn't work", said right after a change made the fast way: the way is dropped and the
  /// screen does it. Anything else said ends "right after".
  Future<String?> didNotWork(String said, {bool inApp = true}) async {
    final last = _learned.lastSet;
    _learned.forgetLast();
    if (last == null || !_didNot.hasMatch(_plain(said))) return null;
    final name = last.row.label.toLowerCase();
    if (_locked()()) return null;
    // What was stored goes back first, so that the screen starts from what the switch shows.
    final back = await bridge.set('learned:${last.row.id}', last.was, locked: _locked()) == SettingSet.done;
    await _learned.drop(last.row);
    _learned
      ..forgetLast()
      ..takeNews();
    final left = back ? '' : ' I could not put its stored value back, so please look at that switch.';
    if (!inApp || last.row.on == null) return 'The fast way for $name stopped working, so I will use the screen for it from now on.$left';
    final done = await _byScreen('turn ${last.value == last.row.on ? 'on' : 'off'} $name');
    return done
        ? 'The fast way for $name stopped working, so I used the screen.$left'
        : 'The fast way for $name stopped working, and I could not do it on the screen either.$left';
  }
}
