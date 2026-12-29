import 'package:flutter_test/flutter_test.dart';
import 'package:private_agent/services/haley_fact_fallback.dart';
import 'package:private_agent/services/haley_headless_turn.dart';
import 'support/haley_both_ways.dart';

void main() {
  final binding = TestWidgetsFlutterBinding.ensureInitialized();


  test('the local IP address stays a private native read when unavailable or locked', () async {
    final h = await HaleyBothWays.start(binding, standIn: false);
    const ask = "what's my IP address";
    final facts = <String>[];
    String? value;
    String? read(Object? words) {
      if (words is! String || words.toLowerCase() != ask.toLowerCase()) return null;
      facts.add('$words');
      return value;
    }
    h.answers['com.local.haley/device_facts.answer'] = read;
    h.facts = (method, [args]) async => method == 'answer' ? read(args) : null;
    expect(HaleyHeadlessTurn.privateWords(ask), isTrue);
    expect(HaleyFactFallback.unavailable("what's my public IP address"), isNull);
    for (final run in [h.screen, h.card]) {
      await run(ask);
      expect(h.spoken, contains('could not read the local network address'));
      expect(h.asked, isEmpty);
    }
    value = 'This phone has local network address 2001:db8::4.';
    await h.card(ask);
    expect(h.spoken, contains('2001:db8::4'));
    expect(h.result['privateRead'], true);
    final alreadyRead = facts.length;
    await h.card(ask, unlocked: false);
    expect(h.spoken, contains('Unlock'));
    expect(facts, hasLength(alreadyRead));
    expect(h.spoken, isNot(contains('2001:db8::4')));
  });

  test('the app and wake card read current sensor facts, never substituting a chat answer', () async {
    final h = await HaleyBothWays.start(binding, standIn: false);
    String? read(Object? words) =>
        words == 'how bright is it in here' ? 'The light sensor reads about 90 lux.' : null;
    h.answers['com.local.haley/device_facts.answer'] = read;
    h.facts = (method, [args]) async => method == 'answer' ? read(args) : null;
    for (final run in [h.screen, h.card]) {
      await run('how bright is it in here');
      expect(h.spoken, 'The light sensor reads about 90 lux.');
      await run('what is the room temperature');
      expect(h.spoken, 'I could not read that from this device just now.');
    }
    for (final words in ["what's my altitude", "what's the air pressure"]) {
      expect(HaleyFactFallback.unavailable(words), contains('could not read'));
    }
    expect(HaleyFactFallback.unavailable('what is the weather in Berlin'), isNull);
  });
}
