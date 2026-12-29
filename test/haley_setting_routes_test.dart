import 'package:flutter_test/flutter_test.dart';
import 'package:private_agent/services/haley_setting_routes.dart';
import 'package:shared_preferences/shared_preferences.dart';

// The reviewed list of direct setting commands: nothing is sent for a row that has not been
// proven on this phone and build, the proof needs the phone's own read to follow a change
// there and back, and every other ending leaves the row off.

/// A pretend phone shell: it keeps the state the commands change and prints what Android prints.
class Shell {
  final sent = <String>[];
  String fingerprint = 'nubia/NX/NX:15/AP3A/1:user/release-keys';
  bool connected = true;

  /// Commands the phone takes without doing anything, and reads that come back unreadable.
  bool ignoreWrites = false, garbleReads = false, answerWrites = true;

  /// The phone says no to every write, in words.
  bool refuseWrites = false;
  final state = <String, String>{
    'wifi': 'enabled', 'global bluetooth_on': '1', 'airplane': 'disabled', 'global mobile_data': '1', 'location': 'true',
    'secure nfc_on': '1', 'global low_power': '0', 'global zen_mode': '0', 'system accelerometer_rotation': '1', 'night': 'no',
    'secure night_display_activated': '0', 'system screen_brightness_mode': '1', 'system screen_brightness': '120',
    'system screen_off_timeout': '60000', 'system font_scale': '1.0', 'vol3': '7', 'vol2': '5', 'vol4': '6', 'vol5': '4',
  };

  Future<({String? out, bool sent})> send(String c) async {
    if (!connected) return (out: null, sent: false);
    sent.add(c);
    if (c == 'getprop ro.build.fingerprint') return (out: '$fingerprint\n', sent: true);
    final read = _read(c);
    if (read != null) return (out: garbleReads ? 'Failure calling service' : read, sent: true);
    if (refuseWrites) return (out: 'Error: Unknown command', sent: true);
    if (!ignoreWrites) _write(c);
    return (out: answerWrites ? '' : null, sent: true);
  }

  String? _read(String c) {
    if (c == 'cmd wifi status') return 'Wifi is ${state['wifi']}\nWifi scanning is only available when wifi is enabled';
    if (c == 'cmd connectivity airplane-mode') return '${state['airplane']}\n';
    if (c == 'cmd location is-location-enabled') return '${state['location']}\n';
    if (c == 'cmd uimode night') return 'Night mode: ${state['night']}\n';
    final get = RegExp(r'^settings get (\w+ \w+)$').firstMatch(c);
    if (get != null) return '${state[get[1]] ?? 'null'}\n';
    final vol = RegExp(r'^cmd media_session volume --stream (\d) --get$').firstMatch(c);
    if (vol != null) return 'volume is ${state['vol${vol[1]}']} in range [0..15]\n';
    return null;
  }

  void _write(String c) {
    RegExpMatch? m;
    if ((m = RegExp(r'^cmd wifi set-wifi-enabled (enabled|disabled)$').firstMatch(c)) != null) state['wifi'] = m![1]!;
    if ((m = RegExp(r'^cmd bluetooth_manager (enable|disable)$').firstMatch(c)) != null) state['global bluetooth_on'] = m![1] == 'enable' ? '1' : '0';
    if ((m = RegExp(r'^cmd connectivity airplane-mode (enable|disable)$').firstMatch(c)) != null) state['airplane'] = '${m![1]}d';
    if ((m = RegExp(r'^svc data (enable|disable)$').firstMatch(c)) != null) state['global mobile_data'] = m![1] == 'enable' ? '1' : '0';
    if ((m = RegExp(r'^cmd location set-location-enabled (true|false)$').firstMatch(c)) != null) state['location'] = m![1]!;
    if ((m = RegExp(r'^svc nfc (enable|disable)$').firstMatch(c)) != null) state['secure nfc_on'] = m![1] == 'enable' ? '1' : '0';
    if ((m = RegExp(r'^cmd power set-mode ([01])$').firstMatch(c)) != null) state['global low_power'] = m![1]!;
    if ((m = RegExp(r'^cmd notification set_dnd (on|off)$').firstMatch(c)) != null) state['global zen_mode'] = m![1] == 'on' ? '1' : '0';
    if ((m = RegExp(r'^cmd uimode night (yes|no)$').firstMatch(c)) != null) state['night'] = m![1]!;
    if ((m = RegExp(r'^settings put (\w+ \w+) ([\d.]+)$').firstMatch(c)) != null) state[m![1]!] = m[2]!;
    if ((m = RegExp(r'^cmd media_session volume --stream (\d) --set (\d+)$').firstMatch(c)) != null) state['vol${m![1]}'] = m[2]!;
  }

  Iterable<String> get writes => sent.where((c) => c != 'getprop ro.build.fingerprint' && _read(c) == null);
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  late Shell shell;
  late HaleySettingRoutes routes;
  setUp(() {
    SharedPreferences.setMockInitialValues({});
    shell = Shell();
    routes = HaleySettingRoutes(send: shell.send, clockMs: () => 1765000000000)..settle = Duration.zero;
  });

  test('every row ships switched off: nothing is sent for a setting that was not proven here', () async {
    for (final r in HaleySettingRoutes.rows) {
      expect(await routes.proven(r.id), isFalse, reason: r.id);
      final now = await routes.read(r.id);
      expect(now, isNotNull, reason: 'the pretend phone can be read for ${r.id}');
      expect(await routes.set(r.id, r.probe(now!)!), SettingSet.notSent, reason: r.id);
    }
    expect(shell.writes, isEmpty);
  });

  group('the caller\'s last word before the command (a locked phone)', () {
    test('not allowed: nothing is sent, proven or not', () async {
      expect(await routes.use('wifi', false, allowed: () async => false), SettingSet.notSent);
      expect(shell.writes, isEmpty);
      expect(await routes.use('wifi', false, allowed: () async => true), SettingSet.done);
      expect(await routes.use('wifi', true, allowed: () async => false), SettingSet.notSent, reason: 'a proven row asks too');
      expect(shell.writes, hasLength(1));
    });

    test('the phone locks while the value is being read: the command is not sent', () async {
      var locked = false;
      final watching = HaleySettingRoutes(
          send: (c) async {
            if (c == 'cmd wifi status') locked = true;
            return shell.send(c);
          },
          clockMs: () => 1765000000000)
        ..settle = Duration.zero;
      expect(await watching.use('wifi', false, allowed: () async => !locked), SettingSet.notSent);
      expect(shell.writes, isEmpty);
    });
  });

  group('proven by its first use (no test to sit through)', () {
    test('every row: one command for the value asked for, the phone reads it back, and the row is on', () async {
      for (final r in HaleySettingRoutes.rows) {
        final want = r.probe((await routes.read(r.id))!)!;
        final before = shell.writes.length;
        expect(await routes.use(r.id, want), SettingSet.done, reason: r.id);
        expect(shell.writes.length, before + 1, reason: '${r.id}: no there-and-back, only what was asked for');
        expect(await routes.read(r.id), want, reason: r.id);
        expect(await routes.proven(r.id), isTrue, reason: r.id);
        expect((await routes.proofs())[r.id]!.watched, isFalse, reason: 'nobody is said to have watched');
      }
    });

    test('already so: nothing is sent and nothing is claimed proven', () async {
      expect(await routes.use('dark_theme', false), SettingSet.done);
      expect(shell.writes, isEmpty);
      expect(await routes.proven('dark_theme'), isFalse);
    });

    test('the phone says no: refused, not proven, so the caller uses the screen', () async {
      shell.refuseWrites = true;
      expect(await routes.use('dark_theme', true), SettingSet.refused);
      expect(await routes.proven('dark_theme'), isFalse);
    });

    test('taken but it does not show: unknown, not proven, and not sent again by itself', () async {
      shell.ignoreWrites = true;
      expect(await routes.use('dark_theme', true), SettingSet.unknown);
      expect(shell.writes, hasLength(1));
      expect(await routes.proven('dark_theme'), isFalse);
    });

    test('a setting that cannot be read is never set blind', () async {
      shell.garbleReads = true;
      expect(await routes.use('dark_theme', true), SettingSet.notSent);
      expect(shell.writes, isEmpty);
    });

    test('no shell, an unknown row or a value outside the row\'s range: nothing is sent', () async {
      expect(await routes.use('no_such_row', true), SettingSet.notSent);
      expect(await routes.use('brightness', 100000), SettingSet.notSent);
      shell.connected = false;
      expect(await routes.use('dark_theme', true), SettingSet.notSent);
      expect(shell.writes, isEmpty);
    });

    test('after an Android update the next use proves it again in the same way', () async {
      expect(await routes.use('dark_theme', true), SettingSet.done);
      shell.fingerprint = 'nubia/NX/NX:16/BP1A/2:user/release-keys';
      final later = HaleySettingRoutes(send: shell.send, clockMs: () => 1765000000000)..settle = Duration.zero;
      expect(await later.proven('dark_theme'), isFalse);
      expect(await later.use('dark_theme', false), SettingSet.done);
      expect(await later.proven('dark_theme'), isTrue);
    });
  });

  test('every row can be proven: changed, read, changed back, read, and only then switched on', () async {
    for (final r in HaleySettingRoutes.rows) {
      final before = Map.of(shell.state);
      shell.sent.clear();
      final p = await routes.prove(r.id);
      expect(p.proven, isTrue, reason: '${r.id}: ${p.spoken}');
      expect(shell.state, before, reason: '${r.id} is back exactly as it was');
      expect(shell.writes.length, 2, reason: '${r.id}: one change there, one back');
      expect(await routes.proven(r.id), isTrue);
      // Now it may be set, and only the phone's read makes it done.
      final other = r.probe((await routes.read(r.id))!)!;
      expect(await routes.set(r.id, other), SettingSet.done, reason: r.id);
      expect(await routes.read(r.id), other);
    }
    expect(HaleySettingRoutes.rows.length, 19);
    expect(HaleySettingRoutes.rows.map((r) => r.id).toSet().length, 19);
  });

  test('a command is only ever built from a fixed template and a checked value', () {
    for (final r in HaleySettingRoutes.rows) {
      for (final bad in <Object>['1; reboot', '\$(reboot)', 'enabled', -1, 100000, 3.5]) {
        final c = r.command(bad);
        if (c != null) {
          expect(bad, isA<int>(), reason: '${r.id} took $bad');
          expect(c, matches(RegExp(r'^[a-z_ -]+ \d+$|^[A-Za-z0-9_ .-]+$')), reason: c);
        }
      }
    }
    expect(HaleySettingRoutes.row('screen_timeout')!.command(45), isNull, reason: 'only the lengths Android offers');
    expect(HaleySettingRoutes.row('screen_timeout')!.command(300), 'settings put system screen_off_timeout 300000');
    expect(HaleySettingRoutes.row('brightness')!.command(0), isNull);
    expect(HaleySettingRoutes.row('wifi')!.command(1), isNull);
    expect(HaleySettingRoutes.row('font_size')!.command(115), 'settings put system font_scale 1.15');
    expect(HaleySettingRoutes.row('secure_lock'), isNull, reason: 'there is no way to name a setting that is not a row');
  });

  test('a phone that takes the command and changes nothing is not proven', () async {
    shell.ignoreWrites = true;
    final p = await routes.prove('auto_rotate');
    expect(p.proven, isFalse);
    expect(p.spoken, contains('do not know whether it changed'), reason: 'taken with nothing to show yet is not a refusal: it may still come');
    expect(await routes.proven('auto_rotate'), isFalse);
  });

  test('only the phone\'s own "no" is a refusal', () async {
    shell.refuseWrites = true;
    final p = await routes.prove('auto_rotate');
    expect(p.spoken, contains('did not take'));
    shell.refuseWrites = false;
    await routes.prove('auto_rotate');
    shell.refuseWrites = true;
    expect(await routes.set('auto_rotate', false), SettingSet.refused);
    shell
      ..refuseWrites = false
      ..ignoreWrites = true;
    expect(await routes.set('auto_rotate', false), SettingSet.unknown);
  });

  test('the owner changes it during the watched test: it is left as the owner set it', () async {
    // The test turns dark theme on; the owner turns it back off by hand while being asked.
    final p = await routes.prove('dark_theme', watched: (q) async {
      shell.state['night'] = 'no';
      return true;
    });
    expect(p.proven, isTrue, reason: 'it reads as before, so there is nothing to put back');
    expect(shell.writes.where((c) => c.startsWith('cmd uimode night')), ['cmd uimode night yes'], reason: 'no second write over the owner\'s own');
    // Brightness: the owner sets a third value during the test. It is not written over.
    final b = await routes.prove('brightness', watched: (q) async {
      shell.state['system screen_brightness'] = '33';
      return true;
    });
    expect(b.proven, isFalse);
    expect(b.spoken, contains('left it as you set it'));
    expect(shell.state['system screen_brightness'], '33');
  });

  test('the watching itself failing counts as not seen, and the value goes back', () async {
    final p = await routes.prove('dark_theme', watched: (q) async => throw StateError('lost'));
    expect(p.proven, isFalse);
    expect(shell.state['night'], 'no');
  });

  test('a result that cannot be read is unknown: not proven, said honestly, not sent again', () async {
    await routes.prove('bluetooth');
    shell
      ..sent.clear()
      ..garbleReads = true
      ..answerWrites = false;
    expect(await routes.set('bluetooth', false), SettingSet.unknown);
    expect(shell.writes.length, 1);

    final other = HaleySettingRoutes(send: shell.send)..settle = Duration.zero;
    shell.garbleReads = false;
    final before = await other.read('location');
    shell.sent.clear();
    // The read fails only after the test's first change went out.
    final flaky = HaleySettingRoutes(
        send: (c) async {
          final r = await shell.send(c);
          return shell.writes.isNotEmpty && c == 'cmd location is-location-enabled' ? (out: 'Failure', sent: true) : r;
        })
      ..settle = Duration.zero;
    final p = await flaky.prove('location');
    expect(before, true);
    expect(p.proven, isFalse);
    expect(p.spoken, contains('do not know whether it changed'));
    expect(shell.writes.length, 1, reason: 'nothing more is sent on top of an unknown result');
    expect(await flaky.proven('location'), isFalse);
  });

  test('the owner not seeing the change outweighs the phone saying it changed', () async {
    final p = await routes.prove('dark_theme', watched: (q) async => false);
    expect(p.proven, isFalse);
    expect(shell.state['night'], 'no', reason: 'put back as it was');
    final yes = await routes.prove('dark_theme', watched: (q) async => true);
    expect(yes.proven, isTrue);
    expect((await routes.proofs())['dark_theme']!.watched, isTrue);
  });

  test('a proof is for this phone on this Android build; an update makes the row dormant again', () async {
    await routes.prove('night_light');
    expect(await routes.proven('night_light'), isTrue);
    shell.fingerprint = 'nubia/NX/NX:16/BP1A/2:user/release-keys';
    final afterUpdate = HaleySettingRoutes(send: shell.send)..settle = Duration.zero;
    expect(await afterUpdate.proven('night_light'), isFalse);
    shell.sent.clear();
    expect(await afterUpdate.set('night_light', true), SettingSet.notSent);
    expect(shell.writes, isEmpty);
    // The owner can also switch a row off.
    await routes.forget('night_light');
    expect((await routes.proofs()).containsKey('night_light'), isFalse);
  });

  test('with no shell nothing is tested, changed or switched on', () async {
    shell.connected = false;
    final p = await routes.prove('wifi');
    expect(p.proven, isFalse);
    expect(p.spoken, contains("shell isn't connected"));
    expect(await routes.set('wifi', false), SettingSet.notSent);
  });

  test('the question before a proof names the setting and what it can interrupt', () {
    final q = HaleySettingRoutes.ask(HaleySettingRoutes.row('wifi')!);
    expect(q, contains('Wi-Fi'));
    expect(q, contains('my own shell'));
    expect(HaleySettingRoutes.row('wifi')!.dropsShell, isTrue);
    expect(HaleySettingRoutes.row('airplane_mode')!.dropsShell, isTrue);
  });
}
