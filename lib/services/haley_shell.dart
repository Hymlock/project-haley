import 'package:flutter/services.dart';
import 'package:permission_handler/permission_handler.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'haley_notes_check.dart';
import 'system_control_service.dart';

// Haley's shell route: commands run with the phone's own shell rights. Two backends, tried in
// this order: her built-in shell (an ADB client inside the app, paired once over Wireless
// debugging, no PC and no other app), then Shizuku when that app is running. Both stay
// unused until the owner turns the shell route on.

/// One home-screen shortcut as the phone itself describes it.
class HaleyShortcut {
  const HaleyShortcut({required this.label, required this.package, this.action, this.data, this.component, this.needsExtras = false});
  final String label, package;
  final String? action, data, component;

  /// The shortcut carries extra values the phone does not print: only a tap can start it.
  final bool needsExtras;
}

class HaleyShell {
  const HaleyShell._();

  static const _adb = MethodChannel('haley/adb');

  /// The owner's switch for the shell route. On by default (owner, Dec 10); it does
  /// nothing until a shell is connected, and Permissions shows which.
  static const switchKey = 'haley_skill_shell';

  static Future<bool> on() async {
    try {
      final prefs = await SharedPreferences.getInstance();
      await prefs.reload();
      return prefs.getBool(switchKey) ?? true;
    } on Object {
      return false;
    }
  }

  static Future<void> turn(bool value) async {
    final prefs = await SharedPreferences.getInstance();
    await prefs.setBool(switchKey, value);
  }

  /// The built-in shell as the phone reports it: paired, connected, wireless (debugging
  /// on), wifi, error. Haley never switches Wireless debugging on herself.
  static Future<Map<String, Object?>> status() async {
    try {
      return (await _adb.invokeMapMethod<String, Object?>('status')) ?? const {};
    } on Object {
      return const {};
    }
  }

  /// Which backend would run a command now: 'built-in', 'shizuku' or null (none ready).
  static Future<String?> backend() async {
    if (!await on()) return null;
    try {
      if (await _adb.invokeMethod<bool>('connect') == true) return 'built-in';
    } on Object {
      // Not this phone, or the shell is not built in: Shizuku may still be there.
    }
    return await SystemControlService.instance.runShizukuCommand('echo ok', ask: false) != null ? 'shizuku' : null;
  }

  /// Runs one command and returns what it printed. Null when the route is off or no backend
  /// is ready (nothing was run).
  static Future<String?> run(String command, {Duration timeout = const Duration(seconds: 20), bool ask = false}) async {
    if (!await on()) return null;
    try {
      final out = await _adb.invokeMethod<String>('run', {'command': command, 'timeoutMs': timeout.inMilliseconds});
      if (out != null) return out;
    } on Object {
      // Fall through to Shizuku.
    }
    final viaShizuku = await SystemControlService.instance.runShizukuCommand(command, ask: ask);
    // The route is on but no shell answered: the owner is told, with the one-tap Restart
    // (owner, Dec 10: "Haley should tell the user when this system has failed"). At most
    // once every ten minutes.
    if (viaShizuku == null && DateTime.now().difference(_toldAt) > const Duration(minutes: 10)) {
      _toldAt = DateTime.now();
      unavailable = true;
      await tellOff();
    }
    return viaShizuku;
  }

  /// Ends an app without losing what it has scheduled. Android's hard stop wipes an app's alarms too:
  /// "close the clock" would have silenced the owner's morning alarm (Dec 12), so Haley never uses it.
  /// stop-app keeps them; an older Android without it ends only what is in the background (kill).
  /// Whether it is gone is looked at after, never assumed. The same as HaleyAdbShell.endApp.
  static String endApp(String pkg) => 'am stop-app $pkg; pidof $pkg >/dev/null && am kill $pkg';

  /// Prints HALEY_GONE only when the phone can tell what runs and nothing of [pkg] does.
  static String goneApp(String pkg) => 'pidof system_server >/dev/null && ! pidof $pkg >/dev/null && echo HALEY_GONE';

  /// Runs one command and says whether it went out at all, for callers that must not do the
  /// same thing a second way when the first may still land. `sent` false: nothing was run
  /// (route off, no shell connected). `sent` true with a null `out`: it went to a connected
  /// shell and no answer came back (a timeout or a dropped link), so it may still take effect.
  /// A command the built-in shell took is never also given to Shizuku. Shows no notification.
  static Future<({String? out, bool sent})> send(String command, {Duration timeout = const Duration(seconds: 20)}) async {
    if (!await on()) return (out: null, sent: false);
    var builtIn = false;
    try {
      builtIn = await _adb.invokeMethod<bool>('connect') == true;
    } on Object {
      // Not this phone, or the shell is not built in.
    }
    if (builtIn) {
      try {
        return (out: await _adb.invokeMethod<String>('run', {'command': command, 'timeoutMs': timeout.inMilliseconds}), sent: true);
      } on Object {
        return (out: null, sent: true);
      }
    }
    final system = SystemControlService.instance;
    if (!await system.shizukuReady()) return (out: null, sent: false);
    return (out: await system.runShizukuCommand(command, ask: false), sent: true);
  }

  /// How starting something through [send] ended: null nothing was sent, true the phone
  /// started it, false the phone refused, and [unknown] set when no answer came back.
  static ({bool? started, bool unknown}) _started(({String? out, bool sent}) r) {
    if (!r.sent) return (started: null, unknown: false);
    final out = r.out;
    if (out == null) return (started: null, unknown: true);
    return (started: out.contains('Starting:') && !RegExp(r'\b(?:Error|Exception|denied)\b').hasMatch(out), unknown: false);
  }

  /// [startStored] with "nothing was sent" and "sent, no answer" told apart.
  static Future<({bool? started, bool unknown})> startStoredSent(Map<String, Object?> v) async {
    final command = startCommand(HaleyShortcut(
        label: '${v['label'] ?? ''}', package: '${v['package'] ?? ''}',
        action: v['action'] as String?, data: v['data'] as String?, component: v['component'] as String?));
    if (command == null) return (started: null, unknown: false);
    return _started(await send(coldSafe(command, '${v['package'] ?? ''}')));
  }

  /// [startShortcut] with "nothing was sent" and "sent, no answer" told apart.
  static Future<({bool? started, bool unknown})> startShortcutSent(String name, {String? package}) async {
    var s = pick(await shortcuts(), name, package: package);
    s ??= pick(await shortcuts(again: true), name, package: package);
    final command = s == null ? null : startCommand(s);
    if (command == null) return (started: null, unknown: false);
    return _started(await send(coldSafe(command, s!.package)));
  }

  static DateTime _toldAt = DateTime.fromMillisecondsSinceEpoch(0);

  /// Set when a command found the route on but no shell connected; a reply may say so.
  static bool unavailable = false;

  /// The line a reply adds when the shell was needed and is not connected.
  static const offLine = "My shell isn't connected. Reconnect it with one tap in Permissions.";

  /// Runs one command through the built-in shell for the permission walkthrough, on the
  /// owner's own tap there; the Skills switch is not needed for that. Null when not paired
  /// or Wireless debugging is off.
  static Future<String?> runForSetup(String command) async {
    try {
      return await _adb.invokeMethod<String>('run', {'command': command, 'timeoutMs': 20000});
    } on Object {
      return null;
    }
  }

  /// Shows the "skill shell is off" notification with its Restart button. Called only when
  /// something the owner asked for needs the shell and nothing else could do it.
  static Future<void> tellOff() async {
    try {
      await _adb.invokeMethod<void>('tellOff');
    } on Object {
      // Not this phone.
    }
  }

  /// The owner's own tap on Restart (Skills page): brings the built-in shell back.
  static Future<bool> restart() async {
    try {
      return await _adb.invokeMethod<bool>('restart') == true;
    } on Object {
      return false;
    }
  }

  /// The owner's switch: keep the built-in shell when Wi-Fi is off, until the phone restarts.
  /// True when the phone did as asked.
  static Future<bool> keepOffline(bool on) async {
    try {
      return await _adb.invokeMethod<bool>('offlinePort', on) == true;
    } on Object {
      return false;
    }
  }

  // ---- pairing the built-in shell --------------------------------------------------------

  /// Starts watching for the phone's pairing screen and puts up the notification that takes
  /// the code; opens Developer options so the owner can get there.
  ///
  /// The code goes into that notification, so Android is asked to allow Haley's first; without it
  /// the notification is dropped in silence (owner's phone, Dec 13). Refused: its page opens, false.
  static Future<bool> pairStart({bool openSettings = true}) async {
    if (!await notesAllowed()) {
      if (openSettings) await openAppSettings();
      return false;
    }
    try {
      await _adb.invokeMethod<void>('pairStart');
      if (openSettings) await _adb.invokeMethod<bool>('openDeveloperOptions');
      return true;
    } on Object {
      return false;
    }
  }

  static Future<bool> Function() notesAllowed = () async {
    try {
      return (await Permission.notification.request()).isGranted;
    } on Object {
      return true; // no way to ask here: pairing goes on as before
    }
  };

  static const needsNotes = "The code goes into Haley's notification, and Android does not allow hers yet. "
      'Turn on Notifications for Haley, then tap Pair again.';

  /// Why [pairStart] said false, in words.
  static Future<String> pairFailed() async =>
      await HaleyNotesCheck.refresh() ? needsNotes : 'Pairing could not start just now. Tap Pair again.';

  static final _code = RegExp(r'^(?:the )?(?:pairing )?code(?: is)?[:\s]+((?:\d[\s-]?){6})$', caseSensitive: false);

  /// "Pairing code 123456", typed or said while the pairing screen is open.
  static bool wantsCode(String said) => _code.hasMatch(said.trim().replaceAll(RegExp(r'[.!]+$'), ''));

  static Future<String> pairWith(String said) async {
    final m = _code.firstMatch(said.trim().replaceAll(RegExp(r'[.!]+$'), ''));
    if (m == null) return 'Tell me the six digits as "pairing code" and the number.';
    String out;
    try {
      out = await _adb.invokeMethod<String>('pair', m.group(1)!.replaceAll(RegExp(r'\D'), '')) ?? 'failed';
    } on Object {
      out = 'failed';
    }
    return pairWords(out);
  }

  static String pairWords(String out) => switch (out) {
        '' => 'Paired. My own shell is ready, and I will reconnect by myself from now on.',
        'bad_code' => 'That was not a six-digit code. Read me the code on the pairing screen.',
        'no_pairing_screen' =>
          'I cannot see the pairing screen. Open Developer options, Wireless debugging, Pair device with pairing code, keep it open, and give me the code again.',
        'refused' => 'The phone did not accept that code. Give me the code that is on the screen now.',
        _ => 'Pairing did not go through. Keep the pairing screen open and give me the code again.',
      };

  /// Why the built-in shell is not ready, in the owner's words; '' when it is.
  static String why(Map<String, Object?> s) {
    if (s.isEmpty) return 'The built-in shell is not part of this build.';
    if (s['connected'] == true) return '';
    if (s['connecting'] == true) return 'Connecting now. This can take up to a minute.';
    if (s['paired'] != true) return 'Not paired yet. Pair once and it is ready from then on.';
    if (s['wireless'] != true && s['wifi'] != true) {
      return 'Wireless debugging is off and the phone is not on Wi-Fi. Android only allows it on Wi-Fi, so the shell waits until Wi-Fi is back.';
    }
    if (s['wireless'] != true) {
      return 'Wireless debugging is off (Android turns it off at every restart). Turn it on in Developer options.';
    }
    if ('${s['error'] ?? ''}'.isNotEmpty) {
      return 'Paired, but the phone did not answer when I tried to connect. Tap Reconnect.';
    }
    return 'Paired. It connects when it is first needed.';
  }

  // ---- home-screen shortcuts --------------------------------------------------------------

  static List<HaleyShortcut>? _shortcuts;
  static DateTime _readAt = DateTime.fromMillisecondsSinceEpoch(0);

  /// The shortcuts pinned to the home screen, read from the phone (needs the shell route).
  /// Empty when it cannot be read.
  static Future<List<HaleyShortcut>> shortcuts({bool again = false}) async {
    final have = _shortcuts;
    if (!again && have != null && DateTime.now().difference(_readAt) < const Duration(minutes: 2)) return have;
    // Only the lines the list is read from come back (the full dump is hundreds of
    // kilobytes of icons and bookkeeping); the whole dump is the fallback.
    var out = await run("dumpsys shortcut | grep -E 'ShortcutInfo \\{|packageName=|shortLabel=|intents='",
        timeout: const Duration(seconds: 15));
    var found = out == null ? const <HaleyShortcut>[] : parseShortcuts(out);
    if (found.isEmpty) {
      out = await run('dumpsys shortcut', timeout: const Duration(seconds: 20));
      found = out == null ? const <HaleyShortcut>[] : parseShortcuts(out);
    }
    // An empty read is never kept: the next ask reads again.
    if (found.isEmpty) return _shortcuts ?? const [];
    _readAt = DateTime.now();
    // The names are kept, so with the shell off later she can still match and ask about them.
    try {
      (await SharedPreferences.getInstance()).setStringList(_knownKey, [for (final s in found) s.label]);
    } on Object {/* kept only in memory */}
    return _shortcuts = found;
  }

  static const _knownKey = 'haley.shortcut_labels';

  /// The home-screen shortcut names last read through the shell (empty when never read).
  static Future<List<String>> knownLabels() async {
    try {
      return (await SharedPreferences.getInstance()).getStringList(_knownKey) ?? const [];
    } on Object {
      return const [];
    }
  }

  /// Reads the pinned shortcuts out of `dumpsys shortcut`.
  static List<HaleyShortcut> parseShortcuts(String dump) {
    final found = <HaleyShortcut>[];
    final seen = <String>{};
    for (final block in dump.split('ShortcutInfo {').skip(1)) {
      final flags = RegExp(r'flags=0x[0-9a-f]+ \[([^\]]*)\]').firstMatch(block)?.group(1) ?? '';
      if (!flags.contains('Pin') || flags.contains('Dis')) continue;
      final package = RegExp(r'packageName=([\w.]+)').firstMatch(block)?.group(1);
      final label = RegExp(r'shortLabel=(.*?), resId=').firstMatch(block)?.group(1)?.trim();
      final intent = RegExp(r'intents=\[Intent \{ ([^}]*)\}').firstMatch(block)?.group(1) ?? '';
      if (package == null || label == null || label.isEmpty || !seen.add('$package/$label')) continue;
      String? part(String key) => RegExp('(?:^| )$key=(\\S+)').firstMatch(intent)?.group(1);
      var component = part('cmp');
      if (component != null && component.contains('/.')) component = component.replaceFirst('/.', '/$package.');
      found.add(HaleyShortcut(
        label: label,
        package: package,
        action: part('act'),
        data: part('dat'),
        component: component,
        needsExtras: intent.contains('(has extras)') || intent.trim().isEmpty,
      ));
    }
    return found;
  }

  static String _plain(String s) =>
      s.toLowerCase().replaceAll(RegExp(r"[’']"), '').replaceAll(RegExp(r'[^a-z0-9 ]+'), ' ').replaceAll(RegExp(r' +'), ' ').trim();

  /// The shortcut the owner means by [name]: the same words, or the only one whose name holds
  /// them all. Null when none or more than one fits (never a guess).
  static HaleyShortcut? pick(List<HaleyShortcut> all, String name, {String? package}) {
    final want = _plain(name);
    if (want.isEmpty) return null;
    final pool = [for (final s in all) if (package == null || s.package == package) s];
    final same = pool.where((s) => _plain(s.label) == want).toList();
    if (same.length == 1) return same.single;
    if (same.length > 1) return null;
    final words = want.split(' ');
    final holds = pool.where((s) {
      final have = _plain(s.label).split(' ');
      return words.every(have.contains);
    }).toList();
    return holds.length == 1 ? holds.single : null;
  }

  /// Only the shortcut whose whole name is [name]; null when none or several have it.
  static HaleyShortcut? exact(List<HaleyShortcut> all, String name) {
    final want = _plain(name);
    final same = all.where((s) => _plain(s.label) == want).toList();
    return same.length == 1 ? same.single : null;
  }

  static final _safe = RegExp(r'^[A-Za-z0-9_.:/$@%+=,~#?&-]+$');

  /// The command that starts [s], or null when it cannot be started by a command.
  static String? startCommand(HaleyShortcut s) {
    if (s.needsExtras) return null;
    final parts = <String>['am start'];
    for (final (flag, value) in [('-a', s.action), ('-d', s.data), ('-n', s.component)]) {
      if (value == null) continue;
      if (!_safe.hasMatch(value)) return null;
      parts.add("$flag '$value'");
    }
    if (parts.length == 1) return null;
    if (s.component == null) {
      if (!_safe.hasMatch(s.package)) return null;
      parts.add("-p '${s.package}'");
    }
    return parts.join(' ');
  }

  /// [command] made safe for an app that is not running yet. Some apps take a shortcut's own
  /// action only once they are up: VLC started cold by its playlist shortcut opens and drops the
  /// playlist, so the owner had to ask twice (Dec 19, "Crown of Hell"). When [package] was not
  /// running, the phone looks 3 s later whether the app came to the front or is playing, and
  /// sends the same start once more only if neither happened. A running app gets it once.
  static String coldSafe(String command, String package) {
    if (!_safe.hasMatch(package) || package.contains("'")) return command;
    return "pidof '$package' >/dev/null || cold=1; $command; "
        "if [ -n \"\$cold\" ]; then sleep 3; p=\$(pidof '$package' | cut -d' ' -f1); "
        "if ! dumpsys activity activities 2>/dev/null | grep -m1 ResumedActivity | grep -q '$package/' "
        "&& ! { [ -n \"\$p\" ] && dumpsys audio 2>/dev/null | grep -q \"/\$p state:started\"; }; then $command; fi; fi";
  }

  /// What a shortcut does, as plain values a skill can keep; null when only a tap starts it.
  static Map<String, Object?>? stored(HaleyShortcut s) => startCommand(s) == null
      ? null
      : {
          'label': s.label, 'package': s.package,
          if (s.action != null) 'action': s.action,
          if (s.data != null) 'data': s.data,
          if (s.component != null) 'component': s.component,
        };

  /// Starts what a skill kept with [stored]. Null when it cannot be run (shell off).
  static Future<bool?> startStored(Map<String, Object?> v) async {
    final command = startCommand(HaleyShortcut(
        label: '${v['label'] ?? ''}', package: '${v['package'] ?? ''}',
        action: v['action'] as String?, data: v['data'] as String?, component: v['component'] as String?));
    if (command == null) return null;
    final out = await run(coldSafe(command, '${v['package'] ?? ''}'));
    if (out == null) return null;
    return out.contains('Starting:') && !RegExp(r'\b(?:Error|Exception|denied)\b').hasMatch(out);
  }

  /// Starts the home-screen shortcut called [name]. True when the phone started it, false
  /// when it refused, null when no single shortcut of that name can be started this way.
  static Future<bool?> startShortcut(String name, {String? package}) async {
    var s = pick(await shortcuts(), name, package: package);
    s ??= pick(await shortcuts(again: true), name, package: package);
    if (s == null) return null;
    final command = startCommand(s);
    if (command == null) return null;
    final out = await run(coldSafe(command, s.package));
    if (out == null) return null;
    return out.contains('Starting:') && !RegExp(r'\b(?:Error|Exception|denied)\b').hasMatch(out);
  }
}
