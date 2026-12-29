import 'dart:async';
import 'dart:convert';

import 'package:flutter/services.dart';

import 'package:flutter_test/flutter_test.dart';
import 'package:private_agent/services/haley_ask.dart';
import 'package:private_agent/services/haley_headless_turn.dart';
import 'package:private_agent/services/haley_taught_skill.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'support/haley_both_ways.dart';

void main() {
  final binding = TestWidgetsFlutterBinding.ensureInitialized();
  const key = 'haley_taught_skills_v1';
  const query = 'what macros do I have';

  Future<void> wake(HaleyBothWays h, {bool locked = false,
      AskSource source = AskSource.ownerTyped}) async {
    await HaleyAsk.nativeCard(query, source: source, locked: locked, nativeTurnId: null)
        .take(() => h.card(query, unlocked: !locked, dispatchFromHome: true));
  }

  test('macro inventory is private on screen and wake and cannot show titles while locked or remote', () async {
    final h = await HaleyBothWays.start(binding, standIn: false);
    final prefs = await SharedPreferences.getInstance();
    final shelf = jsonEncode([
      TaughtSkill(id: 'fixture-macro', name: 'Synthetic Macro Alpha',
          acts: [SkillAct('open_app', {'package': 'local.fixture', 'label': 'Fixture'})]).toJson(),
    ]);
    await prefs.setString(key, shelf);
    await h.screen(query);
    expect(h.spoken, contains('Synthetic Macro Alpha'));
    expect(h.asked, isEmpty);
    await wake(h);
    expect(h.result['spoken'], contains('Synthetic Macro Alpha'));
    expect(h.result['privateRead'], true);
    expect(h.result['launch'], isNull);
    expect(h.asked, isEmpty);
    await wake(h, locked: true);
    expect(h.result['spoken'], contains('Unlock'));
    expect(h.result['spoken'], isNot(contains('Synthetic Macro Alpha')));
    await wake(h, source: AskSource.ownerRemote);
    expect(h.result['spoken'], contains('directly on the phone'));
    expect(h.result['spoken'], isNot(contains('Synthetic Macro Alpha')));
    expect(prefs.getString(key), shelf);
  });


  test('a sealed title result arriving after lock is discarded', () async {
    final h = await HaleyBothWays.start(binding, standIn: false);
    final prefs = await SharedPreferences.getInstance();
    await prefs.setString(key, 'hs1:fixture');
    const secrets = MethodChannel('haley/secrets');
    final waiting = Completer<void>();
    final reply = Completer<String>();
    binding.defaultBinaryMessenger.setMockMethodCallHandler(secrets, (call) async {
      if (call.method == 'open' && (call.arguments as Map)['name'] == 'pref:' + key) {
        if (!waiting.isCompleted) waiting.complete();
        return reply.future;
      }
      return null;
    });
    addTearDown(() => binding.defaultBinaryMessenger.setMockMethodCallHandler(secrets, null));
    final result = wake(h);
    await waiting.future.timeout(const Duration(seconds: 2));
    HaleyHeadlessTurn.cardUnlocked = false;
    reply.complete(jsonEncode([
      TaughtSkill(id: 'macro-late', name: 'Discarded Synthetic Title',
          acts: [SkillAct('open_app', {'package': 'local.fixture', 'label': 'Fixture'})]).toJson(),
    ]));
    await result;
    expect(h.result['spoken'], contains('request ended'));
    expect(h.result['spoken'], isNot(contains('Discarded Synthetic Title')));
    expect(h.result['privateRead'], true);
  });

  test('an unreadable macro shelf is not an empty shelf', () async {
    final h = await HaleyBothWays.start(binding, standIn: false);
    final prefs = await SharedPreferences.getInstance();
    await wake(h);
    expect(h.result['spoken'], contains('no macros yet'));
    await prefs.setString(key, 'hs1:not-available');
    await h.screen(query);
    expect(h.spoken, contains('could not read'));
    expect(h.spoken, isNot(contains('no macros')));
    await wake(h);
    expect(h.result['spoken'], contains('could not read'));
    expect(prefs.getString(key), 'hs1:not-available');
  });
}
