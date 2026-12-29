import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:private_agent/widgets/haley_about_card.dart';
import 'package:shared_preferences/shared_preferences.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  test('every bundled notice loads and joins the licence list', () async {
    for (final (_, _, asset) in HaleyAboutCard.notices) {
      expect((await rootBundle.loadString(asset)).length, greaterThan(500), reason: asset);
    }
    expect(await rootBundle.loadString('assets/haley/license_gpl3.txt'), contains('Version 3, 29 June 2007'));
    HaleyAboutCard.registerLicenses();
    final packages = <String>{};
    await for (final e in LicenseRegistry.licenses) {
      packages.addAll(e.packages);
    }
    expect(packages, containsAll(['Haley', 'Jarvis', 'QuickJS-ng', 'sa3.cpp', 'Stable Audio']));
  });

  test('the privacy policy ships in the app', () async {
    final p = await rootBundle.loadString('assets/haley/privacy.md');
    expect(p, contains('its own analytics or tracking service'));
    expect(p, contains('Online features'));
  });

  testWidgets('the privacy page links to the published policy and terms', (t) async {
    const ch = MethodChannel('plugins.flutter.io/url_launcher');
    final opened = <String>[];
    t.binding.defaultBinaryMessenger.setMockMethodCallHandler(ch, (c) async {
      if (c.method == 'launch') opened.add((c.arguments as Map)['url'] as String);
      return true;
    });
    await t.pumpWidget(MaterialApp(home: Scaffold(body: HaleyAboutCard())));
    await t.tap(find.text('Privacy'));
    // The policy is read from a real file, so let that finish outside the test clock.
    for (var i = 0; i < 50 && find.byType(SelectableText).evaluate().isEmpty; i++) {
      await t.pump(const Duration(milliseconds: 100));
      await t.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 20)));
    }
    await t.pumpAndSettle();
    for (final label in ['Privacy policy on the web', 'Terms on the web']) {
      await t.ensureVisible(find.text(label));
      await t.tap(find.text(label));
      await t.pumpAndSettle();
    }
    expect(opened, ['https://hymlock.github.io/haley/privacy/', 'https://hymlock.github.io/haley/terms/']);
  });

  testWidgets('erase runs only after ERASE is typed, and sends the confirmation word', (t) async {
    SharedPreferences.setMockInitialValues({});
    const ch = MethodChannel('haley/erase');
    final calls = <MethodCall>[];
    t.binding.defaultBinaryMessenger.setMockMethodCallHandler(ch, (c) async {
      calls.add(c);
      return {'keys': true, 'cleared': false};
    });
    await t.pumpWidget(MaterialApp(home: Scaffold(body: HaleyAboutCard())));
    await t.tap(find.text('Erase everything'));
    await t.pumpAndSettle();
    await t.tap(find.text('Erase'));
    await t.pumpAndSettle();
    expect(calls, isEmpty);
    await t.enterText(find.byType(TextField), 'erase');
    await t.pump();
    await t.tap(find.text('Erase'));
    await t.pumpAndSettle();
    expect(calls, isEmpty);
    await t.enterText(find.byType(TextField), 'ERASE');
    await t.pump();
    await t.tap(find.text('Erase'));
    await t.pumpAndSettle();
    expect(calls.single.method, 'eraseEverything');
    expect((calls.single.arguments as Map)['confirm'], 'ERASE');
    expect(find.textContaining('did not clear the rest'), findsOneWidget);
  });

  test('MIT, BSD and Apache notices ship with their full texts', () {
    final models = File('assets/haley/license_models.txt').readAsStringSync();
    expect(models, contains('Copyright (c) 2020-present Silero Team'));
    expect(models, contains('Copyright (c) Facebook, Inc. and its affiliates.'));
    expect(models, contains('Permission is hereby granted, free of charge'));
    final texts = File('assets/haley/license_texts.txt').readAsStringSync();
    for (final w in ['Copyright (c) Microsoft Corporation', 'Copyright 2025 N0, INC.', 'Copyright (c) 2021 RikkaW',
        'Copyright 2014 The PDFium Authors', 'Tim Kientzle', 'Eclipse Distribution License', 'TERMS AND CONDITIONS FOR USE, REPRODUCTION, AND DISTRIBUTION']) {
      expect(texts, contains(w), reason: w);
    }
    expect(HaleyAboutCard.notices.map((n) => n.$3), contains('assets/haley/license_texts.txt'));
  });
}
