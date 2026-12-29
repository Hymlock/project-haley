import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:private_agent/screens/haley_app_pages.dart';
import 'package:private_agent/screens/settings/jarvis_settings_screen.dart';
import 'package:private_agent/services/haley_app_control.dart';
import 'package:private_agent/services/haley_first_slice.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'support/haley_both_ways.dart';

const _words = 'show my starter files';

class _Pages implements HaleyAppHost {
  final pages = <AppPage>[];

  @override
  Future<bool> openPage(AppPage page) async {
    pages.add(page);
    return true;
  }
}

void main() => registerStarterFilesTests();

void registerStarterFilesTests() {
  final binding = TestWidgetsFlutterBinding.ensureInitialized();

  test('starter files route only owns view requests, not edits or exports', () {
    for (final withoutScreen in [false, true]) {
      final route = firstSliceAnswerers(withoutScreen: withoutScreen)
          .singleWhere((r) => r.answerer.name == 'starter_files');
      expect(route.wants(_words), isTrue);
      expect(route.wants('please open the starter files'), isTrue);
      expect(route.wants('export my soul file'), isFalse);
      expect(route.wants('edit the agent file'), isFalse);
      expect(route.wants("don't show my starter files"), isFalse);
      expect(route.wants('show my starter files and send them'), isFalse);
    }
    expect(AppPage.named('starterFiles'), isNull,
        reason: 'the planner cannot open it by id without the direct view route');
  });

  test('starter files typed and wake paths reach the same private screen without editing', () async {
    final h = await HaleyBothWays.start(binding, standIn: false);
    final app = HaleyAppControl.instance;
    final previous = app.host;
    final host = _Pages();
    app.host = host;
    addTearDown(() => app.host = previous);

    await h.card(_words, unlocked: false);
    expect(h.spoken, contains('Unlock'));
    expect(h.result['launch'], isNull);
    expect(host.pages, isEmpty);

    await h.card(_words);
    expect(h.result['launch'], 'haley-app');
    expect(h.result['words'], _words);
    expect(h.spoken, isNot(contains('SOUL.md')));
    expect(host.pages, isEmpty);
    await h.screen(h.result['words'] as String);
    expect(h.spoken, 'Opened Starter files.');
    expect(host.pages, [AppPage.starterFiles]);
    // The exact request also opens the page when typed without a wake hand-off.
    await h.screen(_words);
    expect(host.pages, [AppPage.starterFiles, AppPage.starterFiles]);
    expect(h.trace.where((t) => t.contains('share')), isEmpty);
  });

  testWidgets('starter file destination shows the three existing file tiles', (tester) async {
    SharedPreferences.setMockInitialValues({});
    final page = haleyAppPage(AppPage.starterFiles);
    expect(page, isA<JarvisSettingsScreen>());
    await tester.pumpWidget(MaterialApp(home: page));
    await tester.pump();
    expect(find.text('Starter files'), findsOneWidget);
    expect(find.text('SOUL.md'), findsOneWidget);
    expect(find.text('USER.md'), findsOneWidget);
    expect(find.text('AGENT.md'), findsOneWidget);
    expect(find.text('Voice and models'), findsNothing);
    await tester.pumpWidget(const SizedBox.shrink());
  });
}
