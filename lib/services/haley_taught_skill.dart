import 'dart:convert';

import 'package:flutter/foundation.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'haley_sealed_prefs.dart';

// Taught skills: the owner shows Haley something once, and she keeps what it ACHIEVED, not
// the taps. A skill is a name with blanks ("text {contact} saying {message}"), a list of
// acts by meaning (open this app, play this item there, set this setting, these screen
// steps), and the outcome to check. Each act is tried by its strongest way first: a direct
// Android action, then the shell route (Shizuku/ADB, only when the owner turned it on),
// then screen control, and every way is checked against the real result. A named skill
// never falls back to free planning and never opens some other app.
//
// The order is always strongest first. A way that cannot run right now (her shell is not
// connected) is skipped for this run and leaves no mark, so the next run starts with the
// strongest way again. A way whose command went out and was never answered is not followed
// by another way: the first one may still land, and the act would then happen twice.

/// The ways an act can be done, strongest first.
enum SkillWay { direct, shell, screen }

/// How one attempt to do an act by one way ended.
enum SkillSent {
  /// This way cannot run now; nothing was sent.
  unavailable,

  /// The phone took it.
  done,

  /// The phone answered and refused it; nothing is pending.
  rejected,

  /// It was sent and no answer came back: it may still take effect.
  unknown,
}

class SkillAct {
  SkillAct(this.kind, this.params, {List<SkillWay>? ways, this.lastWay, Map<SkillWay, int>? fails, this.failedAt})
      : ways = ways ?? defaultWays(kind),
        fails = fails ?? {};

  /// open_app, shortcut (a home-screen shortcut by its name), play_media, setting, key,
  /// shell (one command through the owner-enabled shell), screen (recorded screen steps),
  /// pause_for_owner.
  final String kind;
  final Map<String, Object?> params;

  /// The ways this act has. The order they are tried in is [tryOrder], never the order here.
  List<SkillWay> ways;

  /// The way that did it last time, for the Skills page.
  SkillWay? lastWay;

  /// Real failures in a row per way (the phone answered and it did not work). A way that is
  /// only unavailable, or whose answer never came, is never counted.
  final Map<SkillWay, int> fails;

  /// When the last of those failures was (milliseconds since the epoch).
  int? failedAt;

  static const _demoteAfter = 3;
  static const _forgiveAfter = Duration(hours: 24);

  /// [have] in the fixed order of the act's kind, strongest first.
  static List<SkillWay> canonical(String kind, Iterable<SkillWay> have) {
    final order = defaultWays(kind);
    return [for (final w in order) if (have.contains(w)) w, for (final w in SkillWay.values) if (!order.contains(w) && have.contains(w)) w];
  }

  /// The order for one run: strongest first; a way that really failed three times in a row
  /// goes after the others until it works once or a day has passed.
  List<SkillWay> tryOrder(DateTime now) {
    final at = failedAt;
    if (at != null && now.millisecondsSinceEpoch - at > _forgiveAfter.inMilliseconds) {
      fails.clear();
      failedAt = null;
    }
    final base = canonical(kind, ways);
    bool demoted(SkillWay w) => (fails[w] ?? 0) >= _demoteAfter;
    return [...base.where((w) => !demoted(w)), ...base.where(demoted)];
  }

  void noteFailed(SkillWay way, DateTime now) {
    fails[way] = (fails[way] ?? 0) + 1;
    failedAt = now.millisecondsSinceEpoch;
  }

  void noteWorked(SkillWay way) {
    fails.remove(way);
    if (fails.isEmpty) failedAt = null;
    lastWay = way;
  }

  static List<SkillWay> defaultWays(String kind) => switch (kind) {
        'screen' || 'pause_for_owner' => [SkillWay.screen],
        'key' => [SkillWay.screen, SkillWay.shell],
        'shell' => [SkillWay.shell],
        'shortcut' => [SkillWay.direct, SkillWay.screen],
        _ => [SkillWay.direct, SkillWay.shell, SkillWay.screen],
      };

  /// In plain words, for the Skills page and for what she says when a step fails.
  String get words => switch (kind) {
        // A page that belongs to no app with a name of its own.
        'open_app' => params['label'] != null && params['label'] != params['package'] ? 'Open ${params['label']}' : 'Wait for the next page',
        'shortcut' => 'Start the "${params['label']}" shortcut${params['start'] is Map ? ' (direct command)' : ''}',
        'shell' => 'Run: ${params['command']}',
        'play_media' => 'Play ${params['query']} in ${params['label'] ?? params['package']}${params['start'] is Map ? ' (direct command)' : ''}',
        'setting' => switch (params['value']) {
            final bool on => 'Turn ${params['label'] ?? params['name']} ${on ? 'on' : 'off'}',
            final v => 'Set ${params['label'] ?? params['name']} to $v',
          },
        'key' => 'Press ${params['name']}',
        'pause_for_owner' => 'Wait for you to type something private',
        _ => 'On the screen: ${[for (final s in (params['steps'] as List? ?? const [])) _stepWords(s as Map)].join(', then ')}',
      };

  static String _stepWords(Map s) => switch ('${s['action']}') {
        'click_text' => 'tap "${s['text']}"',
        'open' => 'open ${s['label'] ?? s['package']}',
        'click_at' => 'tap a spot',
        'home' => 'go Home',
        'type_text' => 'type ${s['text']}',
        'scroll' => 'scroll ${s['direction'] ?? 'down'}',
        _ => '${s['action']}',
      };

  Map<String, Object?> toJson() => {
        'kind': kind, 'params': params, 'ways': [for (final w in ways) w.name],
        if (lastWay != null) 'lastWay': lastWay!.name,
        if (fails.isNotEmpty) 'fails': {for (final f in fails.entries) f.key.name: f.value},
        if (fails.isNotEmpty && failedAt != null) 'failedAt': failedAt,
      };

  static SkillAct fromJson(Map<String, Object?> j) {
    final kind = '${j['kind']}';
    // Earlier builds moved the way that worked last to the front and saved that order, so a
    // skill run once with the shell down kept tapping for good. The members are kept; the
    // order is the kind's own again.
    final saved = {
      for (final w in (j['ways'] as List? ?? const []))
        SkillWay.values.firstWhere((v) => v.name == w, orElse: () => SkillWay.screen),
    };
    final fails = <SkillWay, int>{};
    for (final f in (j['fails'] as Map? ?? const {}).entries) {
      final way = SkillWay.values.where((v) => v.name == f.key).firstOrNull;
      if (way != null && f.value is num) fails[way] = (f.value as num).toInt();
    }
    return SkillAct(
      kind,
      (j['params'] as Map? ?? const {}).cast<String, Object?>(),
      ways: canonical(kind, saved),
      lastWay: SkillWay.values.where((v) => v.name == j['lastWay']).firstOrNull,
      fails: fails,
      failedAt: (j['failedAt'] as num?)?.toInt(),
    );
  }
}

class TaughtSkill {
  TaughtSkill({required this.id, required this.name, required this.acts, List<String>? sayings, Map<String, String>? blanks, this.outcome, DateTime? at})
      : sayings = sayings ?? [],
        blanks = blanks ?? {},
        createdAt = at ?? DateTime.now();

  final String id;

  /// What the owner calls it; may hold blanks: "play {item} in VLC".
  String name;

  /// Other ways to ask for it.
  final List<String> sayings;

  /// Each blank and the value shown when it was taught.
  final Map<String, String> blanks;
  final List<SkillAct> acts;

  /// What was true at the end of the demonstration: {'front': package, 'media': {package, title}}.
  final Map<String, Object?>? outcome;
  final DateTime createdAt;
  int runs = 0, worked = 0;

  Map<String, Object?> toJson() => {
        'id': id, 'name': name, 'sayings': sayings, 'blanks': blanks, 'acts': [for (final a in acts) a.toJson()],
        if (outcome != null) 'outcome': outcome, 'at': createdAt.millisecondsSinceEpoch, 'runs': runs, 'worked': worked,
      };

  static TaughtSkill fromJson(Map<String, Object?> j) => TaughtSkill(
        id: '${j['id']}',
        name: '${j['name']}',
        sayings: [for (final s in (j['sayings'] as List? ?? const [])) '$s'],
        blanks: (j['blanks'] as Map? ?? const {}).map((k, v) => MapEntry('$k', '$v')),
        acts: [for (final a in (j['acts'] as List? ?? const [])) SkillAct.fromJson((a as Map).cast<String, Object?>())],
        outcome: (j['outcome'] as Map?)?.cast<String, Object?>(),
        at: DateTime.fromMillisecondsSinceEpoch(((j['at'] as num?) ?? 0).toInt()),
      )
        ..runs = ((j['runs'] as num?) ?? 0).toInt()
        ..worked = ((j['worked'] as num?) ?? 0).toInt();
}

/// What the phone looked like at one moment of a demonstration.
class SkillSnapshot {
  const SkillSnapshot({this.front, this.media, this.settings = const {}});
  final String? front;

  /// {'package','title','artist','album','playing'} of the active media session, if any.
  final Map<String, Object?>? media;
  final Map<String, Object?> settings;
}

String _plain(String s) => s.toLowerCase().replaceAll(RegExp(r"[’']"), '').replaceAll(RegExp(r'[^a-z0-9{} ]+'), ' ').replaceAll(RegExp(r' +'), ' ').trim();

/// A setting name that belongs to a direct route (the reviewed list, or one learned on this
/// phone) and to no other way of setting it.
bool directSetting(String name) => name.startsWith('route:') || name.startsWith('learned:');

/// Other words phones and people use for the same switch.
const _settingWords = <String, List<String>>{
  'wi-fi': ['wifi', 'wlan'],
  'airplane mode': ['flight mode', 'aeroplane mode'],
  'mobile data': ['cellular data', 'data connection'],
  'battery saver': ['power saving', 'power saver', 'battery saving'],
  'do not disturb': ['dnd'],
  'auto-rotate': ['autorotate', 'rotate', 'rotation'],
  'dark theme': ['dark mode', 'night mode'],
  'night light': ['eye comfort', 'blue light', 'reading light'],
  'automatic brightness': ['adaptive brightness', 'auto brightness'],
  'screen brightness': ['brightness', 'brightness level'],
  'screen timeout': ['timeout', 'sleep'],
  'font size': ['text size'],
};

/// True when the owner's request [said], or the text of a control that was tapped ([tapped]),
/// names the setting called [label]: its own words or one of its other names, as a whole
/// phrase. A direct route is only ever tied to a request that names its own setting; a switch
/// that merely changed by itself at the same time is not what was asked. A request that
/// names it only to leave it out ("leave Bluetooth alone") does not name it.
bool settingNamed(String? label, String said, [Iterable<String> tapped = const []]) {
  if (label == null || label.trim().isEmpty) return false;
  String flat(String s) => ' ${s.toLowerCase().replaceAll(RegExp(r'[^a-z0-9]+'), ' ').trim()} ';
  final names = {for (final n in [label, ...?_settingWords[label.toLowerCase()]]) flat(n)}..remove('  ');
  final asked = flat(said);
  for (final n in names) {
    final at = asked.indexOf(n);
    if (at >= 0) {
      final lead = '${asked.substring(0, at)} ';
      final spared = RegExp(r' (?:leave|keep|without|except|but not|not|don t|dont|do not|never)(?: \w+){0,3} $').hasMatch(lead);
      if (!spared) return true;
    }
  }
  return tapped.any((t) => names.contains(flat(t)) || names.any((n) => flat(t).contains(n) && flat(t).trim().split(' ').length <= n.trim().split(' ').length + 2));
}

/// Turns a demonstration into acts by meaning.
class HaleySkillLift {
  const HaleySkillLift._();

  /// [events] are the recorder's (click/type/scroll/secret, each with its package and, for a
  /// click, label/x/y). [launchers] are the home-screen apps; [labels] maps a package to its
  /// app name and [byLabel] an app name (lower case) to its package.
  static TaughtSkill lift(
    String goal,
    List<Map<Object?, Object?>> events, {
    SkillSnapshot before = const SkillSnapshot(),
    SkillSnapshot after = const SkillSnapshot(),
    Set<String> launchers = const {},
    Map<String, String> labels = const {},
    Map<String, String> byLabel = const {},
    Set<String> settingsApps = const {'com.android.settings'},
    Map<String, String> settingLabels = const {},
    String? id,
  }) {
    final acts = <SkillAct>[];
    final blanks = <String, String>{};
    var name = goal.trim();
    String label(String pkg) => labels[pkg] ?? pkg;

    /// A value shown in the demonstration that is also in the name becomes a blank there.
    String blank(String value, String called) {
      final at = name.toLowerCase().indexOf(value.toLowerCase());
      if (value.trim().length < 2 || at < 0) return value;
      var key = called;
      for (var n = 2; blanks.containsKey(key); n++) {
        key = '$called$n';
      }
      blanks[key] = value;
      name = name.replaceRange(at, at + value.length, '{$key}');
      return '{$key}';
    }

    // The media that started playing is the point of the demonstration, whatever was tapped
    // to get there: one act, with the recorded taps kept as its last-resort way.
    final media = after.media;
    final startedMedia = media != null &&
        media['playing'] == true &&
        (before.media == null || before.media!['title'] != media['title'] || before.media!['playing'] != true);

    var screen = <Map<String, Object?>>[];
    final homeTaps = <String>[]; // names of home-screen shortcuts tapped
    String? app; // the app the current screen steps belong to
    void flush() {
      if (screen.isEmpty) return;
      acts.add(SkillAct('screen', {'package': app, 'steps': screen}));
      screen = [];
    }

    for (final e in events) {
      final pkg = '${e['package'] ?? ''}';
      final type = '${e['type']}';
      final onHome = launchers.contains(pkg);
      if (onHome && type == 'click') {
        // A tap on the home screen opens something: an app by its name when there is one.
        final tapped = '${e['label'] ?? ''}'.trim();
        final target = byLabel[tapped.toLowerCase()];
        flush();
        if (target != null) {
          acts.add(SkillAct('open_app', {'package': target, 'label': tapped}));
          app = target;
        } else if (tapped.isNotEmpty) {
          // A shortcut the owner keeps on the home screen: started by its name, directly
          // when the phone lets Haley read what the shortcut does, by tapping it otherwise.
          acts.add(SkillAct('shortcut', {'label': tapped, 'home': pkg}));
          homeTaps.add(tapped);
          app = null;
        }
        continue;
      }
      if (onHome) continue; // scrolling the home screen means nothing by itself
      if (pkg.isNotEmpty && pkg != app) {
        flush();
        final opened = acts.any((a) => a.kind == 'open_app' && a.params['package'] == pkg);
        final viaHome = acts.isNotEmpty && acts.last.kind == 'shortcut';
        if (!opened && !viaHome) acts.add(SkillAct('open_app', {'package': pkg, 'label': label(pkg)}));
        app = pkg;
      }
      switch (type) {
        case 'click':
          final text = '${e['label'] ?? ''}'.trim();
          screen.add(text.isNotEmpty
              ? {'action': 'click_text', 'text': text}
              : {'action': 'click_at', 'x': e['x'], 'y': e['y']});
        case 'type':
          final typed = '${e['text'] ?? ''}';
          if (typed.isNotEmpty) screen.add({'action': 'type_text', 'text': blank(typed, 'words')});
        case 'secret':
          flush();
          acts.add(SkillAct('pause_for_owner', {'package': pkg}));
        case 'scroll':
          screen.add({'action': 'scroll', 'direction': e['direction'] ?? 'down'});
      }
    }
    flush();

    if (startedMedia) {
      final pkg = '${media['package']}';
      // What was played, by the name the owner used for it: a shortcut they tapped, the album
      // or the title, whichever is in the skill's name; else the first of those there is.
      final called = [...homeTaps.reversed, media['album'], media['title']].map((v) => '${v ?? ''}'.trim()).where((v) => v.isNotEmpty).toList();
      final item = called.firstWhere((v) => name.toLowerCase().contains(v.toLowerCase()), orElse: () => called.isEmpty ? '' : called.first);
      final byShortcut = homeTaps.where((t) => t.toLowerCase() == item.toLowerCase()).firstOrNull;
      // Everything done inside that app (and the taps that led into it) was the long way to
      // "play this there": kept as the screen way of the one act.
      final lead = <Map<String, Object?>>[];
      final rest = <SkillAct>[];
      for (final a in acts) {
        final mine = a.params['package'] == pkg || a.kind == 'shortcut' || (a.kind == 'key' && a.params['name'] == 'home');
        if (!mine) {
          rest.add(a);
        } else if (a.kind == 'shortcut') {
          // Home once: a later tap may be inside a folder the first tap opened.
          if (lead.isEmpty) lead.add({'action': 'home'});
          lead.add({'action': 'click_text', 'text': a.params['label']});
        } else if (a.kind == 'screen') {
          lead.addAll([for (final s in a.params['steps'] as List) (s as Map).cast<String, Object?>()]);
        }
      }
      if (item.isNotEmpty) {
        acts
          ..clear()
          ..addAll(rest)
          ..add(SkillAct('play_media', {
            'package': pkg, 'label': label(pkg), 'query': blank(item, 'item'), 'shown': item, 'title': '${media['title'] ?? ''}',
            // Started from a home-screen shortcut of that name: another item of the same
            // skill is looked for among the shortcuts first.
            if (byShortcut != null) 'shortcut': blanks.containsKey('item') ? '{item}' : byShortcut,
            if (lead.isNotEmpty) 'steps': lead,
          }));
      }
    }

    // A shortcut started by a name that is in the skill's own name: that name is the blank.
    for (final a in acts.where((a) => a.kind == 'shortcut').toList()) {
      a.params['label'] = blank('${a.params['label']}', 'item');
    }

    // Settings that changed during the demonstration.
    for (final s in after.settings.entries) {
      final was = before.settings[s.key], now = s.value;
      final same = was is num && now is num ? (was - now).abs() < 0.08 : was == now;
      if (!same && now != null) {
        acts.add(SkillAct('setting', {
          'name': s.key,
          'value': s.value,
          if (settingLabels[s.key] case final l?) 'label': l,
        }));
      }
    }

    // One switch with a direct route of its own was changed, and the taps that changed it were
    // in the phone's Settings: those taps were the long way to that one act. They are kept as
    // its last way and no longer done as steps of their own (done as well, they would flip the
    // switch back). With two such switches, or a private field on the way, nothing is folded.
    // A routed switch that changed but is named neither in the request nor on anything tapped
    // was not what was shown (battery saver coming on by itself, say): it is no act at all.
    final tapped = [
      for (final a in acts)
        if (a.kind == 'screen')
          for (final s in a.params['steps'] as List? ?? const [])
            if (s is Map && s['action'] == 'click_text') '${s['text']}',
    ];
    acts.removeWhere((a) =>
        a.kind == 'setting' && directSetting('${a.params['name']}') && !settingNamed(a.params['label'] as String?, goal, tapped));
    final routed = acts.where((a) => a.kind == 'setting' && directSetting('${a.params['name']}')).toList();
    final inSettings = acts.where((a) => settingsApps.contains(a.params['package'])).toList();
    // Only one visit to Settings, as the last thing shown: then the act that replaces the
    // taps stands where they stood. Settings in the middle, or twice, stays as it was shown.
    final others = acts.where((a) => a.kind != 'setting').toList();
    final atEnd = inSettings.isNotEmpty &&
        others.length >= inSettings.length &&
        others.sublist(others.length - inSettings.length).every(inSettings.contains);
    // A route that was read before and not after may be the one that changed: no folding.
    final allRead = before.settings.keys.where(directSetting).every(after.settings.containsKey);
    final oneChange = acts.where((a) => a.kind == 'setting').length == 1;
    if (routed.length == 1 && oneChange && atEnd && allRead && inSettings.every((a) => a.kind == 'open_app' || a.kind == 'screen')) {
      final steps = <Map<String, Object?>>[];
      for (final a in inSettings) {
        if (a.kind == 'open_app') {
          steps.add({'action': 'open', 'package': a.params['package'], 'label': a.params['label']});
        } else {
          steps.addAll([for (final s in a.params['steps'] as List) (s as Map).cast<String, Object?>()]);
        }
      }
      acts.removeWhere(inSettings.contains);
      if (steps.any((s) => s['action'] != 'open')) routed.single.params['steps'] = steps;
    }

    return TaughtSkill(
      id: id ?? 'skill-${DateTime.now().millisecondsSinceEpoch}',
      name: name,
      acts: acts,
      blanks: blanks,
      outcome: {
        if (after.front != null && !launchers.contains(after.front)) 'front': after.front,
        if (startedMedia) 'media': {'package': media['package'], 'title': media['title']},
      },
    );
  }
}

/// The store, and matching what was said to a skill and its blanks.
class HaleyTaughtSkills extends ChangeNotifier {
  HaleyTaughtSkills._();
  static final instance = HaleyTaughtSkills._();
  static const _key = 'haley_taught_skills_v1';

  /// A read-only title inventory. An unavailable sealed shelf is not empty.
  static Future<List<String>?> savedTitles() async {
    try {
      final prefs = await SharedPreferences.getInstance();
      await prefs.reload();
      if (!prefs.containsKey(_key)) return const [];
      final raw = await HaleySealedPrefs.open(_key, prefs.getString(_key));
      if (raw == null) return null;
      final decoded = jsonDecode(raw);
      if (decoded is! List) return null;
      return [
        for (final row in decoded)
          TaughtSkill.fromJson((row as Map).cast<String, Object?>()).name,
      ];
    } on Object {
      return null;
    }
  }

  final List<TaughtSkill> skills = [];
  bool _loaded = false;

  Future<void> load({bool again = false}) async {
    if (_loaded && !again) return;
    _loaded = true;
    try {
      final prefs = await SharedPreferences.getInstance();
      if (again) await prefs.reload();
      final raw = await HaleySealedPrefs.read(prefs, _key);
      skills
        ..clear()
        ..addAll(raw == null
            ? const <TaughtSkill>[]
            : [for (final s in jsonDecode(raw) as List) TaughtSkill.fromJson((s as Map).cast<String, Object?>())]);
      notifyListeners();
    } on Object {
      // An unreadable store is left alone on disk and shown as empty.
    }
  }

  Future<void> _save() async {
    notifyListeners();
    try {
      await HaleySealedPrefs.write(await SharedPreferences.getInstance(), _key, jsonEncode([for (final s in skills) s.toJson()]));
    } on Object {
      // Kept in memory for this session.
    }
  }

  Future<void> keep(TaughtSkill skill) async {
    skills.removeWhere((s) => s.id == skill.id || _matchWords(s.name) == _matchWords(skill.name));
    skills.insert(0, skill);
    await _save();
  }

  Future<bool> rename(String id, String name) async {
    final s = skills.where((x) => x.id == id).firstOrNull;
    final to = name.trim();
    if (s == null || _matchWords(to).isEmpty) return false;
    if (skills.any((other) => other.id != id && _matchWords(other.name) == _matchWords(to))) return false;
    // The blanks must stay: a name that lost one could not fill it.
    if (s.blanks.keys.any((b) => !to.contains('{$b}'))) return false;
    s.name = to;
    await _save();
    return true;
  }

  Future<void> addSaying(String id, String saying) async {
    final s = skills.where((x) => x.id == id).firstOrNull;
    if (s == null || saying.trim().isEmpty) return;
    s.sayings.add(saying.trim());
    await _save();
  }

  Future<void> remove(String id) async {
    skills.removeWhere((s) => s.id == id);
    await _save();
  }

  Future<void> noteRun(TaughtSkill s, bool ok) async {
    s.runs++;
    if (ok) s.worked++;
    await _save();
  }

  // Any ordinary way of asking for a skill by its name: "play the VLC full list",
  // "open my morning routine please", "run macro x".
  static final _lead = RegExp(r'^(?:(?:hey )?haley )?(?:please )?(?:can you |could you |will you )?'
      r'(?:run|replay|do|start|use|play|open|launch|begin|put on|go to|show me|show|give me)(?: me)?(?: my| the)?(?: macro| skill| routine| shortcut)? ');
  static final _tail = RegExp(r'(?: (?:macro|skill|routine))?(?: for me)?(?: please)?(?: now)?$');
  static String _core(String plain) => plain.replaceFirst(RegExp(r'^(?:my|the) '), '');

  // Preserve letters from all scripts. Dropping non-Latin words can turn one
  // routine name into an unrelated saved routine.
  static String _matchWords(String s) => s.toLowerCase()
      .replaceAll(RegExp(r"[’']"), '')
      .replaceAll(RegExp(r'[^\p{L}\p{M}\p{N}{} ]+', unicode: true), ' ')
      .replaceAll(RegExp(r' +'), ' ').trim();

  /// Exact matches by saved name or saying. Returns at most two: the second
  /// match means the request is ambiguous, never a candidate to auto-run.
  List<({TaughtSkill skill, Map<String, String> blanks})> matching(String said) {
    final words = _matchWords(said);
    if (words.isEmpty || words.length > 500) return [];
    final bare = _core(words.replaceFirst(_lead, ''));
    final short = _core(bare.replaceFirst(_tail, ''));
    final found = <({TaughtSkill skill, Map<String, String> blanks})>[];
    for (final s in skills) {
      forms: for (final form in [s.name, ...s.sayings]) {
        final normalized = _core(_matchWords(form));
        if (normalized.isEmpty || normalized.length > 500) continue;
        final groups = <String>{};
        var valid = true;
        final pattern = RegExp.escape(normalized).replaceAllMapped(RegExp(r'\\\{(\w+)\\\}'), (m) {
          final key = m[1]!;
          // Malformed imported sayings must not crash or capture undeclared
          // parameters. The owner can correct them in Taught skills.
          if (!s.blanks.containsKey(key) || !groups.add(key) ||
              !RegExp(r'^[a-z_][a-z0-9_]*$').hasMatch(key)) valid = false;
          return '(?<$key>.+?)';
        });
        if (!valid) continue;
        for (final text in {_core(words), bare, short}) {
          final m = RegExp('^$pattern' r'$').firstMatch(text);
          if (m == null) continue;
          found.add((skill: s, blanks: {for (final b in groups) b: m.namedGroup(b)!.trim()}));
          if (found.length == 2) return found;
          break forms;
        }
      }
    }
    return found;
  }

  /// Only a single saved skill can be a runnable match.
  ({TaughtSkill skill, Map<String, String> blanks})? match(String said) {
    final hits = matching(said);
    return hits.length == 1 ? hits.single : null;
  }

  /// True when the words name a skill outright ("run macro x"), found or not.
  static bool named(String said) => RegExp(r'^(?:please )?(?:run|replay)(?: my| the)? (?:macro|skill|routine)\b').hasMatch(_matchWords(said));

  @visibleForTesting
  void resetForTest() {
    skills.clear();
    _loaded = true;
  }
}

/// How one screen step went.
class StepSeen {
  const StepSeen(this.ok, {this.label, this.changed, this.why});
  final bool ok;

  /// What the pressed thing is called on the screen.
  final String? label;

  /// Whether the screen changed after a press; null when that was not or could not be read.
  final bool? changed;

  /// Why it was not carried out, in plain words.
  final String? why;
}

/// Everything the runner touches on the phone, so it can be tested without one.
class SkillPorts {
  SkillPorts({
    required this.launch,
    required this.front,
    required this.media,
    required this.playFromSearch,
    required this.screenStep,
    required this.pressKey,
    required this.setSetting,
    required this.readSetting,
    this.shell,
    this.shortcut,
    this.start,
    this.send,
    this.shortcutSent,
    this.startSent,
    this.settingRoute,
    this.launchFresh,
    this.wait = const Duration(milliseconds: 900),
    this.settleReads = 4,
    DateTime Function()? now,
  }) : now = now ?? DateTime.now;

  final Future<bool> Function(String package) launch;

  /// Opens the app on its first page, whatever page it was left on. Used when presses on its screen
  /// follow: they were shown from there (owner's phone, Dec 12: Settings came back on another page).
  final Future<bool> Function(String package)? launchFresh;
  final Future<String?> Function() front;
  final Future<Map<String, Object?>?> Function() media;
  final Future<bool> Function(String package, String query) playFromSearch;

  /// One recorded screen step ({'action', ...}), and how it went.
  final Future<StepSeen> Function(Map<String, Object?> step) screenStep;
  final Future<bool> Function(String key) pressKey;
  final Future<bool> Function(String name, Object value) setSetting;
  final Future<Object?> Function(String name) readSetting;

  /// Runs one shell command through the owner-enabled route; null when the route is off.
  final Future<String?> Function(String command)? shell;

  /// Starts the home-screen shortcut of that name (in [package] when given). True when it
  /// was started, false when starting failed, null when no shortcut of that name is known.
  final Future<bool?> Function(String label, String? package)? shortcut;

  /// Starts exactly what a shortcut does from the command kept in the skill when it was
  /// taught (no home screen, no taps, no lookup by name).
  final Future<bool?> Function(Map<String, Object?> start)? start;

  /// Runs one shell command and says whether it went out at all: `sent` false means nothing
  /// was run (no shell connected), `sent` true with a null `out` means it went out and no
  /// answer came back. Used instead of [shell] when given.
  final Future<({String? out, bool sent})> Function(String command)? send;

  /// [shortcut] and [start] with the four outcomes told apart; used instead when given.
  final Future<SkillSent> Function(String label, String? package)? shortcutSent;
  final Future<SkillSent> Function(Map<String, Object?> start)? startSent;

  /// Sets a setting that has a direct route of its own (a name [directSetting] is true for):
  /// one from the reviewed list or one learned on this phone, proven here. Unavailable when
  /// there is no such route now.
  final Future<SkillSent> Function(String name, Object value)? settingRoute;

  /// How long to let the phone settle before a check.
  final Duration wait;

  /// How many times the result is read, [wait] apart, after a command that was never answered.
  final int settleReads;

  final DateTime Function() now;
}

class SkillRunResult {
  SkillRunResult(this.ok, this.spoken, this.steps, {this.unknown = false, this.stoppedAt, this.resumable = false, this.seen = true});
  final bool ok;

  /// False when the steps were run but the result of at least one could not be read where
  /// it normally can: such a run is not counted as one that was seen to work.
  final bool seen;
  final String spoken;

  /// A command went out and was never answered: the step may still happen. Nothing may be
  /// sent again for it, by any way.
  final bool unknown;

  /// The act (counted from 0) that was not finished; the acts before it were done.
  final int? stoppedAt;

  /// The run stopped at [stoppedAt] before anything of that act was sent by any way (the way
  /// it needs is not there now). Only such a run may be carried on later from that act. A run
  /// that was stopped by the owner, ended on an unanswered command, got part of a screen step
  /// done, or failed its end check is never carried on.
  final bool resumable;

  /// One line per act: what was done, by which way, and how it ended.
  final List<({String words, SkillWay? way, bool ok, String note})> steps;
}

/// The shell commands the runner may use: fixed templates, arguments checked, nothing else.
class SkillShell {
  const SkillShell._();
  static final _pkg = RegExp(r'^[A-Za-z][A-Za-z0-9_]*(?:\.[A-Za-z0-9_]+)+$');

  /// Single-quoted for the shell; a quote inside ends the template (refused).
  static String? _quote(String s) => s.contains("'") || s.contains('\n') || s.length > 200 ? null : "'$s'";

  static String? openApp(String package) =>
      _pkg.hasMatch(package) ? 'monkey -p $package -c android.intent.category.LAUNCHER 1' : null;

  static String? playFromSearch(String package, String query) {
    final q = _quote(query);
    return _pkg.hasMatch(package) && q != null
        ? 'am start -a android.media.action.MEDIA_PLAY_FROM_SEARCH -p $package --es query $q'
        : null;
  }

  static String? key(String name) => switch (name) {
        'home' => 'input keyevent KEYCODE_HOME',
        'back' => 'input keyevent KEYCODE_BACK',
        'enter' => 'input keyevent KEYCODE_ENTER',
        _ => null,
      };

  static String? setting(String name, Object value) => switch ((name, value)) {
        ('wifi', bool on) => 'svc wifi ${on ? 'enable' : 'disable'}',
        ('bluetooth', bool on) => 'svc bluetooth ${on ? 'enable' : 'disable'}',
        ('brightness', num v) when v >= 0 && v <= 1 => 'settings put system screen_brightness ${(v * 255).round()}',
        _ => null,
      };
}

class HaleySkillRunner {
  HaleySkillRunner(this.ports);
  final SkillPorts ports;

  static Object? _fill(Object? value, Map<String, String> blanks) {
    if (value is String) {
      return value.replaceAllMapped(RegExp(r'\{(\w+)\}'), (m) => blanks[m[1]] ?? m[0]!);
    }
    if (value is Map) return {for (final e in value.entries) '${e.key}': _fill(e.value, blanks)};
    if (value is List) return [for (final v in value) _fill(v, blanks)];
    return value;
  }

  /// The blanks of [skill] that [given] does not fill.
  static List<String> missing(TaughtSkill skill, Map<String, String> given) =>
      [for (final b in skill.blanks.keys) if ((given[b] ?? '').trim().isEmpty) b];

  /// An act whose check reads the very state it asks for, so "already so" can be told before
  /// anything is sent.
  static bool _absolute(String kind) => kind == 'open_app' || kind == 'setting';

  /// An act whose result the phone can normally show. When it cannot be read this time the
  /// step is carried on from, but never counted as seen to work.
  static bool _readable(String kind) =>
      kind == 'open_app' || kind == 'setting' || kind == 'play_media' || kind == 'shortcut';

  /// Runs [skill] from act [from] on (earlier acts were done by an earlier call and are never
  /// done again).
  Future<SkillRunResult> run(TaughtSkill skill, Map<String, String> blanks, {bool Function()? cancelled, int from = 0}) async {
    final lines = <({String words, SkillWay? way, bool ok, String note})>[];
    final unchecked = <String>[];
    _did.clear();
    _still = null;
    SkillRunResult stopped() => SkillRunResult(
        false, 'Stopped. ${from + lines.length} of ${skill.acts.length} steps were done.', lines, stoppedAt: from + lines.length);
    for (final act in skill.acts.skip(from)) {
      if (cancelled?.call() == true) return stopped();
      final p = (_fill(act.params, blanks) as Map).cast<String, Object?>();
      final words = SkillAct(act.kind, p).words;
      final at = from + lines.length;
      final fresh = act.kind == 'open_app' && ports.launchFresh != null && at + 1 < skill.acts.length && skill.acts[at + 1].kind == 'screen';
      if (fresh) p['_fresh'] = true;
      if (act.kind == 'pause_for_owner') {
        lines.add((words: words, way: null, ok: false, note: 'needs you'));
        return SkillRunResult(false, 'This skill goes through a private field that I never type. I stopped there so you can do that part.', lines, stoppedAt: at);
      }
      SkillWay? worked;
      var already = false, halfDone = false, seen = true;
      var why = '';
      for (final way in act.tryOrder(ports.now())) {
        // Read before sending: what is already as asked is not done again. After an earlier
        // way this also catches a result that arrived late, so a switch is never flipped back.
        // In front on some other page is not yet where the next presses were shown.
        if (_absolute(act.kind) && !(fresh && why.isEmpty) && await _check(act.kind, p) == true) {
          already = true;
          break;
        }
        // What was playing before, so that old playback is never taken for the answer.
        if (act.kind == 'play_media') p['_before'] = await ports.media();
        // The owner's stop counts right up to the moment something would be sent.
        if (cancelled?.call() == true) return stopped();
        _denied = false;
        _partial = false;
        _why = null;
        final out = await _do(act.kind, p, way);
        if (_still != null) {
          lines.add((words: words, way: way, ok: false, note: 'taken, not confirmed'));
          final before = _did.sublist(0, _did.length - 1);
          return SkillRunResult(false, '${before.isEmpty ? '' : '${_told(before)} '}I $_still, but nothing changed on the screen, so I stopped there.', lines,
              unknown: true, stoppedAt: at);
        }
        if (out == SkillSent.unavailable) continue; // not possible now: no mark against it
        if (out == SkillSent.rejected) {
          why = _why ?? 'the ${way.name} way did not go through';
          if (!_denied) act.noteFailed(way, ports.now());
          if (_partial) {
            // Some of its screen steps were carried out: no other way starts over on top.
            halfDone = true;
            break;
          }
          continue;
        }
        if (out == SkillSent.unknown) {
          // Sent, never answered. Only watch: it may still land. Nothing else is sent.
          bool? seen;
          for (var i = 0; i < ports.settleReads && seen != true; i++) {
            await Future<void>.delayed(ports.wait);
            seen = await _check(act.kind, p);
          }
          if (cancelled?.call() == true) return stopped();
          if (seen == true) {
            worked = way;
            break;
          }
          lines.add((words: words, way: way, ok: false, note: 'no answer'));
          return SkillRunResult(
              false,
              'I sent step ${at + 1} of "${skill.name}", $words, but never heard back, so I do not know whether it happened. '
              'I stopped there and did not try it another way, because it could then happen twice.',
              lines,
              unknown: true,
              stoppedAt: at);
        }
        await Future<void>.delayed(ports.wait);
        var checked = await _check(act.kind, p);
        // An app can take a few seconds to come up.
        for (var i = 1; i < ports.settleReads && checked == false && _absolute(act.kind); i++) {
          await Future<void>.delayed(ports.wait);
          checked = await _check(act.kind, p);
        }
        // A stop that came while the phone was settling: nothing is called done after it.
        if (cancelled?.call() == true) return stopped();
        if (checked == null || checked) {
          worked = way;
          // Nothing could be read where a result is normally shown: not counted as seen.
          seen = checked == true || !_readable(act.kind);
          break;
        }
        // The phone took it and the result does not show. It may still come, and the owner
        // may have changed things since; another way on top could do it twice or undo them.
        act.noteFailed(way, ports.now());
        lines.add((words: words, way: way, ok: false, note: 'taken, not confirmed'));
        return SkillRunResult(
            false,
            'I did step ${at + 1} of "${skill.name}", $words, and the phone took it, but I do not see the result. '
            'I stopped there and did not try it another way, because it could then happen twice.',
            lines,
            unknown: true,
            stoppedAt: at);
      }
      if (worked == null && !already) {
        lines.add((words: words, way: null, ok: false, note: why));
        return SkillRunResult(
            false,
            'I could not finish "${skill.name}". Step ${at + 1}, $words, failed: ${why.isEmpty ? 'no way to do it is available' : why.replaceFirst(RegExp(r'\.$'), '')}. '
            '${halfDone ? 'Part of that step was done on the screen. ' : ''}Nothing else was tried.',
            lines,
            stoppedAt: at,
            resumable: !halfDone);
      }
      if (worked != null && seen) act.noteWorked(worked);
      if (act.kind == 'open_app' && p['label'] != null && p['label'] != p['package']) _did.add('opened ${p['label']}');
      if (!seen) unchecked.add(words);
      lines.add((words: words, way: worked, ok: true, note: already ? 'already so' : seen ? '' : 'not checked'));
    }
    // The end state seen when it was taught, where it can be read.
    final want = (_fill(skill.outcome, blanks) as Map?)?.cast<String, Object?>();
    final wantMedia = (want?['media'] as Map?)?.cast<String, Object?>();
    if (wantMedia != null && skill.blanks.isEmpty) {
      final now = await ports.media();
      // A stop that came during that last look: nothing is called done after it.
      if (cancelled?.call() == true) return stopped();
      if (now == null || now['package'] != wantMedia['package'] || now['playing'] != true) {
        return SkillRunResult(false, 'I did every step of "${skill.name}", but nothing is playing in the app it should be. I am not calling that done.', lines);
      }
    }
    final said = skill.name.replaceAllMapped(RegExp(r'\{(\w+)\}'), (m) => blanks[m[1]] ?? m[0]!);
    if (unchecked.isNotEmpty) {
      return SkillRunResult(true, 'I ran the steps of "$said", but I could not see the result of this: ${unchecked.join('; ')}.', lines, seen: false);
    }
    // With presses in it, what was done is told, so a wrong one is noticed.
    final pressed = skill.acts.any((a) => a.kind == 'screen') && _did.isNotEmpty;
    return SkillRunResult(true, 'Done: $said.${pressed ? ' ${_told(_did)}' : ''}', lines);
  }

  /// Set by [_do]: the phone refused for lack of a right (not a fault of the way itself), and
  /// some screen steps of the way were carried out before one failed.
  bool _denied = false, _partial = false;

  /// What was done on the screen in this run, in order; the press that changed nothing; and why
  /// a step was not carried out.
  final _did = <String>[];
  String? _still, _why;

  /// "I opened Settings, pressed Battery, then pressed Battery usage."
  static String _told(List<String> did) =>
      'I ${did.length < 2 ? did.join() : '${did.sublist(0, did.length - 1).join(', ')}, then ${did.last}'}.';

  static SkillSent _sent(bool? v) => v == null ? SkillSent.unavailable : v ? SkillSent.done : SkillSent.rejected;

  /// How the attempt ended; [SkillSent.unavailable] when that way does not exist for this act
  /// or cannot run now.
  Future<SkillSent> _do(String kind, Map<String, Object?> p, SkillWay way) async {
    Future<SkillSent> sh(String? command) async {
      if (command == null) return SkillSent.unavailable;
      String? out;
      final send = ports.send;
      if (send != null) {
        final r = await send(command);
        if (!r.sent) return SkillSent.unavailable;
        out = r.out;
      } else {
        final shell = ports.shell;
        if (shell == null) return SkillSent.unavailable;
        out = await shell(command);
      }
      if (out == null) return SkillSent.unknown;
      if (RegExp(r'\bdenied\b', caseSensitive: false).hasMatch(out)) _denied = true;
      return RegExp(r'\b(?:Error|Exception|not found|denied)\b').hasMatch(out) ? SkillSent.rejected : SkillSent.done;
    }

    Future<SkillSent> steps() async {
      final list = p['steps'];
      if (list is! List || list.isEmpty) return SkillSent.unavailable;
      var done = 0;
      for (final s in list) {
        final step = (s as Map).cast<String, Object?>();
        final seen = switch (step['action']) {
          'home' => StepSeen(await ports.pressKey('home')),
          'open' => StepSeen(await (done + 1 < list.length ? ports.launchFresh ?? ports.launch : ports.launch)('${step['package']}')),
          _ => await ports.screenStep(step),
        };
        if (!seen.ok) {
          _why = seen.why;
          _partial = done > 0;
          return SkillSent.rejected;
        }
        done++;
        final did = switch (step['action']) {
          'click_text' => 'pressed ${seen.label ?? step['text']}',
          'click_at' => 'tapped a spot',
          'type_text' => 'typed ${step['text']}',
          'scroll' => 'scrolled ${step['direction'] ?? 'down'}',
          'open' => 'opened ${step['label'] ?? step['package']}',
          _ => 'went Home',
        };
        _did.add(did);
        if (seen.changed == false) {
          _still = did;
          return SkillSent.done;
        }
        await Future<void>.delayed(ports.wait);
      }
      return SkillSent.done;
    }

    Future<SkillSent> start(Map<String, Object?> v) async =>
        ports.startSent != null ? ports.startSent!(v) : _sent(await ports.start?.call(v));
    Future<SkillSent> shortcut(String label, String? package) async =>
        ports.shortcutSent != null ? ports.shortcutSent!(label, package) : _sent(await ports.shortcut?.call(label, package));

    switch ((kind, way)) {
      case ('open_app', SkillWay.direct):
        return _sent(await (p['_fresh'] == true ? ports.launchFresh! : ports.launch)('${p['package']}'));
      case ('open_app', SkillWay.shell):
        return sh(SkillShell.openApp('${p['package']}'));
      case ('open_app', SkillWay.screen):
        final label = '${p['label'] ?? ''}';
        if (label.isEmpty || label == p['package']) return SkillSent.unavailable;
        return _sent(await ports.pressKey('home') && (await ports.screenStep({'action': 'click_text', 'text': label})).ok);
      case ('shortcut', SkillWay.direct):
        if (p['start'] is Map) {
          final s = await start((p['start'] as Map).cast<String, Object?>());
          if (s == SkillSent.done || s == SkillSent.unknown) return s;
        }
        return shortcut('${p['label']}', p['package'] as String?);
      case ('shortcut', SkillWay.screen):
        return _sent(await ports.pressKey('home') && (await ports.screenStep({'action': 'click_text', 'text': '${p['label']}'})).ok);
      case ('shell', SkillWay.shell):
        return sh('${p['command']}');
      case ('play_media', SkillWay.direct):
        // The owner's own shortcut of that name is the exact thing; a search in the player
        // is the next best.
        if (p['start'] is Map && '${p['query']}'.toLowerCase() == '${p['shown'] ?? p['query']}'.toLowerCase()) {
          final s = await start((p['start'] as Map).cast<String, Object?>());
          if (s == SkillSent.done) p['via'] = 'shortcut';
          if (s == SkillSent.done || s == SkillSent.unknown) return s;
        }
        if (p['shortcut'] != null) {
          final s = await shortcut('${p['shortcut']}', '${p['package']}');
          if (s == SkillSent.done) p['via'] = 'shortcut';
          if (s == SkillSent.done || s == SkillSent.unknown) return s;
        }
        return _sent(await ports.playFromSearch('${p['package']}', '${p['query']}'));
      case ('play_media', SkillWay.shell):
        return sh(SkillShell.playFromSearch('${p['package']}', '${p['query']}'));
      case ('play_media', SkillWay.screen):
        // The recorded taps only fit the item that was shown: with another item asked for,
        // tapping them would play the wrong thing.
        if ('${p['query']}'.toLowerCase() != '${p['shown'] ?? p['query']}'.toLowerCase()) return SkillSent.unavailable;
        return steps();
      case ('setting', SkillWay.direct):
        if (directSetting('${p['name']}')) return SkillSent.unavailable;
        return _sent(await ports.setSetting('${p['name']}', p['value']!));
      case ('setting', SkillWay.shell):
        if (directSetting('${p['name']}')) {
          return await ports.settingRoute?.call('${p['name']}', p['value']!) ?? SkillSent.unavailable;
        }
        return sh(SkillShell.setting('${p['name']}', p['value']!));
      case ('setting', SkillWay.screen):
        // The taps it was shown with flip a switch or pick a named choice; they cannot set a
        // level. They run only after the read before them said it is not yet as asked.
        if (p['value'] is num) return SkillSent.unavailable;
        // Tapped blind, a switch that is already as asked would be flipped the wrong way.
        if (await _check('setting', p) != false) return SkillSent.unavailable;
        return steps();
      case ('key', SkillWay.screen):
        return _sent(await ports.pressKey('${p['name']}'));
      case ('key', SkillWay.shell):
        return sh(SkillShell.key('${p['name']}'));
      case ('screen', SkillWay.screen):
        // The taps were recorded in one app. With another app seen in front (a chooser, an
        // interruption) they would land on the wrong screen: not tapped.
        final front = p['package'] == null ? null : await ports.front();
        if (front != null && front != p['package']) return SkillSent.rejected;
        return steps();
      default:
        return SkillSent.unavailable;
    }
  }

  /// True/false when the result could be read, null when this act has nothing to read.
  Future<bool?> _check(String kind, Map<String, Object?> p) async {
    switch (kind) {
      case 'open_app':
        final front = await ports.front();
        return front == null ? null : front == p['package'];
      case 'shortcut':
        // It opened something: the home screen is no longer in front.
        final front = await ports.front();
        return front == null ? null : front != p['home'];
      case 'play_media':
        // Media takes a moment to start: look a few times.
        for (var i = 0; i < 6; i++) {
          final m = await ports.media();
          if (m != null && m['package'] == p['package'] && m['playing'] == true) {
            final was = (p['_before'] as Map?)?.cast<String, Object?>();
            final fresh = was == null ||
                was['package'] != m['package'] ||
                was['playing'] != true ||
                was['title'] != m['title'] ||
                was['album'] != m['album'];
            if (p['via'] == 'shortcut') {
              // Started from the shortcut of that very name. What was already playing before
              // is not its doing; something new that the player names as asked is it. Something
              // new under another name may be it (a playlist's tracks need not carry its
              // name) but is not seen to be: started, not confirmed.
              if (fresh) {
                final have = _plain('${m['title'] ?? ''} ${m['album'] ?? ''} ${m['artist'] ?? ''}');
                final long = _plain('${p['query']}').split(' ').where((w) => w.length > 2);
                return long.isNotEmpty && long.every(have.contains) ? true : null;
              }
            } else {
              final have = _plain('${m['title'] ?? ''} ${m['album'] ?? ''} ${m['artist'] ?? ''}').trim();
              // A player that names nothing cannot be read.
              if (have.isEmpty) return null;
              final said = _plain('${p['query']}').split(' ').where((w) => w.isNotEmpty).toList();
              final long = said.where((w) => w.length > 2).toList();
              // The right app playing something else is not the item asked for. A name of
              // only short words is matched whole, word for word.
              final words = have.split(' ');
              final match = said.isNotEmpty && (long.isNotEmpty ? long.every(have.contains) : said.every(words.contains));
              if (match) return true;
              // Something new that is not the item: wrong. The old item still on: keep looking.
              if (fresh) return false;
            }
          }
          await Future<void>.delayed(ports.wait);
        }
        return false;
      case 'setting':
        final now = await ports.readSetting('${p['name']}');
        if (now == null) return null;
        final want = p['value'];
        return want is num && now is num ? (want - now).abs() < 0.08 : now == want;
      default:
        return null;
    }
  }
}
