import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:private_agent/services/haley_app_install.dart';
import 'package:shared_preferences/shared_preferences.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  final calls = <String>[];
  var locked = false, may = true;
  Object? apk;

  setUp(() {
    SharedPreferences.setMockInitialValues({});
    HaleyAppInstallRoute.pickedPath = null;
    calls.clear();
    locked = false;
    may = true;
    apk = {'label': 'Demo App', 'package': 'com.demo.app', 'version': '1.2', 'path': "/storage/emulated/0/Download/it's.apk"};
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger.setMockMethodCallHandler(const MethodChannel('haley/files'), (c) async {
      calls.add(c.method == 'install' ? 'install ${(c.arguments as Map)['path']}' : c.method);
      return switch (c.method) { 'access' => {'locked': locked}, 'apkInfo' => apk, 'canInstall' => may, 'install' || 'installSettings' => true, _ => null };
    });
  });

  test('nothing is installed before a yes; then her shell gets the whole path, quoted', () async {
    final ran = <String>[];
    final route = HaleyAppInstallRoute(shell: (c) async {
      ran.add(c);
      return 'Success';
    });
    HaleyAppInstallRoute.pickedPath = "Download/it's.apk";
    expect(route.wants('install this app'), isTrue);
    expect(await route.answer('install this app'), 'Install Demo App, version 1.2, from the file you picked? An install cannot be undone.');
    expect(ran, isEmpty);
    expect(calls, ['access', 'apkInfo']);
    expect(route.wants('what time is it'), isFalse, reason: 'anything but an answer is for someone else');
    expect(route.wants('yes'), isTrue);
    expect(await route.answer('yes'), 'Demo App 1.2 is installed.');
    expect(ran, [r"pm install -r '/storage/emulated/0/Download/it'\''s.apk'"]);
    expect(route.wants('yes'), isFalse);
  });

  test("without a shell Android's installer opens, or its permission first", () async {
    final route = HaleyAppInstallRoute(shell: (_) async => null);
    await route.answer('install demo.apk');
    expect(await route.answer('yes'), contains("Android's installer is open for Demo App"));
    expect(calls.last, "install /storage/emulated/0/Download/it's.apk");
    may = false;
    calls.clear();
    await route.answer('install demo.apk');
    expect(await route.answer('yes'), contains('I opened that setting'));
    expect(calls, isNot(contains(startsWith('install /'))));
  });

  test('no, locked, unreadable and app-store asks install nothing', () async {
    final route = HaleyAppInstallRoute(shell: (_) async => fail('ran'));
    await route.answer('install demo.apk');
    expect(await route.answer('no'), 'Okay, nothing was installed.');
    locked = true;
    expect(await route.answer('install demo.apk'), contains('Unlock'));
    locked = false;
    apk = null;
    expect(await route.answer('install demo.apk'), contains('cannot read an app'));
    HaleyAppInstallRoute.pickedPath = 'Download/demo.apk';
    expect(route.wants('install Instagram'), isFalse);
  });
}
