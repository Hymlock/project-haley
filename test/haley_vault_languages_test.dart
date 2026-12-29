import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:private_agent/screens/settings/haley_model_vault_screen.dart';
import 'package:private_agent/services/haley_model_vault.dart';
import 'package:shared_preferences/shared_preferences.dart';

// The Languages list follows files arriving and leaving while the vault is open.
void main() {
  testWidgets('Languages readiness follows a translator arriving and leaving without closing the vault', (tester) async {
    SharedPreferences.setMockInitialValues({});
    final bus = tester.binding.defaultBinaryMessenger;
    var here = false;
    const vault = MethodChannel('test/vault_languages');
    bus.setMockMethodCallHandler(vault, (call) async => call.method == 'status'
        ? {'ramBytes': 8 << 30, 'items': [
            {'id': 'whisper', 'title': 'Whisper', 'size': 10, 'present': true},
            {'id': 'translator', 'title': 'Translator', 'size': 20, 'present': here},
          ]}
        : null);
    Map<String, Object?> choice(String job, String id, bool present, String download) => {
          'job': job, 'id': id, 'name': id, 'present': present, 'wired': true, 'slot': 'primary', 'downloads': [download], 'blocked': ''};
    Completer<void>? hold;
    bus.setMockMethodCallHandler(const MethodChannel('haley/models'), (call) async {
      if (call.method != 'list') return null;
      final present = here; // what the phone had when it was asked
      final wait = hold;
      hold = null;
      if (wait != null) await wait.future;
      return [choice('languages', 'whisper-base', true, 'whisper'), choice('translate', 'm2m100', present, 'translator')];
    });
    bus.setMockMethodCallHandler(const MethodChannel('haley/interpreter'),
        (call) async => call.method == 'voices' ? {'haley': ['Spanish'], 'phone': <String>[]} : null);
    bus.setMockMethodCallHandler(const MethodChannel('haley/translate'), (call) async => call.method == 'packs' ? <String>[] : null);
    addTearDown(() {
      for (final c in ['test/vault_languages', 'haley/models', 'haley/interpreter', 'haley/translate']) {
        bus.setMockMethodCallHandler(MethodChannel(c), null);
      }
    });
    await tester.binding.setSurfaceSize(const Size(420, 4000));
    addTearDown(() => tester.binding.setSurfaceSize(null));
    await tester.pumpWidget(MaterialApp(home: HaleyModelVaultScreen(
        language: 'Spanish', vault: ModelVaultService(channel: vault, onlineAllowed: () => false))));
    await tester.pumpAndSettle();
    Finder spanish(String state) => find.descendant(of: find.byKey(const ValueKey('language-Spanish')), matching: find.text(state));
    expect(spanish('Translation unavailable'), findsOneWidget);

    here = true; // the translator finished downloading
    await tester.pump(const Duration(seconds: 1));
    await tester.pumpAndSettle();
    expect(spanish('Ready to speak'), findsOneWidget);

    here = false; // and was deleted
    await tester.pump(const Duration(seconds: 1));
    await tester.pumpAndSettle();
    expect(spanish('Translation unavailable'), findsOneWidget);

    // An older read that answers last does not win.
    final late = Completer<void>();
    hold = late;
    here = true; // arrives: this read is held
    await tester.pump(const Duration(seconds: 1));
    here = false; // leaves again: this newer read answers at once
    await tester.pump(const Duration(seconds: 1));
    await tester.pumpAndSettle();
    late.complete(); // the older "present" answer comes in last
    await tester.pumpAndSettle();
    expect(spanish('Translation unavailable'), findsOneWidget);
    await tester.pumpWidget(const SizedBox()); // stops the vault's poll
  });

  testWidgets('a language with a pack in the catalogue is chosen and shows its download like a model', (tester) async {
    SharedPreferences.setMockInitialValues({});
    final bus = tester.binding.defaultBinaryMessenger;
    const vault = MethodChannel('test/vault_packs');
    bus.setMockMethodCallHandler(vault, (call) async => call.method == 'status'
        ? {'ramBytes': 3 << 30, 'items': [
            {'id': 'whisper', 'title': 'Whisper', 'size': 10, 'present': true},
            for (final d in ['en-es', 'es-en'])
              for (final f in ['encoder', 'decoder', 'source', 'target', 'vocab'])
                {'id': 'pack-$d-$f', 'title': '$d $f', 'size': 10 << 20, 'present': false},
            {'id': 'm2m', 'title': 'M2M', 'size': 20, 'present': false},
          ]}
        : null);
    bus.setMockMethodCallHandler(const MethodChannel('haley/models'), (call) async => call.method == 'list'
        ? [
            {'job': 'languages', 'id': 'whisper-base', 'name': 'Whisper', 'present': true, 'wired': true, 'slot': 'primary', 'downloads': ['whisper'], 'blocked': ''},
            {'job': 'translate', 'id': 'm2m100', 'name': 'M2M', 'present': false, 'wired': true, 'slot': 'primary', 'downloads': ['m2m'], 'blocked': ''},
          ]
        : null);
    bus.setMockMethodCallHandler(const MethodChannel('haley/interpreter'),
        (call) async => call.method == 'voices' ? {'haley': <String>[], 'phone': <String>[]} : null);
    bus.setMockMethodCallHandler(const MethodChannel('haley/translate'), (call) async => call.method == 'packs' ? <String>[] : null);
    addTearDown(() {
      for (final c in ['test/vault_packs', 'haley/models', 'haley/interpreter', 'haley/translate']) {
        bus.setMockMethodCallHandler(MethodChannel(c), null);
      }
    });
    await tester.binding.setSurfaceSize(const Size(420, 12000));
    addTearDown(() => tester.binding.setSurfaceSize(null));
    await tester.pumpWidget(MaterialApp(home: HaleyModelVaultScreen(
        language: 'Spanish', vault: ModelVaultService(channel: vault, onlineAllowed: () => false))));
    await tester.pumpAndSettle();
    final row = find.byKey(const ValueKey('language-Spanish'));
    expect(find.descendant(of: row, matching: find.textContaining('Language pack not downloaded (105 MB)')), findsOneWidget);
    final box = find.descendant(of: row, matching: find.byType(Checkbox));
    expect(tester.widget<Checkbox>(box).value, isFalse);
    await tester.tap(box);
    await tester.pumpAndSettle();
    expect(tester.widget<Checkbox>(box).value, isTrue);
    expect(find.text('Other files'), findsNothing); // the pack's files are not loose files
    await tester.pumpWidget(const SizedBox());
  });
}
