import 'dart:convert';

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:private_agent/models/task_history_entry.dart';
import 'package:private_agent/services/task_executor.dart';
import 'package:private_agent/services/haley_learned_settings.dart';
import 'package:private_agent/services/haley_setting_bridge.dart';
import 'package:private_agent/services/haley_setting_routes.dart';
import 'package:shared_preferences/shared_preferences.dart';

// Faster routes learned on the phone. The phone's shell is the only thing replaced: a small
// model of the three settings tables that answers the very commands the real class sends.

class Phone {
  final tables = <String, Map<String, String>>{
    'system': {'screen_brightness': '120', 'reading_mode': '0', 'tick': '1'},
    'secure': {'lock_screen_owner_info': 'x', 'wifi_scan_always': '0', 'night_tint': '0'},
    'global': {'adb_enabled': '1'},
  };
  final sent = <String>[];
  bool connected = true, answers = true;
  String fingerprint = 'nubia/NX769J/1:15/AQ3A/one:user/release-keys';

  /// Values the phone refuses to store.
  final refuses = <String>{};

  /// Called with every command before it is answered.
  void Function(String command)? onSend;

  /// Commands that go out and are never answered (they may still take effect).
  bool Function(String command)? silent;

  Future<({String? out, bool sent})> send(String c) async {
    if (!connected) return (out: null, sent: false);
    sent.add(c);
    onSend?.call(c);
    if (!answers) return (out: null, sent: true);
    final w = c.split(' ');
    if (silent?.call(c) == true) {
      if (w[1] == 'put') tables[w[2]]![w[3]] = w[4];
      return (out: null, sent: true);
    }
    if (c == 'getprop ro.build.fingerprint') return (out: '$fingerprint\n', sent: true);
    if (w[0] == 'settings' && w[1] == 'list') {
      return (out: tables[w[2]]!.entries.map((e) => '${e.key}=${e.value}').join('\n'), sent: true);
    }
    if (w[0] == 'settings' && w[1] == 'get') return (out: '${tables[w[2]]![w[3]] ?? 'null'}\n', sent: true);
    if (w[0] == 'settings' && w[1] == 'put') {
      if (!refuses.contains(w[3])) tables[w[2]]![w[3]] = w[4];
      return (out: '', sent: true);
    }
    return (out: 'Error: unknown', sent: true);
  }

  List<String> get puts => [for (final c in sent) if (c.startsWith('settings put')) c];
}

/// Flips [name] as the switch [label] would, and has it noted.
Future<int> flip(HaleyLearnedSettings h, Phone p, String table, String name, {String to = '1', String label = 'Reading mode', void Function()? also}) async {
  final before = (await h.look())!;
  p.tables[table]![name] = to;
  also?.call();
  return h.note(label, '', before, (await h.look())!, wasOn: false);
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  late Phone phone;
  late HaleyLearnedSettings h;

  setUp(() {
    SharedPreferences.setMockInitialValues({});
    phone = Phone();
    h = HaleyLearnedSettings(send: phone.send, clockMs: () => 1000)..settle = Duration.zero;
  });

  Future<LearnedSetting> noted() async {
    expect(await flip(h, phone, 'system', 'reading_mode'), 1);
    return (await h.all()).single;
  }

  Future<SettingSet> trial(LearnedSetting s, {bool follows = true, void Function()? during}) =>
      h.trial(s, '0', onValue: '1', shows: () async {
        during?.call();
        return follows;
      });

  group('the owner\'s switch', () {
    test('is on by default; off, nothing is read, learned or used', () async {
      expect(await HaleyLearnedSettings.on(), isTrue);
      final s = await noted();
      expect(await trial(s), SettingSet.done);
      (await SharedPreferences.getInstance()).setBool(HaleyLearnedSettings.switchKey, false);
      phone.sent.clear();
      expect(await h.look(), isNull);
      expect(await h.set(s.id, '1'), SettingSet.notSent);
      expect(await h.forSwitch('Reading mode', ''), isNull);
      expect(phone.sent, isEmpty);
    });
  });

  group('noticing', () {
    test('what moved is a candidate; it writes nothing and is not used yet', () async {
      final s = await noted();
      expect((s.table, s.name, s.a, s.b, s.on, s.proven, s.build), ('system', 'reading_mode', '0', '1', '1', false, phone.fingerprint));
      expect(await h.set(s.id, '0'), SettingSet.notSent);
      expect(phone.puts, isEmpty);
    });

    test('connections, the lock, security and developer settings are never noted', () async {
      expect(await flip(h, phone, 'secure', 'wifi_scan_always'), 0);
      expect(await flip(h, phone, 'global', 'adb_enabled', to: '0'), 0);
      expect(await h.all(), isEmpty);
      for (final name in [
        'bluetooth_on', 'airplane_mode_on', 'mobile_data', 'nfc_on', 'lockscreen.disabled', 'lock_screen_show_notifications',
        'install_non_market_apps', 'development_settings_enabled', 'enabled_accessibility_services', 'default_input_method',
        'screen_off_timeout', 'location_mode', 'device_provisioned', 'package_verifier_enable', 'vendor_policy_state',
        'private_dns_mode', 'vendor_dns_opt', 'global_http_proxy_host', 'show_private_notifications', 'redact_otp',
        'sensor_privacy', 'camera_gesture_disabled', 'mic_muted', 'require_auth_for_actions', 'recovery_route', 'safety_center',
      ]) {
        expect(HaleyLearnedSettings.blocked(name), isTrue, reason: name);
      }
      for (final name in ['reading_mode', 'screen_brightness_mode', 'haptic_feedback_enabled', 'font_scale', 'night_tint']) {
        expect(HaleyLearnedSettings.blocked(name), isFalse, reason: name);
      }
    });

    test('a list, a path, or what the built-in list covers is left alone', () async {
      phone.tables['secure']!['theme_overlay'] = 'a';
      phone.tables['secure']!['night_display_activated'] = '0';
      expect(await flip(h, phone, 'secure', 'theme_overlay', to: '{"x":1}; reboot'), 0);
      expect(await flip(h, phone, 'secure', 'night_display_activated'), 0);
      expect(await h.all(), isEmpty);
    });
  });

  group('the first real use', () {
    test('the switch follows: kept, and the value stays as it was asked', () async {
      final s = await noted();
      expect(await trial(s), SettingSet.done);
      expect(phone.puts, ['settings put system reading_mode 0']);
      expect(await h.set(s.id, '1'), SettingSet.done);
      expect(phone.tables['system']!['reading_mode'], '1');
    });

    test('the phone does not keep the value: not a way, and not tried again', () async {
      final s = await noted();
      phone.refuses.add('reading_mode');
      expect(await trial(s, follows: false), SettingSet.refused);
      expect((await h.all()).single.screenOnly, isTrue);
    });

    test('changed by somebody else meanwhile: not written over', () async {
      final s = await noted();
      expect(await trial(s, follows: false, during: () => phone.tables['system']!['reading_mode'] = '7'), SettingSet.refused);
      expect(phone.tables['system']!['reading_mode'], '7');
      expect(phone.puts, hasLength(1));
    });

    test('the put-back fails: the owner is told', () async {
      final s = await noted();
      expect(await trial(s, follows: false, during: () => phone.refuses.add('reading_mode')), SettingSet.unknown);
      expect(h.takeNews(), contains('could not put its stored value back'));
    });

    test('never answered and not landed: nothing more is written on top', () async {
      final s = await noted();
      final quiet = HaleyLearnedSettings(send: (c) async {
        if (!c.startsWith('settings put')) return phone.send(c);
        phone.sent.add(c);
        return (out: null, sent: true);
      })
        ..settle = Duration.zero;
      expect(await quiet.trial(s, '0', onValue: '1', shows: () async => false), SettingSet.unknown);
      expect(phone.puts, hasLength(1));
    });

    test('removed meanwhile: not brought back', () async {
      final s = await noted();
      await trial(s, during: () => h.forget(s.id));
      await Future<void>.delayed(Duration.zero);
      expect(await h.all(), isEmpty);
    });

    test('only the two values the phone was seen to write can ever be sent; already so sends nothing', () async {
      final s = await noted();
      await trial(s);
      phone.sent.clear();
      expect(await h.set(s.id, '7'), SettingSet.notSent);
      expect(await h.set(s.id, '1; reboot'), SettingSet.notSent);
      expect(await h.set(s.id, '0'), SettingSet.done);
      expect(phone.puts, isEmpty);
    });

    test('the shell away: not sent, and nothing is held against the route', () async {
      final s = await noted();
      await trial(s);
      phone.connected = false;
      expect(await h.set(s.id, '1'), SettingSet.notSent);
      phone.connected = true;
      expect(await h.set(s.id, '1'), SettingSet.done);
    });

    test('rows on disk that could not have been learned by the rules never reach the shell', () async {
      const build = 'nubia/NX769J/1:15/AQ3A/one:user/release-keys';
      Map<String, Object?> row(String table, String name, String a, String b) =>
          {'label': 'x', 'table': table, 'name': name, 'a': a, 'b': b, 'build': build, 'proven': true, 'at': 1};
      SharedPreferences.setMockInitialValues({
        HaleyLearnedSettings.switchKey: true,
        'haley_learned_settings_v1': jsonEncode([
          row('system', 'reading_mode; reboot', '0', '1'),
          row('system; reboot', 'reading_mode', '0', '1'),
          row('system', 'ok_name', '0', '1; rm -rf /sdcard'),
          row('global', 'adb_enabled', '0', '1'),
          row('system', 'same_value', '1', '1'),
          row('system', 'fine_one', '0', '1'),
          {'label': 'x', 'table': 'system', 'name': 7},
          'junk',
        ]),
      });
      final fresh = HaleyLearnedSettings(send: phone.send);
      expect([for (final s in await fresh.all()) s.id], ['system/fine_one']);
      phone.sent.clear();
      for (final bad in ['system/reading_mode; reboot', 'system; reboot/reading_mode', 'system/ok_name', 'global/adb_enabled']) {
        expect(await fresh.set(bad, '1'), SettingSet.notSent);
      }
      expect(phone.puts, isEmpty);
    });

    test('the owner\'s delete removes it', () async {
      final id = (await noted()).id;
      await h.forget(id);
      expect(await h.all(), isEmpty);
      expect(await h.set(id, '1'), SettingSet.notSent);
    });
  });

  test('the goal loop uses a proven way with screen control off, and only for that exact switch', () async {
    expect(await trial(await noted()), SettingSet.done);
    final messenger = TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
    const shell = MethodChannel('haley/adb'), screen = MethodChannel('com.privateagent/accessibility');
    messenger.setMockMethodCallHandler(shell, (c) async =>
        c.method == 'connect' ? true : c.method == 'run' ? (await phone.send((c.arguments as Map)['command'] as String)).out : null);
    messenger.setMockMethodCallHandler(screen, (c) async => c.method == 'isServiceEnabled' ? false : null);
    addTearDown(() {
      messenger.setMockMethodCallHandler(shell, null);
      messenger.setMockMethodCallHandler(screen, null);
    });
    phone.tables['system']!['reading_mode'] = '0';
    phone.sent.clear();
    HaleySettingBridge.builtForTest = true;
    addTearDown(() => HaleySettingBridge.builtForTest = null);
    expect(await TaskExecutor.instance.executeTask('turn on reading mode'), TaskStatus.success);
    expect(phone.tables['system']!['reading_mode'], '1');
    expect(phone.puts.length, 1);
    expect(await TaskExecutor.instance.executeTask('turn on reading mode and dim the screen'), TaskStatus.failed);
    expect(phone.puts.length, 1);
  });
}
