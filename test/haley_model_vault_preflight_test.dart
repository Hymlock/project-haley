import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:private_agent/screens/settings/haley_model_vault_screen.dart';
import 'package:private_agent/services/haley_model_vault.dart';

void main() {
  const gib = 1024 * 1024 * 1024;
  test('counts each asset and only unwritten bytes of active work', () {
    final status = ModelVaultStatus.fromMap({
      'freeBytes': 2 * gib + 100 + 60,
      'items': [
        {'id': 'gemma', 'size': 100},
        {'id': 'gemma-vision', 'size': 100, 'phase': 'paused', 'done': 40},
        {'id': 'installed', 'present': true, 'size': 120},
      ],
    });
    const selection = ['gemma', 'gemma', 'gemma-vision', 'installed'];
    expect(status.bytesToFetch(selection), 100);
    expect(status.activeBytesRemaining, 60);
    expect(status.preflight(selection), isNull);
    expect(status.preflight(['gemma-vision']), isNull);
  });

  for (final automatic in [false, true]) { // opened from settings, or with a scan at first setup
    for (final bytes in <int?>[0, null]) {
      testWidgets('storage refusal before downloads ($automatic, $bytes)', (
        tester,
      ) async {
        await tester.binding.setSurfaceSize(const Size(800, 1200));
        addTearDown(() => tester.binding.setSurfaceSize(null));
        const channel = MethodChannel('test/model_vault_preflight');
        final messenger =
            TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
        var downloads = 0;
        messenger.setMockMethodCallHandler(channel, (call) async {
          switch (call.method) {
            case 'status':
              return {
                'online': true,
                'freeBytes': bytes,
                'items': [
                  {'id': 'nemotron', 'size': gib},
                ],
              };
            case 'scan':
              return {'access': true, 'found': []};
            case 'download':
              downloads++;
              return null;
          }
          return null;
        });
        addTearDown(() => messenger.setMockMethodCallHandler(channel, null));
        await tester.pumpWidget(
          MaterialApp(
            home: HaleyModelVaultScreen(
              autoScan: automatic,
              vault: ModelVaultService(
                channel: channel,
                onlineAllowed: () => true,
              ),
            ),
          ),
        );
        await tester.pumpAndSettle();
        {
          final all = find.widgetWithText(
            CheckboxListTile,
            'Select all missing (1)',
          );
          await tester.scrollUntilVisible(all, 150);
          expect(find.descendant(of: all, matching: find.textContaining('Tick this, then tap Download below.')), findsOneWidget, reason: 'a count never stands alone: each missing model is named');
          if (tester.widget<CheckboxListTile>(all).value != true) {
            await tester.tap(all);
            await tester.pumpAndSettle();
          }
          final button = find.textContaining('Download all (');
          await tester.scrollUntilVisible(button, 150);
          await tester.tap(button);
          await tester.pumpAndSettle();
        }
        expect(
          find.text(bytes == null ? 'Free space unknown' : 'Not enough space'),
          findsOneWidget,
        );
        expect(find.text('Download model files?'), findsNothing);
        expect(downloads, 0);
        await tester.pumpWidget(const SizedBox());
      });
    }
  }

  testWidgets('first setup looks again once it may, then waits for an explicit copy', (tester) async {
    await tester.binding.setSurfaceSize(const Size(420, 2600));
    addTearDown(() => tester.binding.setSurfaceSize(null));
    const channel = MethodChannel('test/model_vault_first');
    final messenger = TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
    var access = false, present = false;
    const setup = MethodChannel('com.local.haley/permission_setup');
    messenger.setMockMethodCallHandler(setup, (_) async => null);
    addTearDown(() => messenger.setMockMethodCallHandler(setup, null));
    final imports = <Object?>[];
    messenger.setMockMethodCallHandler(channel, (call) async => switch (call.method) {
          'status' => {
              'online': false,
              'freeBytes': 9 * gib,
              'items': [
                {'id': 'nemotron', 'size': gib, 'present': present},
              ],
            },
          'scan' => {
              'access': access,
              'found': [
                {'id': 'nemotron', 'name': 'n.gguf', 'path': '/d/n.gguf', 'size': gib, 'sizeMatches': true},
              ],
            },
          'importFile' => () {
              imports.add(call.arguments);
              present = true;
            }(),
          _ => null,
        });
    addTearDown(() => messenger.setMockMethodCallHandler(channel, null));
    await tester.pumpWidget(MaterialApp(
        home: HaleyModelVaultScreen(autoScan: true, vault: ModelVaultService(channel: channel, onlineAllowed: () => false))));
    for (var n = 0; n < 5; n++) {
      await tester.pump(const Duration(milliseconds: 300));
    }
    expect(imports, isEmpty);
    access = true; // allowed on Android's page, then back
    for (final s in [AppLifecycleState.inactive, AppLifecycleState.resumed]) {
      tester.binding.handleAppLifecycleStateChanged(s);
    }
    for (var n = 0; n < 10; n++) {
      await tester.pump(const Duration(milliseconds: 300));
    }
    expect(imports, isEmpty, reason: 'returning from Android settings only grants access');
    await tester.scrollUntilVisible(find.text('n.gguf'), 130);
    await tester.tap(find.text('Use').first);
    await tester.pumpAndSettle();
    expect(imports, isEmpty, reason: 'reviewing a file cannot copy it');
    await tester.tap(find.text('Copy'));
    await tester.pumpAndSettle();
    expect(imports, [
      {'id': 'nemotron', 'path': '/d/n.gguf', 'move': false},
    ]);
    await tester.pumpWidget(const SizedBox());
  });

  testWidgets(
    'recommended selects only deduplicated Primary assets and rechecks on approval',
    (tester) async {
      await tester.binding.setSurfaceSize(const Size(800, 1600));
      addTearDown(() => tester.binding.setSurfaceSize(null));
      const choices = MethodChannel('haley/models');
      const vaultChannel = MethodChannel('test/model_vault_primary');
      final messenger =
          TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
      var free = 40 * gib;
      var downloads = 0;
      messenger.setMockMethodCallHandler(
        choices,
        (call) async => call.method == 'list'
            ? [
                {
                  'job': 'chat',
                  'id': 'gemma',
                  'slot': 'primary',
                  'name': 'Gemma',
                },
                {
                  'job': 'speech',
                  'id': 'gemma',
                  'slot': 'primary',
                  'name': 'Gemma hearing',
                },
                {
                  'job': 'chat',
                  'id': 'nemotron',
                  'slot': 'secondary',
                  'name': 'Nemotron',
                },
              ]
            : null,
      );
      messenger.setMockMethodCallHandler(vaultChannel, (call) async {
        if (call.method == 'download') downloads++;
        if (call.method != 'status') return null;
        return {
          'online': true,
          'freeBytes': free,
          'items': [
            {'id': 'gemma', 'size': 1000000000},
            {'id': 'gemma-vision', 'size': 1000000000},
            {'id': 'nemotron', 'size': 1000000000},
          ],
        };
      });
      addTearDown(() {
        messenger.setMockMethodCallHandler(choices, null);
        messenger.setMockMethodCallHandler(vaultChannel, null);
      });
      await tester.pumpWidget(
        MaterialApp(
          home: HaleyModelVaultScreen(
            vault: ModelVaultService(
              channel: vaultChannel,
              onlineAllowed: () => true,
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();
      final all = find.widgetWithText(
        CheckboxListTile,
        'Select all missing (3)',
      );
      await tester.scrollUntilVisible(all, 150);
      await tester.tap(all);
      await tester.pumpAndSettle();
      expect(find.text('Download all (3.0 GB)'), findsOneWidget);
      final recommended = find.byKey(const ValueKey('get-recommended'));
      await tester.ensureVisible(recommended);
      await tester.tap(recommended);
      await tester.pumpAndSettle();
      final download = find.text('Download all (2.0 GB)');
      await tester.ensureVisible(download);
      await tester.tap(download);
      await tester.pumpAndSettle();
      expect(find.text('Download model files?'), findsOneWidget);
      free = 0;
      await tester.tap(find.widgetWithText(FilledButton, 'Download'));
      await tester.pumpAndSettle();
      expect(find.text('Not enough space'), findsOneWidget);
      expect(downloads, 0);
      await tester.pumpWidget(const SizedBox());
    },
  );
}
