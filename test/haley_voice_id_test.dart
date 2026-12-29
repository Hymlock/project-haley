import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:private_agent/services/haley_ask.dart';
import 'package:private_agent/services/haley_headless_turn.dart';
import 'package:private_agent/services/haley_voice_id.dart';
import 'package:shared_preferences/shared_preferences.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  final m = TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
  final asked = <String>[], calls = <String>[];
  var who = 'other', answer = 'OK';
  var sample = 1, allowErase = true, storageIssue = false;
  final confirmed = <Object?>[];
  void Function()? duringProof;

  setUp(() {
    asked.clear();
    calls.clear();
    who = 'other';
    answer = 'OK';
    sample = 1;
    allowErase = true;
    storageIssue = false;
    confirmed.clear();
    duringProof = null;
    SharedPreferences.setMockInitialValues({HaleyVoiceId.key: true});
    m.setMockMethodCallHandler(const MethodChannel('haley/owner_check'), (c) async {
      if (c.method == 'available') return true;
      asked.add((c.arguments as Map)['what'] as String);
      duringProof?.call();
      return answer;
    });
    m.setMockMethodCallHandler(const MethodChannel('haley/voice_id'), (c) async {
      calls.add(c.method);
      switch (c.method) {
        case 'who': return who.isEmpty ? <String, Object?>{} : {'verdict': who, 'sample': sample};
        case 'confirm':
          confirmed.add(c.arguments);
          return c.arguments == sample;
        case 'status': return {'model': true, 'learned': false, 'known': 0, 'need': 6, 'storageIssue': storageIssue};
        case 'forget':
          if (allowErase) storageIssue = false;
          return allowErase;
        default: return null;
      }
    });
  });

  final id = HaleyVoiceId.instance;
  HaleyAsk say(String words, [AskSource from = AskSource.ownerVoice]) => HaleyAsk(words, surface: AskSurface.screen, source: from);
  Future<String?> stops(HaleyAsk ask) => id.stops(ask, HaleyHeadlessTurn.private);

  test('another voice asking for something private waits for the phone lock', () async {
    expect(await stops(say('read my messages')), isNull);
    expect(asked, hasLength(1));
    expect(calls, contains('confirm'), reason: 'the owner with a cold is learned');
    answer = 'NO';
    expect(await stops(say('read my messages')), contains('did not sound like'));
  });

  test('nothing is asked for everyday requests, the owner, an unsure voice, typing, or with it off', () async {
    expect(await stops(say('set a timer for five minutes')), isNull);
    expect(await stops(say('read my messages', AskSource.ownerTyped)), isNull);
    for (who in ['owner', 'unsure', 'learning', '']) {
      expect(await stops(say('read my messages')), isNull);
    }
    who = 'other';
    SharedPreferences.setMockInitialValues({});
    expect(await stops(say('read my messages')), isNull);
    expect(asked, isEmpty);
  });

  test('a phone without a screen lock cannot turn it on, and nobody is learned as the owner there', () async {
    answer = 'NONE';
    expect(await stops(say('read my messages')), contains('no screen lock'));
    expect(await id.setOn(true), contains('no screen lock'));
    expect(calls, isNot(contains('confirm')));
  });

  test('a successful Android owner check only confirms the sample originally measured', () async {
    duringProof = () => sample = 2;
    expect(await stops(say('read my messages')), isNull, reason: 'the real Android confirmation authorized this request');
    expect(confirmed, [1], reason: 'a newer measurement cannot inherit the owner check');
  });

  test('an unsupported build cannot enable voice identification or ask for enrollment', () async {
    SharedPreferences.setMockInitialValues({});
    m.setMockMethodCallHandler(const MethodChannel('haley/voice_id'), null);
    expect(await id.setOn(true), contains("does not include Know my voice"));
    expect(await id.on(), isFalse);
    expect(asked, isEmpty, reason: 'the build cannot use the owner proof here');
  });

  test('the native voice module must still be present when enrollment proof returns', () async {
    SharedPreferences.setMockInitialValues({});
    duringProof = () => m.setMockMethodCallHandler(const MethodChannel('haley/voice_id'), null);
    expect(await id.setOn(true), contains('does not include Know my voice'));
    expect(asked, hasLength(1));
    expect(await id.on(), isFalse);
  });

  test('a supported voice module can prepare enrollment before its model is installed', () async {
    SharedPreferences.setMockInitialValues({});
    m.setMockMethodCallHandler(const MethodChannel('haley/voice_id'), (call) async =>
        call.method == 'status'
            ? {'model': false, 'known': 0, 'need': 6, 'learned': false, 'storageIssue': false}
            : null);
    expect(await id.setOn(true), isNull);
    final status = await id.status();
    expect(status.available, isTrue);
    expect(status.on, isTrue);
    expect(status.model, isFalse, reason: 'the consent is not a claim that a model loaded');
    expect(status.learned, isFalse);
  });

  test('a failed native erase is not reported as a success', () async {
    allowErase = false;
    expect(await id.forget(), contains('could not verify'));
    expect(await id.setOn(false), contains('is off, but'));
    expect(await id.on(), isFalse);
  });

  test('an unverified erased profile cannot be enabled until the owner clears it', () async {
    SharedPreferences.setMockInitialValues({});
    storageIssue = true;
    expect((await id.status()).storageIssue, isTrue);
    expect(await id.setOn(true), contains('Forget my voice first'));
    expect(await id.on(), isFalse);
    expect(await id.forget(), isNull);
    expect((await id.status()).storageIssue, isFalse);
    expect(await id.setOn(true), isNull);
    expect(await id.on(), isTrue);
  });

  test('only the owner turns it on or off; turning it off forgets the voice', () async {
    answer = 'NO';
    expect(await id.setOn(false), isNotNull);
    expect(await id.on(), isTrue);
    answer = 'OK';
    expect(await id.setOn(false), isNull);
    expect(await id.on(), isFalse);
    expect(calls, contains('forget'));
  });
}
