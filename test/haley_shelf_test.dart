import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:private_agent/services/haley_move.dart';
import 'package:private_agent/screens/haley_app_pages.dart';
import 'package:private_agent/screens/settings/haley_connected_accounts_screen.dart';
import 'package:private_agent/services/haley_app_control.dart';
import 'package:private_agent/services/haley_conversation_log.dart';
import 'package:private_agent/services/haley_first_slice.dart';
import 'package:private_agent/services/haley_shelf_catalog.dart';
import 'package:private_agent/services/haley_skill_book.dart';
import 'package:private_agent/widgets/haley_shelf.dart';
import 'package:shared_preferences/shared_preferences.dart';

void main() {
  test('every skill-book area has a home on the shelf, Settings is last', () {
    final housed = {for (final s in haleyShelf) ...s.areas};
    final areas = {for (final s in HaleySkillBook.all) s.area};
    expect(areas.difference(housed), isEmpty, reason: 'areas with no shelf section');
    expect(haleyShelf.last.id, 'settings');
    expect({for (final s in haleyShelf) s.id}.length, haleyShelf.length);
    for (final section in haleyShelf) {
      expect(section.entries, isNotEmpty, reason: section.id);
    }
  });

  test('a shelf button that sends a request sends one Haley has a built skill for', () {
    final problems = <String>[];
    for (final section in haleyShelf) {
      for (final entry in section.entries.where((e) => e.say != null)) {
        final skill = HaleySkillBook.match(entry.say!);
        if (skill == null) {
          problems.add('"${entry.say}" (${entry.title}) finds no skill');
        } else if (skill.status == SkillStatus.notBuilt) {
          problems.add('"${entry.say}" (${entry.title}) goes to ${skill.id}, which is not built');
        }
      }
    }
    expect(problems, isEmpty, reason: problems.join('\n'));
  });

  test('a shelf request is taken by a direct answerer or goes to the planner as a tool skill', () {
    TestWidgetsFlutterBinding.ensureInitialized();
    final answerers = firstSliceAnswerers();
    final problems = <String>[];
    for (final section in haleyShelf) {
      for (final entry in section.entries.where((e) => e.say != null)) {
        final direct = answerers.any((a) => a.wants(entry.say!));
        final skill = HaleySkillBook.match(entry.say!)!;
        if (!direct && skill.route == SkillRoute.direct) {
          problems.add('"${entry.say}" (${skill.id}) is a direct skill but no answerer takes it');
        }
      }
    }
    expect(problems, isEmpty, reason: problems.join('; '));
  });

  test('every Haley page can be opened from the shelf', () {
    final pages = {
      for (final s in haleyShelf)
        for (final e in s.entries)
          if (e.page != null) e.page!,
    };
    // New chat is a request, not a place.
    // The uses gallery and its tools are inside Sensors (one entry per whole tool), and open by name.
    expect(AppPage.values.toSet().difference(pages), {
      AppPage.newChat,
      if (!HaleyMove.ready) AppPage.move,
      AppPage.sensorUses, AppPage.lightCheck, AppPage.metalSweep, AppPage.altimeter, AppPage.chargingPower, AppPage.stepCounter,
    });
  });

  test('Smart home uses the Home Assistant row in Connected accounts', () {
    final tile = haleyShelf
        .expand((section) => section.entries)
        .singleWhere((entry) => entry.title == 'Smart home');
    expect(tile.page, AppPage.smartHome);
    final phrase = HaleyAppControl.match('go to smart home settings');
    expect(phrase, isA<OpenPage>().having((value) => value.page, 'page', tile.page));
    final screen = haleyAppPage(tile.page!);
    expect(screen, isA<HaleyConnectedAccountsScreen>().having((value) => value.at, 'row', 'service:home'));
  });
  testWidgets('shelf opens to sections, then a section, then runs the control', (tester) async {
    final opened = <AppPage>[];
    final said = <String>[];
    await tester.pumpWidget(MaterialApp(
      home: Scaffold(
        body: Stack(children: [
          const SizedBox.expand(),
          HaleyShelf(
            openPage: (p) async {
              opened.add(p);
              return true;
            },
            say: said.add,
          ),
        ]),
      ),
    ));
    expect(find.text('Everything Haley can do'), findsOneWidget);
    await tester.tap(find.byKey(const ValueKey('haley-shelf-handle')));
    await tester.pumpAndSettle();
    expect(find.text('Messages and calls'), findsOneWidget);
    expect(find.text('Camera and pictures'), findsOneWidget);

    await tester.tap(find.byKey(const ValueKey('haley-shelf-pictures')));
    await tester.pumpAndSettle();
    expect(find.text('Camera and pictures'), findsOneWidget);
    await tester.tap(find.text('Look with the camera'));
    await tester.pumpAndSettle();
    expect(said, ["open Haley's camera"]);

    await tester.tap(find.byKey(const ValueKey('haley-shelf-handle')));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const ValueKey('haley-shelf-pictures')));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Pictures Haley made'));
    await tester.pumpAndSettle();
    expect(opened, [AppPage.pictures]);
  });

  testWidgets('let go between two stops, the shelf carries on and settles; a finger takes it back', (tester) async {
    await tester.pumpWidget(MaterialApp(
      home: Scaffold(body: HaleyShelf(openPage: (_) async => true, say: (_) {})),
    ));
    final handle = find.byKey(const ValueKey('haley-shelf-handle'));
    double top() => tester.getTopLeft(handle).dy;
    final rest = top();
    await tester.timedDrag(handle, const Offset(0, -150), const Duration(milliseconds: 120));
    final heights = <double>[];
    for (var i = 0; i < 90; i++) {
      await tester.pump(const Duration(milliseconds: 16));
      heights.add(top());
    }
    expect(top(), closeTo(600 * (1 - HaleyShelf.open), 2));
    expect(heights.reduce((a, b) => a < b ? a : b), lessThan(600 * (1 - HaleyShelf.open) - 2), reason: 'a spring goes a little past');
    await tester.tap(handle);
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 80));
    final caught = await tester.startGesture(tester.getCenter(handle));
    await tester.pump();
    final held = top();
    await tester.pump(const Duration(milliseconds: 200));
    expect(top(), held);
    expect(held, lessThan(rest));
    await caught.cancel();
    await tester.pumpAndSettle();
    expect(top(), anyOf(closeTo(rest, 2), closeTo(600 * (1 - HaleyShelf.open), 2)));
  });

  test('conversation log completes a request with its reply and stays bounded', () async {
    SharedPreferences.setMockInitialValues({});
    final log = HaleyConversationLog.instance..resetForTest();
    await log.note('what time is it', '');
    await log.note('what time is it', 'It is three.');
    expect(log.entries.length, 1);
    expect(log.entries.single.reply, 'It is three.');
    await log.note('what time is it', 'It is three.');
    expect(log.entries.length, 1);
    for (var i = 0; i < HaleyConversationLog.maxEntries + 5; i++) {
      await log.note('ask $i', 'reply $i');
    }
    expect(log.entries.length, HaleyConversationLog.maxEntries);
    log.resetForTest();
    await log.load();
    expect(log.entries.last.asked, 'ask ${HaleyConversationLog.maxEntries + 4}');
    await log.clear();
    expect(log.entries, isEmpty);
    // While a request is worked on, the answer on screen is still the one before.
    await log.note('text Sam', 'Ready when you are.', settled: false);
    await log.note('text Sam', 'What should it say?');
    await log.note('', 'What should it say?');
    await log.note('dinner at six', 'What should it say?', settled: false);
    await log.note('dinner at six', 'Send it?');
    await log.note('', 'Good morning.');
    expect([for (final e in log.entries) (e.asked, e.reply)],
        [('text Sam', 'What should it say?'), ('dinner at six', 'Send it?'), ('', 'Good morning.')]);
    await log.clear();
  });
}
