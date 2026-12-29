import 'package:android_intent_plus/android_intent.dart';
import 'package:flutter/services.dart';
import 'package:installed_apps/app_info.dart';
import 'package:installed_apps/installed_apps.dart';

import 'haley_account_keys.dart';
import 'haley_app_match.dart';
import 'haley_arrival.dart';
import 'haley_calendar.dart' show HaleyCalendarTarget;

/// Queries installed apps and launches them by fuzzy name / package match.
class AppLauncherService {
  AppLauncherService._();
  static final AppLauncherService instance = AppLauncherService._();

  List<AppInfo>? _cache;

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
    if (hits.isNotEmpty) return hits.length == 1 ? hits.single : null;
    final package = HaleyAppMatch.find(query, known(apps)).app?.package;
    return package == null ? null : apps.firstWhere((a) => a.packageName == package);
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
          ? 'Opening $name.' : 'I could not open $name.';

  /// The installed apps [query] may mean when [findApp] gave none: the ones that fit equally
  /// well, or the closest names. A name two packages share cannot be picked by its label.
  Future<List<String>> closeApps(String query) async {
    final apps = await installedApps();
    return [
      for (final a in HaleyAppMatch.find(query, known(apps)).near)
        if (exactApps(a.label, apps).length == 1) a.label,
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
      } catch (_) {}
    }

    // The category is not declared by every calendar app: then the one named Calendar.
    final app = await findApp(calendar ? 'calendar' : query);
    if (app == null) return null;
    try {
      final ok = await HaleyArrival.open(() async => await InstalledApps.startApp(app.packageName) ?? false, package: app.packageName, app: true);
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
