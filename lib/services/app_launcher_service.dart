import 'package:android_intent_plus/android_intent.dart';
import 'package:flutter/services.dart';
import 'package:installed_apps/app_info.dart';
import 'package:installed_apps/installed_apps.dart';

import 'haley_account_keys.dart';
import 'haley_app_match.dart';
import 'haley_arrival.dart';
import 'haley_calendar.dart' show HaleyCalendarTarget;
import 'haley_name_match.dart';

/// Queries installed apps and launches them by fuzzy name / package match.
class AppLauncherService {
  AppLauncherService._();
  static final AppLauncherService instance = AppLauncherService._();

  List<AppInfo>? _cache;

  /// The app the last [launch] found and asked Android for, when it did not come up; null when
  /// it opened or no such app was found. "Not found" and "didn't come up" are told apart from it.
  String? notUp;

  static String notUpWords(String name) => "I asked Android to open $name, but it didn't come up.";

  static const Map<String, String> _aliasPackages = {
    'play store': 'com.android.vending',
    'playstore': 'com.android.vending',
    'google play': 'com.android.vending',
    'google play store': 'com.android.vending',
    'youtube': 'com.google.android.youtube',
    'yt': 'com.google.android.youtube',
    'whatsapp': 'com.whatsapp',
    'instagram': 'com.instagram.android',
    'insta': 'com.instagram.android',
    'chrome': 'com.android.chrome',
    'settings': 'com.android.settings',
    'google maps': 'com.google.android.apps.maps',
    'gmail': 'com.google.android.gm',
  };

  /// All launchable, non-system apps (cached for the process lifetime).
  Future<List<AppInfo>> installedApps({bool forceRefresh = false}) async {
    if (_cache != null && !forceRefresh) return _cache!;
    try {
      _cache = await InstalledApps.getInstalledApps(
        excludeSystemApps: false,
        excludeNonLaunchableApps: true,
        withIcon: false,
      );
    } catch (_) {
      _cache = const [];
    }
    return _cache!;
  }

  static String _compact(String name) {
    final t = name.toLowerCase().trim();
    return RegExp(r'^[a-z0-9 _-]+$').hasMatch(t)
        ? t.replaceAll(RegExp(r'[ _-]+'), '')
        : '';
  }

  static List<AppInfo> exactApps(String query, List<AppInfo> apps) {
    final q = query.trim().toLowerCase();
    if (q.isEmpty) return const [];
    // "Clock by Google": one of the apps that share a name, by the name she gave it when asking.
    final by = RegExp(r'^(.+?) by [a-z0-9]+(?:, number \d+)?$').firstMatch(q.replaceFirst(RegExp(r'[.!?]+$'), '').replaceFirst(RegExp(r',? number '), ', number '));
    if (by != null) {
      final same = [...exactApps(by[1]!, apps)]..sort((a, b) => a.packageName.compareTo(b.packageName));
      final i = [for (final l in sharedLabels(same)) l.toLowerCase()]
          .indexOf(q.replaceFirst(RegExp(r'[.!?]+$'), '').replaceFirst(RegExp(r',? number '), ', number '));
      if (same.length > 1 && i >= 0) return [same[i]];
    }
    final packages = <String, AppInfo>{};
    for (final app in apps) {
      packages.putIfAbsent(app.packageName.toLowerCase(), () => app);
    }
    final package = packages[q];
    if (package != null) return [package];
    final named = packages.values.where((app) => app.name.trim().toLowerCase() == q).toList();
    if (named.isNotEmpty) return named;
    final compact = _compact(query);
    if (compact.length >= 3) {
      final spaced = packages.values.where((app) => _compact(app.name) == compact).toList();
      if (spaced.isNotEmpty) return spaced;
    }
    final alias = packages[_aliasPackages[q]];
    return alias == null ? const [] : [alias];
  }

  Future<AppInfo?> findApp(String query) async {
    final apps = await installedApps(forceRefresh: true);
    final hits = exactApps(query, apps);
    if (hits.length > 1) return sharedPick(query, hits);
    if (hits.isNotEmpty) return hits.single;
    final package = HaleyAppMatch.find(query, known(apps)).app?.package;
    return package == null ? null : apps.firstWhere((a) => a.packageName == package);
  }

  /// The phone's own app for a built-in job, by the intent Android routes that job with: "clock"
  /// is whatever answers SHOW_ALARMS, "phone" whatever dials. Each job's words are the names the
  /// apps for it go by.
  static const Map<String, ({String? action, String? category})> _jobs = {
    // SET_ALARM, as "open my clock" does (HaleyStandardCommands), so both open the same clock.
    'clock|alarm|alarms|alarm clock|timer|timers|stopwatch': (action: 'android.intent.action.SET_ALARM', category: null),
    'calendar': (action: null, category: 'android.intent.category.APP_CALENDAR'),
    'phone|dialer|phone app|call': (action: 'android.intent.action.DIAL', category: null),
    'camera': (action: 'android.media.action.STILL_IMAGE_CAMERA', category: null),
    'messages|messaging|message|texts|sms': (action: null, category: 'android.intent.category.APP_MESSAGING'),
    'contacts|people': (action: null, category: 'android.intent.category.APP_CONTACTS'),
    'browser|internet|web': (action: null, category: 'android.intent.category.APP_BROWSER'),
    'email|mail': (action: null, category: 'android.intent.category.APP_EMAIL'),
    'maps|map': (action: null, category: 'android.intent.category.APP_MAPS'),
    'music': (action: null, category: 'android.intent.category.APP_MUSIC'),
    'gallery|photos': (action: null, category: 'android.intent.category.APP_GALLERY'),
    'calculator': (action: null, category: 'android.intent.category.APP_CALCULATOR'),
  };

  /// The package the phone uses for the job [name] stands for, or null (no such job, or no
  /// default set: Android would show its own chooser). Replaceable for host tests.
  static Future<String?> Function(String name) phoneDefault = (name) async {
    final q = HaleyNameMatch.plain(name).replaceFirst(RegExp(r'^(?:the|my) '), '').replaceFirst(RegExp(r' app$'), '');
    for (final e in _jobs.entries) {
      if (!e.key.split('|').contains(q)) continue;
      // With no default set, the one the phone's maker put on it (owner, Dec 30), as the card opens.
      try {
        return await const MethodChannel('haley/voice_apps').invokeMethod<String>('phoneDefault', q);
      } on MissingPluginException {
        // An engine without the channel reads Android's default alone.
      } on Object {
        return null;
      }
      try {
        final own = (await AndroidIntent(action: e.value.action ?? 'android.intent.action.MAIN', category: e.value.category)
                .getResolvedActivity())
            ?.packageName;
        return own == null || own == 'android' ? null : own;
      } on Object {
        return null;
      }
    }
    return null;
  };

  /// One of [hits], which all go by the name [query]: the phone's own app for that job, else the
  /// one the owner picked before for these words. Null means ask which (never "not there").
  static Future<AppInfo?> sharedPick(String query, List<AppInfo> found) async {
    final hits = [...found]..sort((a, b) => a.packageName.compareTo(b.packageName));
    // The owner's own pick for these words comes first; then the phone's own app for the job.
    final labels = sharedLabels(hits);
    final before = await HaleyNameMatch.instance.taught('app', query);
    final i = before == null ? -1 : labels.indexOf(before);
    if (i >= 0) return hits[i];
    final own = await phoneDefault(query);
    for (final a in hits) {
      if (a.packageName == own) return a;
    }
    return null;
  }

  /// Names that tell apart apps with the same label, by who makes them ("Clock by Google",
  /// "Clock by Nubia"), steady from one time to the next so a remembered pick stays the same app.
  static List<String> sharedLabels(List<AppInfo> apps) => labelsOf([for (final a in apps) (label: a.name, package: a.packageName)]);

  /// [sharedLabels] for any list of apps: a label only one of them has stays as it is.
  static List<String> labelsOf(List<({String label, String package})> apps) {
    String maker(String package) {
      const skip = {'com', 'org', 'net', 'android', 'app', 'apps', 'mobile', 'cn', 'io'};
      final w = package.split('.').firstWhere((p) => !skip.contains(p) && p.length > 1, orElse: () => package);
      return w == 'deskclock' ? 'Android' : w[0].toUpperCase() + w.substring(1);
    }
    final count = <String, int>{};
    for (final a in apps) {
      count[a.label] = (count[a.label] ?? 0) + 1;
    }
    return HaleyNameMatch.unique([for (final a in apps) count[a.label]! > 1 ? '${a.label} by ${maker(a.package)}' : a.label]);
  }

  /// The installed apps called [query], sorted so the same app gets the same name each time,
  /// with their spoken labels; empty when fewer than two share that name.
  Future<({List<AppInfo> apps, List<String> labels})> sharedNamed(String query) async {
    final hits = [...exactApps(query, await installedApps())]..sort((a, b) => a.packageName.compareTo(b.packageName));
    return hits.length < 2 ? (apps: const <AppInfo>[], labels: const <String>[]) : (apps: hits, labels: sharedLabels(hits));
  }

  /// "Which one?" for a name several apps share, through the one question every choice uses; the
  /// pick opens and is remembered. Null when the name is not shared.
  Future<String?> askShared(String query) async {
    final s = await sharedNamed(query);
    if (s.apps.isEmpty) return null;
    return HaleyNameMatch.instance.choose('app', query, s.labels,
        (pick) => openPackage(s.apps[s.labels.indexOf(pick)].packageName, s.apps[s.labels.indexOf(pick)].name));
  }

  /// [apps] as the matcher takes them, without Haley herself.
  static List<HaleyApp> known(Iterable<AppInfo> apps) => [
        for (final a in apps)
          if (a.packageName != HaleyAccountKeys.package) (label: a.name, package: a.packageName),
      ];

  /// The installed apps that all go by the name [query]; more than one is a "which one?".
  Future<List<AppInfo>> appsCalled(String query) async => exactApps(query, await installedApps());

  Future<String> openPackage(String package, String name) async =>
      await HaleyArrival.open(() async => await InstalledApps.startApp(package) ?? false, package: package, app: true)
          ? 'Opening $name.' : notUpWords(name);

  /// The installed apps [query] may mean when [findApp] gave none: the ones that fit equally
  /// well, or the closest names.
  Future<List<String>> closeApps(String query) async {
    final apps = await installedApps();
    return [
      // A name two apps share is listed once: opening it picks the phone's own or asks which.
      ...{for (final a in HaleyAppMatch.find(query, known(apps)).near) a.label},
    ];
  }

  /// The Home queue uses the same strict Android resolver as its wake panel.
  static final _cardOpen = RegExp(
    r'^(?:open|launch) (?:the )?(pandora(?: radio)?|you\s*tube|y\s*t|v\s*l\s*c|weather(?: app)?|calculator(?: app)?)(?: app| application)?[.!?]*$',
    caseSensitive: false,
  );

  static String? cardApp(String text) => _cardOpen.firstMatch(text.trim())?.group(1);

  Future<String> launchFromCard(String name, {String? label}) async {
    try {
      String? reply;
      // Only a start Android took is looked after; a refusal or a question is said as it is.
      final up = await HaleyArrival.open(() async {
        reply = await const MethodChannel('haley/voice_apps').invokeMethod<String>('open', name);
        return reply?.startsWith('I asked Android') ?? false;
      }, app: true) || !(reply?.startsWith('I asked Android') ?? false);
      return up ? reply ?? "I couldn't verify that Android opened the app." : "I asked Android to open ${label ?? name}, but it didn't come up.";
    } on PlatformException {
      return "I couldn't open that app.";
    } on MissingPluginException {
      return 'I cannot open apps from here.';
    }
  }

  /// Launch an explicitly named media app, without fuzzy or web fallbacks.
  Future<bool> openKnownMediaApp(String name) async {
    final package = switch (name) {
      'Pandora' => 'com.pandora.android',
      'YouTube' => _aliasPackages['youtube'],
      _ => null,
    };
    if (package == null) return false;
    try {
      return await HaleyArrival.open(() async => await InstalledApps.startApp(package) == true, package: package, app: true);
    } catch (_) {
      return false;
    }
  }

  /// An explicitly named Google Calendar must not fall back to a different app.
  Future<bool> openCalendar(HaleyCalendarTarget target) async {
    if (target == HaleyCalendarTarget.phone) return await launch('calendar') != null;
    const package = 'com.google.android.calendar';
    try {
      return await HaleyArrival.open(
        () async => await InstalledApps.startApp(package) == true,
        package: package, app: true,
      );
    } catch (_) {
      return false;
    }
  }
  /// Launches [query] (name or package). Returns a human-readable outcome
  /// message: the app name on success, null on failure.
  Future<String?> launch(String query) async {
    final q = query.trim().toLowerCase();
    notUp = null;

    // "Open my calendar": whichever calendar app the phone uses (owner, Dec 7).
    final calendar = const {'calendar', 'my calendar', 'the calendar', 'calendar app'}.contains(q);
    if (calendar) {
      try {
        const ask = AndroidIntent(action: 'android.intent.action.MAIN', category: 'android.intent.category.APP_CALENDAR');
        // Opened by its own icon where Android names one: started by category alone nothing came up (phone, Dec 12).
        final own = (await ask.getResolvedActivity())?.packageName;
        final named = own != null && own != 'android';
        if (await HaleyArrival.open(() async {
          if (named && await InstalledApps.startApp(own) == true) return true;
          await ask.launch();
          return true;
        }, package: named ? own : null, app: named)) {
          return 'Calendar';
        }
        if (named) notUp = 'your calendar';
      } catch (_) {}
    }

    // The category is not declared by every calendar app: then the one named Calendar.
    final app = await findApp(calendar ? 'calendar' : query);
    if (app == null) return null;
    try {
      final ok = await HaleyArrival.open(() async => await InstalledApps.startApp(app.packageName) ?? false, package: app.packageName, app: true);
      notUp = ok ? null : (calendar ? 'your calendar' : app.name);
      return ok ? app.name : null;
    } catch (_) {
      try {
        final intent = AndroidIntent(
          action: 'android.intent.action.MAIN',
          category: 'android.intent.category.LAUNCHER',
          package: app.packageName,
        );
        await intent.launch();
        return app.name;
      } catch (_) {
        return null;
      }
    }
  }
}
