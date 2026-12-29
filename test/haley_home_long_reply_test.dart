import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:private_agent/screens/home/home_screen.dart';
import 'package:private_agent/services/haley_account_route.dart';
import 'package:private_agent/services/proactive_agent_service.dart';
import 'package:private_agent/services/settings_service.dart';
import 'package:private_agent/theme/haley_look.dart';
import 'package:shared_preferences/shared_preferences.dart';

void main() {
  testWidgets('Home can scroll a long description through the last word without opening history', (t) async {
    SharedPreferences.setMockInitialValues({'onboarding_complete': true});
    await SettingsService.instance.init();
    t.view.physicalSize = const Size(360, 760);
    t.view.devicePixelRatio = 1;
    addTearDown(t.view.reset);
    final display = HaleyAccountRoute.instance.display;
    addTearDown(() => display.value = null);
    await t.pumpWidget(MaterialApp(
      builder: (context, child) => MediaQuery(
        data: MediaQuery.of(context).copyWith(textScaler: const TextScaler.linear(1.7)),
        child: child!,
      ),
      home: const HaleyDark(child: HomeScreen()),
    ));
    for (var i = 0; i < 5; i++) {
      await t.pump(const Duration(milliseconds: 300));
    }
    display.value = 'Blue feathers on a duck beside the pond. ' * 80 + 'LAST FEATHER';
    await t.pump();
    final open = find.byKey(const ValueKey('haley-open-full-reply'));
    await t.tap(open);
    await t.pump(const Duration(milliseconds: 350));
    final answer = find.byKey(const ValueKey('haley-full-reply-text'));
    final viewport = find.byKey(const ValueKey('haley-full-reply-scroll'));
    final paragraph = t.renderObject<RenderParagraph>(answer);
    final last = display.value!.length;
    final rect = t.getRect(viewport);
    final scroll = t.state<ScrollableState>(
        find.descendant(of: viewport, matching: find.byType(Scrollable))).position;
    Offset tail() => paragraph.localToGlobal(paragraph.getBoxesForSelection(
        TextSelection(baseOffset: last - 1, extentOffset: last)).last.toRect().center);
    expect(paragraph.didExceedMaxLines, isFalse);
    expect(tail().dy, greaterThan(rect.bottom));
    await t.dragFrom(rect.center, Offset(0, -rect.height * .75));
    await t.pump(const Duration(milliseconds: 400));
    expect(scroll.pixels, greaterThan(0), reason: 'the reply must accept a real swipe');
    scroll.jumpTo(scroll.maxScrollExtent);
    await t.pump();
    expect(rect.contains(tail()), isTrue,
        reason: 'the final glyph must be visible at the end of the scroll');
    display.value = null;
    await t.pump();
    expect(find.textContaining('LAST FEATHER'), findsNothing,
        reason: 'the reader must not retain cleared private reply text');
    await t.tap(find.widgetWithText(TextButton, 'Close'));
    await t.pump();
    await t.pump(const Duration(milliseconds: 350));
    expect(find.byType(AlertDialog), findsNothing);
    expect(find.byType(HomeScreen), findsOneWidget);
    ProactiveAgentService.instance.stopProactiveMonitor();
    await t.pumpWidget(const SizedBox());
    await t.pump(const Duration(minutes: 3));
  });
}
