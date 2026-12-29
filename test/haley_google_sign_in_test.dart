import 'dart:convert';

import 'package:flutter/services.dart';
import 'package:flutter_appauth/flutter_appauth.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:private_agent/services/haley_accounts.dart';
import 'package:private_agent/services/haley_account_keys.dart';
import 'package:private_agent/services/haley_standard_commands.dart';
import 'package:private_agent/services/haley_setting_routes.dart';
import 'package:private_agent/services/settings_service.dart';
import 'package:flutter/material.dart' show ThemeMode;
import 'package:shared_preferences/shared_preferences.dart';

String idToken(String email) => 'x.${base64Url.encode(utf8.encode(jsonEncode({'email': email, 'sub': '77', 'iss': 'https://accounts.google.com'}))).replaceAll('=', '')}.y';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  late Map<String, String> kept;
  late List<AuthorizationTokenRequest> asked;
  late List<TokenRequest> refreshed;
  late List<http.Request> web;
  late HaleyAccounts accounts;
  var declined = false;
  var email = 'me@example.com';
  HaleyAccounts make() => HaleyAccounts(
    authorize: (q) async {
      asked.add(q);
      if (declined) throw PlatformException(code: 'declined');
      return AuthorizationTokenResponse('access', 'refresh', DateTime.now().add(const Duration(hours: 1)), idToken(email), 'Bearer', q.scopes, null, null);
    },
    refresh: (q) async {
      refreshed.add(q);
      return TokenResponse('fresh-access', null, DateTime.now().add(const Duration(hours: 1)), null, 'Bearer', q.scopes, null);
    },
    getSecret: (n) async => kept[n],
    putSecret: (n, v) async { if (v.isEmpty) { kept.remove(n); } else { kept[n] = v; } return true; },
    web: MockClient((r) async { web.add(r); return http.Response('', 200); }),
  );
  setUp(() {
    kept = {}; asked = []; refreshed = []; web = []; declined = false; email = 'me@example.com';
    SharedPreferences.setMockInitialValues({HaleyAccounts.keyOn: true, HaleyAccounts.onlineKey: true});
    accounts = make();
  });
  test('browser request uses registered redirect, offline refresh, consent and existing scopes', () async {
    expect(await accounts.connect(AccountService.google), 'Connected me@example.com.');
    final q = asked.single;
    expect(q.redirectUrl, '${HaleyAccountKeys.package}:/oauth2redirect');
    expect(q.clientId, AccountProvider.google.clientId);
    expect(q.serviceConfiguration!.authorizationEndpoint, 'https://accounts.google.com/o/oauth2/v2/auth');
    expect(q.scopes, AccountProvider.google.scopes);
    expect(q.additionalParameters!['access_type'], 'offline');
    expect(q.promptValues, ['select_account', 'consent']);
    final a = (await accounts.list()).single;
    expect(kept.values.single, 'refresh');
    expect(await make().accessToken(a), 'fresh-access');
    expect(refreshed.single.refreshToken, 'refresh');
    expect(await accounts.disconnect(a), contains('Google cancelled'));
    expect(web.single.url.path, '/revoke');
    expect(web.single.bodyFields, {'token': 'refresh'});
    expect(kept, isEmpty);
  });
  test('legacy account remains sealed and requests explicit sign-in; successful replacement only', () async {
    await accounts.connect(AccountService.google);
    final old = (await accounts.list()).single;
    kept[old.secretName] = 'phone:me@example.com';
    final later = make();
    expect(await later.accessToken(old), isNull);
    expect(await later.whyNoToken(old), contains('signing in again'));
    expect(await later.accessToken(old), isNull);
    expect(refreshed, isEmpty);
    expect(kept[old.secretName], 'phone:me@example.com');
    declined = true;
    expect(await later.connect(AccountService.google, again: old), contains('Nothing was connected'));
    expect((await later.list()).single.secretName, old.secretName);
    declined = false;
    expect(await later.connect(AccountService.google, again: old), 'Connected me@example.com.');
    final now = (await later.list()).single;
    expect(now.secretName, isNot(old.secretName));
    expect(kept, {now.secretName: 'refresh'});
  });
  test('legacy disconnect never sends account marker as an OAuth token', () async {
    await accounts.connect(AccountService.google);
    final old = (await accounts.list()).single;
    kept[old.secretName] = 'phone:me@example.com';
    expect(await make().disconnect(old), contains('Google still lists Haley'));
    expect(web, isEmpty);
    expect(kept, isEmpty);
  });

  test("dark theme is the phone's unless the owner says Haley's", () async {
    SharedPreferences.setMockInitialValues({'ui_theme_mode': 'dark'});
    await SettingsService.instance.init();
    final sent = <bool>[];
    final real = HaleyStandardCommands.phoneLook;
    addTearDown(() => HaleyStandardCommands.phoneLook = real);
    HaleyStandardCommands.phoneLook = (dark) async {
      sent.add(dark);
      return SettingSet.done;
    };
    final c = HaleyStandardCommands(launch: (_) async => true);
    expect((await c.answer('turn off dark theme'))!.spoken, 'Dark theme is off.');
    expect(sent, [false]);
    expect(SettingsService.instance.themeMode, ThemeMode.system, reason: 'Haley goes along');
    for (final (words, dark) in [('switch to dark mode', true), ('use light theme', false), ('turn on dark mode', true), ('dark mode off', false), ('turn off light mode', true), ('dark theme on my phone', true)]) {
      sent.clear();
      await c.answer(words);
      expect(sent, [dark], reason: words);
    }
    sent.clear();
    for (final (words, mode) in [('turn off your dark theme', ThemeMode.light), ("switch to Haley's dark mode", ThemeMode.dark), ('light mode for yourself', ThemeMode.light)]) {
      await c.answer(words);
      expect(SettingsService.instance.themeMode, mode, reason: words);
    }
    expect(sent, isEmpty);
    HaleyStandardCommands.phoneLook = (_) async => SettingSet.notSent;
    expect((await c.answer('dark mode'))!.spoken, 'Dark mode is on in Haley.', reason: 'no shell: her own look');
  });
}
