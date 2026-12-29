import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:private_agent/services/haley_files_access.dart';
import 'package:shared_preferences/shared_preferences.dart';

// #1083: the Shizuku row (panel and walkthrough) reads the real binder state on every call,
// and the binder state is written to the diagnostics as "shizuku binder=ready|missing".
void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  final messenger = TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
  const shizuku = MethodChannel('shizuku_api');
  late List<String> diag;
  late bool binder, granted;
  var pings = 0;

  setUp(() {
    SharedPreferences.setMockInitialValues({});
    diag = [];
    binder = false;
    granted = false;
    pings = 0;
    HaleyFilesAccess.resetDiagForTest();
    HaleyFilesAccess.diagSink = diag.add;
    messenger.setMockMethodCallHandler(shizuku, (call) async {
      if (call.method == 'pingBinder') {
        pings++;
        return binder;
      }
      if (call.method == 'checkPermission') return granted;
      return null;
    });
  });
  tearDown(() => messenger.setMockMethodCallHandler(shizuku, null));

  test('the binder state is read live each time, never remembered', () async {
    var s = await HaleyFilesAccess.status();
    expect((s.running, s.allowed), (false, false));
    binder = true; // the binder arrives later (the provider received it)
    s = await HaleyFilesAccess.status();
    expect((s.running, s.allowed), (true, false), reason: 'running, not yet allowed');
    granted = true;
    s = await HaleyFilesAccess.status();
    expect((s.running, s.allowed), (true, true));
    binder = false; // Shizuku stopped: nothing granted counts without a binder
    s = await HaleyFilesAccess.status();
    expect((s.running, s.allowed), (false, false));
    expect(pings, 4, reason: 'one real ping per read');
  });

  test('a turn trace goes to the existing diagnostics sink once', () {
    HaleyFilesAccess.trace('turn stage=planning origin=screen');
    expect(diag, ['turn stage=planning origin=screen']);
  });

  test('the diagnostics line says binder=ready or missing, once per change', () async {
    await HaleyFilesAccess.status();
    await HaleyFilesAccess.status();
    expect(diag, ['shizuku binder=missing']);
    binder = true;
    await HaleyFilesAccess.status();
    await HaleyFilesAccess.status();
    expect(diag, ['shizuku binder=missing', 'shizuku binder=ready']);
  });

  test('a plugin error counts as no binder, and says so', () async {
    messenger.setMockMethodCallHandler(shizuku, (call) async => throw PlatformException(code: 'x'));
    final s = await HaleyFilesAccess.status();
    expect(s.running, isFalse);
    expect(diag, ['shizuku binder=missing']);
  });

  test('the row text follows the real state', () {
    expect(HaleyFilesAccess.describe((running: false, allowed: false, enabled: true)), contains('stopped'));
    expect(HaleyFilesAccess.describe((running: true, allowed: false, enabled: true)), contains('needs your Shizuku permission'));
    expect(HaleyFilesAccess.describe((running: true, allowed: true, enabled: false)), contains('Turn on the shell route'));
    expect(HaleyFilesAccess.describe((running: true, allowed: true, enabled: true)), contains('running and authorized'));
  });
}
