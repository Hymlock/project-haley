import 'dart:convert';
import 'package:flutter_test/flutter_test.dart';
import 'package:private_agent/services/haley_ask.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'support/haley_both_ways.dart';

void main() {
  final binding = TestWidgetsFlutterBinding.ensureInitialized();
  const query = 'what workflows do I have';
  const studioKey = 'haley.studio.graphs.v1';
  const oldKey = 'haley.pipelines.v2';

  Future<void> card(HaleyBothWays h, String text, {bool locked = false, AskSource source = AskSource.ownerTyped}) async {
    await HaleyAsk.nativeCard(text, source: source, locked: locked,
        nativeTurnId: null).take(() => h.card(text, unlocked: !locked, dispatchFromHome: true));
  }

  test('owner can privately list both saved workflow shelves without opening or running Studio', () async {
    final h = await HaleyBothWays.start(binding, standIn: false);
    final prefs = await SharedPreferences.getInstance();
    final studio = jsonEncode({'Field notes graph': '{"version":3}'});
    final old = jsonEncode({'Outline text': jsonEncode({
      'version': 2, 'name': 'Outline text', 'output': 'input', 'nodes': [],
    })});
    await prefs.setString(studioKey, studio);
    await prefs.setString(oldKey, old);
    const unrelated = '[{"id":"sentry","name":"Synthetic watch"},{"id":"other","name":"Unrelated test mode"}]';
    await prefs.setString('jarvis_workflows_v1', unrelated);
    await h.screen(query);
    expect(h.spoken, allOf(contains('Field notes graph'), contains('Outline text')));
    expect(h.asked, isEmpty);
    await card(h, query);
    expect(h.result['spoken'], allOf(contains('Field notes graph'), contains('Outline text')));
    expect(h.result['privateRead'], true);
    expect(h.result['launch'], isNull);
    expect(h.asked, isEmpty);
    expect(prefs.getString(studioKey), studio);
    expect(prefs.getString(oldKey), old);
    expect(prefs.containsKey('haley.studio.legacyImported'), false);
    expect(prefs.getString('jarvis_workflows_v1'), unrelated);
  });

  test('empty is different from unreadable; lock never gives workflow names', () async {
    final h = await HaleyBothWays.start(binding, standIn: false);
    final prefs = await SharedPreferences.getInstance();
    await card(h, 'list my pipelines');
    expect(h.result['spoken'], contains('no saved Pipeline Studio workflows'));
    await prefs.setString(studioKey, 'hs1:unavailable');
    await card(h, query);
    expect(h.result['spoken'], contains('could not read'));
    expect(h.result['spoken'], isNot(contains('no saved')));
    await prefs.setString(studioKey, jsonEncode({'Private fixture': '{}'}));
    await card(h, query, source: AskSource.external);
    expect(h.result['spoken'], contains('directly on the phone'));
    expect(h.result['spoken'], isNot(contains('Private fixture')));
    await card(h, query, locked: true);
    expect(h.result['spoken'], contains('Unlock'));
    expect(h.result['spoken'], isNot(contains('Private fixture')));
  });
}
