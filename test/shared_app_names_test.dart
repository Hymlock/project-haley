// Apps that share a name (two "Clock" apps on the RedMagic, Dec 30): the phone's own app for the
// job opens; otherwise the owner is asked once, by names that tell them apart, and the pick stays.
import 'package:flutter_test/flutter_test.dart';
import 'package:installed_apps/app_info.dart';
import 'package:private_agent/services/app_launcher_service.dart';
import 'package:private_agent/services/haley_name_match.dart';
import 'package:shared_preferences/shared_preferences.dart';

AppInfo app(String name, String package) => AppInfo.create({'name': name, 'package_name': package});

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  final google = app('Clock', 'com.google.android.deskclock');
  final nubia = app('Clock', 'cn.nubia.deskclock');
  final notes = app('Notes', 'com.example.notes');
  final all = [nubia, notes, google];
  late Future<String?> Function(String) real;

  setUp(() {
    SharedPreferences.setMockInitialValues({});
    real = AppLauncherService.phoneDefault;
  });
  tearDown(() => AppLauncherService.phoneDefault = real);

  test('names that tell two apps of one name apart, the same each time', () {
    final sorted = [google, nubia]..sort((a, b) => a.packageName.compareTo(b.packageName));
    expect(AppLauncherService.sharedLabels(sorted), ['Clock by Nubia', 'Clock by Google']);
    expect(AppLauncherService.labelsOf([(label: 'Weather', package: 'a.b'), (label: 'Clima', package: 'c.d')]), ['Weather', 'Clima'],
        reason: 'a label only one app has stays as it is');
  });

  test('the name given when asking finds that one app, in any case', () {
    for (final said in ['Clock by Nubia', 'clock by nubia', 'Clock by Nubia.']) {
      expect(AppLauncherService.exactApps(said, all).single.packageName, 'cn.nubia.deskclock', reason: said);
    }
    expect(AppLauncherService.exactApps('clock by google', all).single.packageName, 'com.google.android.deskclock');
    expect(AppLauncherService.exactApps('clock', all), hasLength(2));
    expect(AppLauncherService.exactApps('notes by example', all), isEmpty, reason: 'only a shared name is told apart');
  });

  test("the phone's own clock opens for every way of saying it", () async {
    AppLauncherService.phoneDefault = (name) async =>
        const {'clock', 'the clock', 'clock app', 'my clock', 'Clock'}.contains(name) ? 'cn.nubia.deskclock' : null;
    for (final said in ['clock', 'Clock', 'the clock', 'clock app', 'my clock']) {
      expect((await AppLauncherService.sharedPick(said, [google, nubia]))?.packageName, 'cn.nubia.deskclock', reason: said);
    }
  });

  test('no default: null so she asks, never a wrong pick; then the remembered pick', () async {
    AppLauncherService.phoneDefault = (_) async => null;
    expect(await AppLauncherService.sharedPick('clock', [google, nubia]), isNull);
    SharedPreferences.setMockInitialValues({});
  });

  test('a default that is not one of them is not used', () async {
    AppLauncherService.phoneDefault = (_) async => 'com.other.clock';
    expect(await AppLauncherService.sharedPick('clock', [google, nubia]), isNull);
  });

  group('a request that stopped to ask which carries on after the pick', () {
    setUp(() => HaleyNameMatch.instance.clear());

    test('the rest runs once, after the pick is done, for any name question', () async {
      final ran = <String>[];
      for (final (kind, options, said) in [
        ('app', ['Clock by Google', 'Clock by Nubia'], 'Clock by Nubia'),
        ('app', ['Authenticator by Azure', 'Authenticator by Google'], 'the second one'),
        ('contact', ['Sam Lee', 'Sam Park'], 'Sam Park'),
      ]) {
        HaleyNameMatch.instance.ask(kind, 'x', options, (pick) async { ran.add('open $pick'); return 'Opening $pick.'; });
        HaleyNameMatch.instance.carryOn((picked) async { ran.add('rest after $picked'); return 'Timer shown.'; });
        final said2 = await HaleyNameMatch.instance.reply(said);
        expect(said2, endsWith('Timer shown.'), reason: said);
        expect(ran.last, startsWith('rest after '), reason: 'the rest comes after the pick');
        expect(await HaleyNameMatch.instance.reply(said), isNot(contains('Timer shown.')), reason: 'only once');
      }
    });

    test('a no, or a pick that did not happen, does not carry on', () async {
      var rest = 0;
      HaleyNameMatch.instance.ask('app', 'clock', ['Clock by Google', 'Clock by Nubia'], (p) async => 'Opening $p.');
      HaleyNameMatch.instance.carryOn((_) async { rest++; return 'more'; });
      expect(await HaleyNameMatch.instance.reply('neither'), 'Okay, I left it.');
      HaleyNameMatch.instance.ask('app', 'clock', ['Clock by Google', 'Clock by Nubia'], (p) async => 'I could not open $p.');
      HaleyNameMatch.instance.carryOn((_) async { rest++; return 'more'; });
      expect(await HaleyNameMatch.instance.reply('Clock by Google'), 'I could not open Clock by Google.');
      expect(rest, 0);
    });

    test('a newer question drops the carry-on of an older one', () async {
      var rest = 0;
      HaleyNameMatch.instance.ask('app', 'clock', ['Clock by Google', 'Clock by Nubia'], (p) async => 'Opening $p.');
      HaleyNameMatch.instance.carryOn((_) async { rest++; return 'more'; });
      HaleyNameMatch.instance.ask('contact', 'sam', ['Sam Lee', 'Sam Park'], (p) async => 'Calling $p.');
      expect(await HaleyNameMatch.instance.reply('Sam Lee'), 'Calling Sam Lee.');
      expect(rest, 0);
    });
  });
}
