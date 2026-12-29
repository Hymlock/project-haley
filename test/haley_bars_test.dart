// The clock and battery can be read on every page (Dec 12: white on white on the welcome page,
// because the picture board's dark layer over the whole app asked for light ones).
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:private_agent/theme/app_theme.dart';
import 'package:private_agent/theme/haley_look.dart';

void main() {
  Future<Brightness?> icons(WidgetTester t, bool page) async {
    await t.pumpWidget(MaterialApp(
      theme: AppTheme.light(),
      home: Stack(fit: StackFit.expand, children: [
        AnnotatedRegion<SystemUiOverlayStyle>(value: AppTheme.overlay(Brightness.light), child: const SizedBox.expand()),
        HaleyDark(page: page, child: const SizedBox.expand()),
      ]),
    ));
    await t.pumpAndSettle();
    return SystemChrome.latestStyle?.statusBarIconBrightness;
  }

  testWidgets('a dark layer over a light page leaves the clock dark; a dark page makes it light', (t) async {
    expect(await icons(t, false), Brightness.dark);
    expect(await icons(t, true), Brightness.light);
  }, variant: TargetPlatformVariant.only(TargetPlatform.android));

  test('the layers over every page are never dark pages', () {
    final panels = File('lib/app.dart').readAsStringSync().split('class _HaleyPanelsState').last;
    expect(panels, contains('HaleyDark(page: false'));
    expect(panels, isNot(contains('HaleyDark(child')));
  });
}
