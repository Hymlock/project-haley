import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:private_agent/services/haley_ask.dart';
import 'package:private_agent/services/haley_dictation.dart';
import 'package:private_agent/services/haley_first_slice.dart';
import 'package:private_agent/services/haley_headless_turn.dart';
import 'support/haley_both_ways.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  test('start dictating is taken, and talk about dictation is not', () {
    for (final s in ['Start dictating.', 'take dictation', 'type what I say', 'Voice typing', 'dictate this']) {
      expect(HaleyDictation.wants(s), isTrue, reason: s);
    }
    for (final s in ['what is dictation', 'type hello world', 'stop dictating', 'dictate a letter to Sam']) {
      expect(HaleyDictation.wants(s), isFalse, reason: s);
    }
  });

  test('the card is told to begin; her screen brings the card up; off, she says what to turn on', () async {
    HaleyHeadlessTurn.cardUnlocked = true;
    const on = HaleyDictation(controlOn: _yes), off = HaleyDictation(controlOn: _no);
    expect((await on.answer('start dictating', withoutScreen: true)).result, {'dictate': true});
    expect((await off.answer('start dictating', withoutScreen: true)).spoken, HaleyDictation.off);
    final calls = <String>[];
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger.setMockMethodCallHandler(
        const MethodChannel('com.local.haley/local_voice'), (c) async { calls.add(c.method); return true; });
    await on.answer('start dictating', withoutScreen: false);
    expect(calls, ['startDictation']);
    HaleyHeadlessTurn.cardUnlocked = false;
    expect((await on.answer('start dictating', withoutScreen: true)).result, {'needsUnlock': true});
  });


  test('one-shot typing keeps literal text out of chat and separates dictation', () {
    const words = 'Type Hello, Salt and Pepper!';
    expect(HaleyDictation.wantsLiteral(words), isTrue);
    expect(HaleyHeadlessTurn.privateWords(words), isTrue);
    expect(HaleyDictation.wantsLiteral('type what I say'), isFalse);
    expect(HaleyDictation.wantsLiteral('type of paper'), isFalse);
    expect(HaleyDictation.wantsLiteral('type instead'), isFalse);
    expect(HaleyDictation.wantsLiteral('type the verification code'), isFalse);
    expect(HaleyHeadlessTurn.privateWords('type the verification code'), isTrue);
  });

  test('existing private wake route passes unchanged text once and reports receipt', () async {
    final bridge = TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
    const channel = MethodChannel('haley/companion');
    final calls = <MethodCall>[];
    var state = 'OK';
    bridge.setMockMethodCallHandler(channel, (call) async {
      calls.add(call);
      return {'status': state};
    });
    addTearDown(() {
      HaleyHeadlessTurn.cardUnlocked = false;
      bridge.setMockMethodCallHandler(channel, null);
    });
    HaleyHeadlessTurn.cardUnlocked = true;
    const text = 'Type Hello, Salt and Pepper!';
    final turn = HaleyHeadlessTurn();
    Future<Map<String, Object?>> ask(String words, {AskSource source = AskSource.ownerTyped}) =>
        HaleyAsk.nativeCard(words, source: source, locked: false, nativeTurnId: null)
            .take(() => turn.dispatchFromHome(words));
    final done = await ask(text);
    expect(done['privateRead'], true);
    expect(done['spoken'], 'Typed it into the box.');
    expect(calls.map((c) => c.method), ['typeFocused']);
    expect(calls.single.arguments, 'Hello, Salt and Pepper!');
    state = 'UNKNOWN';
    expect((await ask(text))['spoken'], contains('could not verify'));
    expect(calls.length, 2);
    for (final rejected in ['type hello and send it', 'type hi; then open Messages',
      'type hello in the search box', 'type hello\nworld']) {
      expect((await ask(rejected))['spoken'], contains('just the text'));
    }
    expect((await ask(text, source: AskSource.ownerRemote))['spoken'], contains('on your phone'));
    HaleyHeadlessTurn.cardUnlocked = false;
    expect((await ask(text))['needsUnlock'], true);
    expect(calls.length, 2);
  });
  test('actual app command asks for the focused wake surface without calling Android or Chat', () async {
    final h = await HaleyBothWays.start(TestWidgetsFlutterBinding.ensureInitialized(), standIn: false);
    final bridge = TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
    const channel = MethodChannel('haley/companion');
    final calls = <MethodCall>[];
    bridge.setMockMethodCallHandler(channel, (call) async {
      calls.add(call);
      return {'status': 'NO_FIELD'};
    });
    addTearDown(() => bridge.setMockMethodCallHandler(channel, null));
    await h.screen('Type Hello, Salt and Pepper!');
    expect(h.spoken, contains('wake card'));
    expect(h.asked, isEmpty);
    expect(calls, isEmpty);
    const words = 'Type Hello, Salt and Pepper!';
    await HaleyAsk.nativeCard(words, source: AskSource.ownerTyped, locked: false, nativeTurnId: null)
        .take(() => h.card(words, dispatchFromHome: true));
    expect(h.spoken, contains('Tap the box'));
    expect(h.asked, isEmpty);
    expect(calls.single.method, 'typeFocused');
    expect(calls.single.arguments, 'Hello, Salt and Pepper!');
  });

  test('it runs on the card', () => expect(worksWithoutScreen, contains('dictation')));
}

Future<bool> _yes() async => true;
Future<bool> _no() async => false;
