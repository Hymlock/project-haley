import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:private_agent/services/haley_first_slice.dart';
import 'package:private_agent/services/haley_screen_move.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  test('the words, and what is not one of them', () {
    const said = {
      'scroll down': 'down 1', 'Haley, scroll up please': 'up 1', 'page down': 'down 1', 'page up': 'up 1',
      'scroll down three pages': 'down 3', 'go down two pages': 'down 2', 'scroll up twice': 'up 2', 'scroll left': 'left 1',
      'swipe up': 'down 1', 'swipe left': 'right 1', 'keep scrolling': 'down 1', 'scroll down a little': 'down 1',
      'go to the top': 'top 1', 'top of the page': 'top 1', 'end of page': 'end 1', 'go to the end of the page': 'end 1',
      'scroll to the bottom': 'end 1', 'scroll all the way down': 'end 1', 'next page': 'next 1', 'go to the previous page': 'previous 1',
      'turn the page': 'next 1', 'next slide': 'next 1', 'go to the previous slide': 'previous 1', 'add a slide': null, 'slide the picture left': null, 'stop scrolling': 'stop 1', 'scroll down this page': 'down 1',
      'next': null, 'previous': null, 'the end': null, 'start': null, 'read the next page': null, 'go to page 5': null,
      "don't scroll down": null, 'scroll down and tap Buy': null, 'what does scroll up mean': null, 'page Bob': null,
    };
    for (final e in said.entries) {
      final p = HaleyScreenMove.parse(e.key);
      expect(p == null ? null : '${p.way} ${p.times}', e.value, reason: e.key);
    }
  });

  test('both places have it, under the same name', () {
    for (final card in [true, false]) {
      for (final said in ['page down', 'go to the end of the page', 'next page', 'scroll down three pages']) {
        expect(firstSliceAnswerers(withoutScreen: card).firstWhere((a) => a.wants(said)).answerer.name, 'screen_move', reason: said);
      }
    }
  });

  test('another app: the phone side moves it, and what it reports is what is said', () async {
    const channel = MethodChannel('com.privateagent/accessibility');
    final calls = <Object?>[];
    Object? how = 'moved';
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger.setMockMethodCallHandler(channel, (c) async {
      calls.add(c.arguments);
      return how;
    });
    addTearDown(() => TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger.setMockMethodCallHandler(channel, null));
    final card = HaleyScreenMove(onCard: true);
    expect((await card.answer('page down two pages'))!.spoken, 'Scrolled down.');
    expect(calls.single, {'way': 'down', 'times': 2});
    how = 'end';
    expect((await card.answer('go to the top of the page'))!.spoken, 'That is the top.');
    how = 'locked';
    expect((await card.answer('scroll up'))!.spoken, contains('Unlock'));
    how = 'off';
    expect((await card.answer('scroll up'))!.spoken, contains('Screen Control'));
  });

  testWidgets('her own page: a page down, the end, the top, and never the one behind', (tester) async {
    final behind = ScrollController(), front = ScrollController();
    Widget list(ScrollController c) => Scaffold(body: ListView.builder(controller: c, itemCount: 200, itemBuilder: (_, i) => SizedBox(height: 50, child: Text('$i'))));
    final nav = GlobalKey<NavigatorState>();
    await tester.pumpWidget(MaterialApp(navigatorKey: nav, home: list(behind)));
    nav.currentState!.push(MaterialPageRoute<void>(builder: (_) => list(front)));
    await tester.pumpAndSettle();
    final move = HaleyScreenMove(ownPage: () => true);
    Future<String> say(String words) async {
      final said = move.answer(words);
      await tester.pumpAndSettle();
      return (await said)!.spoken;
    }

    expect(await say('page down'), 'Scrolled down.');
    expect(front.offset, closeTo(600 * 0.85, 1));
    expect(await say('next page'), 'Next page.');
    expect(await say('go to the end of the page'), 'That is the end.');
    expect(front.offset, front.position.maxScrollExtent);
    expect(await say('scroll down'), 'That is the end.');
    expect(await say('go to the top'), 'That is the top.');
    expect(front.offset, 0);
    expect(behind.offset, 0);
    expect(await say('scroll left'), 'There is nothing to scroll here.');
  });
}
