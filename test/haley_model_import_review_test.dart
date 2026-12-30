import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:private_agent/screens/settings/haley_model_vault_screen.dart';
import 'package:private_agent/services/haley_model_vault.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'support/haley_both_ways.dart';

void main() {
  test('wake model setup hands only the exact request to the foreground', () async {
    final binding = TestWidgetsFlutterBinding.ensureInitialized();
    final h = await HaleyBothWays.start(binding, standIn: false);
    for (final words in ['find model files on my phone', 'show me the model selection']) {
      await h.card(words);
      expect(h.result['launch'], 'haley-app', reason: words);
      expect(h.result['words'], words);
      expect(h.trace.where((line) => line.startsWith('haley/models.') ||
          line.startsWith('haley/model_vault.')), isEmpty,
          reason: 'the handoff itself does not look through files or change a model');
      await h.card(words, unlocked: false);
      expect(h.result['launch'], isNull);
      expect(h.spoken, contains('Unlock'));
    }
  });

  // The owner's rule, not a preference: importing is automatic, never manual (Dec 5 and 13), and
  // "There should be one approval. And then that's it." (Dec 29). It was taken out once, on Dec 18,
  // as if it were a fault. Do not weaken these two tests to make a change pass.
  Future<List<MethodCall>> openWithFiles(WidgetTester tester, {bool shell = false}) async {
    SharedPreferences.setMockInitialValues({});
    const channel = MethodChannel('test/local_model_import_review');
    final calls = <MethodCall>[];
    final bus = tester.binding.defaultBinaryMessenger;
    var took = false, access = !shell;
    bus.setMockMethodCallHandler(channel, (call) async {
      calls.add(call);
      switch (call.method) {
        case 'status':
          return {'ramBytes': 8 << 30, 'allFilesAccess': access,
            'items': [for (final id in ['one', 'two']) {'id': id, 'title': 'Model $id', 'size': 20, 'present': took}],
            if (took) 'bringing': {'n': 3, 'of': 3, 'moved': 3, 'over': true, 'left': <String>[]}};
        case 'scan':
          return {'access': access, 'found': [
            for (final id in ['one', 'two'])
              {'id': id, 'name': '$id.gguf', 'path': '/Download/Haley models/$id/$id.gguf', 'size': 20, 'sizeMatches': true},
          ], 'take': [
            for (final id in ['one', 'two']) {'path': '/Download/Haley models/$id/$id.gguf', 'title': 'Model $id', 'size': 20},
            {'path': '/Download/Haley models/dictionary/oewn.tsv', 'title': 'dictionary', 'size': 5},
          ]};
        case 'takeIn':
          took = true;
      }
      return null;
    });
    const setup = MethodChannel('com.local.haley/permission_setup'), adb = MethodChannel('haley/adb');
    bus.setMockMethodCallHandler(setup, (_) async => 'com.hymlockgroves.haley');
    addTearDown(() {
      bus.setMockMethodCallHandler(channel, null);
      bus.setMockMethodCallHandler(setup, null);
      bus.setMockMethodCallHandler(adb, null);
    });
    if (shell) {
      bus.setMockMethodCallHandler(adb, (call) async {
        if (call.method != 'run') return null;
        expect((call.arguments as Map)['command'], contains('MANAGE_EXTERNAL_STORAGE allow'));
        access = true;
        return 'HALEY_OK';
      });
    }
    await tester.binding.setSurfaceSize(const Size(420, 2600));
    addTearDown(() => tester.binding.setSurfaceSize(null));
    await tester.pumpWidget(MaterialApp(home: HaleyModelVaultScreen(
        autoScan: true, vault: ModelVaultService(channel: channel, onlineAllowed: () => false))));
    await tester.pumpAndSettle();
    return calls;
  }

  for (final shell in [false, true]) {
    testWidgets('setup finds her models and one yes brings in every one (shell allows it: $shell)', (tester) async {
      final calls = await openWithFiles(tester, shell: shell);
      expect(find.byType(AlertDialog), findsOneWidget, reason: 'she asks by herself, with no tap on Find');
      expect(find.textContaining('3 model files'), findsOneWidget);
      expect(find.descendant(of: find.byType(AlertDialog), matching: find.textContaining('turned on All files access for herself')),
          shell ? findsOneWidget : findsNothing, reason: 'she says what she did');
      expect(calls.where((c) => c.method == 'takeIn'), isEmpty, reason: 'nothing moves before the yes');
      await tester.tap(find.text('Move them all'));
      await tester.pumpAndSettle();
      final took = calls.singleWhere((c) => c.method == 'takeIn').arguments as Map;
      expect(took['paths'], hasLength(3), reason: 'the dictionary comes along');
      expect(find.byType(AlertDialog), findsNothing, reason: 'one approval, and then that is it');
      expect(calls.where((c) => c.method == 'importFile'), isEmpty);
      expect(find.textContaining('All 3 files are in Haley'), findsOneWidget);
      await tester.pumpWidget(const SizedBox());
    });
  }

  testWidgets('not now leaves every file alone and still lists them', (tester) async {
    final calls = await openWithFiles(tester);
    await tester.tap(find.text('Not now'));
    await tester.pumpAndSettle();
    expect(calls.where((c) => c.method == 'takeIn' || c.method == 'importFile'), isEmpty);
    await tester.scrollUntilVisible(find.text('one.gguf'), 130);
    await tester.pumpWidget(const SizedBox());
  });
  testWidgets('an unavailable storage grant only shows the owner-controlled choices', (tester) async {
    SharedPreferences.setMockInitialValues({});
    const channel = MethodChannel('test/model_review_no_access');
    const shellSetup = MethodChannel('com.local.haley/permission_setup');
    final bus = tester.binding.defaultBinaryMessenger;
    final calls = <String>[];
    var shellCalls = 0;
    bus.setMockMethodCallHandler(shellSetup, (_) async { shellCalls++; return null; });
    bus.setMockMethodCallHandler(channel, (call) async {
      calls.add(call.method);
      if (call.method == 'status') return {'allFilesAccess': false, 'items': []};
      if (call.method == 'scan') return {'access': false, 'found': []};
      return null;
    });
    addTearDown(() {
      bus.setMockMethodCallHandler(channel, null);
      bus.setMockMethodCallHandler(shellSetup, null);
    });
    await tester.pumpWidget(MaterialApp(home: HaleyModelVaultScreen(
        autoScan: true, vault: ModelVaultService(channel: channel, onlineAllowed: () => false))));
    await tester.pumpAndSettle();
    await tester.scrollUntilVisible(find.textContaining('Or pick the file yourself'), 130);
    expect(calls.where((call) => call == 'scan'), hasLength(2), reason: 'she looks again: it may have been allowed by hand');
    expect(calls, isNot(contains('openAccess')));
    expect(shellCalls, 1, reason: 'she tries to allow herself (owner, Dec 8)');
    await tester.pumpWidget(const SizedBox());
  });

}
