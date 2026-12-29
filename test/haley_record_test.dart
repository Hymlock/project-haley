import 'dart:convert';

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:private_agent/services/haley_approvals.dart';
import 'package:private_agent/services/haley_continuation.dart';
import 'package:private_agent/services/haley_headless_turn.dart';
import 'package:private_agent/services/haley_name_match.dart';
import 'package:private_agent/services/haley_record.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:shared_preferences_platform_interface/shared_preferences_platform_interface.dart';

/// Her screen and the card keep these together; here the other engine is whoever writes to the store
/// behind this one's back.
void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  final messenger = TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
  Future<void> other(String type, String key, Object value) =>
      SharedPreferencesStorePlatform.instance.setValue(type, 'flutter.$key', value);

  setUp(() => SharedPreferences.setMockInitialValues({}));
  tearDown(() => messenger.setMockMethodCallHandler(HaleyRecord.channel, null));

  test('a write that lost the race is made again on the newer one', () async {
    const key = 'haley_name_alias_app';
    var first = true;
    messenger.setMockMethodCallHandler(HaleyRecord.channel, (c) async {
      if (first) {
        first = false;
        await other('String', key, jsonEncode({'spotty': 'Spotify'}));
      }
      final p = await SharedPreferences.getInstance();
      await p.reload();
      final a = c.arguments as Map;
      if (p.getString(key) != a['old']) return false;
      await other('String', key, a['new'] as String);
      return true;
    });
    await HaleyNameMatch.instance.remember('app', 'tubby', 'YouTube');
    expect(await HaleyNameMatch.instance.taught('app', 'tubby'), 'YouTube');
    expect(await HaleyNameMatch.instance.taught('app', 'spotty'), 'Spotify', reason: 'what the other one wrote is still there');
  });

  test('on the phone a failed write is never written past the lock', () async {
    const key = 'haley_name_alias_app';
    addTearDown(() => HaleyRecord.onPhone = false);
    for (final phone in [false, true]) {
      HaleyRecord.onPhone = phone;
      messenger.setMockMethodCallHandler(HaleyRecord.channel, phone ? null : (c) async {
        await other('String', key, jsonEncode({'spotty': 'Spotify'}));
        throw PlatformException(code: 'DOWN');
      });
      expect(await HaleyRecord.update(key, (_) => '{"tubby":"YouTube"}'), isFalse);
      expect(await HaleyNameMatch.instance.taught('app', 'spotty'), 'Spotify', reason: 'the newer one stands');
    }
  });

  test('a pick made on the other one counts here at once', () async {
    await HaleyNameMatch.instance.remember('app', 'tubby', 'YouTube');
    await other('String', 'haley_name_alias_app', jsonEncode({'spotty': 'Spotify'}));
    expect(await HaleyNameMatch.instance.taught('app', 'spotty'), 'Spotify');
  });

  test('"always" turned off on the other one is off here, and is not brought back by the next change', () async {
    final a = HaleyApprovals.instance;
    final ids = [for (final f in HaleyApprovals.features.take(2)) f.id];
    await a.setAlways(ids[0], true);
    await other('String', 'haley_always_allow_v2', '[]');
    await a.refresh();
    expect(a.isAlways(ids[0]), isFalse);
    await a.setAlways(ids[0], true);
    await other('String', 'haley_always_allow_v2', '[]');
    await a.setAlways(ids[1], true);
    expect(a.isAlways(ids[0]), isFalse);
    expect(a.isAlways(ids[1]), isTrue);
  });

  test('a slow answer never takes the place of a newer request', () async {
    final early = DateTime(2026, 12, 12, 10), late = DateTime(2026, 12, 12, 10, 1);
    await HaleyOpenTurn.write(request: 'what is on my list', reply: '', by: HaleyOpenTurn.screen, asked: late);
    await HaleyOpenTurn.write(request: 'make a picture', reply: 'Here it is.', by: HaleyOpenTurn.card, asked: early);
    expect((await HaleyOpenTurn.read())!.request, 'what is on my list');
    await HaleyOpenTurn.replied('Milk and eggs.', asked: late, by: HaleyOpenTurn.screen);
    expect((await HaleyOpenTurn.read())!.reply, 'Milk and eggs.');
  });

  test('"say that again" is what she said last, on either', () async {
    await HaleyOpenTurn.write(request: 'what is on my list', reply: 'Milk and eggs.', by: HaleyOpenTurn.screen);
    expect(await HaleyOpenTurn.lastReply(by: HaleyOpenTurn.card, own: 'older'), 'Milk and eggs.');
    expect(await HaleyOpenTurn.lastReply(by: HaleyOpenTurn.screen, own: 'Milk and eggs, and bread.'), 'Milk and eggs, and bread.');
  });

  test('a private boundary hides the old answer and made item, then permits a new turn', () async {
    final old = DateTime(2026, 12, 12, 10);
    final cutoff = old.add(const Duration(seconds: 1));
    await HaleyOpenTurn.write(request: 'make a picture of an owl', reply: 'Ready.',
        by: HaleyOpenTurn.card, at: old, asked: old);
    await HaleyOpenTurn.endPrivate(by: HaleyOpenTurn.screen, asked: cutoff);
    expect(await HaleyOpenTurn.read(), isNull);
    await HaleyOpenTurn.replied('Late answer', by: HaleyOpenTurn.card, asked: old);
    expect(await HaleyOpenTurn.read(), isNull);
    expect(await HaleyOpenTurn.lastReply(by: HaleyOpenTurn.card, own: 'Old answer'), '');
    var modelCalls = 0;
    expect(await HaleyOpenTurn.resolve('make it red instead', by: HaleyOpenTurn.card, now: cutoff,
        made: (request: 'make a picture of an owl', at: old), ask: (_) async {
      modelCalls++;
      return 'REQUEST: make a picture of an owl in red';
    }), 'make it red instead');
    expect(modelCalls, 0);
    final next = cutoff.add(const Duration(seconds: 1));
    await HaleyOpenTurn.write(request: 'show the forecast', reply: 'Clear.',
        by: HaleyOpenTurn.screen, at: next, asked: next);
    expect((await HaleyOpenTurn.read())?.reply, 'Clear.');
  });

  test('private answers are known by their words, so they are never stored', () {
    for (final said in ['read my last text', 'check my email', 'read my notifications', 'read my clipboard', 'text Sam saying hi', "what's on my shopping list"]) {
      expect(HaleyHeadlessTurn.privateWords(said), isTrue, reason: said);
    }
    for (final said in ["what's the weather", 'page down']) {
      expect(HaleyHeadlessTurn.privateWords(said), isFalse, reason: said);
    }
  });
}
