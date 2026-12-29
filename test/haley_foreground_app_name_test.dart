import 'package:flutter_test/flutter_test.dart';
import 'package:installed_apps/app_info.dart';

import '../lib/services/app_launcher_service.dart';

AppInfo installed(String name, String pkg) =>
    AppInfo.create({'name': name, 'package_name': pkg});

void main() {
  final apps = [
    installed('Google Play Store', 'com.android.vending'),
    installed('Galaxy Store', 'com.sec.android.app.samsungapps'),
    installed('YouTube', 'com.google.android.youtube'),
    installed('SkyTube', 'org.example.skytube'),
    installed('Settings', 'com.android.settings'),
    installed('App Settings', 'org.example.settings'),
    installed('Pandora', 'com.pandora.android'),
  ];
  String? resolved(String words) {
    final hits = AppLauncherService.exactApps(words, apps);
    return hits.length == 1 ? hits.single.packageName : null;
  }

  test('named apps are never redirected to a similar Google brand', () {
    expect(resolved('Galaxy Store'), 'com.sec.android.app.samsungapps');
    expect(resolved('SkyTube'), 'org.example.skytube');
    expect(resolved('App Settings'), 'org.example.settings');
    expect(AppLauncherService.exactApps('Galaxy Store', apps.take(1).toList()), isEmpty);
    expect(AppLauncherService.exactApps('SkyTube', apps.take(3).toList()), isEmpty);
  });

  test('exact packages, spoken spacing and explicit aliases still resolve', () {
    expect(resolved('com.android.vending'), 'com.android.vending');
    expect(resolved('You tube'), 'com.google.android.youtube');
    expect(resolved('YT'), 'com.google.android.youtube');
    expect(resolved('play store'), 'com.android.vending');
    expect(resolved('Pandora'), 'com.pandora.android');
  });

  test('unconfirmed guesses and store shortcuts do not choose a package', () {
    expect(resolved('Pandor'), isNull);
    expect(resolved('store'), isNull);
    expect(resolved('you'), isNull);
    expect(resolved('go to youtube'), isNull);
    expect(resolved('YouTube 日本'), isNull);
    expect(resolved('settings and calendar'), isNull);
  });

  test('duplicate labels resolve only with an exact package ID', () {
    final duplicate = [...apps, installed('App Settings', 'org.example.settings.other')];
    expect(AppLauncherService.exactApps('App Settings', duplicate).length, 2);
    expect(AppLauncherService.exactApps('org.example.settings.other', duplicate).single.packageName,
        'org.example.settings.other');
  });
}