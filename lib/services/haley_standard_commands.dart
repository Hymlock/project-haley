import 'package:flutter/foundation.dart' show debugPrint, visibleForTesting;
// The everyday commands people know from Google Assistant/Gemini, Siri,
// Alexa and Bixby that Jarvis/Haley did not already handle. Jarvis keeps its
// own (stop, louder, flashlight, screenshot, call, text, alarms, calendar,
// notes, to-do, weather, news, play music, open app, battery, time); this
// fills the gaps only.
//
// Reached as a HaleyIntercepts answerer (owner turns only). Offline unless
// marked: navigation needs the Online features switch. Sound modes and call
// answering need the owner's own Android grant (Do Not Disturb access, the
// answer-calls permission); Haley opens the page or Android's dialog and never
// grants anything herself. Android does not let apps switch Wi-Fi, Bluetooth,
// airplane mode or the hotspot, so those open Android's own panel.
import 'dart:async';
import '../models/task_step.dart';
import 'ai_service.dart' show JarvisIntent;
import 'app_launcher_service.dart';
import 'haley_memory.dart';
import 'haley_media_control.dart';
import 'haley_continuation.dart';
import 'haley_arrival.dart';
import 'haley_calendar.dart';
import 'haley_default_services.dart';
import 'dart:convert';
import 'dart:math';

import 'package:android_intent_plus/android_intent.dart';
import 'package:flutter/material.dart' show ThemeMode;
import 'package:flutter/services.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'haley_intercepts.dart' show HaleyTurnResult;
import 'haley_skill_book.dart';
import 'haley_owner_actions.dart';
import 'haley_screen_help.dart';
import 'jarvis_service.dart';
import 'jarvis_tools_service.dart';
import 'screen_automation_service.dart';
import 'settings_service.dart';
import 'system_control_service.dart';
import 'haley_internet_offer.dart';
import 'haley_name_match.dart';
import 'haley_heard.dart';
import 'haley_phone_night_light.dart';

import 'haley_place_reminders.dart';
import 'haley_setting_routes.dart' show SettingSet;
import 'haley_skill_phone.dart' show HaleySkillPhone;
import 'haley_shell.dart';
import 'haley_time_words.dart';
import 'haley_timers.dart';
import 'haley_undo.dart';
import 'haley_volume.dart';
import 'todo_service.dart';
import 'haley_polite.dart';
import 'haley_landing.dart';

/// An Android intent to start: action, optional data URI and extras.
final class IntentSpec {
  const IntentSpec(this.action, {this.data, this.extras = const {}, this.package, this.category});
  final String action;
  final String? data;
  /// An exact installed app (with [category] launcher: start that app).
  final String? package;
  final String? category;
  final Map<String, Object> extras;
}

/// The alarm Android rings next; [at] null when none is set, [mine] when Haley rings it.
typedef NextAlarm = ({DateTime? at, bool mine});

/// A new alarm as understood: its times settled ([at]) and as said ([raw]), weekly days, or a date.
typedef AlarmMeant = ({List<({int hour, int minute})> at, List<SaidTime> raw, List<int> days, DateTime? date, String? label, bool cannot, bool dayNamed});

typedef IntentLauncher = Future<bool> Function(IntentSpec spec);
typedef ClockIntentLauncher = Future<String> Function(IntentSpec spec);

/// A phone switch her shell can flip, and the setting that reads it back.
typedef PhoneSwitch = ({String command, String done, String fallback, String check, bool on, Set<String> onValues, Set<String> offValues});

/// What pressing the switches in the Clock app's own list came to; see HaleyClockRows.kt.
typedef ClockRows = ({String state, List<({int hour, int minute, String words})> rows});

class HaleyStandardCommands {
  HaleyStandardCommands({
    IntentLauncher? launch,
    HaleyTimers? timers,
    ClockIntentLauncher? clockLaunch,
    Future<NextAlarm?> Function()? nextAlarm,
    Future<String> Function(String want, String? label)? clockNote,
    Future<ClockRows> Function({required bool on, int? hour, int? minute, String? label, String? words})? alarmSwitch,
    Future<List<({String label, String package})>> Function({bool again})? clockChoice,
    MethodChannel? phone,
    FutureOr<String> Function()? lastReply,
    bool Function()? online,
    Future<bool> Function(String key)? screenKey,
    Future<bool> Function()? closeRecents,
    Future<bool> Function(bool on)? torch,
    Future<bool> Function(double v)? setBrightness,
    DateTime Function()? clock,
    Random? random,
    Future<String?> Function(String command)? shell,
    Future<Map<String, Object?>?> Function()? locate,
    Future<String?> Function(String appName)? findPackage,
    Future<String?> Function(IntentSpec spec)? defaultApp,
    Future<({int? id, String title, DateTime? begin, bool allDay, String? error})> Function(String name)? findEvent,
    HaleyCalendar? calendar,
  })  : _calendar = calendar ?? (launch == null && findEvent == null ? HaleyCalendar.instance : null),
        _findPackage = findPackage ?? _installedPackage,
        _defaultApp = defaultApp ?? (launch == null ? _androidDefaultApp : (_) async => null),
        _findEvent = findEvent ?? HaleyCalendar.instance.findEvent,
        _locate = locate ?? _phoneFix,
        _shell = shell ?? ((c) => HaleyShell.run(c)),
        _launch = launch ?? _androidLaunch,
        // Haley's own timers on the phone; a test with its own launcher keeps the Clock path unless it passes some.
        _own = timers ?? (launch == null ? HaleyTimers.instance : null),
        _nextAlarm = nextAlarm ?? (launch == null ? _androidNextAlarm : () async => null),
        _clockNote = clockNote ?? (launch == null ? _androidClockNote : (_, _) async => 'none'),
        _alarmSwitch = alarmSwitch ?? (launch == null ? _androidAlarmSwitch : ({required on, hour, minute, label, words}) async => (state: 'quiet', rows: const <({int hour, int minute, String words})>[])),
        _clockChoice = clockChoice ?? (launch == null ? _androidClockChoice : ({again = false}) async => const []),
        _clockLaunch = clockLaunch ?? (launch == null ? _androidClockLaunch : (s) async =>
            await launch(s) ? 'handedOff' : 'unavailable'),
        _phone = phone ?? const MethodChannel('haley/phone_commands'),
        _lastReply = lastReply ?? (() => HaleyOpenTurn.lastReply(by: HaleyOpenTurn.screen, own: JarvisService.instance.lastJarvisSpeech)),
        _online = online ?? (() => SettingsService.instance.onlineAllowed),
        _screenKey = screenKey ?? ScreenAutomationService.instance.pressKey,
        _closeRecents = closeRecents ?? ScreenAutomationService.instance.closeRecent,
        _torch = torch ?? JarvisToolsService.instance.setTorch,
        _setBrightness = setBrightness ?? SystemControlService.instance.setCheckedSystemBrightness,
        _clock = clock ?? DateTime.now,
        _random = random ?? Random();

  final IntentLauncher _launch;
  final HaleyTimers? _own;

  /// The app Android has set to handle [spec] without asking, as its package; null when Android
  /// would show its "open with" list (or nothing handles it).
  final Future<String?> Function(IntentSpec spec) _defaultApp;

  static Future<String?> _androidDefaultApp(IntentSpec s) async {
    try {
      final r = await AndroidIntent(action: s.action, data: s.data, category: s.category).getResolvedActivity();
      // With no default set, Android resolves to its own chooser (package "android").
      if (r == null || r.packageName == 'android' || r.activityName.contains('ResolverActivity')) return null;
      return r.packageName;
    } on Object {
      return null;
    }
  }

  /// Set by a route that knows whether the requested app verifiably started: 'done' when Android
  /// started the exact app it named, 'unknown' when it showed its list. Read once by [answer].
  String? _outcome;

  /// Opens the phone's own app for [s]: the default app by name when Android has one (then the
  /// start is confirmed: Android accepted starting that exact app, which the owner set as the bar
  /// for "opened" on Dec 9; it is not proof the app is on screen), otherwise Android's own list.
  Future<String> _openApp(IntentSpec s, String done) async {
    final pkg = await _defaultApp(s);
    if (pkg != null) {
      final ok = await _launch(IntentSpec(s.action, data: s.data, extras: s.extras, package: pkg, category: s.category));
      if (ok) {
        _outcome = 'done';
        return done;
      }
    }
    final ok = await _launch(s);
    if (ok) _outcome = 'unknown';
    return ok ? done : 'Android could not open that.';
  }

  /// The one installed app with this name, as its package; null when none or several match.
  final Future<String?> Function(String appName) _findPackage;
  final Future<({int? id, String title, DateTime? begin, bool allDay, String? error})> Function(String name) _findEvent;

  /// The calendar store itself; null in a test that stands in for the Calendar app.
  final HaleyCalendar? _calendar;

  /// "Move my dentist appointment", "cancel the team meeting", "delete the event called dentist".
  static final _eventChange = RegExp(
      r'^(move|reschedule|change|cancel|delete|remove) (?:my |the )?(?:(?:event|appointment|meeting) (?:called |named )?(.+?)|(.+?) (?:event|appointment|meeting))(?: (on|for|to) (.+))?$');
  /// "Delete lunch from my calendar", "move lunch on my calendar to 5 pm".
  static final _calendarChange = RegExp(
      r'^(move|reschedule|change|cancel|delete|remove|take) (?:my |the )?(.+?) (?:from|on|in|off)(?: of)? (?:my |the )?calendar(?: (on|for|to) (.+))?$');

  /// The day and the time in "friday at 3", "tomorrow", "5 pm", "december 20th 10 am".
  ({DateTime? day, int? time}) _dayAndTime(String words) {
    const clock = r'\d{1,2}(?::\d{2})? ?[ap]\.? ?m\.?|noon|midnight';
    var w = words.trim();
    if (!RegExp(r'\b(?:at|from) ').hasMatch(w)) {
      w = RegExp('\\b(?:$clock)').hasMatch(w)
          ? w.replaceFirstMapped(RegExp('\\b($clock)'), (m) => 'at ${m[1]}')
          : w.replaceFirstMapped(RegExp(r'^(\d{1,2}(?::\d{2})?)$'), (m) => 'at ${m[1]}');
    }
    final e = calendarEvent('add an event $w', _clock());
    if (e == null) return (day: null, time: null);
    final named = RegExp('\\b(?:today|tonight|tomorrow|${_weekdays.join('|')}|${_months.join('|')})\\b').hasMatch(w);
    return (day: named ? DateTime(e.start.year, e.start.month, e.start.day) : null, time: e.allDay ? null : e.start.hour * 60 + e.start.minute);
  }

  static Future<String?> _installedPackage(String name) async =>
      (await AppLauncherService.instance.findApp(name))?.packageName;

  /// Haley's shell route (off until the owner turns it on): null when nothing ran.
  final Future<String?> Function(String command) _shell;

  /// A phone switch read by the app itself (HaleyDeviceFacts.setting): the shell's own read is
  /// refused on phones where the shell runs as the app. Null when the app cannot read it.
  static Future<String?> Function(String check) nativeSetting = (check) async {
    try {
      return (await const MethodChannel('com.local.haley/device_facts').invokeMethod<String>('setting', check))?.trim();
    } on Object {
      return null;
    }
  };
  final ClockIntentLauncher _clockLaunch;
  static const _clockChannel = MethodChannel('haley/clock_commands');

  /// The alarm Android will ring next, whichever app set it; null when Android could not be asked.
  final Future<NextAlarm?> Function() _nextAlarm;
  static Future<NextAlarm?> _androidNextAlarm() async {
    final r = await _quiet(() => _clockChannel.invokeMapMethod<String, Object?>('nextAlarm'));
    final at = r?['at'];
    return at is! int ? null : (at: at == 0 ? null : DateTime.fromMillisecondsSinceEpoch(at), mine: r?['mine'] == true);
  }

  /// Presses a button on the Clock app's own timer notification ('cancel', 'pause', 'resume'), or
  /// only looks ('look'). Answers 'done' or 'here'; otherwise 'none' seen, 'several' timers in one
  /// notice, 'failed', or 'off' without notification access.
  final Future<String> Function(String want, String? label) _clockNote;
  static Future<String> _androidClockNote(String want, String? label) async =>
      await _quiet(() => _clockChannel.invokeMethod<String>('timerNote', {'want': want, 'label': label})) ?? 'off';

  final Future<ClockRows> Function({required bool on, int? hour, int? minute, String? label, String? words}) _alarmSwitch;
  static Future<ClockRows> _androidAlarmSwitch({required bool on, int? hour, int? minute, String? label, String? words}) async {
    final r = await _quiet(() => _clockChannel.invokeMapMethod<String, Object?>('alarmSwitch', {'on': on, 'hour': hour, 'minute': minute, 'label': label, 'words': words}));
    return (state: '${r?['state'] ?? 'noScreen'}', rows: [
      for (final x in r?['rows'] as List? ?? const [])
        if (x is Map) (hour: x['hour'] as int, minute: x['minute'] as int, words: '${x['words']}'),
    ]);
  }

  /// The Clock apps to choose from when nothing tells which is the owner's, or [again] when they ask to change it.
  final Future<List<({String label, String package})>> Function({bool again}) _clockChoice;
  static Future<List<({String label, String package})>> _androidClockChoice({bool again = false}) async => [
        for (final x in await _quiet(() => _clockChannel.invokeListMethod<Object?>('clockChoice', again)) ?? const [])
          if (x is Map) (label: '${x['label']}', package: '${x['package']}'),
      ];

  static final _changeClock = RegExp(r'^(?:use|switch(?: to)?|change(?: to)?|pick|choose) (?:which |my |the |a )?(?:other |another |different |right )?'
      r'(?:(?:googles?|samsungs?|phones?(?: own)?) )?clock(?: app)?(?: (?:to use|you use|haley uses))?(?: for (?:my |the |all (?:my )?)?(?:alarms?|timers?)(?: and (?:alarms?|timers?))?)?$');

  /// Asked once and kept; [then] goes on with what was asked for. Null when nothing needs asking.
  Future<String?> _whichClock(Future<String> Function() then, {bool again = false}) async {
    final all = await _clockChoice(again: again);
    if (all.length < 2) return null;
    final labels = HaleyNameMatch.unique([for (final a in all) a.label]);
    Future<String?> use(String? pkg) => _quiet(() => _clockChannel.invokeMethod<String>('clockUse', pkg));
    final ask = HaleyNameMatch.instance.ask('clock', 'clock', labels, (pick) async {
      final before = await use(all[labels.indexOf(pick)].package);
      if (again) {
        HaleyUndo.instance.did(() async {
          await use(before);
          return const Undone.done('I am using the clock from before again.');
        });
      }
      return then();
    }, keep: false);
    return 'Which clock has your alarms? $ask';
  }

  /// The Clock app requests go to now: an undo is for the one the change was made in.
  static Future<String?> _clockNow() => _quiet(() => _clockChannel.invokeMethod<String>('clockPackage'));

  static Future<T?> _quiet<T>(Future<T?> Function() f) async {
    try {
      return await f();
    } on Object {
      return null;
    }
  }
  final MethodChannel _phone;
  final FutureOr<String> Function() _lastReply;
  Future<String> previousReply() async => _lastReply();
  final bool Function() _online;
  final Future<bool> Function(String key) _screenKey;
  final Future<bool> Function() _closeRecents;
  final Future<bool> Function(bool on) _torch;

  static final _home = TaskStep.homeWords;

  /// Android's own way home, which needs no permission.
  Future<String> _goHome() async =>
      await _launch(const IntentSpec('android.intent.action.MAIN', category: 'android.intent.category.HOME'))
          ? 'Here is your home screen.' : await _key('home', 'Here is your home screen.');

  /// The legacy presenter and both normal request surfaces share this operation.
  /// Only the owner's exact words select a direction; a model label never does.
  static Future<({bool on, bool applied, String spoken})?> switchTorch(
    String words, {
    Future<bool> Function(bool on)? set,
  }) async {
    final on = JarvisIntent.torchWanted(words);
    if (on == null) return null;
    final applied = await (set ?? JarvisToolsService.instance.setTorch)(on);
    return (
      on: on,
      applied: applied,
      spoken: !applied
          ? 'I could not reach the flashlight on this phone.'
          : on ? 'Flashlight on.' : 'Flashlight off.',
    );
  }

  /// One location fix from the phone ({status, lat, lon, accuracy}); never asks for the grant.
  final Future<Map<String, Object?>?> Function() _locate;
  static Future<Map<String, Object?>?> _phoneFix() =>
      const MethodChannel('com.local.haley/location').invokeMapMethod<String, Object?>('fix');

  final Future<bool> Function(double v) _setBrightness;
  final DateTime Function() _clock;
  final Random _random;

  /// Starts an Android intent (also used by HaleyInternetOffer for the internet panel).
  static Future<bool> androidLaunch(IntentSpec s) => _androidLaunch(s);

  @visibleForTesting
  static IntentLauncher? intentLaunchForTest;

  static Future<bool> _androidLaunch(IntentSpec s) async {
    final substitute = intentLaunchForTest;
    if (substitute != null) return substitute(s);
    try {
      // Every Clock request goes to the one Clock app Haley keeps to (HaleyClockCommands): with
      // two Clock apps Android's chooser would come up, and nobody answers it by voice.
      var package = s.package;
      final clock = RegExp(r'\.(?:SET|SHOW|DISMISS|SNOOZE)_(?:ALARM|ALARMS|TIMER|TIMERS)$').hasMatch(s.action);
      if (clock && package == null) {
        try {
          package = await _clockChannel.invokeMethod<String>('clockPackage', s.action);
        } on Object {
          package = null;
        }
      }
      final intent = AndroidIntent(action: s.action, data: s.data, package: package, category: s.category,
          arguments: s.extras.isEmpty ? null : s.extras);
      // Only a Clock app that takes the request counts: without one Android shows "No apps
      // can perform this action", and saying "Timer set" then would be untrue. (The manifest
      // lists these actions, so the check sees the Clock app.)
      if (RegExp(r'\.(?:SET|SHOW|DISMISS|SNOOZE)_(?:ALARM|ALARMS|TIMER|TIMERS)$').hasMatch(s.action) &&
          await intent.canResolveActivity() != true) {
        return false;
      }
      Future<bool> start() async {
        await intent.launch();
        return true;
      }

      // Setting, dismissing or snoozing in the Clock app shows no screen of its own.
      if (RegExp(r'\.(?:SET|DISMISS|SNOOZE)_(?:ALARM|TIMER)$').hasMatch(s.action)) return await start();
      return await HaleyArrival.open(start, package: package);
    } on Object {
      return false;
    }
  }

  static Future<String> _androidClockLaunch(IntentSpec s) async {
    // A list that opens is a screen like any other; only setting goes to the Clock app unseen.
    if (s.action != 'android.intent.action.SET_ALARM') return await _androidLaunch(s) ? 'handedOff' : 'unavailable';
    try {
      return await _clockChannel.invokeMethod<String>('setAlarm', s.extras) ?? 'unavailable';
    } on PlatformException {
      return 'unavailable';
    } on MissingPluginException {
      return 'unavailable';
    }
  }

  // ---- recognising ---------------------------------------------------------

  static String _clean(String t) => t
      .toLowerCase()
      .replaceAll(RegExp(r"[’']"), '')
      .replaceAll(RegExp(r'[?!.,]+$'), '')
      .replaceFirst(RegExp(r'^(?:hey\s+)?haley[\s,]+'), '')
      .replaceFirst(RegExp(r'^(?:(?:um+|uh+|er+|so|okay|ok|and|then|also)[\s,]+)+'), '')
      .replaceFirst(HaleyPolite.opener, '').replaceFirst(HaleyPolite.closer, '')
      // Speech often writes the past tense or splits a word: "turned of the flash light".
      .replaceFirst(RegExp(r'^turned\b'), 'turn')
      .replaceFirst(RegExp(r'^turn of\b'), 'turn off')
      .replaceAll('flash light', 'flashlight')
      .replaceAll(RegExp(r'\s+'), ' ')
      .trim()
      // Softeners change nothing ("turn the brightness down a bit"), and a complaint is the
      // request ("it's too bright" asks for dimmer): owner's phone, Dec 10.
      .replaceFirst(RegExp(r' (?:just )?(?:a (?:little|tiny|wee)(?: bit)?|a bit|a tad|a touch|a notch|slightly|some|somewhat|for me|please)$'), '')
      .replaceFirstMapped(RegExp(r'^turn (?:the |my )?((?:screen )?brightness|volume|sound|music) (up|down)$'), (m) => 'turn ${m[2]} the ${m[1]}')
      .replaceFirstMapped(RegExp(r'^(?:its|it is|this is|that is|thats|the (?:screen|phone|display|music|volume|sound) is) (?:way |much |far |a bit |a little )?too (bright|dark|dim|loud|quiet|soft)$'),
          (m) => switch (m[1]) { 'bright' => 'make the screen dimmer', 'dark' || 'dim' => 'make the screen brighter', 'loud' => 'quieter', _ => 'louder' });

  static final _numberWords = {
    'a': 1, 'an': 1, 'couple': 2, 'couple of': 2, 'one': 1, 'two': 2, 'three': 3, 'four': 4, 'five': 5, 'six': 6, 'seven': 7, 'eight': 8,
    'nine': 9, 'ten': 10, 'eleven': 11, 'twelve': 12, 'thirteen': 13, 'fourteen': 14, 'fifteen': 15,
    'sixteen': 16, 'seventeen': 17, 'eighteen': 18, 'nineteen': 19, 'twenty': 20, 'seventy': 70, 'eighty': 80, 'thirty': 30,
    'forty': 40, 'forty five': 45, 'fifty': 50, 'sixty': 60, 'ninety': 90, 'half an': 0.5, 'half a': 0.5,
  };

  /// "Seven times eight" as "7 times 8": spoken sums arrive in words (owner's phone, Dec 12, where
  /// only the digits were worked out). For sums, percentages and conversions only.
  static String figures(String t) {
    const unit = r'(?:zero|one|two|three|four|five|six|seven|eight|nine)';
    const teen = r'(?:ten|eleven|twelve|thirteen|fourteen|fifteen|sixteen|seventeen|eighteen|nineteen)';
    const ten = r'(?:twenty|thirty|forty|fifty|sixty|seventy|eighty|ninety)';
    const small = '(?:$ten(?:[ -]$unit)?|$teen|$unit)';
    const hundreds = '(?:(?:an? |$unit |$teen )?hundred(?: (?:and )?$small)?|$small)';
    const whole = '(?:(?:an? )?thousand(?: (?:and )?$hundreds)?|$hundreds(?: thousand(?: (?:and )?$hundreds)?)?)';
    return t.replaceAllMapped(RegExp('\\b(negative )?($whole)(?: point ($unit(?: $unit)*))?\\b'), (m) {
      var total = 0.0, part = 0.0;
      for (final w in m[2]!.split(RegExp(r'[ -]'))) {
        if (w == 'and') continue;
        if (w == 'thousand') {
          total += (part == 0 ? 1 : part) * 1000;
          part = 0;
        } else if (w == 'hundred') {
          part = (part == 0 ? 1 : part) * 100;
        } else if (w != 'a' && w != 'an') {
          part += w == 'zero' ? 0 : _numberWords[w]!;
        }
      }
      final tail = m[3] == null ? '' : '.${m[3]!.split(' ').map((w) => w == 'zero' ? 0 : _numberWords[w]!.toInt()).join()}';
      return '${m[1] == null ? '' : '-'}${(total + part).toInt()}$tail';
    }).replaceAllMapped(RegExp(r'(^|whats |is |calculate |compute |plus |minus |times |by |over )minus (?=\d)'), (m) => '${m[1]}-');
  }

  static double? _num(String s) {
    final t = s.trim();
    final one = double.tryParse(t) ?? _numberWords[t]?.toDouble();
    if (one != null) return one;
    // "Twenty five", "thirty-two".
    final two = t.split(RegExp(r'[ -]'));
    if (two.length != 2) return null;
    final tens = _numberWords[two[0]], ones = _numberWords[two[1]];
    return tens != null && ones != null && tens >= 20 && tens % 10 == 0 && ones >= 1 && ones <= 9 && two[1].length > 2 ? (tens + ones).toDouble() : null;
  }

  /// Whether this turn is one of the gap commands (fast, no side effects).
  /// A volume or the sound mode, and nothing else: Android does it on the lock screen too.
  static bool soundOnly(String text) {
    return volumeAsk(text) != null || soundMode(_clean(text)) != null || quietAsk(_clean(text)) != null;
  }

  /// Wi-Fi or Bluetooth on or off: also with the phone locked (owner, Dec 13).
  static PhoneSwitch? radio(String text) {
    final s = switchFor(_clean(text));
    return s != null && (s.done.startsWith('Wi-Fi') || s.done.startsWith('Bluetooth')) ? s : null;
  }

  static VolumeAsk? volumeAsk(String text) => HaleyVolume.parse(figures(_clean(text)));

  /// "Do not disturb until 7 AM", "silence my phone for two hours": the mode, and its end as said.
  static ({String mode, String end})? quietAsk(String t) {
    final m = RegExp(r'^(.+?) ((?:until|till|til|for) .+)$').firstMatch(t);
    final mode = m == null ? null : soundMode(m[1]!);
    return const {'vibrate', 'silent', 'dnd_on'}.contains(mode) ? (mode: mode!, end: m![2]!) : null;
  }

  static String? soundMode(String t) => switch (t) {
    _ when RegExp(r'^(?:put (?:the |my )?phone on |turn on |switch to )?vibrate(?: mode)?$|^vibrate only$').hasMatch(t) => 'vibrate',
    _ when RegExp(r'^silence (?:the |my )?phone$|^(?:turn on |switch to |put the phone on )?silent mode$').hasMatch(t) => 'silent',
    _ when RegExp(r'^(?:turn on |switch on |enable )?do not disturb(?: on)?$|^dnd on$|^(?:mute|silence|pause|stop) (?:all )?(?:my |the )?notifications$').hasMatch(t) => 'dnd_on',
    _ when RegExp(r'^(?:turn off |switch off |disable )do not disturb$|^do not disturb off$').hasMatch(t) => 'dnd_off',
    _ when RegExp(r'^(?:turn (?:the )?ringer (?:back )?on|ring mode|sound mode|unsilence (?:the |my )?phone|turn off (?:vibrate|silent mode))$').hasMatch(t) => 'normal',
    _ => null,
  };

  static HaleyPlaceReminders? placeRemindersForTest;

  static const placeReminderActiveKey = #placeReminderActive;

  static Future<HaleyTurnResult> answerPlaceReminder(String words) async {
    final gate = Zone.current[placeReminderActiveKey];
    final answer = await (placeRemindersForTest ?? HaleyPlaceReminders.instance)
        .answer(words, active: gate is bool Function() ? gate : null);
    return HaleyTurnResult(answer, result: const {'privateRead': true});
  }

  bool wants(String text) => HaleyScreenHelp.wants(text) ||
      HaleyPlaceReminders.wants(text) || HaleyHeard.literalWebAddress(text) != null ||
      _route(_clean(text)) != null;

  Future<HaleyTurnResult?> answer(String text) async {
    if (HaleyScreenHelp.wants(text)) return HaleyScreenHelp.answer(text);
    if (HaleyPlaceReminders.wants(text)) return answerPlaceReminder(text);
    final t = _clean(text);
    final literal = HaleyHeard.literalWebAddress(text);
    final r = literal == null ? _route(t) : () => _openBrowserAddress(literal);
    if (r == null) return null;
    _outcome = null;
    final spoken = await r();
    final outcome = _outcome;
    _outcome = null;
    return spoken == null ? null : HaleyTurnResult(spoken, result: outcome == null ? null : {'outcome': outcome});
  }

  /// Words that carry no meaning of their own in a timer or alarm request, with what the recogniser
  /// writes for them: "Set it one minute timer" was refused over "it" (phone, Dec 12). '§' stands
  /// where a time, a day or a length was taken out.
  static const _smallWords = {
    'set', 'start', 'make', 'create', 'begin', 'run', 'get', 'give', 'do', 'put', 'need', 'want', 'wanna', 'would', 'like', 'could', 'can',
    'you', 'i', 'id', 'ill', 'me', 'my', 'us', 'a', 'an', 'the', 'it', 'its', 'this', 'that', 'at', 'up', 'on', 'in', 'for', '4', 'to', '2', 'too', 'of', 'with',
    'and', 'new', 'another', 'one', '1', 'more', 'quick', 'just', 'now', 'please', 'haley', 'hayley', 'hailey', 'hey', 'lets', 'said', 'sit', 'sat', 'say', 'go', 'ahead',
    'off', 'add', 'setup', 'have', 'by', 'around', 'about', 'sharp', 'exactly', 'from', 'right', 'thanks', 'thank', 'once', 'only', 'be', 'timer', 'timers',
    'repeating', 'recurring', 'schedule', 'ring', 'ringing', 'buzz', 'wake', 'waking', 'wakeup', 'call', 'clock', 'phone', 'phones', 'starting', 'time', 'sometime',
    'early', 'then', 'also', 'okay', 'ok', 'um', 'uh', 'will', 'should', 'length', 'long', 'lasting', 'count', 'down', 'till', 'until', 'alarm', 'alarms', '§',
  };
  static bool _small(String words) => words.split(' ').every((w) => w.isEmpty || _smallWords.contains(w));

  static final _question = RegExp(
      r'^(?:what|whats|when|whens|which|how|hows|why|who|where|wheres|is|are|am|was|were|does|did|has|had|if|tell|ask|show|list|check|open|do i|do you|do we|have i|have you|'
      r'(?:will|would|could|can|should) (?:my|the|it|that|this|there|i))\b');
  static final _otherDeed = RegExp(
      r'\b(?:dont|do not|doesnt|didnt|never|not|no|cancel|stop|pause|resume|unpause|restart|reset|delete|dismiss|end|clear|kill|silence|extend|remove|subtract|'
      r'disable|change|move|snooze|turn|shut|switch|push|put off|set off|tell|if|when|after|camera|photo|picture|selfie|video)\b');

  /// A question, a refusal, or something else done with the [noun]: never a new one.
  static bool _notNew(String t, RegExp noun) {
    final at = noun.firstMatch(t);
    return at == null || _question.hasMatch(t) || _otherDeed.hasMatch(t.substring(0, at.start));
  }

  /// What a timer or alarm is for, once its time is out of the sentence. Null when words are left
  /// that fit neither, so the sentence meant something else. Empty when it is for nothing said.
  static String? _forWhat(String rest, String noun) {
    final t = rest.replaceAll(RegExp(r'\s+'), ' ').trim();
    String tidy(String x) => x.replaceFirst(RegExp(r'(?: (?:for|at|in|to|of|on|by|from|around|starting))* ?§.*$'), '')
        .replaceFirst(RegExp(r' (?:please|thanks|thank you)$'), '').trim();
    // Two requests in one are not one with a name.
    if (RegExp(r'\b(?:timers?|alarms?)\b').allMatches(t).length > 1) return null;
    for (final m in RegExp(r'\b(?:called|named|labell?ed|titled|marked|saying|that says|with the (?:label|name)) (.+)$').allMatches(t)) {
      if (_small(t.substring(0, m.start).trim())) return tidy(m[1]!);
    }
    if (_small(t)) return '';
    for (final m in RegExp(r'\b(?:for|to|so i can|so i)(?= )').allMatches(t)) {
      final what = tidy(t.substring(m.end + 1));
      if (what.isNotEmpty && !_small(what) && _small(t.substring(0, m.start).trim())) return what;
    }
    // "Set a ten minute pasta timer", "my gym alarm for 6".
    final m = RegExp('^(.*?)\\b$noun\\b(.*)\$').firstMatch(t);
    if (m != null && _small(m[2]!.trim())) {
      final words = m[1]!.trim().split(' ');
      final what = words.skipWhile(_smallWords.contains).toList();
      if (what.isNotEmpty && what.length <= 3 && !what.any(_smallWords.contains)) return what.join(' ');
    }
    return null;
  }

  /// "An alarm for 6 am and a timer for ten minutes", "a five minute timer and a twelve minute
  /// timer": each is done, or the sentence is left whole.
  Future<String?> Function()? _clockPair(String t) {
    if (RegExp(r'\b(?:timers?|alarms?)\b').allMatches(t).length < 2) return null;
    for (final m in RegExp(r',? (?:and|then|plus)(?: then| also)? ').allMatches(t)) {
      final first = t.substring(0, m.start), second = t.substring(m.end);
      bool one(String x) => timerMeant(x, _clock()) != null || alarmMeant(x, _clock()) != null;
      if (!one(first) || !(one(second) || _clockPair(second) != null)) continue;
      return () async => '${await _route(first)!()} ${await _route(second)!()}';
    }
    return null;
  }

  /// "Two timers for 5 and 10 minutes": the seconds of each, or null when it is not several.
  static List<int>? timersMeant(String said) {
    final t = HaleyTimeWords.plain(said);
    final m = RegExp(r'^(?:set|start|make|create|give me|i need)?(?: me)? ?(?:an? |\d |some |the )?timers? (?:for |of )?(\d{1,3}(?: \d{1,3})* and \d{1,3}) (hours?|minutes?|mins?|seconds?|secs?)$').firstMatch(t);
    if (m == null) return null;
    final each = m[2]!.startsWith('h') ? 3600 : m[2]!.startsWith('m') ? 60 : 1;
    final all = [for (final n in RegExp(r'\d+').allMatches(m[1]!)) int.parse(n[0]!) * each];
    return all.any((s) => s <= 0) || all.length > 5 ? null : all;
  }

  static final _timerWord = RegExp(r'\b(?:timers?|timmer|time her|count ?down)\b');

  /// A timer by what was meant: "timer", a length of time, and nothing else but small words and
  /// perhaps what it is for. [now] lets "a timer until 3:30" be counted too.
  static ({int secs, String? label})? timerMeant(String said, [DateTime? now]) {
    var t = HaleyTimeWords.plain(said).replaceFirst(_timerWord, 'timer');
    if (_notNew(t, RegExp(r'\btimer\b'))) return null;
    int secs;
    final l = HaleyTimeWords.length(t);
    final bare = l != null ? null : RegExp(r'\btimer (?:for |of |to |at )?(\d{1,3})$|\b(\d{1,3}) timer$').firstMatch(t);
    if (l != null) {
      secs = l.secs;
      t = t.replaceRange(l.start, l.end, '§').replaceFirst(RegExp(r'§ from(?: right)?(?: now)?\b'), '§');
      // Time added to one already running.
      if (RegExp(r'§ (?:more |extra )?(?:to|on|onto) (?:the |my |that )?(?:[a-z]+ )?timer\b').hasMatch(t)) return null;
    } else if (bare != null) {
      // "A timer for 10" is minutes.
      secs = int.parse(bare[1] ?? bare[2]!) * 60;
      t = t.replaceFirst(RegExp(r'\b\d{1,3}(?=$| timer$)'), '§');
    } else {
      if (now == null) return null;
      final w = HaleyTimeWords.read(t, now);
      if (w.times.length != 1 || w.days.isNotEmpty || w.date != null) return null;
      final x = w.times.single, sure = x.marked || w.part != null;
      if (!sure && !RegExp(r'\b(?:till|until)\b').hasMatch(t)) return null;
      int until(int hour) => _nextAt(hour, x.minute, now).difference(now).inSeconds;
      secs = sure ? until(HaleyTimeWords.settle(x, w, now).hour) : min(until(x.hour % 12), until(x.hour % 12 + 12));
      t = w.rest;
    }
    final what = secs <= 0 ? null : _forWhat(t, 'timer');
    return what == null ? null : (secs: secs, label: what.isEmpty ? null : what);
  }

  static final _daysUntil = RegExp(r'^(?:how many (?:days|sleeps)|how long) (?:until|till|to|before|is it (?:until|till|to)) (.+)$');
  static final _timeUntil = RegExp(r'^how (?:long|much (?:more )?time|many (?:more )?(?:hours|hrs|minutes|mins|seconds|hours and minutes))(?: is it| is there| is left| are there| are left| do i have| have i got| do we have| left| more)* (?:until|till|til|to|before) (.+)$');

  /// "How long until 5 pm", "how many minutes till half past six": counted from the clock here.
  /// Null when anything but a time (and perhaps a day) is asked about.
  static String? timeUntil(String t, DateTime now) {
    final m = _timeUntil.firstMatch(t.replaceAll(RegExp(r"[’']"), ''));
    if (m == null) return null;
    final w = HaleyTimeWords.read(HaleyTimeWords.plain(m[1]!), now);
    if (w.times.length != 1 || w.days.isNotEmpty || w.rest.replaceAll(RegExp(r'\b(?:at|on|in|the|its|it|is|this|a|today|tonight)\b|§'), '').trim().isNotEmpty) return null;
    final x = w.times.single;
    DateTime end;
    if (w.date != null) {
      final s = HaleyTimeWords.settle(x, w, now);
      end = DateTime(w.date!.year, w.date!.month, w.date!.day, s.hour, s.minute);
      if (!end.isAfter(now)) return '${clockTime(s.hour, s.minute)} has already passed today.';
    } else if (x.marked || w.part != null) {
      final s = HaleyTimeWords.settle(x, w, now);
      end = _nextAt(s.hour, s.minute, now);
    } else {
      final am = _nextAt(x.hour % 12, x.minute, now), pm = _nextAt(x.hour % 12 + 12, x.minute, now);
      end = am.isBefore(pm) ? am : pm;
    }
    // Whole minutes, the way a clock face reads; under a minute in seconds.
    final left = end.difference(now).inSeconds;
    final said = _duration(left < 60 ? left : (left + 59) ~/ 60 * 60);
    final day = DateTime(end.year, end.month, end.day).difference(DateTime(now.year, now.month, now.day)).inHours;
    return '$said until ${clockTime(end.hour, end.minute)}${day > 12 && day < 36 ? ' tomorrow' : day >= 36 ? ' on ${_months[end.month - 1][0].toUpperCase()}${_months[end.month - 1].substring(1)} ${end.day}' : ''}.';
  }

  static final _percentOf = RegExp(r'^(?:whats|what is|calculate)? ?(\d+(?:\.\d+)?) ?(?:%|percent) of (\d+(?:\.\d+)?)$');
  static final _arith = RegExp(r'^(?:whats|what is|calculate|compute)? ?(-?\d+(?:\.\d+)?) ?(plus|\+|minus|-|times|x|\*|multiplied by|divided by|over|/) ?(-?\d+(?:\.\d+)?)(?: equals?)?$');
  /// "How many ounces in a pound", "how many feet are there in a mile": one of the second, in the first.
  static String _unitQuestion(String t) {
    final m = RegExp(r'^how many ([a-z]+) (?:are |is )?(?:there )?in (?:a|an|one) ([a-z]+)$').firstMatch(t);
    return m == null ? t : '1 ${m[2]} in ${m[1]}';
  }

  static final _convert = RegExp(r'^(?:convert |how many |whats |what is )?(\d+(?:\.\d+)?) ?([a-z°]+(?: [a-z]+)?) (?:in|to|into|is how many|in to) ([a-z°]+(?: [a-z]+)?)$');
  static final _spell = RegExp(r'^(?:how do you spell|spell) ([a-z\-]{2,30})$');
  static final _navigate = RegExp(r'^(?:navigate|directions|get directions|take me|drive|route me) (?:to|home to)? ?(.{2,80})$');
  static final _brightTo = RegExp(r'^(?:set |turn |put |change )?(?:the )?(?:screen )?brightness (?:(?:to|at) )?(\d{1,3}) ?(?:%|percent)?$|^(\d{1,3}) ?(?:%|percent) brightness$');
  static final _brightWord = RegExp(r'^(?:set |turn |put |change |bring )?(?:the |my )?(?:screen )?brightness (?:(?:up|down|all the way) )*(?:to |at )?(?:the )?(full|max|maximum|highest|half|halfway|medium|middle|low|lowest|min|minimum|up|down)$|^(half|low|medium) brightness$');
  static final _dim = RegExp(r'^(?:dim|darken) (?:the |my )?(?:screen|display|phone)$|^(?:make )?(?:the |my )?(?:screen|display|phone) (?:dimmer|darker)$|^(?:lowest|minimum|min) brightness$|^(?:turn down|lower|decrease|reduce) (?:the |my )?(?:screen )?brightness$');
  // "Make the screen brighter": a set bright level (there is no reading of the current one).
  static final _brighter = RegExp(r'^(?:make )?(?:the |my )?(?:screen|display|phone) brighter$|^(?:turn up|raise|increase) (?:the |my )?(?:screen )?brightness$');
  static final _bright = RegExp(r'^(?:brighten|light up) (?:the |my )?(?:screen|display|phone)$|^(?:full|max|maximum) brightness$');
  // Where I parked (Stage 5 location): the phone's fix kept on the phone, said back as distance and
  // direction from here; walking directions open with online features on.
  static final _parkSave = RegExp(
      r'^(?:i (?:just )?parked(?: the car| my car)?(?: here| over here)?|(?:remember|save|mark|note) (?:where i (?:just )?parked|(?:my |the )?(?:parking (?:spot|space|place)|car(?: location)?|car park spot))(?: here)?|(?:my |the )?car is parked here|this is where i parked)$');
  static final _parkWhere = RegExp(
      r'^(?:where (?:did i park|have i parked|is my car|is the car|was i parked|i parked)(?: again)?|wheres my car|find my car|how far (?:away )?is my car|(?:take me|lead me|walk me|get me) (?:back )?to (?:my|the) car|(?:directions|navigate|navigation|walking directions) (?:back )?to (?:my|the) (?:car|parking spot))$');
  static final _parkForget = RegExp(r'^(?:forget|clear|delete) (?:where i parked|my parking (?:spot|space)|the parking spot)|^i found my car$');
  static const _parkKey = 'haley_parked_v1';
  /// "I parked on level 3", "remember I parked at spot 42": kept with the place, word for word.
  static final _parkNote = RegExp(r'^(?:(?:please )?(?:remember|note|save) (?:that )?)?i(?:ve| have)?(?: just)? parked(?: the car| my car)? ((?:on|in|at|by|near|under|behind|next to|outside|across from) .{2,80})$');

  /// About the parked car, so not a fact for her memory.
  static bool parks(String said) {
    final t = said.toLowerCase().replaceAll(RegExp(r"[’'.!?]"), '').trim();
    return _parkSave.hasMatch(t) || _parkNote.hasMatch(t);
  }

  static final _whereAmI = RegExp(r'^(?:where am i(?: right now)?|whats my (?:location|current location)|what is my (?:current )?location|where are we)$');
  // Haley cannot read the call log (that permission waits for the owner's yes): the phone's
  // own call history is opened instead, and nothing about calls is made up.
  static final _callLog = RegExp(r'^(?:who (?:called|rang|has called|just called) me(?: today| last| recently)?|(?:did i|have i) (?:miss(?:ed)?|get) any (?:calls|phone calls)(?: today)?|(?:show|open|check) (?:me )?(?:my )?(?:call log|call history|recent calls|missed calls)|(?:any |my )?missed calls)$');
  static final _blockNumber = RegExp(r'^block (?:this|that|the last) (?:number|caller|call)$');
  static final _youtubeSearch = RegExp(r'^(?:open |go to )?youtube and search (?:for )?(.{1,120})$|^search (?:on )?youtube for (.{1,120})$');
  static final _browserSearch = RegExp(r'^(?:open|go to|launch) (?:chrome|google chrome|the browser|my browser|firefox|google|the internet) and (?:search|look up|google)(?: for)? (.{1,120})$');
  static final _findPhone = RegExp(r'^(?:find|locate|ring|where is|wheres) (?:my |the )?(?:phone|other phone|tablet|device)$|^help me find my phone$');

  Future<String?> Function()? _route(String t) {
    if (t.contains('sleep timer')) {
      final media = HaleyMediaControl.parse(t)?.action;
      if (media == 'sleep_set' || media == 'sleep_cancel') return null;
    }
    if (t.isEmpty || t.length > 160) return null;
    // Talk.
    if (RegExp(r'^(?:repeat (?:that|it|yourself|the last thing)|say (?:that|it) again|what did you (?:just )?say|come again|pardon)$').hasMatch(t)) {
      return () async {
        final last = (await _lastReply()).trim();
        return last.isEmpty ? 'I have not said anything yet.' : last;
      };
    }
    if (RegExp(r'^(?:what can you do|what are you able to do|help|what can i (?:say|ask you)|what commands do you know)$').hasMatch(t)) {
      return () async => help();
    }
    // "Do you have the ability to make pictures?" is answered from the skill book, never guessed
    // by the chat model, which said no to things she does every day (phone, Dec 11).
    final able = _ability.firstMatch(t)?.group(1);
    if (able != null) {
      // Asked in general ("make pictures"), listed for one ("make a picture").
      final skill = HaleySkillBook.match(able) ?? HaleySkillBook.match(able.replaceAllMapped(RegExp(r'(\w{3,}[^s\s])s\b'), (m) => m[1]!)) ??
          HaleySkillBook.about(able);
      if (skill != null) return () async => ability(skill);
    }
    // Timers, alarms and the stopwatch (the Clock app does the counting).
    final late = _tomorrowAtNight(t);
    if (late != null) return late;
    final several = timersMeant(t);
    if (several != null) {
      return () async => [for (final s in several) await _setTimer(s, null)].join(' ');
    }
    final both = _clockPair(t);
    if (both != null) return both;
    final meant = timerMeant(t, _clock());
    if (meant != null) return () => _setTimer(meant.secs, meant.label);
    // Reminders (master list, card headless: "remind me to call mom at 5 pm" was refused).
    // Haley has no reminder store of her own that rings; the Clock app does the ringing, as a
    // labelled timer ("in 20 minutes") or a labelled one-time alarm ("at 5 pm"), so a reminder
    // is never claimed without a real alert behind it.
    // A new event in the phone's Calendar app: its own new-event screen opens filled in, and
    // the owner checks it and taps Save. Nothing is written silently (phone assistant parity).
    final event = calendarEvent(t, _clock());
    if (event != null) {
      if (_undated(event, t)) {
        return () async => 'When is it? Say it with the day, for example "add ${event.title.toLowerCase()} on Friday at 2 PM". Nothing was added.';
      }
      return () async {
        // Straight into the calendar, as an assistant should (owner, Dec 12); the app's own form only
        // where that cannot be done.
        final added = await _calendar?.add(title: event.title, start: event.start, allDay: event.allDay, said: event.said, calendar: event.calendar);
        if (added != null) return added;
        final ok = await _launch(IntentSpec('android.intent.action.INSERT', data: 'content://com.android.calendar/events', extras: {
          'title': event.title,
          'beginTime': event.start.millisecondsSinceEpoch,
          'endTime': event.start.add(const Duration(hours: 1)).millisecondsSinceEpoch,
          if (event.allDay) 'allDay': true,
        }));
        return ok
            ? 'I opened a new calendar event, ${event.title}, ${event.said}. Check it and tap Save.'
            : 'No calendar app took the new event. Nothing was added.';
      };
    }
    final reminder = _reminder(t);
    if (reminder != null) return reminder;
    final keep = _keepInMind(t);
    if (keep != null) return keep;
    final byDay = _alarmByDay(t);
    if (byDay != null) return byDay;
    final alarm = alarmMeant(t, _clock());
    if (alarm != null) {
      if (alarm.cannot) return () => _openAlarmReview('The Clock app has no alarm that repeats like that.');
      return () => _setAlarms(alarm);
    }
    final moved = _alarmMove(t);
    if (moved != null) return moved;
    if (_clockOpen.hasMatch(t)) return _openClock;
    if (_changeClock.hasMatch(t)) {
      return () async => await _whichClock(() async => 'I will use that clock for your alarms and timers.', again: true)
          ?? 'This phone has one clock app, and that is the one I use.';
    }
    final hold = _holdTimer.firstMatch(t);
    if (hold != null) return () => _holdTimers(hold[1] == 'pause' || hold[1] == 'hold', hold[2]?.trim());
    final cancelTimer = _cancelTimer.firstMatch(t);
    if (cancelTimer != null) {
      return () => _stopTimers(all: cancelTimer[1] != null || cancelTimer[3] == 'timers', what: (cancelTimer[4] ?? cancelTimer[2])?.trim());
    }
    final on = _alarmOn(t);
    if (on != null) return on;
    final off = _alarmOff(t);
    if (off != null) return off;
    final snooze = _snooze.firstMatch(t);
    if (snooze != null) {
      final l = HaleyTimeWords.length(HaleyTimeWords.plain(snooze[1] ?? '').replaceFirst(RegExp(r'\b(?:more|another|extra) '), ''));
      if (l != null || snooze[1] == null) {
        final mins = l == null ? 0 : (l.secs / 60).ceil();
        return () => _clockApp(IntentSpec('android.intent.action.SNOOZE_ALARM', extras: {
              if (mins > 0) 'android.intent.extra.alarm.SNOOZE_DURATION': mins,
            }), 'I asked the Clock app to snooze it${mins > 0 ? ' for ${_duration(mins * 60)}' : ''}.');
      }
    }
    if (RegExp(r'^(?:what|which|show(?: me)?|list|see|check|open|pull up|bring up)(?: are)?(?: all)?(?: of)?(?: the| my)? alarms?(?: do i have| have i(?: got)?| are)?(?: set| on)?(?: up)?$').hasMatch(t)) {
      return _showAlarms;
    }
    if (_alarmAsked(t)) return _sayNextAlarm;
    // Her reminders ring as alarms and timers with a name, so that is where they are listed.
    if (_remindersAsked.hasMatch(t)) return () async => 'Your reminders are alarms and timers with their own names. ${await _showAlarms()}';
    if (RegExp(r'^(?:(?:show(?: me)?|list|what are) (?:my |the )?)?alarms? (?:on weekdays|on weekends|every weekday|every weekend|daily)$').hasMatch(t)) {
      return () => _clockShow(const IntentSpec('android.intent.action.SHOW_ALARMS'), 'your alarm list', _alarmTab,
          (where) => '$where Check the repeat days there; I cannot filter the alarms from here.');
    }
    final extend = RegExp(
        r'^(?:add|give me|put) (?:another )?(\d{1,3}|[a-z]+(?: [a-z]+)?) (?:more |extra )?(seconds?|minutes?|hours?)(?: more)?(?:(?: to| on) (?:the |my )?([a-z0-9]+(?: [a-z0-9]+)? )?(timer))?$')
        .firstMatch(t);
    if (extend != null && _own != null && (extend[4] != null || HaleyTimers.known)) {
      final secs = _seconds(extend[1]!, extend[2]!);
      if (secs > 0) return () => _extendTimer(secs, extend[3]?.trim(), named: extend[4] != null);
    }
    if (extend != null && extend[4] != null) {
      return () => _clockShow(const IntentSpec('android.intent.action.SHOW_TIMERS'), 'your timers', _timerTab,
          (where) => '$where I did not add time; adjust the countdown in Clock.');
    }
    if (extend != null && _timers.any((timer) => timer.ends.isAfter(_clock()))) {
      return () async => 'If you mean the timer, I cannot add time here. Say “show my timers” to adjust it in Clock.';
    }
    if (RegExp(r'^(?:how many timers (?:are (?:running|on|going|set|there)|do i have)(?: running| going| set| on)?(?: right now| now)?|how (?:much time|long) is left(?: on (?:the |my )?timers?)?|how much longer(?: on (?:the |my )?timer)?)$').hasMatch(t)) {
      return () async {
        final own = await _ownLeft();
        if (own != null) return own;
        final left = _timeLeft();
        if (left != null) return left;
        return _clockShow(const IntentSpec('android.intent.action.SHOW_TIMERS'), 'your timers', _timerTab, (where) => 'I cannot see the countdown now. $where');
      };
    }
    if (RegExp(r'^(?:show(?: me)?|check|open|pull up|bring up|how long is left on) (?:the |my |all my )?timers?$|^how much time is left$').hasMatch(t)) {
      return () => _clockShow(const IntentSpec('android.intent.action.SHOW_TIMERS'), 'your timers', _timerTab, (where) => where);
    }
    if (RegExp(r'^(?:start|open) (?:a |the )?stopwatch$').hasMatch(t)) {
      return () => _clockShow(const IntentSpec('android.intent.action.SHOW_TIMERS'), 'the stopwatch', const ['Stopwatch'], (where) => '$where Tap Start.');
    }
    // Quick answers, offline.
    if (timeUntil(t, _clock()) != null) return () async => timeUntil(t, _clock());
    final wu = RegExp(r'^how many weeks (?:until|till|to|before|is it (?:until|till|to)) (.+)$').firstMatch(t);
    final weeksTo = wu == null ? null : _date(wu[1]!);
    if (weeksTo != null) {
      return () async {
        final now = _clock();
        final n = DateTime.utc(weeksTo.year, weeksTo.month, weeksTo.day).difference(DateTime.utc(now.year, now.month, now.day)).inDays;
        if (n < 7) return daysUntil(weeksTo);
        final w = n ~/ 7, d = n % 7;
        return '$w week${w == 1 ? '' : 's'}${d == 0 ? '' : ' and $d day${d == 1 ? '' : 's'}'}.';
      };
    }
    final du = _daysUntil.firstMatch(t);
    if (du != null) {
      if (RegExp(r'^(?:my|my next) birthday$').hasMatch(du.group(1)!)) {
        return () async {
          final saved = await birthday();
          if (saved == null) return 'You have not told me your birthday yet. Say, for example, my birthday is March 3rd.';
          final day = _date(saved.toLowerCase().replaceFirst(RegExp(r',? \d{4}$'), ''));
          return day == null ? 'You told me your birthday is $saved, and I cannot count the days to that.' : daysUntil(day);
        };
      }
      final d = _date(du.group(1)!);
      if (d != null) return () async => daysUntil(d);
    }
    // "What day is Christmas this year", "when is Thanksgiving", "what day of the week is July 4
    // 2027": worked out from the calendar, never left to a model (owner's phone, Dec 10: the
    // model said Thursday for a Friday).
    final wd = _whatDay.firstMatch(t.replaceAll("'", ''));
    if (wd != null) {
      var what = wd.group(1)!.trim();
      int? year;
      final now = _clock();
      final y = RegExp(r'(?:,? (?:in |of )?(\d{4})| (this year)| (next year)| (last year))$').firstMatch(what);
      if (y != null) {
        year = y[1] != null ? int.parse(y[1]!) : y[2] != null ? now.year : y[3] != null ? now.year + 1 : now.year - 1;
        what = what.substring(0, y.start).trim();
      }
      final d = what.isEmpty ? null : _date(what, year: year);
      if (d != null) {
        const days = ['Monday', 'Tuesday', 'Wednesday', 'Thursday', 'Friday', 'Saturday', 'Sunday'];
        final name = '${what[0].toUpperCase()}${what.substring(1)}';
        final today = DateTime(now.year, now.month, now.day);
        final month = '${_months[d.month - 1][0].toUpperCase()}${_months[d.month - 1].substring(1)}';
        return () async => '$name ${d.isBefore(today) ? 'was' : 'is'} on ${days[d.weekday - 1]}, $month ${d.day}, ${d.year}.';
      }
    }
    final sum = figures(t);
    final po = _percentOf.firstMatch(sum);
    if (po != null) {
      return () async => '${_fmt(double.parse(po.group(1)!) / 100 * double.parse(po.group(2)!))}.';
    }
    final power = powers(sum);
    if (power != null) return () async => power;
    final ar = _arith.firstMatch(sum);
    if (ar != null) {
      return () async => arithmetic(double.parse(ar.group(1)!), ar.group(2)!, double.parse(ar.group(3)!));
    }
    final cv = _convert.firstMatch(_unitQuestion(t)) ?? _convert.firstMatch(sum);
    if (cv != null) {
      final out = convert(double.parse(cv.group(1)!), cv.group(2)!, cv.group(3)!);
      if (out != null) return () async => out;
    }
    final sp = _spell.firstMatch(t);
    if (sp != null) return () async => sp.group(1)!.toUpperCase().split('').join(', ');
    if (RegExp(r'^(?:flip|toss) a coin$|^heads or tails$').hasMatch(t)) {
      return () async => _random.nextBool() ? 'Heads.' : 'Tails.';
    }
    final dice = RegExp(r'^(?:roll|throw) (?:(?:an?|the|some|(\d)) )?(?:die|dice)(?: for me)?$').firstMatch(sum);
    if (dice != null) {
      final n = int.parse(dice[1] ?? '1');
      if (n < 2) return () async => 'You rolled a ${_random.nextInt(6) + 1}.';
      return () async {
        final each = [for (var i = 0; i < n; i++) _random.nextInt(6) + 1];
        return 'You rolled ${each.sublist(0, n - 1).join(', ')} and ${each.last}, ${each.fold(0, (a, b) => a + b)} in all.';
      };
    }
    final between = RegExp(r'^(?:pick|choose|give me|tell me|say|generate) (?:an? )?(?:random )?number (?:between|from) (\d{1,6}) (?:and|to) (\d{1,6})$').firstMatch(sum);
    if (between != null) {
      final a = int.parse(between[1]!), b = int.parse(between[2]!), low = min(a, b);
      return () async => '${low + _random.nextInt((a - b).abs() + 1)}.';
    }
    final tip = RegExp(r'^(?:whats |what is |calculate |how much is |figure out )?(?:an? |the )?(\d+(?:\.\d+)?) ?(?:%|percent) tip (?:on|for|of) (?:an? )?\$?(\d+(?:\.\d+)?)(?: dollars?| bucks)?(?: bill)?$').firstMatch(sum);
    if (tip != null) {
      final bill = double.parse(tip[2]!), more = bill * double.parse(tip[1]!) / 100;
      String money(double v) => v == v.roundToDouble() ? '\$${v.round()}' : '\$${v.toStringAsFixed(2)}';
      return () async => 'The tip is ${money(more)}, so ${money(bill + more)} in all.';
    }
    if (RegExp(r'^what (?:did i|was the last thing i|have i) (?:just )?(?:ask|asked|tell|told|say|said)(?: to)?(?: you)?(?: to do)?(?: last| just now| before)?$').hasMatch(t)) {
      return () async {
        final last = await HaleyOpenTurn.read();
        return last == null || _clean(last.request) == t ? 'I do not have your last request any more.' : 'You said "${last.request}", and I answered: ${last.reply}';
      };
    }
    if (HaleyVolume.parse(figures(t)) case final ask?) return () => HaleyVolume.run(ask, shell: _shell);
    // "Fifty percent" as well as "50%" (review Dec 30, #20), as the volume already reads it.
    final bt = _brightTo.firstMatch(figures(t));
    if (bt != null) {
      final p = int.parse((bt.group(1) ?? bt.group(2))!).clamp(1, 100);
      return () => _brightnessAt(p);
    }
    final bw = _brightWord.firstMatch(t);
    if (bw != null) {
      final p = switch (bw[1] ?? bw[2]) { 'full' || 'max' || 'maximum' || 'highest' => 100, 'half' || 'halfway' || 'medium' || 'middle' => 50, 'up' => t.contains('all the way') ? 100 : 80, 'lowest' || 'min' || 'minimum' => 1, 'down' when t.contains('all the way') => 1, _ => 20 };
      return () => _brightnessAt(p);
    }
    // "Dim the screen" goes to a set low level (there is no reading of the current one).
    if (_dim.hasMatch(t)) {
      return () => _brightnessAt(20);
    }
    if (_brighter.hasMatch(t)) {
      return () => _brightnessAt(80);
    }
    if (_bright.hasMatch(t)) {
      return () => _brightnessAt(100);
    }
    // No tool rings or locates a phone: said plainly, nothing claimed.
    if (_whereAmI.hasMatch(t)) return _whereNow;
    if (_parkSave.hasMatch(t)) return _parkHere;
    final spot = _parkNote.firstMatch(t);
    if (spot != null) return () => _parkHere(spot[1]!);
    if (_parkWhere.hasMatch(t)) return () => _parkedWhere(RegExp(r'take|lead|walk|get me|directions|navigat').hasMatch(t));
    if (_parkForget.hasMatch(t)) {
      return () async {
        await (await SharedPreferences.getInstance()).remove(_parkKey);
        return 'Forgot where you parked.';
      };
    }
    if (_callLog.hasMatch(t)) {
      return () async => await _launch(const IntentSpec('android.intent.action.VIEW', data: 'content://call_log/calls'))
          ? 'I cannot read your calls myself yet, so I opened your call history.'
          : 'I cannot read your calls myself yet. Your Phone app shows them under Recents.';
    }
    if (_blockNumber.hasMatch(t)) {
      return () async => 'I cannot block numbers myself. In your Phone app, open Recents, press and hold the number, '
          'then choose Block.';
    }
    if (_findPhone.hasMatch(t)) {
      return () async => 'I cannot find a phone yet. From another device, Google Find My Device can ring or '
          'locate it. If you mean this phone, it is the one you are talking to.';
    }
    // Sound modes (Do Not Disturb access).
    final mode = soundMode(t);
    if (mode != null) return () => _ringer(mode);
    final quiet = quietAsk(t);
    if (quiet != null) return () => _quietUntil(quiet.mode, quiet.end);
    // Calls (answer-calls permission).
    if (RegExp(r'^(?:answer|pick up|accept) (?:the |this )?(?:phone |call|phone call)?$|^answer it$').hasMatch(t)) return () => _call('answer');
    // Android lets only the phone app move call audio to the speaker: say so plainly.
    if (RegExp(r'^(?:turn (?:on|off) (?:the )?speaker ?phone|(?:put|switch) (?:it|the call|this call|me|the phone) (?:on|to) (?:the )?speaker(?: ?phone)?|speaker ?phone (?:on|off))$').hasMatch(t)) {
      return () async => 'Android only lets the phone app switch the speaker. Tap Speaker on the call screen.';
    }
    if (RegExp(r'^(?:un)?mute (?:the |this |my )?(?:phone )?call$|^(?:un)?mute me$').hasMatch(t)) {
      return () async => 'Android only lets the phone app mute a call. Tap Mute on the call screen.';
    }
    if (RegExp(r'^(?:hang up|end (?:the |this )?call|decline (?:the |this )?call|reject (?:the |this )?call)$').hasMatch(t)) return () => _call('end');
    if (JarvisIntent.torchWanted(t) != null) {
      return () async => (await switchTorch(t, set: _torch))!.spoken;
    }
    if (_home.hasMatch(t)) return _goHome;
    // Screen control global actions (accessibility).
    if (RegExp(r'^(?:lock (?:the |my )?(?:phone|screen)|turn off (?:the )?screen)$').hasMatch(t)) {
      return () => _key('lock', 'Locking the screen.');
    }
    if (RegExp(r'^(?:close|clear|quit|shut|kill|exit) (?:all |everything |all of )?(?:of )?(?:my |the )?(?:open |running |background |recent )?(?:apps|applications)(?: (?:on|in) (?:my|the) (?:phone|background))?$').hasMatch(t)) {
      return _closeAll;
    }
    if (RegExp(r'^(?:show |open )?(?:my )?recent apps$|^(?:show |open )?recents$').hasMatch(t)) return () => _key('recents', 'Opening your recent apps.');
    if (TaskStep.backWords.hasMatch(t)) return () => _key('back', 'Going back.');
    if (RegExp(r'^(?:open|show|pull down) (?:the |my )?notification (?:shade|panel|bar)$').hasMatch(t)) return () => _key('notifications', 'Opening notifications.');
    if (RegExp(r'^(?:open|show) (?:the )?quick settings$').hasMatch(t)) return () => _key('quick_settings', 'Opening quick settings.');
    if (RegExp(r'^(?:open|show) (?:the )?power menu$|^(?:(?:turn|power|switch) off|shut down|restart|reboot|power down) (?:my |the |this )?phone$|^(?:turn|shut|power|switch) (?:my |the |this )?phone (?:off|down)$').hasMatch(t)) return () => _key('power_dialog', 'Here is the power menu. Android lets only you power off or restart.');
    final nightLight = HaleyPhoneNightLight.parse(t);
    if (nightLight != null) return () => _nightLight(nightLight);
    // Android's own panels for what apps may not switch. With the owner's shell route on,
    // the switch is flipped for real first (sweep, Dec 8: "manipulate anything by voice").
    // "Is my Bluetooth on", "is the wifi off", "do I have location turned on": the same switches,
    // only read, with what the phone itself reports (owner's phone, Dec 10: no answer at all).
    final asked = RegExp(r"^(?:is|are|do i have|have i got|check if|check whether|tell me if) (?:my |the )?(.+?)(?: (?:is|are))?(?: (?:turned|switched))? (?:on|off|enabled|disabled|connected)(?: (?:right )?now)?$").firstMatch(t);
    final read = asked == null ? null : switchFor('turn on ${asked[1]}');
    if (read != null) {
      return () async {
        final name = read.done.replaceFirst(RegExp(r' is on\.$'), '');
        // The app's own reading first; the shell only when the app cannot read this one.
        var value = await nativeSetting(read.check);
        if (value == null || !(read.onValues.contains(value) || read.offValues.contains(value))) {
          if ((await _shell('echo HALEY_READY'))?.contains('HALEY_READY') != true) return "I can't check $name without my shell. Reconnect it with one tap in Permissions.";
          value = (await _shell(read.check))?.trim();
        }
        if (value != null && read.onValues.contains(value)) return '$name is on.';
        if (value != null && read.offValues.contains(value)) return '$name is off.';
        return 'I could not read whether $name is on.';
      };
    }
    final panel = _panel(t);
    final flip = switchFor(t);
    if (flip != null) {
      return () async {
        final r = await flipSwitch(flip);
        // Android refused the switch (apps may not flip Bluetooth and the like): its own switch
        // is put in front of the owner instead of a bare "did not switch".
        if (r != null && r.startsWith('Android did not switch it') && panel != null) {
          await _open(panel.$1, panel.$2);
          return '$r Android only lets you flip this one, so here is its switch.';
        }
        if (r != null) return r;
        return panel == null ? flip.fallback : _open(panel.$1, panel.$2);
      };
    }
    if (panel != null) return () => _open(panel.$1, panel.$2);
    // A web address in the owner's own browser: their own browsing, so no Online switch is
    // involved (Haley herself fetches nothing).
    // Speech writes "wikipedia dot org", and the card's hearing turns "wikipedia.org" into
    // "wikipedia org": both become the address again for the common endings.
    final spokenSite = t
        .replaceFirst(RegExp(r'^(?:open|launch) (?:my |the )?(?:chrome|firefox|edge|browser|web browser|internet)(?: browser| app)? and (?=(?:open|go to|visit|load|pull up) )'), '')
        .replaceAll(' dot ', '.')
        .replaceFirstMapped(RegExp(r' (com|org|net|edu|gov|io)$'), (m) => '.${m[1]}');
    final site = RegExp(r'^(?:open|go to|visit|load|pull up|show me)(?: the)?(?: website| site| web ?page| page)? ((?:https?://)?(?:www\.)?[a-z0-9-]+(?:\.[a-z0-9-]+)*\.(?:com|org|net|edu|gov|io|co|uk|ca|de|fr|app|dev|tv|me|info|us|ai)(?:/\S*)?)$').firstMatch(spokenSite);
    if (site != null) return () => _openBrowserAddress(site[1]!);
    if (RegExp(r'^(?:change|set|pick|choose) (?:my |the )?(?:wallpaper|background|home screen background|lock screen background)$').hasMatch(t)) {
      return () => _open(const IntentSpec('android.intent.action.SET_WALLPAPER'), 'Here is the wallpaper picker.');
    }
    // Installing, uninstalling and an app's own page: Android's store and App info screens,
    // where the owner taps Install, Uninstall or Clear cache themself.
    final install = RegExp(r'^(?:install|download) (?:the )?(.{2,40}?)(?: app)?(?: from the (?:play )?store)?$').firstMatch(t);
    if (install != null && !RegExp(r'^(?:a |an |the |my |some |me |it$|that$|this\b)|\bapk$').hasMatch(install[1]!) &&
        !RegExp(r'\b(?:update|picture|photo|file|song|video|model|models|music|book|pdf)s?\b').hasMatch(install[1]!)) {
      final q = Uri.encodeQueryComponent(install[1]!);
      return () => _open(IntentSpec('android.intent.action.VIEW', data: 'market://search?q=$q&c=apps'),
          'Here is ${install[1]} in your app store. Tap Install if it is the right one.');
    }
    final info = RegExp(r'^(?:uninstall|remove|delete) (?:the )?(.{2,40}?)(?: app)$|^uninstall (?:the )?(.{2,40}?)$|^(?:open|show) (?:the )?app info (?:for|of) (?:the )?(.{2,40}?)(?: app)?$|^clear (?:the )?cache (?:for|of) (?:the )?(.{2,40}?)(?: app)?$').firstMatch(t);
    if (info != null) {
      final name = info[1] ?? info[2] ?? info[3] ?? info[4]!;
      final what = info[1] != null || info[2] != null ? 'Tap Uninstall to remove it.' : info[4] != null ? 'Tap Storage, then Clear cache.' : '';
      return () async {
        final pkg = await _findPackage(name);
        if (pkg == null) return 'I could not find one app called $name. Nothing was changed.';
        final ok = await _launch(IntentSpec('android.settings.APPLICATION_DETAILS_SETTINGS', data: 'package:$pkg'));
        return ok ? 'Here is App info for $name. $what'.trim() : 'Android could not open App info for $name.';
      };
    }
    // The phone's own notes app: the first of the usual ones that is installed.
    if (RegExp(r'^open (?:the |my )?(?:phone.?s )?notes app$|^open (?:google )?keep(?: notes)?$|^open samsung notes$').hasMatch(t)) {
      return () async {
        for (final name in const ['Keep Notes', 'Google Keep', 'Samsung Notes', 'Notes', 'OneNote', 'ColorNote']) {
          final pkg = await _findPackage(name);
          if (pkg == null) continue;
          final ok = await _launch(IntentSpec('android.intent.action.MAIN', package: pkg, category: 'android.intent.category.LAUNCHER'));
          if (ok) {
            _outcome = 'done'; // that exact app was started by name
            return 'Opening $name.';
          }
        }
        return 'I could not find a notes app on this phone. For the notes Haley keeps, say "open Haley notes".';
      };
    }
    // The phone's own gallery, music player and recorder (learned meaning sends "my photos" here
    // once the owner picks the phone's app).
    if (RegExp(r'^open (?:the |my )?(?:photo )?gallery(?: app)?$|^open (?:the )?(?:phone.s )?photos app$').hasMatch(t)) {
      return () => _openApp(const IntentSpec('android.intent.action.VIEW', data: 'content://media/external/images/media'),
          'Opening your gallery.');
    }
    if (RegExp(r'^open (?:the |my )?(?:music|music player)(?: app)?$').hasMatch(t) && t != 'open my music') {
      return () => _openApp(const IntentSpec('android.intent.action.MUSIC_PLAYER'), 'Opening your music app.');
    }
    if (RegExp(r'^open (?:the |my )?(?:voice |sound )?recorder(?: app)?$|^open (?:the )?voice memos? app$').hasMatch(t)) {
      return () => _openApp(const IntentSpec('android.provider.MediaStore.RECORD_SOUND'), 'Opening your voice recorder.');
    }
    // An event in the phone's calendar is moved or removed there. One that repeats, or has guests,
    // opens in the Calendar app, where the owner says how far the change goes.
    final onCalendar = _calendarChange.firstMatch(t);
    final change = onCalendar ?? _eventChange.firstMatch(t);
    if (change != null) {
      final name = (onCalendar != null ? onCalendar[2]! : change[2] ?? change[3]!).trim();
      final prep = change[onCalendar != null ? 3 : 4], tail = change[onCalendar != null ? 4 : 5];
      final cancel = RegExp(r'^(?:cancel|delete|remove|take)$').hasMatch(change[1]!);
      return () async {
        final asked = tail == null ? null : _dayAndTime(tail);
        final moving = !cancel && prep == 'to';
        final done = await _calendar?.change(name, remove: cancel, on: moving ? null : asked?.day,
            day: moving ? asked?.day : null, time: moving ? asked?.time : null);
        if (done != null) return done;
        final e = await _findEvent(name);
        if (e.id == null) return e.error ?? 'Nothing was changed.';
        final opened = await _launch(IntentSpec('android.intent.action.VIEW', data: 'content://com.android.calendar/events/${e.id}'));
        if (!opened) return 'Android could not open that event. Nothing was changed.';
        final when = e.begin == null ? '' : ', ${HaleyCalendar.whenSaid(e.begin!, e.allDay)},';
        return 'I opened ${e.title}$when in your Calendar. ${cancel ? 'Tap Delete to cancel it' : 'Tap Edit to move it'}. Nothing changes until you do.';
      };
    }
    // Camera with a self-timer: the camera app takes the timer when it supports it.
    final timed = RegExp(r'^(?:take|snap) (?:a |me a )?(selfie|photo|picture|pic)(?: (?:with|on|using) (?:the )?front camera)?'
            r'(?: in (\w+) seconds?| with (?:a |the )?(\w+)(?: |-)seconds? timer)$')
        .firstMatch(t);
    if (timed != null) {
      const spoken = {'one': 1, 'two': 2, 'three': 3, 'five': 5, 'ten': 10, 'fifteen': 15, 'twenty': 20, 'thirty': 30};
      final said = timed[2] ?? timed[3]!;
      final secs = int.tryParse(said) ?? spoken[said];
      if (secs != null && secs > 0 && secs <= 60) {
        final front = timed[1] == 'selfie' || t.contains('front camera');
        return () => _open(IntentSpec('android.media.action.STILL_IMAGE_CAMERA', extras: {
              'android.intent.extra.TIMER_DURATION_SECONDS': secs,
              if (front) ...{'android.intent.extras.CAMERA_FACING': 1, 'android.intent.extras.LENS_FACING_FRONT': 1, 'android.intent.extra.USE_FRONT_CAMERA': true},
            }), 'The ${front ? 'front ' : ''}camera is open with a $secs second timer. If your camera app does not start it, set the timer in the camera and tap the shutter.');
      }
    }
    // Camera.
    if (RegExp(r'^(?:take|snap) (?:a |me a )?selfie$|^open (?:the )?front camera$|^(?:take|snap) (?:a |me a )?(?:picture|photo|pic) (?:with|on|using) (?:the )?front camera$').hasMatch(t)) {
      return () => _open(const IntentSpec('android.media.action.STILL_IMAGE_CAMERA', extras: {
            'android.intent.extras.CAMERA_FACING': 1, 'android.intent.extras.LENS_FACING_FRONT': 1, 'android.intent.extra.USE_FRONT_CAMERA': true,
          }), 'The front camera is open. Tap the shutter when you are ready.');
    }
    if (RegExp(r'^(?:take|snap) (?:a |me a )?(?:photo|picture)(?: with the camera)?$').hasMatch(t)) {
      return () => _open(const IntentSpec('android.media.action.STILL_IMAGE_CAMERA'), 'The camera is open.');
    }
    if (RegExp(r'^(?:record|take|shoot) (?:a )?video$').hasMatch(t)) {
      return () => _open(const IntentSpec('android.media.action.VIDEO_CAMERA'), 'The video camera is open.');
    }
    // The phone's look, unless the owner says it is Haley's.
    final look = _lookWords.firstMatch(t);
    if (look != null) {
      final on = !RegExp(r'\boff\b').hasMatch(t), hers = (look[1] ?? look[3] ?? '').startsWith(RegExp('your|haley|hayley|hailey'));
      return () => _theme((look[2] == 'dark') == on, hers: hers);
    }
    // Navigation (online).
    // "Open YouTube and search for lofi", "open Chrome and search for cats": the owner's own
    // app does the search (online, like directions), opened at its results.
    final yt = _youtubeSearch.firstMatch(t);
    if (yt != null) {
      final q = (yt.group(1) ?? yt.group(2))!.trim();
      return () => _openSearch(q, IntentSpec('android.intent.action.VIEW',
          data: 'https://www.youtube.com/results?search_query=${Uri.encodeQueryComponent(q)}'), 'YouTube');
    }
    final ws = _browserSearch.firstMatch(t);
    if (ws != null) {
      final q = ws.group(1)!.trim();
      return () => _openSearch(q, IntentSpec('android.intent.action.WEB_SEARCH', extras: {'query': q}), 'your browser');
    }
    final nav = _navigate.firstMatch(t);
    if (nav != null && !RegExp(r'\b(settings|page|screen|tab)\b').hasMatch(nav.group(1)!)) {
      return () => _navigateTo(nav.group(1)!);
    }
    return null;
  }

  // ---- doing -----------------------------------------------------------------

  static int _seconds(String n, String unit) {
    final v = _num(n);
    if (v == null) return 0;
    final mult = unit.startsWith('h') ? 3600 : unit.startsWith('m') ? 60 : 1;
    return (v * mult).round();
  }

  static String _duration(int s) {
    final h = s ~/ 3600, m = (s % 3600) ~/ 60, sec = s % 60;
    String part(int n, String w) => '$n $w${n == 1 ? '' : 's'}';
    return [if (h > 0) part(h, 'hour'), if (m > 0) part(m, 'minute'), if (sec > 0) part(sec, 'second')].join(' and ');
  }

  Future<String> _setTimer(int secs, String? label) async {
    if (secs > 24 * 3600) return 'Timers go up to 24 hours.';
    final ask = await _whichClock(() => _setTimer(secs, label));
    if (ask != null) return ask;
    final length = Duration(seconds: secs), name = label?.trim();
    // The phone's Clock app does the counting (owner, Dec 12: "My phone's current alarms and clock
    // systems should already handle this"), wherever Haley can also stop it by voice: with sight of
    // its notice, and no other timer in Clock that would share it. Otherwise the timer is her own,
    // which she can always stop.
    final clock = await _clockTakes();
    if (!clock) {
      final said = await _ownTimer(length, label);
      if (said != null) return said;
    }
    if (await _launch(IntentSpec('android.intent.action.SET_TIMER', extras: {
      'android.intent.extra.alarm.LENGTH': secs,
      'android.intent.extra.alarm.SKIP_UI': true,
      'android.intent.extra.alarm.MESSAGE': name ?? 'Haley timer',
    }))) {
      final done = 'I asked Clock to set a timer for ${_duration(secs)}.';
      const noWay = 'I cannot reach a timer in the Clock app from here. Stop it in Clock.';
      final t = await _quiet(() async => _own?.noteClock(length, name));
      if (t == null) {
        _timers.add((ends: _clock().add(length), label: name));
        HaleyUndo.instance.cannot(noWay);
        return done;
      }
      // Undo is offered only when Haley can find this very timer's notice, with its label and a
      // button she can press. Otherwise she says so now, and counts the next timers herself.
      if (clock && !await _clockProves()) {
        HaleyUndo.instance.cannot(noWay);
        return '$done I cannot stop Clock timers by voice on this phone, so I will count the next ones myself.';
      }
      if (!await _clockFinds(name ?? 'Haley timer')) {
        HaleyUndo.instance.cannot(noWay);
        return '$done I cannot see that timer in Clock to undo it, so stop it in Clock if you change your mind.';
      }
      HaleyUndo.instance.did(() async {
        final all = await _own!.active();
        final hit = [for (final x in all) if (x.id == t.id) x];
        if (hit.isEmpty) return const Undone.gone();
        if (!await _stopInClock(hit)) return const Undone.failed(noWay);
        if ((await _own.cancel(hit)).isEmpty) return const Undone.failed('I could not confirm the timer stopped.');
        return const Undone.done('I cancelled that timer.');
      });
      return done;
    }
    return await _ownTimer(length, label) ?? 'The Clock app did not take the timer.';
  }

  /// Whether a new timer goes to the Clock app.
  Future<bool> _clockTakes() async =>
      _own == null || (await _quiet(_own.clockObeys) != false && await _clockNote('look', null) == 'none');

  /// Before Undo is offered for a timer in Clock: its own notice, showing its label and a button
  /// Haley can press, has to be there (some Clock apps draw the label where she cannot read it,
  /// and then neither Undo nor "cancel the timer" could stop it).
  Future<bool> _clockFinds(String label) async {
    for (var i = 0; i < 5; i++) {
      if (i > 0) await Future<void>.delayed(const Duration(milliseconds: 200));
      if (await _clockNote('find', label) == 'here') return true;
    }
    return false;
  }

  /// After the first timer in Clock: its notice, with a button Haley can press, has to show up.
  /// What is found is kept for this phone.
  Future<bool> _clockProves() async {
    if (_own == null || await _quiet(_own.clockObeys) != null) return true;
    var seen = false;
    for (var i = 0; i < 10 && !seen; i++) {
      if (i > 0) await Future<void>.delayed(const Duration(milliseconds: 300));
      seen = await _clockNote('look', null) == 'here';
    }
    await _quiet(() => _own.setClockObeys(seen));
    return seen;
  }

  Future<String?> _ownTimer(Duration length, String? label) async {
    final own = await _quiet(() async => _own?.start(length, label));
    if (own == null) return null;
    HaleyUndo.instance.did(() async {
      final hit = [for (final t in await _own!.active()) if (t.id == own.id) t];
      if (hit.isEmpty) return const Undone.gone();
      if ((await _own.cancel(hit)).isEmpty) return const Undone.failed('I could not confirm the timer stopped.');
      return const Undone.done('I cancelled that timer.');
    });
    return 'Timer set for ${_duration(length.inSeconds)}${own.label == null ? '' : ' for ${own.label}'}. Say cancel the timer to stop it.';
  }

  // "Cancel the timer", "stop the egg timer", "cancel the ten minute timer", "cancel all timers".
  static final _cancelTimer = RegExp(
      r'^(?:cancel|stop|delete|dismiss|turn off|end|clear|silence|kill) (?:the |my |that |this )?(all (?:of )?(?:the |my )?)?'
      r'(?:(.+?) )?(timers?)(?: (?:called|named|for) (?:the |my )?(.+?))?(?: please)?$');

  String _named(HaleyTimer t) => t.label != null ? 'the ${t.label} timer' : 'the ${_duration(t.secs)} timer';

  static List<String> _timerName(String raw) => raw.toLowerCase().replaceAll(RegExp(r'[^\p{L}\p{N}]+', unicode: true), ' ')
      .trim().split(' ').where((w) => w.isNotEmpty).toList();

  /// An exact label (allowing simple spoken plurals) or the original length.
  List<HaleyTimer> _matching(List<HaleyTimer> all, String? what) {
    if (what == null || what.isEmpty || what == 'current') return all;
    final now = _clock();
    if (what == 'ringing') return all.where((t) => t.held == null && !t.ends.isAfter(now)).toList();
    if (what == 'running' || what == 'active') return all.where((t) => t.held == null && t.ends.isAfter(now)).toList();
    final words = _timerName(what);
    bool labelMatches(String label) {
      final name = _timerName(label);
      if (words.isEmpty || name.length != words.length) return false;
      for (var i = 0; i < words.length; i++) {
        final a = name[i], b = words[i];
        if (a != b && !(a.length >= 3 && b == '${a}s') && !(b.length >= 3 && a == '${b}s')) return false;
      }
      return true;
    }
    final length = RegExp(r'^((?:\d+|[a-z]+)(?: [a-z]+)?) (seconds?|secs?|minutes?|mins?|hours?|hrs?)$').firstMatch(what.toLowerCase().replaceAll('-', ' '));
    final secs = length == null ? 0 : _seconds(length[1]!, length[2]!);
    return [for (final t in all) if ((secs > 0 && t.secs == secs) ||
        (t.label != null && labelMatches(t.label!))) t];
  }
  /// Several timers fit: which one is asked with their names as choices. A pick is for that timer
  /// alone, found again by its number, and never a lesson about the next timers.
  String _whichTimer(List<HaleyTimer> hit, Future<String> Function(int? id) act, {bool orAll = false}) {
    final labels = HaleyNameMatch.unique([for (final t in hit.take(orAll ? 5 : 6)) _named(t)]);
    const every = 'all of them';
    final ask = HaleyNameMatch.instance.ask('timer', 'timer', [...labels, if (orAll) every],
        (pick) => act(pick == every ? null : hit[labels.indexOf(pick)].id), keep: false);
    return 'You have ${hit.length} timers. $ask';
  }

  Future<String> _stopTimers({required bool all, String? what, int? id, List<HaleyTimer>? reviewed}) async {
    final own = _own == null ? const <HaleyTimer>[] : await _own.active();
    final named = what != null && what.isNotEmpty;
    if (own.isEmpty) {
      if (id != null || reviewed != null) return 'That timer is not there any more.';
      final note = await _clockNote('cancel', what);
      if (note == 'done') return 'Cancelled the timer in the Clock app.';
      if (named || all || note == 'several' || note == 'failed') {
        return _clockShow(const IntentSpec('android.intent.action.SHOW_TIMERS'), 'your timers', _timerTab,
            (where) => 'I could not identify and stop that timer. $where Choose the one to stop there.');
      }
      return _clockApp(const IntentSpec('android.intent.action.DISMISS_TIMER'),
          'I have no timer of mine running, so I asked the Clock app to stop a ringing timer.');
    }
    final hit = reviewed != null ? [for (final t in own) if (reviewed.any((x) => HaleyTimers.sameTimer(x, t))) t]
        : all ? own : id != null ? [for (final t in own) if (t.id == id) t] : _matching(own, what);
    if (reviewed != null && reviewed.length != hit.length) {
      return 'The timers changed while I waited. Say which timer to cancel again.';
    }
    if (hit.isEmpty) {
      if (id != null || reviewed != null) return 'That timer is not there any more.';
      return 'I have no timer like that. Running: ${own.map(_named).join(', ')}.';
    }
    if (hit.length > 1 && !all) {
      return _whichTimer(hit, (id) => _stopTimers(all: id == null, id: id,
          reviewed: id == null ? hit : hit.where((t) => t.id == id).toList()), orAll: !named);
    }
    final now = _clock();
    final rang = hit.where((t) => !t.ends.isAfter(now) && t.held == null).length;
    final clock = [for (final t in hit) if (t.inClock) t];
    final accepted = [for (final t in hit) if (!t.inClock) t];
    final clockStopped = clock.isEmpty || await _stopInClock(clock);
    if (clockStopped) accepted.addAll(clock);
    final stopped = await _own!.cancel(accepted);
    if (!clockStopped) {
      final partial = stopped.isEmpty ? '' : 'Cancelled ${stopped.length} of ${hit.length} timers. ';
      return _clockShow(const IntentSpec('android.intent.action.SHOW_TIMERS'), 'your timers', _timerTab, (where) =>
          '${partial}I could not stop ${clock.length == 1 ? _named(clock.single) : 'those timers'} from here. $where Tap stop there.');
    }
    if (stopped.length != hit.length) {
      return stopped.isEmpty ? 'I could not confirm the timer stopped. It is still on my list.'
          : 'Cancelled ${stopped.length} of ${hit.length} timers. I could not confirm the rest stopped.';
    }
    if (hit.length == 1) return rang == 1 ? 'Stopped ${_named(hit.single)}.' : 'Cancelled ${_named(hit.single)}.';
    return 'Cancelled ${hit.length} timers.';
  }

  // A tracked Clock timer always needs exact notification action and readback.
  // Launching a generic DISMISS_TIMER intent cannot prove which timer stopped.
  Future<bool> _stopInClock(List<HaleyTimer> which) async {
    if (which.length != 1) return false;
    final timer = which.single;
    if (await _clockNote('cancel', timer.label ?? 'Haley timer') == 'done') return true;
    await _quiet(() async => _own?.setClockObeys(false));
    return false;
  }
  static final _holdTimer = RegExp(r'^(pause|hold|resume|unpause|continue) (?:the |my )?(?:(.+?) )?timer$');

  Future<String> _holdTimers(bool pause, String? what, {int? id}) async {
    final all = await _quiet(() async => _own?.active()) ?? const <HaleyTimer>[];
    final hit = id != null ? [for (final t in all) if (t.id == id) t] : _matching(all, what);
    if (id != null && hit.isEmpty) return 'That timer is not there any more.';
    if (hit.length > 1) return _whichTimer(hit, (id) => _holdTimers(pause, null, id: id));
    if (hit.length == 1 && !hit.single.inClock) return 'I cannot pause a timer I count myself. It is still running. Say cancel the timer to stop it.';
    final label = hit.firstOrNull == null ? what : hit.single.label ?? 'Haley timer';
    if (await _clockNote(pause ? 'pause' : 'resume', label) == 'done') {
      if (hit.length == 1) await _own!.hold(hit.single, pause);
      return pause ? 'Paused the timer.' : 'The timer is running again.';
    }
    return _clockShow(const IntentSpec('android.intent.action.SHOW_TIMERS'), 'your timers', _timerTab,
        (where) => 'I could not ${pause ? 'pause' : 'resume'} it from here. $where');
  }

  Future<String> _extendTimer(int secs, String? what, {required bool named, int? id}) async {
    final running = await _own!.running();
    if (running.isEmpty) {
      return named ? 'I have no timer running. Say set a timer for ${_duration(secs)} to start one.' : 'I have no timer running to add time to.';
    }
    final hit = id != null ? [for (final t in running) if (t.id == id) t] : _matching(running, what);
    if (hit.length != 1) {
      return hit.isEmpty ? 'I have no timer like that. Running: ${running.map(_named).join(', ')}.'
          : _whichTimer(hit, (id) => _extendTimer(secs, null, named: named, id: id));
    }
    final old = hit.single;
    if (old.inClock) {
      // Android cannot lengthen a Clock timer: the old one is stopped and one with the new time set.
      final left = old.ends.difference(_clock()).inSeconds + secs;
      if (left > 24 * 3600) return 'Timers go up to 24 hours.';
      if (!await _stopInClock([old])) {
        return _clockShow(const IntentSpec('android.intent.action.SHOW_TIMERS'), 'your timers', _timerTab,
            (where) => 'I could not add time from here. $where It is still running as before.');
      }
      if ((await _own.cancel([old])).isEmpty) return 'I stopped the old timer but could not update my timer list. I did not start another one.';
      final set = await _setTimer(left, old.label);
      return set.startsWith('The Clock') ? 'I stopped the old timer, but the new one was not taken. Nothing is counting now.'
          : 'Added ${_duration(secs)}. ${_duration(left)} left.';
    }
    final moved = await _own.extend(old, Duration(seconds: secs));
    if (moved == null) return 'I could not move that timer. It is still set as before.';
    return 'Added ${_duration(secs)}. ${_leftOn(moved)}';
  }

  String _leftOn(HaleyTimer t) {
    final left = t.held ?? t.ends.difference(_clock()).inSeconds;
    if (t.held != null) return '${_duration(left)} left${t.label == null ? '' : ' on ${t.label}'}, paused.';
    return '${_duration(left < 1 ? 1 : left)} left${t.label == null ? '' : ' on ${t.label}'}.';
  }

  Future<String?> _ownLeft() async {
    if (_own == null) return null;
    final all = await _own.active();
    if (all.isEmpty) return null;
    final now = _clock();
    // One timer in the Clock app, and no sign of it there: it was probably stopped by hand.
    if (all.length == 1 && all.single.inClock && all.single.held == null && all.single.ends.isAfter(now) && await _clockNote('look', null) == 'none') {
      return '${_leftOn(all.single)} That is from when I set it; I do not see it counting in Clock right now.';
    }
    final parts = [
      for (final t in all) t.held != null || t.ends.isAfter(now) ? _leftOn(t).replaceAll(RegExp(r'\.$'), '') : '${_named(t)} is ringing'
    ];
    return '${parts.join(', and ')}.'.replaceFirstMapped(RegExp(r'^.'), (m) => m[0]!.toUpperCase());
  }

  /// Timers Haley set, so "how much time is left" is answered instead of opening Clock.
  /// A timer stopped in the Clock app is not seen here, so the answer says it is from when she set it.
  static final List<({DateTime ends, String? label})> _timers = [];

  String? _timeLeft() {
    final now = _clock();
    _timers.removeWhere((t) => !t.ends.isAfter(now));
    if (_timers.isEmpty) return null;
    final parts = [
      for (final t in _timers)
        '${_duration(t.ends.difference(now).inSeconds.clamp(1, 1 << 30))}${t.label == null || t.label!.isEmpty ? '' : ' on ${t.label}'}'
    ];
    return '${parts.length == 1 ? 'There is' : 'There are'} ${parts.join(', and ')} left, '
        'estimated from when I asked Clock to start ${parts.length == 1 ? 'it' : 'them'}.';
  }

  // ---- alarms ----------------------------------------------------------------

  static DateTime _nextAt(int hour, int minute, DateTime now) {
    final today = DateTime(now.year, now.month, now.day, hour, minute);
    return today.isAfter(now) ? today : DateTime(now.year, now.month, now.day + 1, hour, minute);
  }

  static final _alarmWord = RegExp(
      r'\balarms?\b|\bwake ?up call\b|\b(?:wake|get) me(?: up)?\b|^wake up (?:at|by|in)\b|^i (?:need|want) to (?:be|get|wake) up\b');

  /// A new alarm by what was meant, however it was put; null when it is not one.
  static AlarmMeant? alarmMeant(String said, DateTime now) {
    final t = HaleyTimeWords.plain(said);
    if (_notNew(t, _alarmWord)) return null;
    final waking = !RegExp(r'\balarms?\b').hasMatch(t);
    // "In half an hour", "ten minutes from now"; but "30 minutes before 8" is a time.
    final l = HaleyTimeWords.length(t);
    if (l != null) {
      final after = t.substring(l.end);
      if ((RegExp(r'\b(?:in|for|at) $').hasMatch(t.substring(0, l.start)) || RegExp(r'^ from\b').hasMatch(after)) &&
          !RegExp(r'^ (?:before|after|past|prior|(?:to|till|until) (?:\d|noon|midnight))').hasMatch(after)) {
        final what = _forWhat(t.replaceRange(l.start, l.end, '§').replaceFirst(RegExp(r'§ from(?: right)?(?: now)?\b'), '§'), 'alarm');
        if (what == null || l.secs > 24 * 3600) return null;
        final at = now.add(Duration(seconds: l.secs));
        return (at: [(hour: at.hour, minute: at.minute)], raw: [SaidTime(at.hour, at.minute, marked: true)], days: const [], date: null,
            label: what.isEmpty ? null : what, cannot: false, dayNamed: false);
      }
    }
    final w = HaleyTimeWords.read(t, now);
    if (w.times.isEmpty) return null;
    if (w.cannot) return (at: const [], raw: w.times, days: const [], date: null, label: null, cannot: true, dayNamed: false);
    final what = _forWhat(w.rest, 'alarm');
    if (what == null) return null;
    final at = [for (final x in w.times) HaleyTimeWords.settle(x, w, now, waking: waking)];
    final date = w.date;
    return (at: at, raw: w.times, days: w.days, date: date, label: what.isEmpty ? null : what, cannot: false,
        dayNamed: date != null && RegExp(_dayWord).hasMatch(t));
  }

  /// The first time of an alarm request as said: without am or pm it is the morning one.
  static ({int hour, int minute, List<int> days, String? label})? parseAlarm(String said, DateTime now) {
    final a = alarmMeant(said, now);
    if (a == null || a.at.isEmpty) return null;
    final raw = a.raw.first;
    final part = RegExp(r'\b(?:morning|afternoon|evening|night|tonight)\b').hasMatch(said.toLowerCase());
    final at = raw.marked || part ? a.at.first : (hour: raw.hour, minute: raw.minute);
    return (hour: at.hour, minute: at.minute, days: a.days, label: a.label);
  }

  static const _dayWord = r'(?:sunday|monday|tuesday|wednesday|thursday|friday|saturday)';
  static const _dayNames = ['Sunday', 'Monday', 'Tuesday', 'Wednesday', 'Thursday', 'Friday', 'Saturday'];
  String _describeAlarmDays(List<int> days) {
    if (days.length == 7) return ' every day';
    if (days.length == 5 && [2, 3, 4, 5, 6].every(days.contains)) return ' on weekdays';
    if (days.length == 2 && days.contains(1) && days.contains(7)) return ' on weekends';
    return days.isEmpty ? '' : ' every ' + days.map((d) => _dayNames[d - 1]).join(' and ');
  }

  Future<String> _openAlarmReview(String reason) async {
    final result = await _clockLaunch(const IntentSpec('android.intent.action.SHOW_ALARMS'));
    return switch (result) {
      'handedOff' => '$reason I asked Clock to open your alarm list. No alarm was changed.',
      'chooseClock' => '$reason Choose a Clock app to open your alarm list. No alarm was changed.',
      _ => '$reason No alarm was changed.',
    };
  }

  /// Android DAYS is weekly repetition, never a one-time calendar date.
  Future<String> Function()? _alarmByDay(String original) {
    if (!RegExp(r'\b' '$_dayWord' r's?\b|\b(?:weekends?|weekdays?|workdays?|school days?|the month)\b').hasMatch(original)) return null;
    if (RegExp(r'^(?:dont|do not) set\b[^;]*\balarm\b[^;]*;\s*(?:show|list|tell me)\b').hasMatch(original)) {
      return () => _openAlarmReview('Here is the review path only.');
    }
    if (RegExp(r'^(?:show(?: me)?|list|what|which)\b.*\balarms?\b').hasMatch(original)) {
      return () => _openAlarmReview('I cannot filter alarms by day here.');
    }
    // With its time said as well, it can be found.
    if (_alarmMove(original) != null) return null;
    if (RegExp(r'^(?:move|change|reschedule|edit|cancel|dismiss|delete|turn off|stop)\b.*\balarms?\b').hasMatch(original)) {
      return () => _openAlarmReview('I cannot safely identify that exact alarm.');
    }
    return null;
  }

  Future<String> _setAlarms(AlarmMeant a) async {
    final said = <String>[];
    for (final x in a.at) {
      said.add(await _alarmAt(x.hour, x.minute, a));
    }
    return said.join(' ');
  }

  /// One alarm of the request. Android's Clock request holds a time of day and weekly days, never a
  /// date, so a single alarm further off than its next time round is rung by Haley herself.
  Future<String> _alarmAt(int hour, int minute, AlarmMeant a, {String? reminder}) async {
    final now = _clock(), next = _nextAt(hour, minute, now), date = a.date;
    final as = reminder == null ? '' : ', called "$reminder", as your reminder';
    final alarm = (hour: hour, minute: minute, days: a.days, label: reminder ?? a.label);
    if (a.days.isNotEmpty) return _setAlarm(alarm, whenOverride: '${_describeAlarmDays(a.days)}$as');
    if (date == null) return _setAlarm(alarm, whenOverride: reminder == null ? null : ' ${_dayOf(next)}$as');
    final at = DateTime(date.year, date.month, date.day, hour, minute);
    if (!at.isAfter(now)) return '${clockTime(hour, minute)} has already passed today. Nothing was set.';
    if (at == next) {
      return _setAlarm(alarm, whenOverride: reminder != null ? ' ${_dayOf(at)}$as'
          : a.dayNamed ? ' on ${_dayNames[date.weekday % 7]} (one time)' : null);
    }
    final mine = await _quiet(() async => _own?.startAlarm(at, reminder ?? a.label));
    if (mine != null) {
      HaleyUndo.instance.did(() async {
        final hit = [for (final t in await _own!.alarms()) if (t.id == mine.id) t];
        if (hit.isEmpty) return const Undone.gone();
        if ((await _own.cancel(hit)).isEmpty) return const Undone.failed('I could not confirm the alarm stopped.');
        return const Undone.done('I cancelled that alarm.');
      });
      final first = await _quiet(_own!.firstDatedAlarm) ?? true;
      return '${reminder == null ? 'Alarm' : 'Reminder'} set for ${clockTime(hour, minute)} ${_dayOf(at)}${reminder == null ? '' : ', called "$reminder"'}.'
          '${first ? ' The Clock app does not take a date, so this one rings as my own notification and is not in its list. Ask what your alarms are and I will include it.' : ''}';
    }
    final why = 'The Clock app can only set the next ${clockTime(hour, minute)}, and that is ${_dayOf(next)}';
    return reminder != null
        ? '$why, so I did not set a reminder. Ask on the day, or set it in the Clock app.'
        : _openAlarmReview('$why.');
  }

  static bool _isNight(DateTime now) => now.hour < 5;
  static final _tomorrow = RegExp(r"(?:\b(?:for|on) )?\btomorrow(?:'?s)?\b(?: (morning|afternoon|evening|night)\b)?");

  /// "Tomorrow" said between midnight and dawn means the coming morning to some and the next date to
  /// others. For an alarm, a reminder or an event whose time is still ahead today, she asks which.
  Future<String> Function()? _tomorrowAtNight(String t) {
    final now = _clock(), said = _tomorrow.firstMatch(t);
    if (!_isNight(now) || said == null || t.contains('after tomorrow') || t.contains('from tomorrow') || RegExp('\\b(?:every|$_dayWord)\\b').hasMatch(t)) return null;
    ({int hour, int minute})? at;
    final event = calendarEvent(t, now);
    if (event != null) {
      if (!event.allDay) at = (hour: event.start.hour, minute: event.start.minute);
    } else if (RegExp('$_remindLead\\b').hasMatch(t)) {
      final w = HaleyTimeWords.read(HaleyTimeWords.plain(t), now, loose: false);
      if (w.times.length != 1) return null;
      at = HaleyTimeWords.settle(w.times.single, w, now, daytime: true);
    } else {
      final alarm = alarmMeant(t, now);
      if (alarm == null || alarm.at.isEmpty) return null;
      at = alarm.at.first;
    }
    if (at != null && !DateTime(now.year, now.month, now.day, at.hour, at.minute).isAfter(now)) return null;
    final next = DateTime(now.year, now.month, now.day + 1), part = said[1];
    String day(DateTime d) => '${_dayNames[d.weekday % 7]} the ${_nth(d.day)}';
    final first = at == null ? 'Today, ${day(now)}'
        : 'This ${at.hour < 12 ? 'morning' : at.hour < 17 ? 'afternoon' : 'evening'} at ${clockTime(at.hour, at.minute)}';
    final today = t.replaceRange(said.start, said.end, part == 'night' ? 'tonight' : part == null ? 'today' : 'this $part');
    final later = t.replaceRange(said.start, said.end, 'on ${_dayNames[next.weekday % 7].toLowerCase()}${part == null ? '' : ' $part'}');
    return () async => HaleyNameMatch.instance.ask('day', 'tomorrow', [first, day(next)], keep: false,
        (pick) async => (await answer(pick == first ? today : later))?.spoken ?? 'Say the day and the time again. Nothing was set.');
  }

  static String _nth(int n) => '$n${n ~/ 10 == 1 ? 'th' : switch (n % 10) { 1 => 'st', 2 => 'nd', 3 => 'rd', _ => 'th' }}';

  /// "today", "tomorrow", "on Friday, December 18".
  String _dayOf(DateTime at) {
    final now = _clock();
    final n = DateTime.utc(at.year, at.month, at.day).difference(DateTime.utc(now.year, now.month, now.day)).inDays;
    // After midnight both words are unclear, so the day is named too.
    final name = _isNight(now) ? ', ${_dayNames[at.weekday % 7]}' : '';
    if (n == 0) return 'today$name';
    if (n == 1) return 'tomorrow$name';
    final month = _months[at.month - 1];
    return 'on ${_dayNames[at.weekday % 7]}, ${month[0].toUpperCase()}${month.substring(1)} ${at.day}';
  }

  static final _clockOpen = RegExp(
      r'^(?:open|launch|show|display|start|see|get|pull|bring|put|go|take|let|give|run|switch)(?: me| us)?(?: see| into| over)?(?: up| to| open)? '
      r'(?:the |my |a )?(?:phones? |google |android |samsung |default )?clocks?(?: app| application)?(?: up| open)?(?: on (?:my|the) (?:phone|screen))?$');

  /// [said] only opens the Clock app ("open my clock").
  static bool opensClock(String said) => _clockOpen.hasMatch(_clean(said));

  /// The owner's Clock, the same one every alarm goes to; never a question which.
  Future<String> _openClock() async {
    final pkg = await _quiet(() => _clockChannel.invokeMethod<String>('clockPackage', 'android.intent.action.SET_ALARM'));
    if (pkg != null && await _launch(IntentSpec('android.intent.action.MAIN', package: pkg, category: 'android.intent.category.LAUNCHER'))) {
      _outcome = 'done';
      return 'Opening your clock.';
    }
    return await _launch(const IntentSpec('android.intent.action.SHOW_ALARMS')) ? 'Opening your clock.' : 'I could not open the Clock app.';
  }

  static const _askWords = {
    'what', 'whats', 'time', 'is', 'my', 'the', 'next', 'alarm', 'alarms', 'set', 'for', 'when', 'whens', 'will', 'does', 'go', 'going', 'off', 'ring',
    'do', 'i', 'have', 'an', 'any', 'on', 'are', 'am', 'there', 'a', 'tomorrow', 'tomorrows', 'today', 'tonight', 'morning', 'up', 'currently', 'now',
    'at', 'in', 'got', 'to', 'wake', 'waking', 'getting', 'get', 'tell', 'me', 'of', 'right',
  };
  static final _remindersAsked = RegExp(r'^(?:(?:what are|what|whats|show|show me|list|read|read me|tell me|check|open|see)(?: all| any| of)*(?: my| the)?|(?:do i have|have i got|are there)(?: any)?) reminders'
      r'(?: do i have| have i got| are there| are set| set)?(?: (?:for )?(?:today|tomorrow|this week))?$');
  static bool _alarmAsked(String t) =>
      RegExp(r'^(?:what|whats|when|whens|do i|is|are|am i|have i|will my|tell me)\b').hasMatch(t) &&
      RegExp(r'\balarms?\b|\b(?:wake|waking|get|getting) (?:me )?up\b').hasMatch(t) && t.split(' ').every(_askWords.contains);

  Future<String> _sayNextAlarm() async {
    final next = await _nextAlarm();
    if (next == null) return _showAlarms();
    final at = next.at, mine = await _mineSaid(at);
    if (at == null) return mine.isEmpty ? 'You have no alarm set.' : mine.trim();
    return 'Your next alarm is at ${clockTime(at.hour, at.minute)} ${_dayOf(at)}.$mine';
  }

  /// Haley's own dated alarms, besides the [next] one just named.
  Future<String> _mineSaid(DateTime? next) async {
    final now = _clock();
    final mine = [
      for (final t in await _myAlarms())
        if (t.ends.isAfter(now) && (next == null || t.ends.difference(next).inSeconds.abs() >= 60))
          '${clockTime(t.ends.hour, t.ends.minute)} ${_dayOf(t.ends)}${t.label == null ? '' : ' for ${t.label}'}'
    ];
    return mine.isEmpty ? '' : ' I will also ring at ${mine.join(', and at ')}.';
  }

  Future<String> _showAlarms() async {
    final at = (await _nextAlarm())?.at, mine = await _mineSaid(at);
    return _clockShow(const IntentSpec('android.intent.action.SHOW_ALARMS'), 'your alarms', _alarmTab, (where) =>
        '${at == null ? '' : 'Your next alarm is at ${clockTime(at.hour, at.minute)} ${_dayOf(at)}. '}$where$mine');
  }

  static final _snooze = RegExp(r'^(?:hit |press )?snooze(?: (?:the|my|this|that) alarm| it| that| alarm| button)?(?:(?: for)? (.+))?$');
  static const _offWord = r'(?:cancel|stop|delete|dismiss|turn off|shut off|switch off|remove|disable|kill|clear|silence|get rid of|end)';
  static final _offAlarm = RegExp('^$_offWord (.*?)\\balarms?\\b(.*)\$|^(?:turn|shut|switch) (.*?)\\balarms?\\b(.*) off\$');
  static const _whichWords = {'next', 'current', 'all', 'every', 'both', 'called', 'named', 'labeled', 'upcoming'};

  /// Turning an alarm off: the next one, all, one at a time of day, or one by its name. The Clock
  /// app looks it up itself and asks on its own screen when several fit.
  /// What [_switchOff] says when the alarm's switch is off now.
  static final _wentOff = RegExp(r'^(?:I turned off|Your clock now shows .* off\b)');

  Future<String> Function()? _alarmOff(String said) {
    final off = _alarmOffPlain(said);
    if (off == null || !RegExp(r'^(?:delete|remove|get rid of)\b').hasMatch(said)) return off;
    // Deleted from the Clock app, a repeating alarm could not be brought back: it is switched off, and that is said.
    return () async {
      final done = await off();
      return _wentOff.hasMatch(done) ? '$done ${done.startsWith(RegExp(r'(?:I turned off|Your clock now shows) \d')) ? 'They stay' : 'It stays'} in your list, switched off.' : done;
    };
  }

  Future<String> Function()? _alarmOffPlain(String said) {
    final m = _offAlarm.firstMatch(said);
    if (m == null) return null;
    final now = _clock();
    final w = HaleyTimeWords.read('${m[1] ?? m[3]} alarm ${m[2] ?? m[4]}', now);
    final words = [for (final x in w.rest.split(' ')) if (!_smallWords.contains(x) && !_whichWords.contains(x)) x];
    const action = 'android.intent.action.DISMISS_ALARM', mode = 'android.intent.extra.alarm.SEARCH_MODE';
    if (w.cannot || w.days.isNotEmpty || w.times.length > 1) return () => _openAlarmReview('I cannot safely identify that exact alarm.');
    if (w.times.length == 1) {
      if (words.isNotEmpty) return null;
      return () async {
        final x = w.times.single, next = (await _nextAlarm())?.at;
        // Without am or pm, the one Android is about to ring is meant when the time fits.
        final at = !x.marked && w.part == null && _sameOnDial(next, x)
            ? (hour: next!.hour, minute: next.minute) : HaleyTimeWords.settle(x, w, now, waking: true);
        final mine = [for (final t in await _myAlarms()) if (t.ends.hour == at.hour && t.ends.minute == at.minute) t];
        if (mine.isNotEmpty) {
          if ((await _own!.cancel(mine)).length != mine.length) return 'I could not confirm the matching alarms stopped.';
          return 'Cancelled your ${clockTime(at.hour, at.minute)} alarm.';
        }
        return _switchOff(at: at, extras: _atTime(at.hour, at.minute), asked: 'I asked the Clock app to turn off your ${clockTime(at.hour, at.minute)} alarm.');
      };
    }
    if (words.isNotEmpty) {
      final label = words.join(' ');
      return () async {
        final mine = _matching(await _myAlarms(), label);
        if (mine.isNotEmpty) {
          if ((await _own!.cancel(mine)).length != mine.length) return 'I could not confirm the matching alarms stopped.';
          return 'Cancelled the $label alarm.';
        }
        return _switchOff(label: label, extras: {mode: 'android.label', 'android.intent.extra.alarm.MESSAGE': label},
            asked: 'I asked the Clock app to turn off the $label alarm.');
      };
    }
    if (RegExp(r'\b(?:all|every|both)\b|\balarms$').hasMatch(said)) {
      return () async {
        final mine = await _myAlarms();
        final stopped = mine.isEmpty ? <int>{} : await _own!.cancel(mine);
        final clock = await _switchOff(extras: const {mode: 'android.all'}, asked: 'I asked the Clock app to turn off all your alarms.');
        if (mine.isEmpty) return clock;
        if (stopped.length != mine.length) return 'I could not confirm all my own alarms stopped. $clock';
        // Hers, for another day, were never in the Clock's list: said, or "there is no alarm" reads as nothing done.
        final hers = 'I cancelled ${mine.length == 1 ? 'the alarm' : 'the ${mine.length} alarms'} I was keeping for another day.';
        return clock.startsWith('There is no alarm') ? '$hers There is no other alarm in your clock.' : '$hers $clock';
      };
    }
    return () async {
      final mine = await _myAlarms(), next = await _nextAlarm(), at = next?.at;
      if (w.date != null && (at == null || DateTime(at.year, at.month, at.day) != w.date)) {
        return next != null && at == null ? 'You have no alarm set.' : _openAlarmReview('I do not see which alarm that is.');
      }
      if (mine.isNotEmpty && (!mine.first.ends.isAfter(_clock()) || next?.mine == true)) {
        if ((await _own!.cancel([mine.first])).isEmpty) return 'I could not confirm the alarm stopped.';
        return 'Cancelled your ${clockTime(mine.first.ends.hour, mine.first.ends.minute)} alarm.';
      }
      const asked = 'I asked the Clock app to turn off your next alarm.';
      if (next != null && at == null) return 'You have no alarm set.';
      // By its time, so the same alarm is meant whether the app does it or the switch is pressed.
      return at == null ? await _whichClock(() => _clockApp(const IntentSpec(action, extras: {mode: 'android.next'}), asked)) ??
              await _clockApp(const IntentSpec(action, extras: {mode: 'android.next'}), asked)
          : _switchOff(at: (hour: at.hour, minute: at.minute), extras: const {mode: 'android.next'}, asked: asked);
    };
  }

  static final _onAlarm = RegExp(r'^(?:turn|switch) (?:back )?on (.*?)\balarms?\b(.*)$|^(?:turn|switch) (.*?)\balarms?\b(.*?) (?:back )?on(?: again)?$|^(?:enable|reactivate) (.*?)\balarms?\b(.*)$');

  /// "Turn on my 4:44 AM alarm": one that is in the owner's Clock and switched off.
  Future<String> Function()? _alarmOn(String said) {
    final m = _onAlarm.firstMatch(said);
    if (m == null) return null;
    final now = _clock();
    final w = HaleyTimeWords.read('${m[1] ?? m[3] ?? m[5]} alarm ${m[2] ?? m[4] ?? m[6]}', now);
    const small = {'back', 'again'};
    final words = [for (final x in w.rest.split(' ')) if (x.isNotEmpty && !_smallWords.contains(x) && !_whichWords.contains(x) && !small.contains(x)) x];
    if (w.cannot || w.date != null || w.times.length > 1 || w.times.isNotEmpty && words.isNotEmpty) return () => _openAlarmReview('I cannot tell which alarm that is.');
    // "Turn on alarm sounds in the video": not an alarm at all.
    final after = (m[2] ?? m[4] ?? m[6])!.trim();
    if (w.times.isEmpty && after.isNotEmpty && !RegExp(r'^(?:called|named|labell?ed|for|again|back|please|now)\b').hasMatch(after)) return null;
    if (w.times.isEmpty && words.isEmpty) return () => _openAlarmReview('Tell me the time of the alarm to turn on.');
    final x = w.times.isEmpty ? null : w.times.single;
    return () => _switchOn(x == null ? null : HaleyTimeWords.settle(x, w, now, waking: true), x == null ? words.join(' ') : null);
  }

  Future<String> _switchOn(({int hour, int minute})? at, String? label) async {
    final ask = await _whichClock(() => _switchOn(at, label));
    if (ask != null) return ask;
    final name = at != null ? '${clockTime(at.hour, at.minute)} alarm' : '$label alarm';
    if (!await _launch(const IntentSpec('android.intent.action.SHOW_ALARMS'))) return 'The Clock app did not open.';
    final clock = await _clockNow();
    var r = await _alarmSwitch(on: true, hour: at?.hour, minute: at?.minute, label: label);
    // Its switch says so, and Android could not confirm it: only what was seen is said.
    final shown = r.state == 'shown';
    if (shown) r = (state: 'done', rows: r.rows);
    if (r.state == 'already') return 'Your $name is already on.';
    if (r.state != 'done' || r.rows.isEmpty) {
      return switch (r.state) {
        'missing' => 'There is no $name in your clock. Your alarms are open.',
        'several' => 'You have ${r.rows.length} like that. Your alarms are open, so switch on the one you mean.',
        'noScreen' => 'Your clock only opened its list. Switch the alarm on there, or turn on Haley Screen Control and I can do it.',
        _ => 'I could not switch it on, so your alarms are open.',
      };
    }
    final row = r.rows.single;
    HaleyUndo.instance.did(() async {
      if (await _clockNow() != clock) return const Undone.failed('That alarm is in the clock you used before, so I left it.');
      if (!await _launch(const IntentSpec('android.intent.action.SHOW_ALARMS'))) return const Undone.failed('The Clock app did not open.');
      final back = await _alarmSwitch(on: false, hour: row.hour, minute: row.minute, words: row.words);
      return const {'done', 'shown', 'already'}.contains(back.state)
          ? Undone.done('Your ${clockTime(row.hour, row.minute)} alarm is off again.')
          : Undone.failed('I could not switch the ${clockTime(row.hour, row.minute)} alarm off again.');
    });
    if (shown) return 'Your clock now shows the ${clockTime(row.hour, row.minute)} alarm on${row.words.isEmpty ? '' : ', ${row.words}'}.';
    return 'Your ${clockTime(row.hour, row.minute)} alarm is on${row.words.isEmpty ? '' : ', ${row.words}'}.';
  }

  /// Turns alarms off in the Clock app. An app that takes the request does it unseen; one that only
  /// opens its list has the switch pressed there (owner's phone, Dec 12). [asked] is what to say when
  /// the app did it itself.
  Future<String> _switchOff({({int hour, int minute})? at, String? label, required Map<String, Object> extras, required String asked, bool undoing = false, void Function(ClockRows)? seen}) async {
    // Which Clock is settled before any alarm is touched.
    final ask = await _whichClock(() => _switchOff(at: at, label: label, extras: extras, asked: asked, seen: seen));
    if (ask != null) return ask;
    final clock = await _clockNow();
    var shown = false;
    Future<ClockRows> press() async {
      final r = await _alarmSwitch(on: false, hour: at?.hour, minute: at?.minute, label: label);
      // Its switch says so, and Android could not confirm it: only what was seen is said.
      return (shown = r.state == 'shown') ? (state: 'done', rows: r.rows) : r;
    }

    Future<bool> still() async {
      final next = at == null ? null : (await _nextAlarm())?.at;
      return next != null && next.hour == at!.hour && next.minute == at.minute;
    }

    // Some Clocks delete a once-only alarm they turn off: gone from the list is then done, not missing.
    // Only Android's own next alarm proves it: this one before the request, and no longer after it.
    final there = await still();
    // Asked is enough to say after a request; an undo that cannot be seen is not a done one.
    final unseen = undoing && !there ? 'I asked the Clock app to turn that alarm off, but I cannot see whether it did. Look in your clock.' : asked;
    if (!await _launch(IntentSpec('android.intent.action.DISMISS_ALARM', extras: extras))) return 'The Clock app could not do that.';
    var r = await press();
    if (r.state == 'missing' && there && !await still()) return asked;
    if (r.state == 'quiet') {
      // Nothing shown, yet Android is about to ring it: a Clock that is only slow to open its list.
      if (!await still()) return unseen;
      r = await press();
      if (r.state == 'quiet') return await still() ? 'The Clock app did not turn your ${clockTime(at!.hour, at.minute)} alarm off.' : unseen;
    }
    // About to ring before she asked, off now: the app did it itself, and it is hers to undo.
    if (r.state == 'already' && there && r.rows.isNotEmpty) r = (state: 'done', rows: r.rows);
    seen?.call(r);
    final name = at != null ? '${clockTime(at.hour, at.minute)} alarm' : label != null ? '$label alarm' : 'alarms';
    if (r.state == 'already') return 'Your $name ${name == 'alarms' ? 'are' : 'is'} already off.';
    if (!undoing && r.rows.isNotEmpty && r.state != 'several') {
      HaleyUndo.instance.did(() async {
        if (await _clockNow() != clock) return const Undone.failed('That alarm is in the clock you used before, so I left it.');
        for (final x in r.rows) {
          if (!await _launch(const IntentSpec('android.intent.action.SHOW_ALARMS'))) return const Undone.failed('The Clock app did not open.');
          final back = await _alarmSwitch(on: true, hour: x.hour, minute: x.minute, words: x.words);
          if (!const {'done', 'shown', 'already'}.contains(back.state)) return Undone.failed('I could not switch the ${clockTime(x.hour, x.minute)} alarm back on.');
        }
        return Undone.done(r.rows.length == 1 ? 'Your ${clockTime(r.rows.single.hour, r.rows.single.minute)} alarm is on again.' : 'Your alarms are on again.');
      });
    }
    if (r.rows.isEmpty || r.state != 'done') {
      return switch (r.state) {
        'missing' => 'There is no ${name == 'alarms' ? 'alarm' : name} in your clock now. Your alarms are open.',
        'several' => 'You have ${r.rows.length} like that. Your alarms are open, so switch off the one you mean.',
        'noScreen' => 'Your clock only opened its list. Switch the alarm off there, or turn on Haley Screen Control and I can do it.',
        _ => 'I could not switch ${r.rows.isEmpty ? 'it' : 'all of them'} off, so your alarms are open.',
      };
    }
    if (r.rows.length > 1) return '${shown ? 'Your clock now shows' : 'I turned off'} ${r.rows.length} alarms${shown ? ' off' : ''}: ${[for (final x in r.rows) clockTime(x.hour, x.minute)].join(', ')}.';
    // Its days are said: switched off, a repeating alarm stays off.
    final x = r.rows.single;
    if (shown) return 'Your clock now shows the ${clockTime(x.hour, x.minute)} alarm off${x.words.isEmpty ? '' : ', ${x.words}'}.';
    return 'I turned off your ${clockTime(x.hour, x.minute)} alarm${x.words.isEmpty ? '' : ', ${x.words}'}.';
  }

  static bool _sameOnDial(DateTime? at, SaidTime x) => at != null && at.hour % 12 == x.hour % 12 && at.minute == x.minute;

  Future<List<HaleyTimer>> _myAlarms() async => await _quiet(() async => _own?.alarms()) ?? const [];

  /// The search Android defines for an alarm by its time: a twelve-hour clock with its half named.
  static Map<String, Object> _atTime(int hour, int minute) => {
        'android.intent.extra.alarm.SEARCH_MODE': 'android.time',
        'android.intent.extra.alarm.HOUR': hour > 12 ? hour - 12 : hour,
        'android.intent.extra.alarm.MINUTES': minute,
        'android.intent.extra.alarm.IS_PM': hour >= 12,
      };

  static final _move = RegExp(r'^(?:move|change|reschedule|push|switch|adjust|edit)(?: back| up)? (.*?)\balarms?\b(.*?) (?:back |up )?(?:to|till|until) (.+)$');

  static const _dayShort = ['sun', 'mon', 'tue', 'wed', 'thu', 'fri', 'sat'];

  /// What an alarm's row in the Clock app says beside its time: its days (Sunday is 1), and its name
  /// when that is all that stands before them. No days: it rings once.
  static ({List<int> days, String? label}) alarmRow(String words) {
    const day = r'(?:sun|mon|tue|wed|thu|fri|sat)(?:day|s|sday|nesday|rs|rsday|urday)?';
    final every = RegExp(r'\b(?:every ?day|daily)\b', caseSensitive: false).allMatches(words);
    final half = RegExp(r'\b(?:(weekdays?)|(weekends?))\b', caseSensitive: false).allMatches(words);
    final lists = RegExp('\\b$day(?:(?:,? and |, ?| ?- ?| to | )$day)*\\b', caseSensitive: false).allMatches(words).toList()
      ..sort((a, b) => (b.end - b.start) != (a.end - a.start) ? (b.end - b.start) - (a.end - a.start) : b.start - a.start);
    final Match hit;
    final days = <int>{};
    if (every.isNotEmpty) {
      hit = every.last;
      days.addAll([1, 2, 3, 4, 5, 6, 7]);
    } else if (lists.isNotEmpty) {
      hit = lists.first;
      final said = hit[0]!.toLowerCase();
      int of(Match d) => _dayShort.indexOf(d[0]!.substring(0, 3)) + 1;
      final named = [for (final d in RegExp(day).allMatches(said)) of(d)];
      if (named.length == 2 && RegExp(r' ?- ?| to ').hasMatch(said)) {
        for (var d = named.first;; d = d % 7 + 1) {
          days.add(d);
          if (d == named.last) break;
        }
      } else {
        days.addAll(named);
      }
    } else if (half.isNotEmpty) {
      hit = half.last;
      days.addAll(hit[1] != null ? [2, 3, 4, 5, 6] : [1, 7]);
    } else {
      return (days: const [], label: null);
    }
    final name = words.substring(0, hit.start).trim();
    final plain = hit.end == words.trimRight().length && name.length > 1 && name.length <= 60 &&
        !RegExp(r'\d|\b(?:alarms?|rings?|repeats?|on|off|in)\b', caseSensitive: false).hasMatch(name);
    return (days: days.toList()..sort(), label: plain ? name : null);
  }

  /// "Move my 7 alarm to 7:30": the old one is turned off, and the new one keeps its days and name.
  Future<String> Function()? _alarmMove(String said) {
    final m = _move.firstMatch(HaleyTimeWords.plain(said));
    if (m == null) return null;
    final now = _clock();
    final from = HaleyTimeWords.read('${m[1]} ${m[2]}'.replaceAll(RegExp(r'\b(?:weekday|weekend|every ?day|daily)\b'), ' '), now), to = HaleyTimeWords.read(m[3]!, now);
    if (to.times.length != 1 || from.times.length > 1 || !_small(from.rest) || !_small(to.rest) || (from.days.isNotEmpty && from.times.isEmpty) || to.cannot) return null;
    Future<String> move() async {
      final next = (await _nextAlarm())?.at;
      if (from.times.isEmpty && next == null) return _openAlarmReview('I cannot see which alarm to move.');
      final old = from.times.isEmpty || (!from.times.single.marked && _sameOnDial(next, from.times.single))
          ? (hour: next!.hour, minute: next.minute) : HaleyTimeWords.settle(from.times.single, from, now, waking: true);
      final x = to.times.single;
      // Without am or pm the new time stays on the old one's side of noon.
      final at = x.marked || to.part != null ? HaleyTimeWords.settle(x, to, now) : (hour: x.hour % 12 + (old.hour >= 12 ? 12 : 0), minute: x.minute);
      final was = clockTime(old.hour, old.minute);
      Future<String> put(List<int> days, String? label) =>
          _alarmAt(at.hour, at.minute, (at: [at], raw: to.times, days: days, date: to.date, label: label, cannot: false, dayNamed: false));
      bool taken(String said) => RegExp(r'^(?:I asked the Clock app to set|Alarm set)').hasMatch(said);
      final mine = [for (final t in await _myAlarms()) if (t.ends.hour == old.hour && t.ends.minute == old.minute) t];
      if (mine.isNotEmpty) {
        final set = await put(to.days, null);
        if (!taken(set)) return set;
        if ((await _own!.cancel(mine)).length != mine.length) return '$set I could not confirm the old alarm stopped.';
        return '$set The $was one is cancelled.';
      }
      // The old one first: its row in the clock is where its days are read.
      ClockRows? row;
      final off = await _switchOff(at: old, extras: _atTime(old.hour, old.minute), asked: '', seen: (r) => row = r);
      final seen = row != null && row!.rows.length == 1 ? row!.rows.single : null;
      final kept = seen == null ? null : alarmRow(seen.words);
      // "My Monday alarm", whose row could not be read: a new one for tomorrow would be the wrong day.
      if (seen == null && (from.days.isNotEmpty || from.date != null) && to.days.isEmpty && to.date == null && !_wentOff.hasMatch(off)) {
        return _openAlarmReview('I could not see your $was alarm in the Clock app.');
      }
      final set = await put(to.days.isNotEmpty ? to.days : to.date != null ? const [] : kept?.days ?? const [], kept?.label);
      final wentOff = _wentOff.hasMatch(off);
      if (!taken(set)) {
        if (!wentOff || seen == null) return set;
        await _launch(const IntentSpec('android.intent.action.SHOW_ALARMS'));
        final back = await _alarmSwitch(on: true, hour: seen.hour, minute: seen.minute, words: seen.words);
        return const {'done', 'shown', 'already'}.contains(back.state)
            ? '$set Your $was alarm is on as before.' : '$set Your $was alarm is off now; switch it on in the Clock app.';
      }
      if (wentOff) return '$set The $was one is off.';
      if (off.isEmpty) return '$set I also asked it to turn off the $was one. If that one repeats, only its next ring is off.';
      if (off.endsWith('already off.')) return '$set The $was one was already off.';
      if (row?.state == 'missing') return '$set There was no $was alarm in your clock.';
      return '$set The $was one is still on, and I could not see whether it repeats, so the new one rings ${to.days.isEmpty ? 'once' : 'on the days you said'}.';
    }

    return () async => await _whichClock(move) ?? await move();
  }

  static String clockTime(int hour, int minute) {
    final h = hour % 12 == 0 ? 12 : hour % 12;
    return '$h${minute == 0 ? '' : ':${minute.toString().padLeft(2, '0')}'} ${hour < 12 ? 'AM' : 'PM'}';
  }

  static const _weekdays = ['monday', 'tuesday', 'wednesday', 'thursday', 'friday', 'saturday', 'sunday'];

  /// "Add an event tomorrow at 3 pm called dentist", "schedule a meeting with Sam on Friday at 2",
  /// "put dentist on my calendar for December 12 at 10 am". Null when it is not a new event.
  static final _namedEvent = RegExp(r'^(?:add|create|make|schedule|set up|put in)(?: me)? (?:an? |my |the )?(?!(?:new|calendar|reminder|alarm|timer)\b)'
      r'((?:[a-z][a-z-]* ){1,3}(?:appointment|meeting|checkup|interview|class|party|visit)|(?:breakfast|brunch|lunch|dinner|coffee|drinks|meeting|appointment|interview|call)(?: with (?:(?!on |at |for |from |today|tonight|tomorrow|this |next )[a-z-]+ ?){1,3})?)'
      r'((?: (?:on|at|for|from|this|next|today|tonight|tomorrow)\b.*)?)$');

  /// An event with no day and no time said: asked for, never put on today by itself.
  static bool _undated(({String title, DateTime start, bool allDay, String said, String? calendar}) e, String t) =>
      e.allDay && e.said == 'today, all day' && !t.contains('today');

  static ({String title, DateTime start, bool allDay, String said, String? calendar})? calendarEvent(String t, DateTime now) {
    String? title;
    String rest;
    final a = RegExp(r'^(?:add|create|make|schedule|set up|book)(?: me)?(?: an?| a new| new)? (calendar event|event|appointment|meeting)(?: (?:to|in|on) (?:my |the )?(?:([a-z][a-z ]{1,24}?) )?calendar)?\b(.*)$').firstMatch(t);
    final b = RegExp(r'^(?:put|add) (.+?) (?:on|to|in) (?:my |the )?(?:([a-z][a-z ]{1,24}?) )?calendar\b(.*)$').firstMatch(t);
    var calendar = a?[2] ?? b?[2];
    if (const {'google', 'phone', 'own', 'main', 'my', 'the'}.contains(calendar)) calendar = null;
    var kind = 'Event';
    if (a != null) {
      kind = a[1] == 'meeting' ? 'Meeting' : a[1] == 'appointment' ? 'Appointment' : 'Event';
      rest = ' ${a[3]!.trim()} ';
    } else if (b != null) {
      title = b[1];
      rest = ' ${b[3]!.trim()} ';
    } else if (_namedEvent.firstMatch(t) case final c?) {
      // "Add dentist appointment on Friday at 2 PM", "schedule lunch with Sam tomorrow at noon".
      title = c[1];
      rest = ' ${c[2]!.trim()} ';
    } else {
      return null;
    }
    final named = RegExp(r' (?:called|named|titled|for|about) (.+?) ?$').firstMatch(rest);
    final dayRe = RegExp(r' (?:on |for |this |next )?(today|tonight|tomorrow|' '${_weekdays.join('|')}' r'|(?:' '${_months.join('|')}' r') \d{1,2}(?:st|nd|rd|th)?)(?= )');
    final timeRe = RegExp(r' (?:at|from) (\d{1,2}(?::\d{2})?(?: ?[ap]\.? ?m\.?)?|noon|midnight)(?= )');
    final day = dayRe.firstMatch(rest), time = timeRe.firstMatch(rest);
    String strip(String x) => (' $x ').replaceAll(dayRe, ' ').replaceAll(timeRe, ' ').replaceAll(RegExp(r'\s+'), ' ').trim();
    if (title == null && named != null) title = strip(named[1]!);
    if (title == null) {
      final w = RegExp(r' with (.+?) ?$').firstMatch(rest);
      if (w != null) title = '$kind with ${strip(w[1]!)}';
    }
    title = (title ?? kind).replaceFirst(RegExp(r'^(?:my|an?|the) '), '').trim();
    if (title.isEmpty || title.length > 80) return null;
    title = title[0].toUpperCase() + title.substring(1);
    var date = DateTime(now.year, now.month, now.day);
    final d = day?[1];
    if (d == 'tomorrow') {
      date = date.add(const Duration(days: 1));
    } else if (d != null && _weekdays.contains(d)) {
      var ahead = (_weekdays.indexOf(d) + 1 - now.weekday) % 7;
      if (ahead == 0) ahead = 7;
      date = date.add(Duration(days: ahead));
    } else if (d != null && d != 'today' && d != 'tonight') {
      final parts = d.split(' ');
      final m = _months.indexOf(parts[0]) + 1, dd = int.parse(parts[1].replaceAll(RegExp(r'\D'), ''));
      if (dd < 1 || dd > 31) return null;
      date = DateTime(now.year, m, dd);
      if (date.isBefore(DateTime(now.year, now.month, now.day))) date = DateTime(now.year + 1, m, dd);
    }
    final dayWords = d == null || d == 'today' || d == 'tonight'
        ? 'today'
        : d == 'tomorrow' ? 'tomorrow' : '${_weekdays[date.weekday - 1][0].toUpperCase()}${_weekdays[date.weekday - 1].substring(1, 3)} '
            '${_months[date.month - 1][0].toUpperCase()}${_months[date.month - 1].substring(1, 3)} ${date.day}';
    if (time == null) {
      if (d == 'tonight') return (title: title, start: date.add(const Duration(hours: 19)), allDay: false, said: 'tonight at 7 PM', calendar: calendar);
      return (title: title, start: date, allDay: true, said: '$dayWords, all day', calendar: calendar);
    }
    final at = parseAlarm('alarm at ${time[1]}', now);
    if (at == null) return null;
    var hour = at.hour;
    // "at 3" with no am or pm: afternoon for 1 to 7, as people mean it for appointments.
    if (!RegExp(r'[ap]\.? ?m|noon|midnight').hasMatch(time[1]!) && hour >= 1 && hour <= 7) hour += 12;
    if (d == 'tonight' && hour < 12) hour += 12;
    return (title: title, start: date.add(Duration(hours: hour, minutes: at.minute)), allDay: false,
        said: '$dayWords at ${clockTime(hour, at.minute)}', calendar: calendar);
  }

  static final _forget = RegExp(r"^(?:(?:oh |and )?i (?:(?:really |also )*(?:need|have|want|ought|got|gotta|must|should|would like)(?: to)?) (?:remember|not forget)|(?:help me |make sure (?:that )?i )remember"
      r"|(?:dont|do not) let me forget|(?:make sure (?:that )?)?i (?:dont|do not|must ?not|mustnt|cant|cannot|can not|shouldnt|should not|better not) (?:want to |wanna )?forget) (?:to |about |that i (?:need|have) to )(.+)$");

  /// "I need to remember to buy dog food", "don't let me forget to call Mom at 5": with a time it is
  /// a reminder, without one a line on the to-do list (owner's phone, Dec 12: her model thought
  /// about it for a quarter of a minute).
  Future<String> Function()? _keepInMind(String t) {
    final what = _forget.firstMatch(t)?[1]?.trim();
    if (what == null || what.isEmpty) return null;
    final plain = HaleyTimeWords.plain(what), timed = HaleyTimeWords.read(plain, _clock(), loose: false);
    if (HaleyTimeWords.length(plain) != null && RegExp(r'\bin \S').hasMatch(plain) || timed.times.length == 1 && !timed.cannot) return _reminder('remind me to $what');
    return () async {
      final added = await TodoService.instance.addTask(what);
      if (!await TodoService.instance.verifyTask(added)) return 'I could not confirm that was saved.';
      return 'I added "$what" to your to-do list.';
    };
  }

  static const _remindLead = r'^(?:(?:set|make|create|add)(?: me)? an? reminder|remind me|reminder)';

  /// "Remind me to X in 20 minutes", "remind me in an hour to X", "remind me to X at 5 pm",
  /// "set a reminder for 9 tomorrow to pay rent". Null when it is not a reminder.
  Future<String> Function()? _reminder(String t) {
    if (!RegExp(_remindLead + r'\b').hasMatch(t)) return null;
    String task(String x) => x.trim().replaceFirst(RegExp(r'^(?:to|about|that|for)\s+'), '').replaceFirst(RegExp(r'^i (?:need|have) to\s+'), '').trim();
    final body = HaleyTimeWords.plain(t.substring(RegExp(_remindLead).firstMatch(t)!.end)), now = _clock();
    // In a while: a labelled Clock timer.
    final l = HaleyTimeWords.length(body);
    if (l != null) {
      var before = body.substring(0, l.start), after = body.substring(l.end);
      final fromNow = RegExp(r'^ from(?: right)?(?: now)?\b').firstMatch(after);
      final inAWhile = RegExp(r'^$|\b(?:in|for|at) $').hasMatch(before) &&
          !RegExp(r'^ (?:before|after|past|prior|(?:to|till|until) (?:\d|noon|midnight))').hasMatch(after);
      if (fromNow != null || inAWhile) {
        before = before.replaceFirst(RegExp(r'\b(?:in|for|at) $'), '');
        after = after.substring(fromNow?.end ?? 0);
        final what = task('$before $after'.replaceAll(RegExp(r'\s+'), ' '));
        return () async {
          final said = await _setTimer(l.secs, what.isEmpty ? 'Haley reminder' : what);
          return said.startsWith('I asked Clock')
              ? 'I set a timer for ${_duration(l.secs)}${what.isEmpty ? '' : ' called "$what"'} in the Clock app to remind you.'
              : said;
        };
      }
    }
    // At a time: a labelled Clock alarm, repeating when days were said.
    final w = HaleyTimeWords.read(body, now, loose: false);
    if (w.times.length == 1 && !w.cannot) {
      final what = task(w.rest.replaceAll(RegExp(r'(?:\b(?:at|for|by|on|around|about|of) )*§'), ' ').replaceAll(RegExp(r'\s+'), ' '));
      final at = HaleyTimeWords.settle(w.times.single, w, now, daytime: true);
      return () => _alarmAt(at.hour, at.minute, (at: [at], raw: w.times, days: w.days, date: w.date, label: null, cannot: false, dayNamed: false),
          reminder: what.isEmpty ? 'Haley reminder' : what);
    }
    // A reminder with no time or a date further away: said plainly, nothing set.
    return () async => 'Tell me when: at a time ("remind me to call Mom at 5 pm", "every Monday at 8") '
        'or after a while ("remind me in 20 minutes to check the oven"). Nothing was set.';
  }

  Future<String> _setAlarm(({int hour, int minute, List<int> days, String? label}) a, {String? whenOverride}) async {
    final ask = await _whichClock(() => _setAlarm(a, whenOverride: whenOverride));
    if (ask != null) return ask;
    final status = await _clockLaunch(IntentSpec('android.intent.action.SET_ALARM', extras: {
      'android.intent.extra.alarm.HOUR': a.hour,
      'android.intent.extra.alarm.MINUTES': a.minute,
      'android.intent.extra.alarm.SKIP_UI': true,
      'android.intent.extra.alarm.MESSAGE': (a.label ?? 'Haley alarm').trim(),
      if (a.days.isNotEmpty) 'android.intent.extra.alarm.DAYS': a.days,
    }));
    if (status == 'chooseClock') return 'Choose a Clock app to finish setting the alarm.';
    if (status != 'handedOff') return 'The Clock app did not take the alarm.';
    // The day is always said, also when Android cannot confirm the alarm.
    final when = whenOverride ?? (a.days.isEmpty ? ' ${_dayOf(_nextAt(a.hour, a.minute, _clock()))}' : _describeAlarmDays(a.days));
    if (a.days.isEmpty) {
      final clock = await _clockNow();
      HaleyUndo.instance.did(() async {
        if (await _clockNow() != clock) return const Undone.failed('That alarm is in the clock you used before, so I left it.');
        final said = await _switchOff(at: (hour: a.hour, minute: a.minute), extras: _atTime(a.hour, a.minute), undoing: true,
            asked: 'I asked the Clock app to turn off the ${clockTime(a.hour, a.minute)} alarm.');
        // Handed over is not done: Android's next alarm still being this one says it is on.
        final still = (await _nextAlarm())?.at;
        if (still != null && still.hour == a.hour && still.minute == a.minute) return const Undone.failed('The Clock app did not turn that alarm off.');
        return RegExp(r'^I turned|^Your clock now shows|already off').hasMatch(said) || (said.startsWith('I asked') && !said.contains('cannot see')) ? Undone.done(said) : Undone.failed(said);
      });
      // Android knows which alarm rings next: when it is this one, it is certain to be set.
      final at = _nextAt(a.hour, a.minute, _clock());
      for (var i = 0; i < 4; i++) {
        final next = await _nextAlarm();
        if (next == null) break;
        if (next.at != null && next.at!.difference(at).inSeconds.abs() < 60) {
          return 'Alarm set for ${clockTime(a.hour, a.minute)}${whenOverride ?? ' ${_dayOf(at)}'}.';
        }
        // Another alarm comes first: nothing more to learn by waiting.
        if (next.at != null && next.at!.isBefore(at)) break;
        await Future<void>.delayed(const Duration(milliseconds: 300));
      }
    }
    return 'I asked the Clock app to set an alarm for ${clockTime(a.hour, a.minute)}$when.';
  }

  /// The names Clock apps give their timer and alarm tabs.
  static const _timerTab = ['Timer', 'Timers', 'Countdown'];
  static const _alarmTab = ['Alarm', 'Alarms'];

  Future<String> _clockApp(IntentSpec s, String done) async => await _launch(s) ? done : 'The Clock app could not do that.';

  /// Clock opened on a place in it ([what]: "your timers"; [tab]: the names its tab goes by).
  /// What she says of it ([say] gets that sentence) comes only after she has looked where she
  /// landed: there, she says so; elsewhere, which tab to tap; when she cannot tell, only what she
  /// asked (owner, Dec 30: never "Here are your alarms" and then that they did not show).
  Future<String> _clockShow(IntentSpec s, String what, List<String> tab, String Function(String where) say) async {
    final open = Stopwatch()..start();
    final launched = await _launch(s);
    debugPrint('[HaleyPanel] clock show launch ms=${open.elapsedMilliseconds} ok=$launched');
    if (!launched) return 'The Clock app could not do that.';
    final where = switch (await HaleyLanding.reach(tab)) {
      true => 'Here ${what.endsWith('s') ? 'are' : 'is'} $what in the Clock app.',
      false => 'I opened Clock, but it did not show its ${tab.first} tab; tap ${tab.first} there.',
      null => 'I asked Clock to open $what.',
    };
    return say(where);
  }


  Future<String> _openBrowserAddress(String address) {
    final scheme = RegExp(r'^https?://', caseSensitive: false);
    final url = scheme.hasMatch(address)
        ? address.replaceFirstMapped(scheme, (m) => m[0]!.toLowerCase())
        : 'https://$address';
    final host = Uri.tryParse(url)?.host;
    return _open(IntentSpec('android.intent.action.VIEW', data: url),
        host == null || host.isEmpty ? 'Opening the address in your browser.' : 'Opening $host in your browser.');
  }

  Future<String> _open(IntentSpec s, String done) async => await _launch(s) ? done : 'Android could not open that.';

  /// A key press is a request to Android, so [done] says what was asked, not what the screen
  /// shows. A [StateError] means it was sent but no answer came back: said, not retried.
  /// The recent apps page's own Clear all, pressed for the owner; left open for them when it has none.
  Future<String> _closeAll() async {
    try {
      if (await _closeRecents()) return 'I cleared your recent apps. Android may keep some running in the background.';
    } on Object {
      // The page itself is next.
    }
    return _key('recents', 'I could not press Clear all on this phone. Here are your recent apps: swipe them away, or tap Clear all.');
  }

  Future<String> _key(String key, String done) async {
    try {
      return await _screenKey(key) ? done : 'That needs Haley Screen Control, which is off. Turn it on in Permissions.';
    } on StateError catch (e) {
      return e.message;
    }
  }

  /// Flips [flip] through the shell and says only what the phone reports afterwards:
  /// null when the shell route is off (nothing ran), so Android's own switch opens instead.
  /// Turning Wi-Fi off can drop the shell's own connection: then the outcome is unknown and
  /// said so, with no retry.
  Future<String?> flipSwitch(PhoneSwitch flip, {bool undoing = false}) async {
    if ((await _shell('echo HALEY_READY'))?.contains('HALEY_READY') != true) return null;
    final was = await nativeSetting(flip.check) ?? (await _shell(flip.check))?.trim();
    final out = await _shell('${flip.command} >/dev/null 2>&1; sleep 1; ${flip.check}');
    var value = out?.trim();
    // A shell running as the app is refused the read: the app reads the switch itself.
    if (value == null || !(flip.onValues.contains(value) || flip.offValues.contains(value))) {
      value = await nativeSetting(flip.check) ?? value;
    }
    if (value == null || value.isEmpty) {
      return 'I asked Android to switch it ${flip.on ? 'on' : 'off'}, but I could not hear back, so I am not sure it changed. Check it in quick settings.';
    }
    // Only the documented values count: anything else is not a reading.
    // The whole reply must be exactly one value this setting reports.
    final isOn = flip.onValues.contains(value)
        ? true
        : flip.offValues.contains(value)
            ? false
            : null;
    if (isOn == null) {
      return 'I asked Android to switch it ${flip.on ? 'on' : 'off'}, but its reply was not clear, so I am not sure it changed. Check it in quick settings.';
    }
    if (isOn == flip.on) {
      if (!undoing) _switchBack(flip, was);
      return flip.done;
    }
    return 'Android did not switch it, so it is still ${isOn ? 'on' : 'off'}.';
  }

  Future<Undone> _flipBack(PhoneSwitch to, String name) async {
    final said = await flipSwitch(to, undoing: true);
    return said == to.done ? Undone.done('$name is ${to.on ? 'on' : 'off'} again.') : Undone.failed(said ?? 'I cannot reach my shell to switch it back.');
  }

  /// Leaves the way back for a switch that really changed. [was] is what it read before.
  void _switchBack(PhoneSwitch flip, String? was) {
    final before = flip.onValues.contains(was) ? true : flip.offValues.contains(was) ? false : null;
    if (before == null || before == flip.on) return;
    final name = flip.done.replaceFirst(RegExp(r' is (?:on|off)\.$'), '');
    final other = flip.command.contains('set_dnd')
        ? (command: 'cmd notification set_dnd ${before ? 'on' : 'off'}', done: 'Do Not Disturb is ${before ? 'on' : 'off'}.', fallback: '', check: flip.check, on: before, onValues: flip.onValues, offValues: flip.offValues)
        : switchFor('turn ${before ? 'on' : 'off'} ${name.toLowerCase()}');
    if (other == null) return;
    HaleyUndo.instance.did(() async {
      final now = await nativeSetting(flip.check) ?? (await _shell(flip.check))?.trim();
      if (now != null && !(flip.on ? flip.onValues : flip.offValues).contains(now)) return Undone.gone('$name has been changed since, so I left it.');
      final said = await flipSwitch(other, undoing: true);
      return said == other.done ? Undone.done('$name is ${before ? 'on' : 'off'} again.', redo: () async {
        final said = await flipSwitch(flip, undoing: true);
        return said == flip.done ? Undone.done(flip.done, redo: () => _flipBack(other, name)) : Undone.failed(said ?? 'I cannot reach my shell for that.');
      }) : Undone.failed(said ?? 'I cannot reach my shell to switch it back.');
    });
  }

  /// A phone switch the shell can flip: Wi-Fi, Bluetooth, airplane mode, location, auto-rotate,
  /// battery saver, each with the setting that reads it back. Dark mode stays Haley's own
  /// theme. [fallback] is said when there is no panel to open.
  static PhoneSwitch? switchFor(String t) {
    final m = RegExp(r'^(?:turn|switch|put) (on|off) (?:the |my )?(.+?)$|^(?:turn|switch|put) (?:the |my )?(.+?) (on|off)$|^(enable|disable) (?:the |my )?(.+?)$|^(.+?) (on|off)$').firstMatch(t);
    if (m == null) return null;
    final word = (m[1] ?? m[4] ?? m[5] ?? m[8])!;
    final on = word == 'on' || word == 'enable';
    final what = (m[2] ?? m[3] ?? m[6] ?? m[7])!.replaceFirst(RegExp(r' (?:mode|setting)$'), '');
    const off = "I can't switch that without Haley's shell. Turn the skill shell on in Skills, or switch it in Settings.";
    String state(String name) => '$name is ${on ? 'on' : 'off'}.';
    final r = switch (what) {
      // wifi_on 2 and 3 are Wi-Fi on, remembered across airplane mode.
      'wifi' || 'wi-fi' || 'wi fi' => ('cmd wifi set-wifi-enabled ${on ? 'enabled' : 'disabled'} || svc wifi ${on ? 'enable' : 'disable'}', 'Wi-Fi', 'settings get global wifi_on'),
      'bluetooth' => ('cmd bluetooth_manager ${on ? 'enable' : 'disable'} || svc bluetooth ${on ? 'enable' : 'disable'}', 'Bluetooth', 'settings get global bluetooth_on'),
      'airplane' || 'aeroplane' || 'flight' => ('cmd connectivity airplane-mode ${on ? 'enable' : 'disable'}', 'Airplane mode', 'settings get global airplane_mode_on'),
      'location' || 'gps' => ('cmd location set-location-enabled ${on ? 'true' : 'false'}', 'Location', 'cmd location is-location-enabled'),
      'auto rotate' || 'auto-rotate' || 'autorotate' || 'screen rotation' => ('settings put system accelerometer_rotation ${on ? 1 : 0}', 'Auto-rotate', 'settings get system accelerometer_rotation'),
      'battery saver' || 'power saving' => ('cmd power set-mode ${on ? 1 : 0}', 'Battery saver', 'settings get global low_power'),
      _ => null,
    };
    if (r == null) return null;
    final isWord = r.$3.startsWith('cmd location');
    final onValues = isWord ? const {'true'} : r.$2 == 'Wi-Fi' ? const {'1', '2', '3'} : r.$2 == 'Bluetooth' ? const {'1', '2'} : const {'1'};
    final offValues = isWord ? const {'false'} : const {'0'};
    return (command: r.$1, done: state(r.$2), fallback: off, check: r.$3, on: on, onValues: onValues, offValues: offValues);
  }

  /// Brightness through the shell (manual mode, 1 to 255), for the card outside the screen.
  static Future<bool> shellBrightness(Future<String?> Function(String) shell, double v) async {
    if ((await shell('echo HALEY_READY'))?.contains('HALEY_READY') != true) return false;
    final level = (v.clamp(0, 1) * 255).round().clamp(1, 255);
    // The level first, then manual mode, then both read back: a partial change is not "done".
    final out = await shell('settings put system screen_brightness $level && settings put system screen_brightness_mode 0; '
        'echo "\$(settings get system screen_brightness) \$(settings get system screen_brightness_mode)"');
    if (out?.trim() == '$level 0') return true;
    throw StateError('I asked Android to change the brightness, but I could not confirm it took.');
  }

  /// The shell command for a Screen Control key, or null when the shell has none for it.
  static String? shellKey(String key) => switch (key) {
        // Not back: with the wake panel up, a back key would close the panel, not the app behind it.
        // Screen Control makes the panel step out for it (HaleyMacroChannel.kt).
        'recents' => 'input keyevent KEYCODE_APP_SWITCH',
        'notifications' => 'cmd statusbar expand-notifications',
        'quick_settings' => 'cmd statusbar expand-settings',
        'lock' => 'input keyevent KEYCODE_SLEEP',
        _ => null,
      };

  Future<String> _brightnessAt(int p) async {
    const readLevel = 'settings get system screen_brightness', readMode = 'settings get system screen_brightness_mode';
    final level = int.tryParse(await nativeSetting(readLevel) ?? ''), auto = await nativeSetting(readMode) == '1';
    try {
      final ok = await _setBrightness(p / 100);
      final now = await nativeSetting(readLevel);
      if (ok && level != null && now != null) {
        HaleyUndo.instance.did(() async {
          if (await nativeSetting(readLevel) != now) return const Undone.gone('The brightness has changed since, so I left it.');
          if (!await _setBrightness(level / 255)) return const Undone.failed('I could not put the brightness back.');
          // Automatic brightness goes on again where her shell can do it.
          if (auto) await _shell('settings put system screen_brightness_mode 1');
          return const Undone.done('The brightness is back how it was.');
        });
      }
      return ok ? 'Brightness at $p percent.' : 'I could not change the brightness. For that, allow Modify system settings in Permissions.';
    } on StateError catch (e) {
      return e.message;
    }
  }

  /// When [said] ends, or null when no time can be read in it.
  DateTime? _endOf(String said) {
    final now = _clock(), t = HaleyTimeWords.plain(said);
    final long = said.startsWith('for ') ? HaleyTimeWords.length(t) : null;
    if (long != null) return long.secs < 60 || long.secs > 7 * 86400 ? null : now.add(Duration(seconds: long.secs));
    final w = HaleyTimeWords.read(said, now);
    if (w.cannot || w.days.isNotEmpty || w.times.length != 1) return null;
    final at = HaleyTimeWords.settle(w.times.single, w, now), d = w.date;
    final end = d == null ? _nextAt(at.hour, at.minute, now) : DateTime(d.year, d.month, d.day, at.hour, at.minute);
    return end.isAfter(now) ? end : null;
  }

  Future<String> _quietUntil(String mode, String said) async {
    final end = _endOf(said);
    if (end == null) return 'I did not catch when that should end, so I changed nothing. Say, for example, until 7 AM, or for two hours.';
    final done = await _ringer(mode, until: end);
    if (!done.contains(' is ')) return done;
    return _timed
        ? '${done.substring(0, done.length - 1)} until ${clockTime(end.hour, end.minute)} ${_dayOf(end)}.'
        : '$done I could not set its end, so it stays that way until you change it.';
  }

  /// Whether the phone took an end for the sound mode just set.
  bool _timed = false;

  Future<String> _ringer(String mode, {DateTime? until}) async {
    _timed = false;
    String? r;
    try {
      r = await _phone.invokeMethod<String>('ringer', {'mode': mode, 'until': ?until?.millisecondsSinceEpoch});
      if (r == 'OK_UNTIL') {
        _timed = true;
        r = 'OK';
      }
    } on PlatformException {
      r = null;
    } on MissingPluginException {
      r = null;
    }
    if (r != 'OK' && (mode == 'dnd_on' || mode == 'dnd_off')) {
      final said = await flipSwitch((command: 'cmd notification set_dnd ${mode == 'dnd_on' ? 'on' : 'off'}', done: mode == 'dnd_on' ? 'Do Not Disturb is on.' : 'Do Not Disturb is off.',
          fallback: '', check: 'settings get global zen_mode', on: mode == 'dnd_on',
          onValues: const {'1', '2', '3'}, offValues: const {'0'}));
      if (said != null) return said;
    }
    if (r == 'NEEDS_ACCESS') {
      await _launch(const IntentSpec('android.settings.NOTIFICATION_POLICY_ACCESS_SETTINGS'));
      return 'I need Do Not Disturb access for that. Android\'s page is open: switch Haley on, then ask again.';
    }
    if (r != 'OK') return 'I could not change the sound mode.';
    return switch (mode) {
      'vibrate' => 'The phone is on vibrate.',
      'silent' => 'The phone is silent.',
      'dnd_on' => 'Do Not Disturb is on.',
      'dnd_off' => 'Do Not Disturb is off.',
      _ => 'The ringer is back on.',
    };
  }

  Future<String> _call(String action) async {
    String? r;
    try {
      r = await _phone.invokeMethod<String>('call', {'action': action});
    } on PlatformException {
      r = null;
    } on MissingPluginException {
      r = null;
    }
    return switch (r) {
      'OK' => action == 'answer' ? 'Answering.' : 'Call ended.',
      'NO_CALL' => 'There is no call to end.',
      'NEEDS_PERMISSION' => 'Android is asking whether Haley may answer calls. Allow it, then ask again.',
      'LOCKED' => 'Unlock your phone before asking me to change the call.',
      'REVOKED' => 'Android did not allow the call action. Check Answer calls in Permissions.',
      'UNSUPPORTED' => 'This phone does not let apps answer calls.',
      _ => 'I could not do that with the call.',
    };
  }

  Future<Undone> _look(ThemeMode from, ThemeMode to) async {
    final s = SettingsService.instance;
    if (s.themeMode != from) return const Undone.gone();
    await s.setThemeMode(to);
    return Undone.done(switch (to) {
      ThemeMode.system => 'Haley follows your phone\'s light or dark look again.',
      ThemeMode.dark => 'Dark mode is on in Haley again.',
      ThemeMode.light => 'Light mode is on in Haley again.',
    }, redo: () => _look(to, from));
  }

  static final _lookWords = RegExp(r"^(?:(?:turn|switch) (?:on|off) |switch to |use |put on |go to |change to )?(?:the |my |a )?(?:phones? |(your |haleys? |hayleys? |haileys? ))?(dark|light) (?:mode|theme|look)(?: (?:on|off))?(?: (?:(?:on|for) (?:my |the |this )?phone|(?:in|on|for) (haley|hayley|hailey|you(?:r ?self)?)))?$");

  /// Keep direct settings behind the existing shell and direct-route switches,
  /// with the same read-back and Undo as a taught settings action.
  static Future<SettingSet> Function(bool on) phoneNightLight =
      (on) => HaleySkillPhone.routeSet('route:night_light', on);
  static Future<Object?> Function() readPhoneNightLight =
      () => HaleySkillPhone.routeRead('route:night_light');

  Future<String> _nightLight(HaleyPhoneNightLight ask) async {
    Future<String> display() => _open(
        const IntentSpec('android.settings.DISPLAY_SETTINGS'),
        'Here are your phone’s Display settings. Look for Night Light or Eye Comfort.');
    if (ask == HaleyPhoneNightLight.open) return display();
    if (ask == HaleyPhoneNightLight.status) {
      final value = await readPhoneNightLight();
      if (value is bool) return 'Night Light is ${value ? 'on' : 'off'}.';
      return display();
    }
    final on = ask == HaleyPhoneNightLight.on;
    return switch (await phoneNightLight(on)) {
      SettingSet.done => 'Night Light is ${on ? 'on' : 'off'}.',
      SettingSet.unknown => 'I could not confirm whether Night Light changed. Check the phone’s Display settings.',
      SettingSet.refused || SettingSet.notSent => await display(),
    };
  }

  /// The phone's dark theme, set by her fast route; tests answer for the phone.
  static Future<SettingSet> Function(bool dark) phoneLook = (dark) => HaleySkillPhone.routeSet('route:dark_theme', dark);

  /// "Dark mode" is the phone's, as anywhere else on it, and Haley goes along. Only when the owner
  /// says Haley's, or the phone's cannot be set from here, is it her own look alone.
  Future<String> _theme(bool dark, {bool hers = false}) => HaleyUndo.asOne(() async {
        if (!hers) {
          final set = await phoneLook(dark);
          if (set == SettingSet.done) {
            final s = SettingsService.instance, was = s.themeMode;
            if (was != ThemeMode.system && (was == ThemeMode.dark) != dark) {
              await s.setThemeMode(ThemeMode.system);
              HaleyUndo.instance.did(() => _look(ThemeMode.system, was));
            }
            return dark ? 'Dark theme is on.' : 'Dark theme is off.';
          }
          if (set == SettingSet.unknown) return 'I asked your phone for that, but could not see whether it changed.';
        }
        return _ownLook(dark);
      });

  Future<String> _ownLook(bool dark) async {
    final s = SettingsService.instance, was = s.themeMode, now = dark ? ThemeMode.dark : ThemeMode.light;
    await s.setThemeMode(now);
    if (was != now) HaleyUndo.instance.did(() => _look(now, was));
    return dark ? 'Dark mode is on in Haley.' : 'Light mode is on in Haley.';
  }

  /// "Where am I": the phone's own fix, said as it is. With online features on, the map app
  /// opens at that spot too; offline nothing leaves the phone.
  Future<String> _whereNow() async {
    Map<String, Object?>? r;
    try {
      r = await _locate();
    } on Object {
      r = null;
    }
    switch (r?['status']) {
      case 'denied':
        return 'Location permission is off. Turn it on for Haley in Permissions, then ask again.';
      case 'off':
        return 'Location is off on this phone. Turn it on in quick settings, then ask again.';
      case 'ok':
        break;
      default:
        return 'I could not get a location fix just now. Try again in a moment, outdoors if you can.';
    }
    final lat = (r!['lat'] as num).toDouble(), lon = (r['lon'] as num).toDouble();
    final acc = (r['accuracy'] as num?)?.toDouble() ?? -1;
    final at = '${lat.toStringAsFixed(5)}, ${lon.toStringAsFixed(5)}';
    final within = acc > 0 ? ', to within about ${acc.round()} meters' : '';
    if (_online() && await _launch(IntentSpec('android.intent.action.VIEW', data: 'geo:$lat,$lon?q=$lat,$lon'))) {
      return 'You are at $at$within. I opened it on your map.';
    }
    return 'You are at $at$within.';
  }

  Future<(String?, Map<String, Object?>?)> _fix() async {
    Map<String, Object?>? r;
    try {
      r = await _locate();
    } on Object {
      r = null;
    }
    return switch (r?['status']) {
      'ok' => (null, r),
      'denied' => ('Location permission is off. Turn it on for Haley in Permissions, then ask again.', null),
      'off' => ('Location is off on this phone. Turn it on in quick settings, then ask again.', null),
      _ => ('I could not get a location fix just now. Try again in a moment, outdoors if you can.', null),
    };
  }

  Future<String> _parkHere([String? spot]) async {
    final (why, r) = await _fix();
    // Said in words, it is kept without a fix too: a garage has none.
    if (r == null && spot == null) return '$why Nothing was saved.';
    final acc = (r?['accuracy'] as num?)?.toDouble();
    await (await SharedPreferences.getInstance()).setString(_parkKey,
        jsonEncode({'lat': ?r?['lat'], 'lon': ?r?['lon'], 'accuracy': ?acc, 'spot': ?spot, 'at': _clock().millisecondsSinceEpoch}));
    if (r == null) return 'Saved: you parked $spot. Say where did I park to hear it.';
    return 'Saved where you parked${acc != null && acc > 0 ? ', to within about ${acc.round()} meters' : ''}. '
        'Say where did I park to find it.';
  }

  static double _metresBetween(double la1, double lo1, double la2, double lo2) {
    final p1 = la1 * pi / 180, p2 = la2 * pi / 180, dl = (lo2 - lo1) * pi / 180;
    final a = sin((p2 - p1) / 2) * sin((p2 - p1) / 2) + cos(p1) * cos(p2) * sin(dl / 2) * sin(dl / 2);
    return 2 * 6371000 * asin(sqrt(a));
  }

  static String _compass(double la1, double lo1, double la2, double lo2) {
    final p1 = la1 * pi / 180, p2 = la2 * pi / 180, dl = (lo2 - lo1) * pi / 180;
    final deg = (atan2(sin(dl) * cos(p2), cos(p1) * sin(p2) - sin(p1) * cos(p2) * cos(dl)) * 180 / pi + 360) % 360;
    const names = ['north', 'north-east', 'east', 'south-east', 'south', 'south-west', 'west', 'north-west'];
    return names[((deg + 22.5) % 360 ~/ 45)];
  }

  static String _ago(Duration d) {
    if (d.inMinutes < 2) return 'just now';
    if (d.inMinutes < 60) return '${d.inMinutes} minutes ago';
    if (d.inHours < 48) return '${d.inHours} hour${d.inHours == 1 ? '' : 's'}${d.inMinutes % 60 >= 10 && d.inHours < 6 ? ' ${d.inMinutes % 60} minutes' : ''} ago';
    return '${d.inDays} days ago';
  }

  Future<String> _parkedWhere(bool go) async {
    final raw = (await SharedPreferences.getInstance()).getString(_parkKey);
    Map<String, Object?>? car;
    try {
      car = raw == null ? null : (jsonDecode(raw) as Map).cast<String, Object?>();
    } on FormatException {
      car = null;
    }
    final spot = car?['spot'] is String ? ' ${car!['spot']}' : '';
    if (car == null || car['lat'] is! num || car['lon'] is! num) {
      if (spot.isNotEmpty) return 'You parked$spot, ${_ago(_clock().difference(DateTime.fromMillisecondsSinceEpoch((car!['at'] as num?)?.toInt() ?? 0)))}.';
      return 'I do not have a parking spot saved. When you park, say "I parked here".';
    }
    final lat = (car['lat'] as num).toDouble(), lon = (car['lon'] as num).toDouble();
    final when = _ago(_clock().difference(DateTime.fromMillisecondsSinceEpoch((car['at'] as num?)?.toInt() ?? 0)));
    final (why, here) = await _fix();
    var said = 'You parked$spot${spot.isEmpty ? '' : ','} $when.';
    if (here != null) {
      final hl = (here['lat'] as num).toDouble(), ho = (here['lon'] as num).toDouble();
      final m = _metresBetween(hl, ho, lat, lon);
      final acc = max((here['accuracy'] as num?)?.toDouble() ?? 0, (car['accuracy'] as num?)?.toDouble() ?? 0);
      said = m <= max(25, acc)
          ? 'Your car should be right around here, within about ${max(25, acc).round()} meters. You parked$spot${spot.isEmpty ? '' : ','} $when.'
          : 'Your car is about ${m < 1000 ? '${(m / 10).round() * 10} meters' : '${(m / 1000).toStringAsFixed(1)} kilometers'} '
              '${_compass(hl, ho, lat, lon)} of you. You parked$spot${spot.isEmpty ? '' : ','} $when.';
    } else {
      said = '$said I cannot tell how far it is: ${why!.replaceFirst(RegExp(r' Try again.*$'), '')}';
    }
    if (go || _online()) {
      if (!_online()) return '$said Walking directions need the internet, and my online features are off.';
      if (go && await _launch(IntentSpec('android.intent.action.VIEW', data: 'google.navigation:q=$lat,$lon&mode=w'))) {
        return '$said Starting walking directions.';
      }
      if (await _launch(IntentSpec('android.intent.action.VIEW', data: 'geo:$lat,$lon?q=$lat,$lon(My car)'))) {
        return '$said I showed it on your map.';
      }
    }
    return said;
  }

  Future<String> _openSearch(String q, IntentSpec spec, String where) async {
    if (!_online()) {
      return HaleyInternetOffer.instance.offer('search for $q', lead: 'Searching needs the internet, and my online features are off.');
    }
    return await _launch(spec) ? 'Searching $where for $q.' : 'I could not open $where.';
  }

  Future<String> _navigateTo(String place) async {
    if (!_online()) {
      return HaleyInternetOffer.instance
          .offer('navigate to $place', lead: 'Directions need the internet, and my online features are off.');
    }
    final q = Uri.encodeComponent(place.trim());
    final app = await HaleyDefaultServices.instance.chosen(DefaultKind.maps);
    if (app != null) {
      // Waze takes a place by its own link; the rest by Android's.
      for (final link in [if (app.id == 'com.waze') 'https://waze.com/ul?q=$q&navigate=yes' else 'google.navigation:q=$q', 'geo:0,0?q=$q']) {
        if (await _launch(IntentSpec('android.intent.action.VIEW', data: link, package: app.id))) {
          return link.startsWith('geo') ? 'Showing $place in ${app.name}.' : 'Starting directions to $place in ${app.name}.';
        }
      }
    }
    if (await _launch(IntentSpec('android.intent.action.VIEW', data: 'google.navigation:q=$q'))) return 'Starting directions to $place.';
    return await _launch(IntentSpec('android.intent.action.VIEW', data: 'geo:0,0?q=$q'))
        ? 'Showing $place in your maps app.'
        : 'No maps app is installed.';
  }

  static (IntentSpec, String)? _panel(String said) {
    // "Turn bluetooth off" is "turn off bluetooth".
    final t = said.replaceFirstMapped(RegExp(r'^(turn|switch) (?:the |my )?(.+?) (on|off)$'), (m) => '${m[1]} ${m[3]} ${m[2]}');
    bool m(String p) => RegExp(p).hasMatch(t);
    if (m(r'^(?:turn (?:on|off)|switch (?:on|off)|enable|disable|toggle|open) (?:the )?(?:wi-?fi|wifi|internet)(?: settings)?$|^wi-?fi (?:on|off)$')) {
      return (const IntentSpec('android.settings.panel.action.WIFI'), "Here is Android's Wi-Fi switch. Android lets only you turn it on or off.");
    }
    if (m(r'^(?:turn (?:on|off)|switch (?:on|off)|enable|disable|toggle|open) (?:the )?bluetooth(?: settings)?$|^bluetooth (?:on|off)$')) {
      return (const IntentSpec('android.settings.BLUETOOTH_SETTINGS'), "Here is Android's Bluetooth page. Android lets only you switch it.");
    }
    if (m(r'^(?:turn (?:on|off)|enable|disable|toggle|open) (?:the )?(?:airplane|aeroplane|flight) mode(?: settings)?$')) {
      return (const IntentSpec('android.settings.AIRPLANE_MODE_SETTINGS'), 'Here is the airplane mode switch.');
    }
    if (m(r'^(?:turn (?:on|off)|enable|disable|open) (?:the |my )?(?:mobile )?hotspot(?: settings)?$')) {
      return (const IntentSpec('android.settings.TETHER_SETTINGS'), 'Here are the hotspot settings.');
    }
    if (m(r'^(?:turn (?:on|off)|enable|disable|open) (?:the )?(?:battery saver|power saving)(?: mode| settings)?$')) {
      return (const IntentSpec('android.settings.BATTERY_SAVER_SETTINGS'), 'Here is battery saver.');
    }
    if (m(r'^(?:turn (?:on|off)|enable|disable|open) (?:the )?(?:location|gps)(?: settings)?$')) {
      return (const IntentSpec('android.settings.LOCATION_SOURCE_SETTINGS'), 'Here are the location settings.');
    }
    if (m(r'^(?:turn (?:on|off) |open )?(?:auto[- ]?rotate|screen rotation)(?: settings)?$|^(?:open|show) (?:the |my )?(?:display|screen|brightness|screen brightness) settings$')) {
      return (const IntentSpec('android.settings.DISPLAY_SETTINGS'), 'Here are the display settings.');
    }
    if (m(r'^(?:make|turn|set) (?:the |my )?(?:phone |phones )?(?:text|font|letters|words|writing|text size|font size) (?:bigger|larger|smaller|up|down)(?: on (?:my|the) (?:phone|screen))?$'
        r'|^(?:increase|decrease|raise|lower|change|reduce) (?:the |my )?(?:phone |phones )?(?:text|font) size(?: on (?:my|the) (?:phone|screen))?$|^(?:bigger|larger|smaller) (?:text|font)$')) {
      return (const IntentSpec('android.settings.DISPLAY_SETTINGS'), 'Here are the display settings. The text size is under Display size and text.');
    }
    if (m(r'^(?:turn (?:on|off)|switch (?:on|off)|enable|disable|open) (?:the )?nfc(?: settings)?$|^nfc (?:on|off)$')) {
      return (const IntentSpec('android.settings.NFC_SETTINGS'), 'Here is the NFC switch. Android lets only you turn it on or off.');
    }
    if (m(r'^(?:how much (?:mobile |cellular )?data (?:have i|did i|am i) (?:used|using|use)(?: this month)?|(?:show|check|open) (?:my )?(?:mobile )?data usage)$')) {
      return (const IntentSpec('android.settings.DATA_USAGE_SETTINGS'), 'I cannot read your data use myself, so here is the Android data usage page.');
    }
    if (m(r'^(?:redial|call back|ring back)(?: the last (?:number|caller|call))?$')) {
      return (const IntentSpec('android.intent.action.DIAL'), 'I opened your Phone app. The last number is at the top of Recents; tap it to call.');
    }
    if (m(r'^(?:open|show) (?:the |my )?(?:sound|volume|media volume|audio) settings$')) return (const IntentSpec('android.settings.SOUND_SETTINGS'), 'Here are the sound settings.');
    // "open settings" stays with Jarvis's app opener.
    return null;
  }

  // ---- quick answers -------------------------------------------------------

  static const _months = ['january', 'february', 'march', 'april', 'may', 'june', 'july', 'august', 'september', 'october', 'november', 'december'];

  static final _whatDay = RegExp(
      r'^(?:(?:what|which) (?:day|date)(?: of the week)? (?:is|was|does|did|will)|when is|whens|when was|when does|what day is it on) (.+?)(?: fall(?: on)?| land(?: on)?| be(?: on)?| on)?$');

  /// The date [s] names: a holiday or a month and day. In [year] when given, else the next one
  /// to come (today counts).
  DateTime? _date(String s, {int? year}) {
    final now = _clock();
    final t = s.replaceAll("'", '').replaceAll(RegExp(r'\b(the|next|this)\b'), '').replaceAllMapped(RegExp(r'(\d+)(?:st|nd|rd|th)\b'), (m) => m[1]!).replaceAll(RegExp(r'\s+'), ' ').trim();
    final today = DateTime(now.year, now.month, now.day);
    DateTime pick(DateTime Function(int year) on) {
      if (year != null) return on(year);
      final d = on(now.year);
      return d.isBefore(today) ? on(now.year + 1) : d;
    }
    DateTime upcoming(int month, int day) => pick((y) => DateTime(y, month, day));
    // The nth (1..4) or last (-1) given weekday of a month.
    DateTime nth(int y, int month, int weekday, int n) {
      if (n > 0) {
        // By day number, not by adding hours: a clock change in the month must not move it.
        return DateTime(y, month, 1 + (weekday - DateTime(y, month, 1).weekday + 7) % 7 + 7 * (n - 1));
      }
      final last = DateTime(y, month + 1, 0);
      return DateTime(y, month, last.day - (last.weekday - weekday + 7) % 7);
    }
    DateTime easter(int y) {
      final a = y % 19, b = y ~/ 100, c = y % 100, d = b ~/ 4, e = b % 4, f = (b + 8) ~/ 25, g = (b - f + 1) ~/ 3;
      final h = (19 * a + b - d - g + 15) % 30, i = c ~/ 4, k = c % 4, l = (32 + 2 * e + 2 * i - h - k) % 7, m = (a + 11 * h + 22 * l) ~/ 451;
      return DateTime(y, (h + l - 7 * m + 114) ~/ 31, (h + l - 7 * m + 114) % 31 + 1);
    }
    switch (t) {
      case 'christmas' || 'christmas day' || 'xmas':
        return upcoming(12, 25);
      case 'christmas eve':
        return upcoming(12, 24);
      case 'new year' || 'new years' || 'new years day':
        return upcoming(1, 1);
      case 'new years eve':
        return upcoming(12, 31);
      case 'halloween':
        return upcoming(10, 31);
      case 'valentines day' || 'valentines':
        return upcoming(2, 14);
      case 'st patricks day' || 'saint patricks day':
        return upcoming(3, 17);
      case 'independence day' || 'fourth of july' || '4 of july' || 'july fourth':
        return upcoming(7, 4);
      case 'juneteenth':
        return upcoming(6, 19);
      case 'veterans day':
        return upcoming(11, 11);
      case 'thanksgiving' || 'thanksgiving day':
        return pick((y) => nth(y, 11, DateTime.thursday, 4));
      case 'black friday':
        return pick((y) => DateTime(y, 11, nth(y, 11, DateTime.thursday, 4).day + 1));
      case 'memorial day':
        return pick((y) => nth(y, 5, DateTime.monday, -1));
      case 'labor day':
        return pick((y) => nth(y, 9, DateTime.monday, 1));
      case 'mothers day':
        return pick((y) => nth(y, 5, DateTime.sunday, 2));
      case 'fathers day':
        return pick((y) => nth(y, 6, DateTime.sunday, 3));
      case 'martin luther king day' || 'mlk day' || 'martin luther king jr day':
        return pick((y) => nth(y, 1, DateTime.monday, 3));
      case 'presidents day':
        return pick((y) => nth(y, 2, DateTime.monday, 3));
      case 'columbus day' || 'indigenous peoples day':
        return pick((y) => nth(y, 10, DateTime.monday, 2));
      case 'easter' || 'easter sunday':
        return pick(easter);
      case 'good friday':
        return pick((y) {
          final e = easter(y);
          return DateTime(y, e.month, e.day - 2);
        });
    }
    for (final (i, name) in _months.indexed) {
      final a = RegExp('^$name (\\d{1,2})\$').firstMatch(t) ?? RegExp('^(\\d{1,2}) (?:of )?$name\$').firstMatch(t);
      if (a != null) {
        final day = int.parse(a.group(1)!);
        if (day >= 1 && day <= 31) return upcoming(i + 1, day);
      }
    }
    return null;
  }

  String daysUntil(DateTime d) {
    final now = _clock();
    // In UTC, where every day has 24 hours: a clock change in between must not lose a day.
    final n = DateTime.utc(d.year, d.month, d.day).difference(DateTime.utc(now.year, now.month, now.day)).inDays;
    if (n == 0) return 'That is today.';
    if (n == 1) return 'That is tomorrow.';
    return '$n days, on ${_months[d.month - 1][0].toUpperCase()}${_months[d.month - 1].substring(1)} ${d.day}.';
  }

  static String _fmt(double v) {
    if (v == v.roundToDouble() && v.abs() < 1e15) return v.toInt().toString();
    return v.toStringAsFixed(v.abs() >= 100 ? 2 : 4).replaceFirst(RegExp(r'0+$'), '').replaceFirst(RegExp(r'\.$'), '');
  }

  /// A sum, percentage or unit conversion worked out on the phone, or null when [expression]
  /// is not one ("25% of 140", "12 times 4", "5 miles to km"). Never a guess.
  static String? calculate(String expression) {
    final raw = figures(_clean(expression));
    final t = raw.startsWith('whats ') || raw.startsWith('what is ') ? raw : 'whats $raw';
    final po = _percentOf.firstMatch(t);
    if (po != null) return '${_fmt(double.parse(po.group(1)!) / 100 * double.parse(po.group(2)!))}.';
    final ar = _arith.firstMatch(t);
    if (ar != null) return arithmetic(double.parse(ar.group(1)!), ar.group(2)!, double.parse(ar.group(3)!));
    final cv = _convert.firstMatch(_unitQuestion(raw));
    if (cv != null) return convert(double.parse(cv.group(1)!), cv.group(2)!, cv.group(3)!);
    return null;
  }

  /// The owner's birthday as saved in her memory. Replaced in tests.
  static Future<String?> Function() birthday = () async {
    try {
      final saved = await HaleyMemory.instance.factFor('when is my birthday');
      return saved?.subject == 'birthday' ? saved!.value : null;
    } on Object {
      return null;
    }
  };

  /// "The square root of 144", "12 squared", "2 to the power of 10".
  static String? powers(String t) {
    final root = RegExp(r'^(?:whats |what is |calculate )?(?:the )?square root of (\d+(?:\.\d+)?)$').firstMatch(t);
    if (root != null) return '${_fmt(double.parse(sqrt(double.parse(root[1]!)).toStringAsFixed(4)))}.';
    final m = RegExp(r'^(?:whats |what is |calculate )?(\d+(?:\.\d+)?) (squared|cubed|(?:raised )?to the (?:power of )?(\d{1,2})(?:st|nd|rd|th)?(?: power)?)$').firstMatch(t);
    if (m == null) return null;
    final r = pow(double.parse(m[1]!), m[2] == 'squared' ? 2 : m[2] == 'cubed' ? 3 : int.parse(m[3]!)).toDouble();
    return r.isFinite && r < 1e15 ? '${_fmt(double.parse(r.toStringAsFixed(4)))}.' : null;
  }

  static String arithmetic(double a, String op, double b) {
    final r = switch (op) {
      'plus' || '+' => a + b,
      'minus' || '-' => a - b,
      'times' || 'x' || '*' || 'multiplied by' => a * b,
      _ => b == 0 ? double.nan : a / b,
    };
    return r.isNaN ? 'You cannot divide by zero.' : '${_fmt(r)}.';
  }

  static const _units = <String, (String, double)>{
    'second': ('time', 1), 'seconds': ('time', 1), 'minute': ('time', 60), 'minutes': ('time', 60),
    'hour': ('time', 3600), 'hours': ('time', 3600), 'day': ('time', 86400), 'days': ('time', 86400),
    'week': ('time', 604800), 'weeks': ('time', 604800), 'year': ('time', 31536000), 'years': ('time', 31536000),
    'km': ('length', 1000), 'kilometer': ('length', 1000), 'kilometers': ('length', 1000), 'kilometres': ('length', 1000),
    'm': ('length', 1), 'meter': ('length', 1), 'meters': ('length', 1), 'metres': ('length', 1),
    'cm': ('length', 0.01), 'centimeters': ('length', 0.01), 'centimetres': ('length', 0.01),
    'mile': ('length', 1609.344), 'miles': ('length', 1609.344), 'mi': ('length', 1609.344),
    'foot': ('length', 0.3048), 'feet': ('length', 0.3048), 'ft': ('length', 0.3048),
    'inch': ('length', 0.0254), 'inches': ('length', 0.0254), 'in': ('length', 0.0254),
    'yard': ('length', 0.9144), 'yards': ('length', 0.9144),
    'kg': ('mass', 1000), 'kilo': ('mass', 1000), 'kilos': ('mass', 1000), 'kilograms': ('mass', 1000),
    'g': ('mass', 1), 'grams': ('mass', 1), 'gram': ('mass', 1),
    'lb': ('mass', 453.59237), 'lbs': ('mass', 453.59237), 'pound': ('mass', 453.59237), 'pounds': ('mass', 453.59237),
    'oz': ('mass', 28.349523125), 'ounce': ('mass', 28.349523125), 'ounces': ('mass', 28.349523125),
    'l': ('volume', 1000), 'liter': ('volume', 1000), 'liters': ('volume', 1000), 'litres': ('volume', 1000),
    'ml': ('volume', 1), 'milliliters': ('volume', 1), 'millilitres': ('volume', 1),
    'cup': ('volume', 236.588), 'cups': ('volume', 236.588), 'gallon': ('volume', 3785.41), 'gallons': ('volume', 3785.41),
    'tablespoon': ('volume', 14.7868), 'tablespoons': ('volume', 14.7868), 'teaspoon': ('volume', 4.92892), 'teaspoons': ('volume', 4.92892),
  };

  static String? _temp(String u) => switch (u) {
        'c' || '°c' || 'celsius' || 'degrees celsius' || 'centigrade' => 'c',
        'f' || '°f' || 'fahrenheit' || 'degrees fahrenheit' => 'f',
        _ => null,
      };

  static String? convert(double v, String from, String to) {
    final tf = _temp(from), tt = _temp(to);
    if (tf != null && tt != null && tf != tt) {
      final r = tf == 'c' ? v * 9 / 5 + 32 : (v - 32) * 5 / 9;
      return '${_fmt(v)} degrees ${tf == 'c' ? 'Celsius' : 'Fahrenheit'} is ${_fmt(double.parse(r.toStringAsFixed(1)))} degrees ${tt == 'c' ? 'Celsius' : 'Fahrenheit'}.';
    }
    var a = _units[from], b = _units[to];
    if (a == null || b == null) return null;
    // Ounces in a cup or a gallon are fluid ounces.
    const fluid = {'oz', 'ounce', 'ounces'}, fluidOunce = ('volume', 29.5735);
    final poured = a.$1 != b.$1 && (fluid.contains(from) && b.$1 == 'volume' || fluid.contains(to) && a.$1 == 'volume');
    if (poured) fluid.contains(from) ? a = fluidOunce : b = fluidOunce;
    if (a.$1 != b.$1) return null;
    final r = v * a.$2 / b.$2;
    return '${_fmt(v)} ${poured && fluid.contains(from) ? 'fluid ' : ''}$from is ${_fmt(double.parse(r.toStringAsPrecision(4)))} ${poured && fluid.contains(to) ? 'fluid ' : ''}$to.';
  }

  /// A short spoken overview, from the skill book's ready and working areas.
  static final _ability = RegExp(
      r'^(?:(?:do you have|have you got) (?:the |an? )?(?:ability|capability|feature|power|skill) (?:to |for |of )|(?:are you|would you be) (?:able to|capable of) |do you (?:know how to|support) |is it possible for you to |is there a way for you to )(.{3,120})$');

  /// Whether she can do [skill], in her own words, with something to say for it.
  static String ability(HaleySkill skill) {
    final example = skill.say.isEmpty ? '' : ' Say, for example, "${skill.say.first}".';
    if (skill.status == SkillStatus.notBuilt) return 'Not yet: ${skill.title.toLowerCase()} is not built in.';
    final part = skill.status == SkillStatus.partial && skill.gap.isNotEmpty ? ' Only part of it works so far.' : '';
    return 'Yes, I can do that.$part$example';
  }


  static String _recentHelp() => [
    for (final (_, label, words) in HaleySkillBook.recentHelp) '$label: "$words".',
    for (final (_, label, words) in HaleySkillBook.recentCopyHelp)
      if (HaleyOwnerActions.wants(words)) '$label: "$words".',
  ].join(' ');

  static String help() {
    final areas = <String>{for (final s in HaleySkillBook.all) if (s.status != SkillStatus.notBuilt) s.area};
    return 'I can talk with you, remember things, set alarms and timers, open apps, take notes and to-dos, '
        'read and chart documents, make pictures and sounds, translate, control volume, brightness and the flashlight, '
        'and run your saved workflows. Areas I cover: ${areas.join(', ')}. '
        'Here are recent commands to try. ${_recentHelp()} '
        'Some actions need the right permission, a supported device, or your approval. The full skill book is in Haley settings.';
  }
}
