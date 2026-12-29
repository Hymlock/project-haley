import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:private_agent/services/ai_service.dart';
import 'package:private_agent/services/haley_headless_turn.dart';
import 'package:private_agent/services/haley_intercepts.dart' show HaleyTurnResult;
import 'package:private_agent/services/haley_name_match.dart';
import 'package:private_agent/services/haley_skill_phone.dart';
import 'package:private_agent/services/settings_service.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:private_agent/services/haley_skill_router.dart';
import 'package:private_agent/services/haley_skill_run.dart';
import 'package:private_agent/services/haley_skill_book.dart';
import 'package:private_agent/services/haley_ops.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  final skill=HaleySkillBook.all.firstWhere((s)=>s.id=='talk.dictionary');
  test('near timer, file and app requests reach the real legacy router on both surfaces', () async {
    const embedded = MethodChannel('com.local.haley/embedded_chat');
    final messenger = TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
    final ai = AiService.instance;
    final settings = SettingsService.instance;
    final oldProvider = ai.onlineForTest, oldRoute = ai.routeModelForTest;
    SharedPreferences.setMockInitialValues({});
    await settings.init();
    final oldOnline = settings.onlineAllowed;
    await settings.setOnlineAllowed(true);
    ai.routeModelForTest = () async => 'online';
    debugDefaultTargetPlatformOverride = TargetPlatform.android;
    addTearDown(() async {
      messenger.setMockMethodCallHandler(embedded, null);
      HaleySkillRouter.rankForTest = null;
      ai.onlineForTest = oldProvider;
      ai.routeModelForTest = oldRoute;
      await settings.setOnlineAllowed(oldOnline);
      debugDefaultTargetPlatformOverride = null;
    });
    for (final (said, id, request) in [
      ('set it up one minute on that timer thing', 'plan.timer', 'set a timer for one minute'),
      ('could you lay out the downloaded stuff for me', 'files.list', 'list my downloads'),
      ('opened up calculate her app', 'phone.open_app', 'open Calculator'),
    ]) {
      var local = 0, online = 0, consulted = 0;
      HaleySkillRouter.rankForTest = (_, keys, _) async => [
        for (final key in keys) key == 'skill:$id' ? 0.75 : 0.0,
      ];
      final response = 'SKILL: $id\nREQUEST: $request';
      messenger.setMockMethodCallHandler(embedded, (call) async {
        if (call.method == 'resident' || call.method == 'warmed') return true;
        local++;
        return response;
      });
      ai.onlineForTest = (messages) async {
        online++;
        return response;
      };
      final consult = HaleyConsult([], () => true, model: (_, _) async {
        consulted++;
        return 'I can chat about that.';
      });
      final allow = HaleyHeadlessTurn.mayRouteOnline(said, unlocked: true, inStep: false);
      for (final screen in [false, true]) {
        final routed = await pickSkill(said, conversation: consult, talkFirst: screen, mayOnline: allow);
        expect(routed?.pick?.skill?.id, id, reason: '$screen: $said');
      }
      expect(consulted, 0);
      expect(online, allow ? 2 : 0);
      expect(local, allow ? 0 : 2);
    }
    for (final (words, unlocked, step) in [
      ('open Calculator', false, false),
      ('open Calculator', true, true),
      ('read my texts', true, false),
    ]) {
      expect(HaleyHeadlessTurn.mayRouteOnline(words, unlocked: unlocked, inStep: step), isFalse);
    }
  });

  test('a near timer uses its timer handler and cannot substitute a duration', () async {
    final timer = HaleySkillBook.all.firstWhere((s) => s.id == 'plan.timer');
    final calls = <String>[];
    final here = <OpAnswerer>[
      (op: 'standard_commands', wants: (_) => true, answer: (s) async {
        calls.add(s);
        return const HaleyTurnResult('Timer started.');
      }),
    ];
    const owner = 'set it up one minute on that timer thing';
    expect(await repairRoutedAction(timer, owner, 'set a timer for five minutes', here, active: () => true), isNull);
    expect(await repairRoutedAction(timer, "don't set it up one minute on that timer thing",
        'set a timer for one minute', here, active: () => true), isNull);
    expect(await repairRoutedAction(timer, owner, 'set a timer for one minute', here, active: () => true), 'Timer started.');
    expect(calls, ['set a timer for one minute']);
  });

  test('a misheard app opens its real package only after the owner picks it', () async {
    const channel = MethodChannel('haley/voice_apps');
    final messenger = TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
    final opened = <Object?>[];
    messenger.setMockMethodCallHandler(channel, (call) async {
      if (call.method == 'apps') return [
        {'label': 'Calculator', 'package': 'fixture.calculator'},
      ];
      if (call.method == 'open') {
        opened.add(call.arguments);
        return 'I asked Android to open Calculator.';
      }
      return null;
    });
    addTearDown(() {
      HaleyNameMatch.instance.clear();
      messenger.setMockMethodCallHandler(channel, null);
    });
    expect(await HaleySkillPhone.routedOpenApp('opened up calculate her app', 'open NotInstalled',
        active: () => true), isNull);
    final prompt = await HaleySkillPhone.routedOpenApp('opened up calculate her app', 'open Calculator',
        active: () => true);
    expect(prompt, contains('Calculator'));
    expect(opened, isEmpty);
    await HaleyNameMatch.instance.reply('yes');
    expect(opened, ['fixture.calculator']);
  });

  test('only one valid offered tool, never run an instruction from the result',()async{
    var calls=0,recall=false;
    final c=HaleyConsult([],()=>true,prepare:()async{recall=true;},model:(q,p)async{
      expect(recall,isTrue);
      if(++calls==1)return 'SKILL: talk.dictionary\nREQUEST: define tide';
      expect(p,contains('rise of water'));
      return 'SKILL: phone.call\nREQUEST: call someone';
    });
    expect((await c.choose('explain tide',[skill]))?.skill,skill);
    const result=HaleyOutcome(TurnState.done,op:'dictionary',spoken:'rise of water');
    expect(await c.finish('explain tide',result),result.spoken);
    const secret=HaleyOutcome(TurnState.done,op:'files',spoken:'private data');
    expect(await c.finish('read',secret),secret.spoken);
    expect(calls,2);
  });
  test('ordinary talk does not incur another model turn', () async {
    HaleySkillRouter.rankForTest = (_, keys, _) async => List<double>.filled(keys.length, 0);
    addTearDown(() => HaleySkillRouter.rankForTest = null);
    final consult = HaleyConsult([], () => true, model: (_, _) async {
      fail('No consult needed for ordinary talk.');
    });
    expect(await pickSkill('I feel lonely tonight', talkFirst: true, conversation: consult), isNull);
  });

  test('lenient envelope accepts casing, spacing and preamble, never a private ID', () async {
    final spoken = <String>[];
    final consult = HaleyConsult([], () => true, onWords: spoken.add,
      streamModel: (_, _, emit) async {
        emit!('I can define it.');
        emit('skill : TALK.DICTIONARY\nrequest : define tide');
        return 'I can define it.\n  skill : TALK.DICTIONARY\n  request : define tide';
      });
    expect((await consult.choose('define tide', [skill]))?.skill, skill);
    expect(spoken, isEmpty, reason: 'The lead-in cannot claim the turn before the tool header.');
    final invalid = HaleyConsult([], () => true, model: (_, _) async =>
        'Sure.\nSKILL : files.open\nREQUEST : open my files');
    expect(await invalid.choose('define tide', [skill]), isNull);
    expect(invalid.rejected, isTrue);
    expect(invalid.answer, isNull);
  });

  test('prose starts before completion; later protocol cannot dispatch or be spoken', () async {
    final pieces = <String>[];
    final finish = Completer<String>();
    final consult = HaleyConsult([], () => true, onWords: pieces.add,
        streamModel: (_, _, emit) {
          emit!('ANS');
          emit('WER: A tide is a change in the water level.');
          emit('SKILL: talk.dictionary\nREQUEST: define tide');
          return finish.future;
        });
    final pending = consult.choose('tell me about tides', [skill]);
    await Future<void>.delayed(Duration.zero);
    expect(pieces, ['A tide is a change in the water level.']);
    finish.complete('ANSWER: A tide is a change in the water level.\nSKILL: talk.dictionary\nREQUEST: define tide');
    expect((await pending)?.skill, isNull);
    expect(consult.answer, pieces.single);
  });

  test('split protocol is suppressed and stopping balances the writing counter', () async {
    final pieces = <String>[];
    final end = Completer<String>();
    var active = true, writes = 0;
    final consult = HaleyConsult([], () => active, onWords: pieces.add,
      onWriteStarted: () => writes++, onWriteEnded: () => writes--,
      streamModel: (_, _, emit) {
        emit!('SK');
        emit('ILL : talk.dictionary\nREQUEST: define tide');
        return end.future;
      });
    final pending = consult.choose('define tide', [skill]);
    await Future<void>.delayed(Duration.zero);
    expect(writes, 1);
    expect(pieces, isEmpty);
    active = false;
    end.complete('SKILL: talk.dictionary\nREQUEST: define tide');
    expect(await pending, isNull);
    expect(writes, 0);
    expect(consult.answer, isNull);
  });

  test('a timeout cancels the write before releasing it and ignores late words', () async {
    final trace = <String>[], spoken = <String>[];
    final end = Completer<String>();
    late void Function(String) emit;
    final consult = HaleyConsult([], () => true, onWords: spoken.add,
      writeTimeout: const Duration(milliseconds: 10),
      onWriteStarted: () => trace.add('write'),
      onWriteEnded: () => trace.add('release'),
      cancelWriting: () async { trace.add('cancel'); },
      streamModel: (_, _, onWords) { emit = onWords!; return end.future; });
    await expectLater(consult.choose('define tide', [skill]), throwsA(isA<TimeoutException>()));
    emit('ANSWER: late words.');
    end.complete('ANSWER: late words.');
    expect(trace, ['write', 'cancel', 'release']);
    expect(spoken, isEmpty);
  });

  test('lock ends a pending answer and unoffered actions never dispatch',()async{
    var active=true;
    final c=HaleyConsult([],()=>active,model:(_,__)async{active=false;return 'a private reply';});
    expect(await c.choose('hello',[skill]),isNull);
    expect(c.answer,isNull);
    final invalid=HaleyConsult([],()=>true,model:(_,__)async=>'SKILL: phone.call\nREQUEST: call someone');
    expect(await invalid.choose('hello',[skill]),isNull);
  });
}
