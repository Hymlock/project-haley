import 'package:flutter_test/flutter_test.dart';
import 'package:private_agent/services/haley_app_control.dart';
import 'package:private_agent/services/haley_headless_turn.dart';
import 'package:private_agent/services/haley_run.dart';
import 'package:private_agent/services/haley_continuation.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'support/haley_both_ways.dart';

final class _PrivateSearch implements HaleyAppHost, HaleyMemorySearchHost {
  final queries = <String>[];
  @override
  Future<bool> openPage(AppPage page) async => false;

  @override
  Future<bool> openLocalMemorySearch(String query) async {
    queries.add(query);
    return true;
  }
}

void main() {
  final binding = TestWidgetsFlutterBinding.ensureInitialized();

  test('private memory search is narrowly recognized, including a password topic', () {
    expect(HaleyAppControl.match('search my memory for the wifi password'),
        isA<SearchLocalMemory>().having((s) => s.query, 'terms', 'wifi password'));
    expect(HaleyAppControl.match('search my past conversations for the violet binder'),
        isA<SearchLocalMemory>().having((s) => s.query, 'terms', 'violet binder'));
    expect(HaleyAppControl.match('search the web for memory cards'), isNull);
    expect(HaleyHeadlessTurn.mayRouteOnline('search my memory for the wifi password',
        unlocked: true, inStep: false), isFalse);
    expect(HaleyHeadlessTurn.privateWords('search my memory for the wifi password'), isTrue);
    expect(HaleyAppControl.match('search my memory for ${'x' * 130}'),
        isA<SearchLocalMemory>().having((s) => s.query, 'terms', isEmpty));
  });

  test('typed memory search opens local results and wake passes it to the private foreground only', () async {
    final h = await HaleyBothWays.start(binding, standIn: false);
    final old = HaleyAppControl.instance.host;
    final host = _PrivateSearch();
    HaleyAppControl.instance.host = host;
    addTearDown(() => HaleyAppControl.instance.host = old);
    const words = 'search my memory for the wifi password';

    await h.card(words, unlocked: false);
    expect(h.spoken, contains('Unlock'));
    expect(h.result['launch'], isNull);
    expect(host.queries, isEmpty);
    await h.card(words);
    expect(h.result['launch'], 'haley-app');
    expect(h.result['words'], words);
    expect(h.result['privateRead'], true);
    expect(host.queries, isEmpty);
    await h.screen(h.result['words'] as String);
    expect(host.queries, ['wifi password']);
    expect(h.spoken, 'I opened your local memory results.');
    expect(h.asked, isEmpty);
    expect(h.trace.where((t) => t.contains('web_search') || t.contains('embedded_chat.chatFull')), isEmpty);

    const conversations = 'search my past conversations for the violet binder';
    await h.card(conversations);
    expect(h.result['launch'], 'haley-app');
    expect(h.result['privateRead'], true);
    await h.screen(h.result['words'] as String);
    expect(host.queries, ['wifi password', 'violet binder']);
    expect(h.asked, isEmpty);
  });

  test('private history search never opens or enters a compound task', () async {
    final h = await HaleyBothWays.start(binding, standIn: false);
    final prefs = await SharedPreferences.getInstance();
    final old = HaleyAppControl.instance.host;
    final host = _PrivateSearch();
    HaleyAppControl.instance.host = host;
    addTearDown(() => HaleyAppControl.instance.host = old);
    const query = 'inverted violet cabinet';
    const ask = 'search my past conversations for the $query';
    const many = 'brain dump: $ask; what time is it';
    for (final wake in [false, true]) {
      HaleyRuns.instance.resetForTest();
      if (wake) {
        await h.card(many, fresh: false, dispatchFromHome: true);
      } else {
        await h.screen(many, fresh: false);
      }
      final run = HaleyRuns.instance.runs.firstWhere((r) => r.steps.length == 2);
      for (var i = 0; !run.over && i < 100; i++) {
        await Future<void>.delayed(const Duration(milliseconds: 20));
      }
      expect(host.queries, isEmpty);
      expect(run.toJson().toString(), isNot(contains(query)));
      expect(run.steps.map((s) => s.state), [RunState.failed, RunState.done]);
      String? saved;
      final id = '"id":' + run.id.toString();
      for (var i = 0; i < 100; i++) {
        await prefs.reload();
        saved = prefs.getString('haley_runs_v1');
        if (saved?.contains(id) == true) break;
        await Future<void>.delayed(const Duration(milliseconds: 20));
      }
      expect(saved, contains(id));
      expect(saved, isNot(contains(query)));
    }
    await h.screen(ask);
    expect(host.queries, [query]);
    expect(await HaleyOpenTurn.read(), isNull);
  });

}
