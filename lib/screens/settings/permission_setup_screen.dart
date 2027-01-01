import '../../theme/app_theme.dart';
import '../../widgets/haley_loading.dart';
import 'dart:async';

import '../../widgets/haley_shell_status.dart';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:permission_handler/permission_handler.dart';

import '../../services/voice_service.dart';
import '../../services/haley_files_access.dart';
import '../../services/haley_shell.dart';
import '../../services/system_control_service.dart';
import '../../theme/haley_look.dart';

/// One step of the guided permission set-up.
class PermissionSetupStep {
  const PermissionSetupStep(
    this.key,
    this.title,
    this.why,
    this.look, {
    this.runtime,
    this.optional = false,
  });

  /// The key of this step in the native state map.
  final String key;
  final String title;
  final String why;

  /// What the owner should see and tap on the Android page.
  final String look;

  /// Set for permissions Android asks for with its own Allow dialog.
  final Permission? runtime;
  final bool optional;
}

/// Extra directions for phones whose menus differ from stock Android.
/// Keyed by maker (lower case, as Android reports it), then by step key.
const permissionMakerNotes = <String, Map<String, String>>{
  'nubia': {
    'restricted':
        'On RedMagic the three dots can take a while to appear: go back and open App info again.',
    'battery': 'Also set Haley to "No restrictions" under Battery, App battery usage.',
  },
  'samsung': {
    'accessibility': 'On Samsung, Haley is under "Installed apps" on the Accessibility page.',
    'restricted':
        'On Samsung with Auto Blocker on, turn Auto Blocker off first under Security and privacy.',
    'battery': 'Also set Battery to "Unrestricted" on Haley\'s App info page.',
  },
  'xiaomi': {
    'accessibility': 'On Xiaomi, Haley is under "Downloaded apps" on the Accessibility page.',
    'battery': 'Also turn on "Autostart" for Haley and set Battery saver to "No restrictions".',
    'overlay': 'On Xiaomi this is under "Other permissions", "Display pop-up windows".',
  },
  'google': {
    'accessibility': 'On Pixel, Haley is under "Downloaded apps" on the Accessibility page.',
  },
};

const permissionSetupSteps = <PermissionSetupStep>[
  PermissionSetupStep('notifications', 'Notifications', 'So Haley can show that she is listening, and take the pairing code in the next steps.',
      'Tap "Allow".', runtime: Permission.notification),
  PermissionSetupStep('developer', 'Developer options',
      'Needed once so Haley can turn on everything else for you with one tap.',
      'Haley opens About phone. Tap "Build number" seven times (some phones keep it under Software information), '
          'enter your PIN if asked, then come back to Haley.'),
  PermissionSetupStep('shell', "Haley's own shell (pair once)",
      'Lets Haley switch on everything else for you. It uses Android\'s Wireless debugging, on this phone, with no computer.',
      'Follow the four steps below. Haley ticks each one as you do it and says the next.'),
  PermissionSetupStep(
      'restricted',
      'Sideload lock',
      'Android locks texts, screen control and notification access for apps installed from a file.',
      'Haley does this herself once her shell is paired. By hand: on Haley\'s App info page, tap the three dots at the top right, '
          'then "Allow restricted settings". If there are no dots, go back, open App info again and wait a few seconds: '
          'Android adds them late. If they never come, tap Next: Android hides them once the lock is lifted.'),
  PermissionSetupStep('microphone', 'Microphone', 'So Haley can hear you.',
      'Tap "While using the app".', runtime: Permission.microphone),
  PermissionSetupStep('camera', 'Camera', 'So Haley can look at things when you ask.',
      'Tap "While using the app".', runtime: Permission.camera),
  PermissionSetupStep('calendar', 'Calendar', 'So Haley can read your calendar, and add, move or remove events when you ask.',
      'In Permissions, choose Calendar. Android will ask you to decide.', optional: true),
  PermissionSetupStep('photos', 'Photos', 'So Haley can open the photos Android lets her see.',
      'Choose photo access in Android. You can allow all photos, choose specific photos, or leave access off.', optional: true),
  PermissionSetupStep('location', 'Precise location', 'So "nearest" means nearest to you. Used only when you ask.',
      'Tap "While using the app" and leave "Precise" on.', runtime: Permission.location),
  PermissionSetupStep('backgroundLocation', 'Location all the time',
      'So a routine can start when you arrive or leave, and the sensor record can note places. Each has its own switch in Haley and stays off until you turn it on.',
      'Choose "Allow all the time".', runtime: Permission.locationAlways, optional: true),
  PermissionSetupStep('activity', 'Physical activity',
      'So Haley can count steps and start a routine when you walk or run. Each has its own switch in Haley.',
      'Tap "Allow".', runtime: Permission.activityRecognition, optional: true),
  PermissionSetupStep('bluetooth', 'Bluetooth devices',
      'So a routine can start when your car or headphones connect. It has its own switch in Haley.',
      'Tap "Allow".', runtime: Permission.bluetoothConnect, optional: true),
  PermissionSetupStep('contacts', 'Contacts', 'So "call Mom" and "text John" find the right person.',
      'Tap "Allow".', runtime: Permission.contacts),
  PermissionSetupStep('sms', 'Text messages', 'So Haley can read and draft texts.',
      'Tap "Allow".', runtime: Permission.sms),
  PermissionSetupStep('answerCalls', 'Answer calls', 'So "answer the call" and "hang up" work by voice.',
      'Tap "Allow".', runtime: Permission.phone, optional: true),
  PermissionSetupStep('music', 'Music and videos', 'So "load This Must Be Love into the studio" finds your songs and videos.',
      'Tap "Allow".', runtime: Permission.audio, optional: true),
  PermissionSetupStep(
      'accessibility',
      'Screen control',
      'So Haley can tap, scroll and type in other apps for you.',
      'Scroll to "Downloaded apps", tap "Haley Screen Control", turn the switch on, then tap "Allow". '
          'If the switch is already on, Android has dropped the connection (it can after an update): turn it off and on again. '
          'Leave the shortcut switch off.'),
  PermissionSetupStep(
      'notificationAccess',
      'Notification access',
      'So Haley can read your messages and notifications to you.',
      'Find Haley in the "Not allowed" list, tap it, turn on "Allow notification access", then tap "Allow".'),
  PermissionSetupStep('systemSettings', 'Change system settings',
      'So Haley can change brightness and screen timeout.',
      'Turn on "Allow modifying system settings".'),
  PermissionSetupStep('overlay', 'Display over other apps', 'So the floating bubble can show over other apps.',
      'Find Haley and turn on "Allow display over other apps".', optional: true),
  PermissionSetupStep('usageAccess', 'Usage access', 'So Haley knows which app is in front.',
      'Turn on "Permit access to app usage data" for Haley.'),
  PermissionSetupStep('battery', 'Run in the background',
      'So Android does not stop Haley listening for her wake phrase.',
      'Find Haley, choose "Don\'t optimize" or "Unrestricted".'),
  // ZTE, Nubia and RedMagic only (owner's RedMagic, Dec 30): on "Automatic" the phone refused to
  // start Haley again after it closed her, and wake and screen control stayed off.
  PermissionSetupStep('autoStart', 'Start again by herself',
      'So Haley comes back by herself when the phone closes her: wake phrase, screen control and the assistant. '
          'Haley reads this switch through her own shell when it is connected; without it she takes your word.',
      'Haley opens Battery. Scroll to the app list, tap Haley, then "App optimization". '
          'Set all three to "Allowed": Auto-start, Secondary launch and Background running. Then come back to Haley.'),
  PermissionSetupStep('assistant', 'Default assistant',
      'So the wake phrase can answer over any app and on the lock screen.',
      'Tap "Digital assistant app" and choose Haley.'),
  // Haley's own switch, not Android's: the owner's tap here turns it on (Dec 8: after a reset
  // it was off and the wake phrase stopped with the screen off; setup never asked).
  PermissionSetupStep('lockedWake', 'Listen with the screen off',
      'So "Haley" works when the screen is off or the phone is locked. Anyone near the phone can then wake her; what she does while locked stays limited.',
      'Tap to turn it on. You can turn it off any time in Wake phrase settings.'),
  PermissionSetupStep('doNotDisturb', 'Do Not Disturb access',
      'So "silence my phone" and "turn on Do Not Disturb" work by voice.',
      'Find Haley in the list and turn on "Allow Do Not Disturb".', optional: true),
  PermissionSetupStep('shizuku', 'Shizuku access', 'For restricted folders on shared storage.',
      'One tap starts Shizuku through Haley\'s own shell, offline too. After a phone restart it needs Wi-Fi or USB once (Wireless debugging on); then it works offline until the next restart. Allow Haley when Shizuku asks. The shell route switch is under Skills.', optional:true),
  PermissionSetupStep('secureSettings', 'Secure settings (one tap)',
      'So Haley can reconnect her own shell by herself after a phone restart, when "Keep the shell without Wi-Fi" is on and you are on Wi-Fi.',
      'Tap and Haley grants it through her own shell.'),
  PermissionSetupStep('allFiles', 'All files', 'So Haley can find and manage files anywhere on the phone, and bring in models already in Download by herself.',
      'Turn on "Allow access to manage all files". Skip this to keep Haley inside the folder you chose.',
      optional: true),
];

/// The steps this phone has. Shizuku only when it is on the phone; Haley's own shell does setup without it.
List<PermissionSetupStep> permissionSetupShown(Map<String, Object?> state) => [
      for (final s in permissionSetupSteps)
        if (state.containsKey(s.key) && (s.key != 'shizuku' || state['shizukuInstalled'] == true)) s,
    ];

/// How many are on, of how many: the one count both permission pages show (owner, Dec 13: one
/// said 21 of 22 while the other said 26 of 26).
({int on, int all}) permissionSetupCount(Map<String, Object?> state) {
  final known = [for (final s in permissionSetupShown(state)) if (state[s.key] case final bool on) on];
  return (on: known.where((on) => on).length, all: known.length);
}

/// The command that grants a setup step as Android's shell user (Haley's own Wireless
/// debugging shell or Shizuku), on the owner's tap. Null when only the owner can switch it
/// (Shizuku itself) or when it is left to the owner on purpose (all files: it widens Haley's
/// reach beyond the folder they chose). [pkg] is Haley's own package, already checked.
String? shellGrant(String key, String pkg) {
  String grant(List<String> perms) => [for (final p in perms) 'pm grant $pkg android.permission.$p 2>/dev/null'].join(' ; ');
  const a11y = 'com.privateagent.private_agent.AgentAccessibilityService';
  const reader = 'com.privateagent.private_agent.InboxNotificationListenerService';
  switch (key) {
    case 'microphone': return grant(['RECORD_AUDIO']);
    case 'notifications': return grant(['POST_NOTIFICATIONS']);
    case 'camera': return grant(['CAMERA']);
    case 'location': return grant(['ACCESS_FINE_LOCATION', 'ACCESS_COARSE_LOCATION']);
    case 'backgroundLocation': return grant(['ACCESS_FINE_LOCATION', 'ACCESS_COARSE_LOCATION', 'ACCESS_BACKGROUND_LOCATION']);
    case 'activity': return grant(['ACTIVITY_RECOGNITION']);
    case 'bluetooth': return grant(['BLUETOOTH_CONNECT']);
    case 'contacts': return grant(['READ_CONTACTS', 'WRITE_CONTACTS']);
    case 'sms': return grant(['SEND_SMS', 'READ_SMS', 'RECEIVE_SMS']);
    case 'answerCalls': return grant(['ANSWER_PHONE_CALLS', 'CALL_PHONE', 'READ_PHONE_STATE']);
    case 'music': return grant(['READ_MEDIA_AUDIO', 'READ_MEDIA_VIDEO', 'READ_EXTERNAL_STORAGE']);
    case 'restricted': return 'appops set $pkg ACCESS_RESTRICTED_SETTINGS allow';
    case 'accessibility':
      // Added to whatever screen readers are already on, never replacing them.
      return 'cur=\$(settings get secure enabled_accessibility_services) ; '
          'case "\$cur" in *$pkg/$a11y*) ;; ""|null) settings put secure enabled_accessibility_services $pkg/$a11y ;; '
          '*) settings put secure enabled_accessibility_services "\$cur:$pkg/$a11y" ;; esac ; '
          'settings put secure accessibility_enabled 1';
    case 'notificationAccess': return 'cmd notification allow_listener $pkg/$reader';
    case 'systemSettings': return 'appops set $pkg WRITE_SETTINGS allow';
    case 'usageAccess': return 'appops set $pkg GET_USAGE_STATS allow';
    case 'battery': return 'dumpsys deviceidle whitelist +$pkg ; cmd appops set $pkg RUN_ANY_IN_BACKGROUND allow';
    case 'assistant': return 'cmd role add-role-holder --user 0 android.app.role.ASSISTANT $pkg';
    case 'doNotDisturb': return 'cmd notification allow_dnd $pkg';
    case 'secureSettings': return grant(['WRITE_SECURE_SETTINGS']);
    case 'overlay': return 'appops set $pkg SYSTEM_ALERT_WINDOW allow';
    default: return null;
  }
}

/// Walks the owner through every permission, one Android page at a time.
/// Haley opens the page and says what to switch on; the owner makes each change.
class PermissionSetupScreen extends StatefulWidget {
  const PermissionSetupScreen({super.key, this.readFileAccess = HaleyFilesAccess.status, this.onExitGuided});

  final VoidCallback? onExitGuided;

  final Future<({bool running, bool allowed, bool enabled})> Function() readFileAccess;

  @override
  State<PermissionSetupScreen> createState() => _PermissionSetupScreenState();
}

class _PermissionSetupScreenState extends State<PermissionSetupScreen>
    with WidgetsBindingObserver {
  static const _port = MethodChannel('com.local.haley/permission_setup');
  Map<String, Object?> _state = const {};
  final _skipped = <String>{};
  String? _spokenFor;
  String? _opened; // how the last page opened: direct, list, appInfo, none
  bool _loading = true;
  bool _statusUnavailable = false;
  bool _pollExpired = false;
  bool _reading = false;
  String? _openedFor;
  Timer? _watchDeadline;
  bool _speak = true;
  Map<String, Object?> _shell = const {};
  int _shellStep = -1;
  String _lastSaid = '';
  DateTime _lastSaidAt = DateTime(2000);
  bool _away = false; // the owner is on an Android page Haley opened
  bool _autoGranted = false;
  Timer? _watch;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    _refresh();
  }

  @override
  void dispose() {
    _watch?.cancel();
    _watchDeadline?.cancel();
    WidgetsBinding.instance.removeObserver(this);
    super.dispose();
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.resumed) {
      _away = false;
      _refresh();
    } else if (state == AppLifecycleState.paused && _watch != null) {
      _away = true;
    }
  }

  List<PermissionSetupStep> get _steps => permissionSetupShown(_state);

  PermissionSetupStep? get _current {
    for (final s in _steps) {
      if (_state[s.key] == false && !_skipped.contains(s.key)) return s;
    }
    return null;
  }

  /// One voice, one line at a time: whatever she was saying stops, and the same line is
  /// never said twice in a row (owner, Dec 8: two voices over each other, lines repeated).
  void _say(String text) {
    if (!_speak || text.trim().isEmpty) return;
    final now = DateTime.now();
    if (text == _lastSaid && now.difference(_lastSaidAt) < const Duration(seconds: 30)) return;
    _lastSaid = text;
    _lastSaidAt = now;
    unawaited(() async {
      await VoiceService.instance.stopSpeaking();
      await VoiceService.instance.speak(text, anyVoice: true);
    }());
  }

  /// The four parts of pairing Haley's shell, each ticked from what the phone reports.
  static const _pairSteps = [
    ('Connect to Wi-Fi.', 'Connect to any Wi-Fi network. Wireless debugging needs one, but no internet.'),
    ('Turn on Wireless debugging.',
        'Haley opens Developer options at Wireless debugging. Turn it on, and tap Allow when Android asks about this network.'),
    ('Tap "Pair device with pairing code".',
        'Tap the words Wireless debugging to open its page, then tap Pair device with pairing code. A six-digit code appears.'),
    ('Type the code into Haley\'s notification.',
        'Haley\'s notification drops down from the top. Tap Enter pairing code and type the six digits. If you missed it, pull down from the top of the screen.'),
  ];

  int _pairIndex() {
    if (_state['shell'] == true) return 4;
    if (_shell['wifi'] != true) return 0;
    if (_shell['wireless'] != true) return 1;
    if (_shell['pairingSeen'] != true) return 2;
    return 3;
  }

  String _note(PermissionSetupStep step) =>
      step.key=='shizuku' ? _state['shizukuNote'].toString() : permissionMakerNotes[_state['maker']]?[step.key] ?? '';

  Future<void> _refresh({bool observeOnly = false}) async {
    if (_reading) return;
    _reading = true;
    try {
      final state = await _port.invokeMapMethod<String, Object?>('state')
          .timeout(const Duration(seconds: 5));
      if (state == null ||
          !permissionSetupSteps.any((step) => state[step.key] is bool)) {
        _unavailable();
        return;
      }
      final shizuku = await widget.readFileAccess().timeout(const Duration(seconds: 5));
      if (!mounted) return;
      setState(() {
        _state = {...state,'shizuku':shizuku.allowed,'shizukuNote':HaleyFilesAccess.describe(shizuku)};
        _loading = false;
        _statusUnavailable = false;
      });
    } on PlatformException {
      _unavailable();
      return;
    } on MissingPluginException {
      _unavailable();
      return;
    } on TimeoutException {
      _unavailable();
      return;
    } finally {
      _reading = false;
    }
    if (!mounted || observeOnly) return;
    // The moment Haley's own shell is paired (or Shizuku allowed), she turns on the rest
    // herself: no further taps (owner, Dec 8).
    if (widget.onExitGuided == null && !_autoGranted && (_state['shell'] == true || _state['shizuku'] == true) &&
        _steps.any((s) => _state[s.key] != true && shellGrant(s.key, 'p') != null)) {
      _autoGranted = true;
      _spokenFor = 'granting';
      await _grantAll();
    }
    final step = _current;
    if (step?.key == 'shell') {
      final st = await HaleyShell.status();
      if (mounted) setState(() => _shell = st);
      final i = _pairIndex();
      if (i < 4 && i != _shellStep) {
        final first = _shellStep < 0;
        _shellStep = i;
        _spokenFor = 'shell';
        _say('${first ? "Next, Haley's own shell. ${step!.why} " : ''}Step ${i + 1} of 4. ${_pairSteps[i].$2}'
            '${first ? ' No Wi-Fi? Tap Use a computer instead.' : ''}');
      }
      return;
    }
    if (_spokenFor != (step?.key ?? 'done')) {
      _spokenFor = step?.key ?? 'done';
      _say(step == null ? 'That is everything. All set.' : '${step.title}. ${step.why} ${step.look}');
    }
  }

  void _unavailable() {
    if (!mounted) return;
    setState(() {
      _loading = false;
      _statusUnavailable = true;
      _spokenFor = null;
    });
  }

  /// Status observation ends after ten minutes. Recheck never edits permissions.
  void _watchPages() {
    _watch?.cancel();
    _watchDeadline?.cancel();
    if (_pollExpired) setState(() => _pollExpired = false);
    _watch = Timer.periodic(const Duration(milliseconds: 1500), (t) {
      if (!mounted || (!_statusUnavailable && _current == null)) {
        t.cancel();
        _watchDeadline?.cancel();
        if (identical(_watch, t)) _watch = null;
        return;
      }
      if (_away) unawaited(_refresh());
    });
    _watchDeadline = Timer(const Duration(minutes: 10), () {
      _watch?.cancel();
      _watch = null;
      if (mounted) setState(() => _pollExpired = true);
    });
  }

  Future<void> _open(PermissionSetupStep step) async {
    if (_spokenFor != step.key) {
      _spokenFor = step.key;
      _say('${step.look} ${_note(step)}');
    } else if (_note(step).isNotEmpty) {
      _say(_note(step));
    }
    if (step.runtime == null) _watchPages();
    // Developer options done: the pairing notification is already up for the next step.
    if (step.key == 'developer' && _state['notifications'] == true) unawaited(HaleyShell.pairStart(openSettings: false));
    final runtime = step.runtime;
    if(step.key=='shizuku'){await HaleyFilesAccess.request();}
    else if (step.key == 'shell') {
      // Watches for the pairing screen and puts up the notification that takes the code.
      if (!await HaleyShell.pairStart()) {
        final why = await HaleyShell.pairFailed();
        _say(why);
        if (mounted) ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(why)));
      }
    }
    else if (shellGrant(step.key, 'p') != null && await _grantByShell([step.key]) == true) {
      // Granted through Haley's own shell or Shizuku on this tap: no Android page needed.
    }
    else if (step.key == 'secureSettings') {
      // The owner's tap grants it through Haley's own shell (Wireless debugging) or Shizuku,
      // both of which run as Android's shell user; no PC needed (owner, Dec 8).
      final said = await _grantSecure();
      if (mounted) ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(said)));
      _say(said);
    }
    else if (runtime != null) {
      final status = await runtime.request();
      await _refresh(observeOnly: true);
      // Android stops showing its dialog after two refusals, and an older Android has no dialog
      // for some permissions. Either way the tap opens the page instead of doing nothing.
      final noDialog = status.isGranted || (step.key == 'notifications' && (_state['sdk'] as int? ?? 33) < 33);
      if (status.isPermanentlyDenied || (noDialog && _state[step.key] == false)) await _native(step.key);
    } else {
      await _native(step.key);
    }
    await _refresh();
  }

  Future<String> _grantSecure() async {
    String? pkg;
    try {
      pkg = await _port.invokeMethod<String>('package');
    } on PlatformException {
      pkg = null;
    }
    if (pkg == null || !RegExp(r'^[A-Za-z0-9_.]+$').hasMatch(pkg)) return 'I could not read my own app name, so nothing was changed.';
    final cmd = 'pm grant $pkg android.permission.WRITE_SECURE_SETTINGS && echo HALEY_OK';
    var out = await HaleyShell.runForSetup(cmd);
    out ??= await SystemControlService.instance.runShizukuCommand(cmd, ask: true);
    if (out == null) {
      final st = await HaleyShell.status();
      if (st['paired'] != true) return 'Pair my shell first: the "Haley\'s own shell" row. Then I can do this myself.';
      if (st['wireless'] != true) return 'My shell needs Wireless debugging on. Turn it on in Developer options, then tap this again.';
      // Owner, Dec 8: never a "tap again" loop. When her shell cannot connect on this phone,
      // the computer route is offered right away, with its steps.
      if (mounted) unawaited(_computerWay());
      return 'My shell could not connect on this phone, so nothing was changed. '
          'The computer way does the same in one step: plug the phone into a computer and follow the steps on screen.';
    }
    return out.contains('HALEY_OK') ? 'Secure settings granted.' : 'Android did not grant it. Nothing was changed.';
  }

  /// Runs the shell grants for [keys] through Haley's own shell, else Shizuku (its allow
  /// prompt shows once). True when every one is on afterwards, false when some stayed off,
  /// null when neither shell is running (the Android pages are used instead).
  Future<bool?> _grantByShell(List<String> keys) async {
    String? pkg;
    try {
      pkg = await _port.invokeMethod<String>('package');
    } on PlatformException {
      pkg = null;
    }
    if (pkg == null || !RegExp(r'^[A-Za-z0-9_.]+$').hasMatch(pkg)) return null;
    final lines = [for (final k in keys) ?shellGrant(k, pkg)];
    if (lines.isEmpty) return null;
    final cmd = '${lines.join(' ; ')} ; echo HALEY_OK';
    var out = await HaleyShell.runForSetup(cmd);
    out ??= await SystemControlService.instance.runShizukuCommand(cmd, ask: true);
    if (out == null || !out.contains('HALEY_OK')) return null;
    // Android connects a newly switched-on service a moment later.
    await Future<void>.delayed(const Duration(milliseconds: 1200));
    await _refresh();
    return keys.every((k) => _state[k] == true);
  }

  /// "Turn on everything": every step Haley's shell can grant, in one go.
  Future<void> _grantAll() async {
    final keys = [for (final s in _steps) if (_state[s.key] != true && shellGrant(s.key, 'p') != null) s.key];
    final all = await _grantByShell(keys);
    final left = [for (final s in _steps) if (_state[s.key] != true && !_skipped.contains(s.key)) s.title];
    final said = all == null
        ? 'First pair my own shell (the "Haley\'s own shell" row), or use a computer. Until then each row opens its Android page.'
        : left.isEmpty
            ? 'Everything is on.'
            : 'Done. Still off: ${left.join(', ')}. Tap a row to do it on its Android page.';
    if (mounted) ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(said)));
    _say(said);
  }

  /// The other way in: a computer with a USB cable. One command grants everything the
  /// shell would; the owner copies it or sends it to the computer.
  Future<void> _computerWay() async {
    String? pkg;
    try {
      pkg = await _port.invokeMethod<String>('package');
    } on PlatformException {
      pkg = null;
    }
    if (pkg == null || !mounted) return;
    final all = [for (final s in permissionSetupSteps) ?shellGrant(s.key, pkg)].join(' ; ');
    final cmd = "adb shell '${all.replaceAll("'", r"'\''")}'";
    const how = 'On the PC, open HALEY-PC-PERMISSIONS-GUIDE.md in the Project Haley folder. '
        'Use the companion PowerShell script in DryRun mode first if you only need to restore Secure settings.\n\n'
        'For the existing full guided setup by USB:\n'
        '1. Turn on Developer options (its row below), then "USB debugging" in Developer options.\n'
        '2. On the computer, install Android Platform Tools from developer.android.com/tools/releases/platform-tools.\n'
        '3. Plug the phone in and tap "Allow" on the phone when it asks about USB debugging.\n'
        '4. Open a terminal in the platform-tools folder and paste the command below.';
    _say('The Project Haley folder on your computer has the PC Permissions Guide. It shows the dry run for Secure settings. The full setup steps are on this screen.');
    await showDialog<void>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('Use a computer instead'),
        content: SingleChildScrollView(
          child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
            const Text(how),
            const SizedBox(height: 12),
            SelectableText('Haley package on this phone: $pkg'),
            const SizedBox(height: 12),
            SelectableText(cmd, style: const TextStyle(fontFamily: 'monospace', fontSize: HaleyDesign.small)),
          ]),
        ),
        actions: [
          TextButton(
            onPressed: () async {
              await Clipboard.setData(ClipboardData(text: cmd));
              if (ctx.mounted) Navigator.of(ctx).pop();
            },
            child: const Text('Copy'),
          ),
          TextButton(onPressed: () => Navigator.of(ctx).pop(), child: const Text('Close')),
        ],
      ),
    );
    // The command may run any time now: Haley keeps checking and says what is left.
    _watchPages();
    _away = true;
  }

  Future<void> _native(String key) async {
    try {
      final how = await _port.invokeMethod<String>('open', key);
      if (mounted) setState(() { _opened = how; _openedFor = key; });
      if (how == 'done') await _refresh();
    } on PlatformException {
      if (mounted) setState(() { _opened = 'none'; _openedFor = key; });
    }
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final steps = _steps;
    final current = _current;
    final count = permissionSetupCount(_state);
    return Scaffold(
      appBar: AppBar(
        title: Text(widget.onExitGuided == null ? 'Set up permissions' : 'Permissions and switches'),
        leading: widget.onExitGuided == null ? null : BackButton(onPressed: widget.onExitGuided),
        actions: [
          IconButton(
            tooltip: 'PC permission guide',
            icon: const Icon(Icons.usb),
            onPressed: _computerWay,
          ),
          IconButton(
            tooltip: _speak ? 'Voice prompts on' : 'Voice prompts off',
            icon: Icon(_speak ? Icons.volume_up_outlined : Icons.volume_off_outlined),
            onPressed: () {
              setState(() => _speak = !_speak);
              if (!_speak) unawaited(VoiceService.instance.stopSpeaking());
            },
          ),
        ],
      ),
      body: _loading
          ? Column(children: [
              if (!MediaQuery.disableAnimationsOf(context)) const LinearProgressIndicator(),
              const Expanded(child: HaleyLoading('Checking permissions')),
            ])
          : _statusUnavailable
          ? Center(child: Padding(
              padding: const EdgeInsets.all(24),
              child: Column(mainAxisSize: MainAxisSize.min, children: [
                const Text('Permission status unavailable'),
                const Text('Haley could not verify which permissions are on.'),
                TextButton(onPressed: () => _refresh(observeOnly: true), child: const Text('Check again')),
              ]),
            ))
          : ListView(
              padding: const EdgeInsets.fromLTRB(16, 12, 16, 36),
              children: [
                if (_pollExpired)
                  ListTile(
                    title: const Text('Automatic status checking stopped after 10 minutes.'),
                    trailing: TextButton(onPressed: () async {
                      setState(() => _pollExpired = false);
                      await _refresh(observeOnly: true);
                    }, child: const Text('Check again')),
                  ),
                Text('${count.on} of ${count.all} permissions allowed',
                    style: theme.textTheme.titleMedium),
                const SizedBox(height: 8),
                // The line above already says it in words; a screen reader would read the bar as a bare "29".
                ExcludeSemantics(
                  child: LinearProgressIndicator(
                      value: count.all == 0 ? 0 : count.on / count.all, minHeight: 6),
                ),
                const SizedBox(height: 12),
                if (current != null) ...[
                  Text(
                    _state['shell'] == true
                        ? 'Pairing can help with supported permissions. Calendar and Photos are yours to set in Android.'
                        : 'You can set permissions individually below. Pairing helps with some steps, '
                            'but Calendar and Photos are yours to set in Android.',
                    style: theme.textTheme.bodySmall,
                  ),
                  const SizedBox(height: 8),
                  FilledButton.icon(
                    icon: const Icon(Icons.done_all),
                    label: const Text('Set up supported permissions'),
                    onPressed: _grantAll,
                  ),
                ],
                // Always here, unlike Shizuku (owner, Dec 10): whether the shell is on and
                // connected right now, and the one tap that connects it.
                const SizedBox(height: 16),
                const Card(child: Padding(padding: EdgeInsets.all(12), child: HaleyShellStatus())),
                const SizedBox(height: 16),
                if (current == null)
                  Card(
                    child: ListTile(
                      leading: Icon(Icons.check_circle, color: Colors.green.ink(context)),
                      title: Text(steps.any((s) => _state[s.key] is! bool)
                          ? 'Some permissions could not be verified' : 'Setup reviewed'),
                      subtitle: Text(_skipped.isEmpty
                          ? 'All checked permissions are on.'
                          : 'You skipped ${_skipped.length}. Tap a row below to go back to it.'),
                    ),
                  )
                else
                  _stepCard(theme, current),
                const SizedBox(height: 16),
                for (final s in steps)
                  ListTile(
                    dense: true,
                    leading: Icon(
                      _state[s.key] == true
                          ? Icons.check_circle
                          : _skipped.contains(s.key)
                              ? Icons.remove_circle_outline
                              : Icons.radio_button_unchecked,
                      color: _state[s.key] == true ? Colors.green.ink(context) : null,
                    ),
                    title: Text(s.title),
                    subtitle: _state[s.key] is! bool
                        ? const Text('Status unknown')
                        : s.key == 'photos' && _state['photosScope'] == 'selected'
                            ? const Text('Selected photos · Tap to change access')
                            : s.key == 'photos' && _state['photosScope'] == 'full'
                                ? const Text('All photos · Tap to change access')
                                : s.optional ? const Text('Optional') : null,
                    onTap: _state[s.key] == true && s.key != 'photos'
                        ? null
                        : () {
                            setState(() => _skipped.remove(s.key));
                            _open(s);
                          },
                  ),
              ],
            ),
    );
  }

  Widget _stepCard(ThemeData theme, PermissionSetupStep step) {
    final note = _note(step);
    return Card(
      child: Padding(
        padding: const EdgeInsets.all(16),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(step.title, style: theme.textTheme.titleLarge),
            const SizedBox(height: 4),
            Text(step.why),
            const SizedBox(height: 12),
            Text('What to do', style: theme.textTheme.labelLarge),
            Text(step.look),
            if (step.key == 'shell') ...[
              const SizedBox(height: 8),
              for (var i = 0; i < _pairSteps.length; i++)
                ListTile(
                  dense: true,
                  contentPadding: EdgeInsets.zero,
                  leading: Icon(
                    i < _pairIndex() ? Icons.check_circle : i == _pairIndex() ? Icons.arrow_forward : Icons.radio_button_unchecked,
                    color: i < _pairIndex() ? Colors.green.ink(context) : null,
                  ),
                  title: Text('${i + 1}. ${_pairSteps[i].$1}'),
                  subtitle: i == _pairIndex() ? Text(_pairSteps[i].$2) : null,
                ),
              TextButton.icon(
                icon: const Icon(Icons.usb),
                label: const Text('No Wi-Fi? Use a computer instead'),
                onPressed: _computerWay,
              ),
            ],
            if (note.isNotEmpty) ...[const SizedBox(height: 8), Text(note)],
            if (_openedFor == step.key && (_opened == 'list' || _opened == 'appInfo')) ...[
              const SizedBox(height: 8),
              Text(
                _opened == 'list'
                    ? 'Android opened a list rather than Haley’s page. Select Haley, then follow the instructions above.'
                    : step.runtime != null
                        ? 'On Haley’s App info page, open Permissions. Find this permission and choose whether to allow it.'
                        : 'Android opened Haley’s App info instead. Use the instructions above if this page offers the setting.',
                style: theme.textTheme.bodySmall,
              ),
            ],
            if (_openedFor == step.key && _opened == 'none') ...[
              const SizedBox(height: 8),
              Text('This phone would not open the page. Open Settings, Apps, Haley by hand.',
                  style: theme.textTheme.bodySmall),
            ],
            const SizedBox(height: 16),
            Row(
              children: [
                FilledButton.icon(
                  onPressed: () => _open(step),
                  icon: const Icon(Icons.open_in_new, size: 18),
                  label: Text(step.runtime != null ? 'Ask now' : 'Open the page'),
                ),
                const SizedBox(width: 12),
                TextButton(
                  onPressed: () {
                    setState(() {
                      _skipped.add(step.key);
                      _opened = null;
                      _openedFor = null;
                    });
                    _refresh();
                  },
                  child: Text(step.key == 'restricted' ? 'Next' : 'Skip'),
                ),
              ],
            ),
          ],
        ),
      ),
    );
  }
}
