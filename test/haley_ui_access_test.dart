import 'package:private_agent/widgets/haley_loading.dart';
import 'package:private_agent/widgets/haley_rows.dart';
import 'package:private_agent/widgets/haley_picture_viewer.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:private_agent/screens/settings/settings_screen.dart';
import 'package:private_agent/services/haley_app_control.dart';
import 'package:private_agent/services/settings_service.dart';
import 'package:private_agent/theme/app_theme.dart';
import 'package:private_agent/widgets/haley_shelf.dart';
import 'package:shared_preferences/shared_preferences.dart';

void main() {
  Widget frame(Widget child) => MaterialApp(
    theme: AppTheme.dark(),
    home: MediaQuery(
      data: const MediaQueryData(
        disableAnimations: true,
        textScaler: TextScaler.linear(2),
      ),
      child: child,
    ),
  );

  testWidgets('loading and row actions adapt to narrow large text', (t) async {
    await t.pumpWidget(frame(const Scaffold(body: SizedBox(width: 248, height: 150,
      child: HaleyLoading('Opening memory')))));
    expect(find.bySemanticsLabel('Opening memory'), findsOneWidget);
    expect(find.byType(CircularProgressIndicator), findsNothing);
    int taps = 0;
    await t.pumpWidget(frame(Scaffold(body: SizedBox(width: 248,
      child: HaleyRow(title: 'Voice', control: HaleyButton('Try again', () => taps++))))));
    expect(t.getSize(find.byType(OutlinedButton)).height, greaterThanOrEqualTo(48));
    await t.tap(find.text('Try again'));
    expect(taps, 1);
  });

  testWidgets('stale picture selection offers recovery instead of pushing a broken route', (t) async {
    await t.pumpWidget(frame(const Scaffold(body: Text('Gallery'))));
    await HaleyPictureViewer.open(t.element(find.text('Gallery')), [], 0);
    await t.pump();
    expect(find.textContaining('Picture unavailable'), findsOneWidget);
  });

  testWidgets('search restores settings after a miss', (t) async {
    t.view.physicalSize = const Size(360, 720);
    t.view.devicePixelRatio = 1;
    addTearDown(t.view.reset);
    SharedPreferences.setMockInitialValues({});
    await SettingsService.instance.init();
    await t.pumpWidget(frame(const SettingsScreen()));
    final field = find.byKey(const ValueKey('settings-search'));
    await t.enterText(field, 'absent-keyword');
    await t.pumpAndSettle();
    expect(find.textContaining('No matching'), findsOneWidget);
    await t.enterText(field, 'floating bubble');
    await t.pumpAndSettle();
    expect(find.text('Floating Haley bubble'), findsOneWidget);
    await t.enterText(field, 'Theme');
    await t.pumpAndSettle();
    expect(find.text('Look'), findsOneWidget);
    expect(find.text('Voice and hearing'), findsNothing);
    await t.tap(find.byTooltip('Clear search'));
    await t.pumpAndSettle();
    expect(find.text('Voice and hearing'), findsOneWidget);
  });

  testWidgets('large text shelf opens sensors once without animation', (
    t,
  ) async {
    t.view.physicalSize = const Size(360, 720);
    t.view.devicePixelRatio = 1;
    addTearDown(t.view.reset);
    final pages = <AppPage>[];
    await t.pumpWidget(
      frame(
        Scaffold(
          body: HaleyShelf(
            openPage: (page) async {
              pages.add(page);
              return true;
            },
            say: (_) => fail('Unexpected request'),
          ),
        ),
      ),
    );
    await t.tapAt(const Offset(180, 690));
    await t.pump();
    final tile = find.byKey(const ValueKey('haley-shelf-sensors'));
    await t.scrollUntilVisible(tile, 200);
    await t.pumpAndSettle();
    expect(t.getSize(tile).height, greaterThanOrEqualTo(48));
    await t.tap(tile);
    expect(pages, [AppPage.sensors]);
  });
}
