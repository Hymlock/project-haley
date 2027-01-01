// Automatic starts for saved Pipeline Studio workflows: a time of day, the
// phone being unlocked, a notification, an NFC tag, Haley's wake word, or what
// is happening around the phone (charging, pocket, dark, walking, a named place,
// a Bluetooth device: HaleyContextWatch.java).
// Each kind has its own switch in Studio settings and is off until the owner
// turns it on; with a kind off, its events are not even listened to. A fired
// workflow runs quietly on a copy (the open canvas is untouched), at most once
// a minute per workflow. Event text (a notification's words) is input data for
// the workflow, never a command. Native events arrive on
// com.local.haley/studio_trigger_events (StudioTriggerEvents.kt); the wake
// word is passed in by the app's wake callback.
import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:permission_handler/permission_handler.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../services/haley_sensor_catalog.dart';
import '../services/haley_sensor_query.dart';
import '../services/haley_sensor_record.dart';
import '../services/haley_sensor_words.dart';
import 'studio_session.dart';

enum StudioTriggerKind { schedule, unlock, notification, nfc, wake, charging, pocket, dark, walking, place, bluetooth, sensor }

extension StudioTriggerKindText on StudioTriggerKind {
  String get nodeType => 'trigger.$name';
  String get title => switch (this) {
        StudioTriggerKind.schedule => 'At a time of day',
        StudioTriggerKind.unlock => 'When the phone is unlocked',
        StudioTriggerKind.notification => 'When a notification arrives',
        StudioTriggerKind.nfc => 'When an NFC tag is touched',
        StudioTriggerKind.wake => 'When you say the wake word',
        StudioTriggerKind.charging => 'When the phone is plugged in or unplugged',
        StudioTriggerKind.pocket => 'When the phone goes in or out of a pocket',
        StudioTriggerKind.dark => 'When it gets dark or light',
        StudioTriggerKind.walking => 'When you start or stop walking or running',
        StudioTriggerKind.place => 'When you arrive at or leave a place',
        StudioTriggerKind.bluetooth => 'When a Bluetooth device connects',
        StudioTriggerKind.sensor => 'When a sensor reading goes over or under a level',
      };
  String get detail => switch (this) {
        StudioTriggerKind.schedule => 'Runs workflows that start with an At a time step while Haley is running.',
        StudioTriggerKind.unlock => 'Runs workflows that start with a When unlocked step.',
        StudioTriggerKind.notification =>
          "Needs Haley's notification access. Only the app and words you set on the step start it; the notification text is data for the workflow.",
        StudioTriggerKind.nfc => 'Reads tags only while Haley is on screen. Needs NFC switched on in Android.',
        StudioTriggerKind.wake => 'Runs workflows that start with a When woken step after Haley hears her wake word. '
            'Over another app this works while Haley is still open in the background; if Android has closed her, open her once.',
        StudioTriggerKind.charging => 'Runs workflows that start with a When charging step while Haley is running.',
        StudioTriggerKind.pocket => 'Uses the proximity and light sensors. A phone lying on its face or held to your ear in a call does not count.',
        StudioTriggerKind.dark => 'Uses the light sensor. It has to stay dark for half a minute, so a shadow does not count.',
        StudioTriggerKind.walking => 'Uses the step sensor. Android asks for Physical activity when you turn this on.',
        StudioTriggerKind.place =>
          'Works for places you named with Haley ("this place is home") that have a location. Android asks for Location all the time when you turn this on.',
        StudioTriggerKind.bluetooth =>
          'Your car, headphones or any paired device. Android asks for Nearby devices when you turn this on.',
        StudioTriggerKind.sensor =>
          'Your sensor alerts ("tell me if my battery goes over 42 degrees"). Only the sensors an alert needs are watched, while Haley is running.',
      };
}

/// Asks Android for what a kind needs, when its switch is turned on. True when it may be used.
Future<bool> _askAndroid(StudioTriggerKind k) async {
  Future<bool> ask(Permission p) async => await p.isGranted || (await p.request()).isGranted;
  try {
    return switch (k) {
      StudioTriggerKind.walking => await ask(Permission.activityRecognition),
      // Android gives "all the time" only after the first grant, as a second question.
      StudioTriggerKind.place => await ask(Permission.locationWhenInUse) && await ask(Permission.locationAlways),
      StudioTriggerKind.bluetooth => await ask(Permission.bluetoothConnect),
      _ => true,
    };
  } on MissingPluginException {
    return false;
  } on PlatformException {
    return false;
  }
}

/// One saved workflow's trigger step, as the matcher sees it.
final class StudioTriggerStep {
  const StudioTriggerStep(this.workflow, this.kind, this.fields);
  final String workflow;
  final StudioTriggerKind kind;
  final Map<String, Object?> fields;
  String text(String k) => '${fields[k] ?? ''}'.trim();
}

final class StudioTriggers extends ChangeNotifier {
  StudioTriggers({
    StudioSession? session,
    Future<SharedPreferences> Function()? prefs,
    DateTime Function()? clock,
    Future<Object?> Function(String workflow, String input)? start,
    Stream<Object?>? events,
    MethodChannel? control,
    Future<bool> Function(StudioTriggerKind kind)? ask,
    Future<List<Map<String, Object?>>> Function()? places,
    Future<bool> Function()? unlocked,
  })  : _session = session,
        _prefs = prefs ?? SharedPreferences.getInstance,
        _clock = clock ?? DateTime.now,
        _start = start,
        _eventsOverride = events,
        _ask = ask ?? _askAndroid,
        _places = places ?? HaleySensorRecord.locatedPlaces,
        _unlockedNow = unlocked,
        _control = control ?? const MethodChannel('com.local.haley/studio_triggers');

  static final instance = StudioTriggers();
  static const minGap = Duration(minutes: 1);

  /// A start while the phone is locked waits this long for it to be unlocked, then is dropped.
  static const holdFor = Duration(minutes: 15);

  final StudioSession? _session;
  final Future<SharedPreferences> Function() _prefs;
  final DateTime Function() _clock;
  final Future<Object?> Function(String workflow, String input)? _start;
  final Stream<Object?>? _eventsOverride;
  final MethodChannel _control;
  final Future<bool> Function(StudioTriggerKind kind) _ask;
  final Future<List<Map<String, Object?>>> Function() _places;
  final Future<bool> Function()? _unlockedNow;
  final List<({StudioTriggerStep step, String wire, String text, DateTime until,
      bool Function()? current})> _held = [];
  final Map<String, ({String direction, Object stamp})> _placeEdges = {};
  Timer? _holdTimer;

  /// Read from Android each time; not known counts as locked.
  Future<bool> _unlocked() async {
    if (_unlockedNow != null) return _unlockedNow();
    try {
      return await _control.invokeMethod<bool>('unlocked') ?? false;
    } on MissingPluginException {
      return false;
    } on PlatformException {
      return false;
    }
  }

  /// The kind is still on and the saved workflow is exactly the one that was started.
  bool _stands(StudioTriggerStep s, String wire) => isOn(s.kind) && session.savedWire(s.workflow) == wire;

  Future<void> _begin(StudioTriggerStep s, String text, bool Function()? current) async {
    final wire = session.savedWire(s.workflow);
    if (wire == null || current?.call() == false) return;
    if (!session.savedHarmless(s.workflow) && !await _unlocked()) {
      if (current?.call() == false || !_stands(s, wire)) return;
      _held.removeWhere((h) => h.step.workflow == s.workflow);
      _held.add((step: s, wire: wire, text: text, until: _clock().add(holdFor), current: current));
      _note('${s.workflow}: waits until the phone is unlocked');
      _holdTimer ??= Timer.periodic(const Duration(seconds: 5), (_) => unawaited(release()));
      return;
    }
    await _go(s, wire, text, current);
  }

  Future<void> _go(StudioTriggerStep s, String wire, String text, bool Function()? current) async {
    bool still() => _stands(s, wire) && current?.call() != false;
    if (!still()) return;
    final start = _start;
    if (start != null) {
      await start(s.workflow, text);
    } else {
      await session.runSavedQuietly(s.workflow, text, still: still, mayAct: _unlocked);
    }
  }

  /// Starts what waited for the unlock; what was switched off, changed or got too old is dropped.
  Future<void> release() async {
    _held.removeWhere((h) => _clock().isAfter(h.until) ||
        h.current?.call() == false || !_stands(h.step, h.wire));
    if (_held.isNotEmpty && await _unlocked()) {
      final now = [..._held];
      _held.clear();
      for (final h in now) {
        unawaited(_go(h.step, h.wire, h.text, () =>
            !_clock().isAfter(h.until) && h.current?.call() != false).catchError((_) {}));
      }
    }
    if (_held.isEmpty) {
      _holdTimer?.cancel();
      _holdTimer = null;
    }
  }

  void _note(String line) {
    recent.insert(0, line);
    if (recent.length > 20) recent.removeLast();
    notifyListeners();
  }

  StudioSession get session => _session ?? StudioSession.instance;
  final Map<StudioTriggerKind, bool> _on = {};
  String _rules = '';
  final Map<String, DateTime> _lastRun = {};
  final Map<String, String> _firedMinute = {};
  StreamSubscription<Object?>? _sub;
  Timer? _clockTimer;
  bool _loaded = false;

  /// What Android reported last: NFC present/on, notification access connected.
  Map<String, bool> device = const {};

  /// Recent automatic starts, newest first, for the Studio to show.
  final List<String> recent = [];

  /// False when this build has no phone side for the automatic starts: the switches then say so.
  bool connected = true;

  bool isOn(StudioTriggerKind k) => _on[k] ?? false;

  Future<void> load() async {
    if (_loaded) return;
    _loaded = true;
    final p = await _prefs();
    for (final k in StudioTriggerKind.values) {
      _on[k] = p.getBool('studio_trigger_${k.name}') ?? false;
    }
    HaleySensorRecord.onPlacesChanged = () {
      _placeEdges.clear();
      if (isOn(StudioTriggerKind.place)) unawaited(_apply());
    };
    session.addListener(() => unawaited(_sessionChanged()));
    await _apply();
  }

  /// What each saved sensor step watches for, as the phone side takes it. The workflow's name is the
  /// rule's id, so a reading starts only the workflow it belongs to.
  List<Map<String, Object?>> sensorRules() => [
        for (final s in session.savedTriggers())
          if (s.kind == StudioTriggerKind.sensor && SensorCatalog.of(s.text('stream')) != null && num.tryParse(s.text('level')) != null)
            {
              'id': s.workflow, 'key': s.text('stream'),
              s.text('when') == 'under' ? 'under' : 'over': num.parse(s.text('level')).toDouble(),
              'holdSec': ((num.tryParse(s.text('hold')) ?? 0) * 60).round().clamp(0, 86400),
            },
      ];

  /// A saved sensor step was added, changed or removed: the phone side is told, and only then.
  Future<void> _sessionChanged() async {
    if (isOn(StudioTriggerKind.sensor) && sensorRules().toString() != _rules) await _apply();
  }

  /// Turns a kind on or off. False when Android's permission for it was refused; it stays off then.
  Future<bool> setOn(StudioTriggerKind k, bool on) async {
    if (on && !await _ask(k)) {
      notifyListeners();
      return false;
    }
    _on[k] = on;
    if (k == StudioTriggerKind.place && !on) _placeEdges.clear();
    await (await _prefs()).setBool('studio_trigger_${k.name}', on);
    await _apply();
    notifyListeners();
    return true;
  }

  /// The named places with a location, as the place step can use them.
  Future<List<String>> placeNames() async => [for (final p in await _places()) '${p['name']}'];

  Future<void> _apply() async {
    final native = [
      for (final k in StudioTriggerKind.values)
        if (k != StudioTriggerKind.schedule && k != StudioTriggerKind.wake && isOn(k)) k.name,
    ];
    // The wake word on her own screen comes by the app's wake callback; said over another app
    // it comes from the card as an event, so that one is listened for too.
    final listen = native.isNotEmpty || isOn(StudioTriggerKind.wake);
    if (listen && _sub == null) {
      try {
        _sub = (_eventsOverride ?? const EventChannel('com.local.haley/studio_trigger_events').receiveBroadcastStream())
            .listen((e) => unawaited(onEvent(e)), onError: (_) {});
      } on MissingPluginException {
        _sub = null;
      }
    } else if (!listen && _sub != null) {
      await _sub!.cancel();
      _sub = null;
    }
    try {
      if (isOn(StudioTriggerKind.place)) await _control.invokeMethod<void>('setPlaces', await _places());
      if (isOn(StudioTriggerKind.sensor)) {
        final rules = sensorRules();
        _rules = rules.toString();
        await _control.invokeMethod<void>('setSensors', rules);
      }
      final r = await _control.invokeMapMethod<String, Object?>('setEnabled', native);
      device = {for (final e in (r ?? const {}).entries) if (e.value is bool) e.key: e.value as bool};
      connected = true;
    } on MissingPluginException {
      device = const {};
      connected = false;
    } on PlatformException {
      device = const {};
    }
    if (isOn(StudioTriggerKind.schedule)) {
      _clockTimer ??= Timer.periodic(const Duration(seconds: 20), (_) => unawaited(tick()));
    } else {
      _clockTimer?.cancel();
      _clockTimer = null;
    }
  }

  /// A native event map: {kind: unlock|notification|nfc, ...} or {kind, when, name} from the context watch.
  Future<List<String>> onEvent(Object? raw) async {
    if (raw is! Map) return const [];
    return switch (raw['kind']) {
      'unlock' => unlocked(),
      'notification' => notification('${raw['app'] ?? ''}', '${raw['title'] ?? ''}', '${raw['text'] ?? ''}'),
      'nfc' => nfc('${raw['tag'] ?? ''}'),
      'wake' => wake('${raw['words'] ?? ''}'),
      'charging' || 'pocket' || 'dark' || 'walking' || 'place' || 'bluetooth' => context(
          StudioTriggerKind.values.byName(raw['kind'] as String), '${raw['when'] ?? ''}', '${raw['name'] ?? ''}'),
      'sensor' => sensor('${raw['when'] ?? ''}', '${raw['name'] ?? ''}', (raw['value'] as num?)?.toDouble()),
      _ => Future.value(const <String>[]),
    };
  }

  /// The reading of [key] passed the level of the sensor step in [workflow].
  Future<List<String>> sensor(String workflow, String key, double? value) {
    final e = SensorCatalog.of(key);
    if (e == null || value == null) return Future.value(const []);
    final step = session.savedTriggers().where((s) => s.kind == StudioTriggerKind.sensor && s.workflow == workflow && s.text('stream') == key).firstOrNull;
    if (step == null) return Future.value(const []);
    final way = step.text('when') == 'under' ? 'under' : 'over', level = num.tryParse(step.text('level'))?.toDouble();
    // The rule may have been changed since this reading was sent: it has to hold for the rule as it is.
    if (level == null || (way == 'over' ? value <= level : value >= level)) return Future.value(const []);
    return _fire(StudioTriggerKind.sensor, '${e.label} is $way ${SensorQueries.withUnit(level, e.unit)}: ${SensorQueries.withUnit(value, e.unit)} now.', (s) {
      if (s.workflow != workflow) return false;
      final cool = Duration(minutes: num.tryParse(s.text('cooldown'))?.toInt().clamp(1, 1440) ?? 15);
      final last = _lastRun[s.workflow];
      return last == null || _clock().difference(last) >= cool;
    });
  }

  Future<List<String>> unlocked() => _fire(StudioTriggerKind.unlock, 'The phone was unlocked.', (s) {
        final cool = Duration(minutes: num.tryParse(s.text('cooldown'))?.toInt().clamp(1, 1440) ?? 60);
        final last = _lastRun[s.workflow];
        return last == null || _clock().difference(last) >= cool;
      });

  Future<List<String>> notification(String app, String title, String text) {
    final body = [title, text].where((t) => t.trim().isNotEmpty).join(': ');
    return _fire(StudioTriggerKind.notification, '$app: $body', (s) {
      final wantApp = s.text('app').toLowerCase(), words = s.text('words').toLowerCase();
      if (wantApp.isEmpty && words.isEmpty) return false; // never every notification
      if (wantApp.isNotEmpty && !app.toLowerCase().contains(wantApp)) return false;
      return words.isEmpty || body.toLowerCase().contains(words);
    });
  }

  Future<List<String>> nfc(String tag) => _fire(StudioTriggerKind.nfc, tag, (s) {
        final want = s.text('tag').toLowerCase().replaceAll(RegExp(r'[^0-9a-f]'), '');
        return want.isEmpty || want == tag.toLowerCase();
      });

  /// Something around the phone changed: [when] is one of the step's own choices ("plugged in",
  /// "arrive"), [name] the place or device.
  Future<List<String>> context(StudioTriggerKind kind, String when, [String name = '']) {
    bool Function()? current;
    if (kind == StudioTriggerKind.place) {
      if (!isOn(kind) || (when != 'arrive' && when != 'leave')) return Future.value(const []);
      final key = name.toLowerCase();
      final watched = {
        for (final step in session.savedTriggers())
          if (step.kind == kind) step.text('place').toLowerCase(),
      }..remove('');
      _placeEdges.removeWhere((name, _) => !watched.contains(name));
      if (!watched.contains(key)) return Future.value(const []);
      final old = _placeEdges[key];
      final stamp = old != null && old.direction == when ? old.stamp : Object();
      _placeEdges[key] = (direction: when, stamp: stamp);
      final until = _clock().add(holdFor);
      current = () => identical(_placeEdges[key]?.stamp, stamp) && !_clock().isAfter(until);
    }
    final said = switch (kind) {
      StudioTriggerKind.charging => 'The phone was $when.',
      StudioTriggerKind.pocket => 'The phone ${when == 'goes in' ? 'went into a pocket' : 'came out of a pocket'}.',
      StudioTriggerKind.dark => 'It ${when == 'gets dark' ? 'got dark' : 'got light'}.',
      StudioTriggerKind.walking => switch (when) {
          'starts running' => 'You started running.',
          'starts walking' => 'You started walking.',
          _ => 'You stopped walking.',
        },
      StudioTriggerKind.place => when == 'arrive' ? 'You arrived at $name.' : 'You left $name.',
      _ => '${name.isEmpty ? 'A Bluetooth device' : name} ${when == 'connects' ? 'connected' : 'disconnected'}.',
    };
    return _fire(kind, said, (s) {
      if (s.text('when') != when) return false;
      final want = s.text(kind == StudioTriggerKind.place ? 'place' : 'device').toLowerCase();
      if (kind == StudioTriggerKind.place && (want.isEmpty || want != name.toLowerCase())) return false;
      if (kind == StudioTriggerKind.bluetooth && want.isNotEmpty && !name.toLowerCase().contains(want)) return false;
      final cool = Duration(minutes: num.tryParse(s.text('cooldown'))?.toInt().clamp(1, 1440) ?? 5);
      final last = _lastRun[s.workflow];
      return last == null || _clock().difference(last) >= cool;
    }, current: current);
  }

  /// The step a spoken "when ..." or "at ..." asks for, or null when it is none of them. General
  /// words for each kind, so it covers however the owner puts it.
  static ({StudioTriggerKind kind, Map<String, Object?> fields})? fromWords(String words) {
    final t = words.toLowerCase().trim().replaceAll(RegExp(r'[.!?,]+$'), '').replaceAll(RegExp(r'\s+'), ' ');
    ({StudioTriggerKind kind, Map<String, Object?> fields}) one(StudioTriggerKind k, [Map<String, Object?> f = const {}]) => (kind: k, fields: f);
    const who = r"(?:i|i'm|i am|my phone|the phone|my phone's|the phone's|it|it's|my phone is|the phone is|it is)";
    const phone = r'(?: (?:my|the) phone| it)?';
    final days = RegExp(r'\bweekdays?\b').hasMatch(t) ? 'weekdays' : RegExp(r'\bweekends?\b').hasMatch(t) ? 'weekends' : 'every day';
    final clock = RegExp(r'(?:^|\b(?:at|every (?:day|morning|night|evening|weekday|weekend) at) )(\d{1,2})(?:[:.](\d{2}))? ?(a\.?m\.?|p\.?m\.?)?(?= |$)').firstMatch(t);
    if (clock != null && RegExp(r'^(?:at|every|on|daily|\d)').hasMatch(t)) {
      var h = int.parse(clock.group(1)!);
      final half = clock.group(3);
      if (half != null) {
        if (h < 1 || h > 12) return null;
        h = h % 12 + (half.startsWith('p') ? 12 : 0);
      } else if (h < 12 && RegExp(r'\b(?:night|evening|afternoon)\b').hasMatch(t)) {
        h += 12;
      }
      final at = normalTime('$h:${clock.group(2) ?? '00'}');
      return at == null ? null : one(StudioTriggerKind.schedule, {'time': at, 'days': days});
    }
    final m = RegExp(r'^(?:when(?:ever)?|every time|each time|as soon as|once|after|if) (.+)$').firstMatch(t);
    if (m == null) return null;
    final w = m.group(1)!;
    if (SensorWords.level(w) case final l?) {
      return one(StudioTriggerKind.sensor, {'stream': l.key, 'when': l.over ? 'over' : 'under', 'level': SensorQueries.number(l.level), 'hold': l.holdMinutes});
    }
    bool has(String p) => RegExp('^(?:$p)\$').hasMatch(w);
    if (has('$who unlock(?:ed|s)?$phone')) return one(StudioTriggerKind.unlock);
    if (has('$who (?:unplug(?:ged|s)?|(?:take|takes|took)(?: (?:my|the) phone| it)? off (?:the |its )?charger|(?:stops?|stopped) charging)$phone(?: from (?:the |its )?charger)?')) {
      return one(StudioTriggerKind.charging, {'when': 'unplugged'});
    }
    if (has('$who (?:(?:plug|plugs|plugged)$phone in|(?:plug|plugs|plugged) in$phone|(?:starts?|started) charging|charging|charge$phone|(?:put|puts)(?: (?:my|the) phone| it) on (?:the |its )?charger|on (?:the |its )?charger)(?: to charge)?')) {
      return one(StudioTriggerKind.charging, {'when': 'plugged in'});
    }
    if (has('$who (?:(?:take|takes|took|pull|pulls|pulled)$phone|comes?|gets?|goes) out of (?:my |a |the )?(?:pocket|bag|purse)')) {
      return one(StudioTriggerKind.pocket, {'when': 'comes out'});
    }
    if (has('$who (?:(?:put|puts|stick|sticks)$phone|goes|gets)?(?: ?in| ?into| ?inside) (?:my |a |the )?(?:pocket|bag|purse)')) {
      return one(StudioTriggerKind.pocket, {'when': 'goes in'});
    }
    if (has("(?:it|it's|it is|the room|the room is)(?: (?:gets?|goes|turns|is))? dark(?: (?:in here|outside|out))?|the lights (?:go|are) (?:out|off)|(?:i )?(?:turn|switch)(?:ed|es)? (?:off|out) the lights?")) {
      return one(StudioTriggerKind.dark, {'when': 'gets dark'});
    }
    if (has("(?:it|it's|it is|the room|the room is)(?: (?:gets?|goes|turns|is))? (?:light|bright)(?: (?:in here|outside|out))?|the lights (?:come|go|are) on|(?:i )?(?:turn|switch)(?:ed|es)? on the lights?")) {
      return one(StudioTriggerKind.dark, {'when': 'gets light'});
    }
    if (has('$who (?:stop|stops|finish|quit) (?:walking|running|jogging|moving|(?:my|a) (?:walk|run))')) return one(StudioTriggerKind.walking, {'when': 'stops'});
    if (has('$who (?:(?:start|starts|begin|go|go for|start on)? ?(?:running|jogging|(?:a |my )(?:run|jog)))')) return one(StudioTriggerKind.walking, {'when': 'starts running'});
    if (has('$who (?:(?:start|starts|begin|go|go for|start on)? ?(?:walking|(?:a |my )walk))')) return one(StudioTriggerKind.walking, {'when': 'starts walking'});
    final bt = RegExp(r'^(?:(?:i|my phone|the phone|it) )?(disconnects?|disconnected|connects?|connected) (?:to|from) (?:my |the )?(.+)$').firstMatch(w) ??
        RegExp(r'^(?:my |the )?(.+?) (?:is |gets )?(disconnects?|disconnected|connects?|connected)(?: to (?:my|the) phone)?$').firstMatch(w);
    if (bt != null) {
      final verbFirst = RegExp(r'^(?:dis)?connect').hasMatch(bt.group(1)!);
      final verb = verbFirst ? bt.group(1)! : bt.group(2)!, device = (verbFirst ? bt.group(2)! : bt.group(1)!);
      return one(StudioTriggerKind.bluetooth, {
        'when': verb.startsWith('dis') ? 'disconnects' : 'connects',
        'device': device.replaceAll(RegExp(r"^bluetooth$|'s bluetooth$| bluetooth$"), ''),
      });
    }
    final went = RegExp(r"^i(?:'m| am)? ?(leave|leaving|left|get|gets|got|arrive|arrived|come|came|reach|reached|am|)(?: back)?(?: (?:to|at|in))?(?: (?:my|the))? (.+)$").firstMatch(w);
    if (went != null && went.group(1)!.isNotEmpty) {
      return one(StudioTriggerKind.place, {'when': went.group(1)!.startsWith('le') ? 'leave' : 'arrive', 'place': went.group(2)!});
    }
    return null;
  }

  /// "Run my lights workflow when I get home": puts that step into the saved workflow and turns its
  /// switch on. Says what will happen, or plainly what is missing.
  Future<String> attach(String workflow, String when) async {
    await load();
    final key = session.findSaved(workflow);
    if (key == null) return 'I have no saved workflow called $workflow.';
    final step = fromWords(when);
    if (step == null) {
      return 'I can start it at a time, or when you unlock, plug in, pocket, walk, arrive, leave, connect Bluetooth, it gets dark, or a sensor reading goes over or under a level. I did not recognize "$when".';
    }
    final fields = {...step.fields};
    if (step.kind == StudioTriggerKind.place) {
      final want = '${fields['place']}';
      final hit = (await placeNames()).where((n) => n.toLowerCase() == want).toList();
      if (hit.isEmpty) {
        return 'I do not know where $want is yet. When you are there, turn on Place and speed on the Sensors page, and say "this place is $want". Then ask me again.';
      }
      fields['place'] = hit.first;
    }
    if (!await setOn(step.kind, true)) {
      return 'Android did not give me the permission that needs, so I did not set it up.';
    }
    final again = session.savedTriggers().any((s) =>
        s.workflow == key && s.kind == step.kind && fields.entries.every((f) => s.text(f.key) == '${f.value}'));
    if (!again && !await session.addStepToSaved(key, step.kind.nodeType, fields)) {
      return 'The workflow $key is full, so I could not add an automatic start.';
    }
    // Set from the wake card, nothing here watches for it: the phone side of automatic starts is
    // her screen's. She says so instead of promising a start (review Dec 30, #14).
    if (!connected) {
      return 'I saved that: $key runs ${describe(step.kind, fields)}. Automatic starts are watched by Haley\'s screen, so it begins once Haley is open. Say "stop running $key automatically" to end it.';
    }
    return '$key will now run ${describe(step.kind, fields)} while Haley is running. Say "stop running $key automatically" to end it.';
  }

  /// Takes every automatic start out of a saved workflow. The switches stay as they are.
  Future<String> detach(String workflow) async {
    await load();
    final key = session.findSaved(workflow);
    if (key == null) return 'I have no saved workflow called $workflow.';
    final n = await session.removeSavedTriggers(key);
    return n == 0 ? '$key had no automatic start.' : '$key no longer starts by itself.';
  }

  static String describe(StudioTriggerKind k, Map<String, Object?> f) => switch (k) {
        StudioTriggerKind.schedule => 'at ${f['time']} ${f['days'] == 'every day' ? 'every day' : 'on ${f['days']}'}',
        StudioTriggerKind.unlock => 'when you unlock the phone',
        StudioTriggerKind.charging => 'when the phone is ${f['when']}',
        StudioTriggerKind.pocket => f['when'] == 'goes in' ? 'when the phone goes into a pocket' : 'when the phone comes out of a pocket',
        StudioTriggerKind.dark => 'when it ${f['when']}',
        StudioTriggerKind.walking => 'when you ${switch (f['when']) { 'stops' => 'stop walking', 'starts running' => 'start running', _ => 'start walking' }}',
        StudioTriggerKind.place => f['when'] == 'leave' ? 'when you leave ${f['place']}' : 'when you arrive at ${f['place']}',
        StudioTriggerKind.bluetooth => 'when ${'${f['device']}'.isEmpty ? 'a Bluetooth device' : f['device']} ${f['when']}',
        StudioTriggerKind.sensor => 'when ${(SensorCatalog.of('${f['stream']}')?.label ?? 'the reading').toLowerCase()} goes ${f['when']} '
            '${SensorQueries.withUnit((num.tryParse('${f['level']}') ?? 0).toDouble(), SensorCatalog.of('${f['stream']}')?.unit ?? '')}'
            '${(num.tryParse('${f['hold']}') ?? 0) > 0 ? ' for ${f['hold']} minutes' : ''}',
        _ => k.title.toLowerCase(),
      };

  /// Called by the app's wake callback with whatever was said after the wake word.
  Future<List<String>> wake([String words = '']) => _fire(StudioTriggerKind.wake, words, (s) {
        final phrase = s.text('phrase').toLowerCase();
        return phrase.isEmpty || words.toLowerCase().trim().startsWith(phrase);
      });

  /// Runs workflows whose At a time step matches this minute (called every 20 s).
  Future<List<String>> tick([DateTime? at]) {
    final now = at ?? _clock();
    final hhmm = '${now.hour.toString().padLeft(2, '0')}:${now.minute.toString().padLeft(2, '0')}';
    final minute = '${now.year}-${now.month}-${now.day} $hhmm';
    return _fire(StudioTriggerKind.schedule, hhmm, (s) {
      if (normalTime(s.text('time')) != hhmm) return false;
      final weekend = now.weekday >= DateTime.saturday;
      final days = s.text('days');
      if (days == 'weekdays' && weekend) return false;
      if (days == 'weekends' && !weekend) return false;
      if (_firedMinute[s.workflow] == minute) return false;
      _firedMinute[s.workflow] = minute;
      return true;
    }, gap: Duration.zero);
  }

  /// "8:5", "08:05", "8.05" -> "08:05"; null when it is not a time.
  static String? normalTime(String t) {
    final m = RegExp(r'^(\d{1,2})[:.](\d{1,2})$').firstMatch(t.trim());
    if (m == null) return null;
    final h = int.parse(m.group(1)!), mi = int.parse(m.group(2)!);
    if (h > 23 || mi > 59) return null;
    return '${h.toString().padLeft(2, '0')}:${mi.toString().padLeft(2, '0')}';
  }

  Future<List<String>> _fire(StudioTriggerKind kind, String input, bool Function(StudioTriggerStep) matches,
      {Duration gap = minGap, bool Function()? current}) async {
    if (!isOn(kind)) return const [];
    final started = <String>[];
    for (final s in session.savedTriggers()) {
      if (s.kind != kind || started.contains(s.workflow)) continue;
      final last = _lastRun[s.workflow];
      if (gap > Duration.zero && last != null && _clock().difference(last) < gap) continue;
      if (!matches(s)) continue;
      _lastRun[s.workflow] = _clock();
      started.add(s.workflow);
      final text = input.length > 700 ? input.substring(0, 700) : input;
      recent.insert(0, '${s.workflow}: ${kind.title.toLowerCase()}');
      if (recent.length > 20) recent.removeLast();
      unawaited(_begin(s, text, current).catchError((_) {}));
    }
    if (started.isNotEmpty) notifyListeners();
    return started;
  }
}
