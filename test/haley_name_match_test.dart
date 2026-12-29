import 'package:private_agent/services/haley_experience.dart';
import 'package:private_agent/services/haley_heard.dart';
import 'package:private_agent/services/haley_undo.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:private_agent/services/haley_name_match.dart';
import 'package:shared_preferences/shared_preferences.dart';

void main() {
  const names = ['HYMLOCK Groves', 'Gym log', 'YouTube Music', 'Eldritch inquiry', 'Groceries'];

  setUp(() => SharedPreferences.setMockInitialValues({}));

  test('a protected choice refuses to display labels when access ends during lookup', () async {
    final choices = HaleyNameMatch();
    var accessChecks = 0;
    var ran = false;
    final answer = await choices.choose('memory', 'fixture', ['Private label A', 'Private label B'],
      (_) async { ran = true; return 'should not run'; },
      refusal: () => ++accessChecks == 1 ? null : 'Unlock to check memory.');
    expect(answer, 'Unlock to check memory.');
    expect(choices.shown.value, isEmpty);
    expect(choices.waiting, isFalse);
    expect(ran, isFalse);
  });

  test('shared choices respect pause and learn only completed picks', () async {
    final names = HaleyNameMatch();
    final learning = HaleyExperience.instance;
    await learning.setPaused(true);
    await names.choose('project', 'work', ['Alpha', 'Beta'], (pick) async => 'Opened $pick.');
    expect(await names.reply('first'), 'Opened Alpha.');
    expect(await names.taught('project', 'work'), isNull);
    await learning.setPaused(false);
    names.ask('project', 'work', ['Alpha', 'Beta'], (pick) async => 'I could not open it.');
    await names.reply('second');
    expect(await names.taught('project', 'work'), isNull);
    await names.choose('project', 'work', ['Alpha', 'Beta'], (pick) async => 'Opened $pick.');
    await names.reply('second');
    expect(await names.taught('project', 'work'), 'Beta');
  });

  test('a misheard name is found by sound and spelling; part of a name is asked about', () async {
    final m = HaleyNameMatch();
    expect((await m.resolve('shortcut', 'him lock groves', names)).sure, 'HYMLOCK Groves');
    expect((await m.resolve('shortcut', 'hemlock groves', names)).sure, 'HYMLOCK Groves');
    expect((await m.resolve('shortcut', 'eldritch inquiry', names)).sure, 'Eldritch inquiry');
    final part = await m.resolve('shortcut', 'groves', names);
    expect(part.sure, isNull);
    expect(part.options, contains('HYMLOCK Groves'));
    expect((await m.resolve('shortcut', 'weather radar', names)).none, isTrue);
  });

  test('did you mean: a pick by order, yes or name runs it and is remembered; no runs nothing', () async {
    final m = HaleyNameMatch();
    final ran = <String>[];
    Future<String> run(String n) async {
      ran.add(n);
      return 'Started $n.';
    }

    expect(m.ask('shortcut', 'groves', ['HYMLOCK Groves', 'Groceries'], run), 'Did you mean HYMLOCK Groves or Groceries?');
    expect(await m.reply('the first one'), 'Started HYMLOCK Groves.');
    expect((await m.resolve('shortcut', 'groves', names)).sure, 'HYMLOCK Groves', reason: 'remembered for what was heard');

    m.ask('shortcut', 'gym', ['Gym log'], run);
    expect(await m.reply('yes'), 'Started Gym log.');
    m.ask('shortcut', 'x', ['Gym log', 'Groceries'], run);
    expect(await m.reply('groceries'), 'Started Groceries.');
    m.ask('shortcut', 'x', ['Gym log', 'Groceries'], run);
    expect(await m.reply('neither'), 'Okay, I left it.');
    m.ask('shortcut', 'x', ['Gym log', 'Groceries'], run);
    expect(await m.reply('what time is it'), isNull, reason: 'a new request drops the question');
    expect(m.waiting, isFalse);
    expect(ran, ['HYMLOCK Groves', 'Gym log', 'Groceries']);
  });

  test('exact name beats a remembered pick; sound alone only proposes', () async {
    final m = HaleyNameMatch();
    await m.remember('shortcut', 'gym log', 'Groceries');
    expect((await m.resolve('shortcut', 'gym log', names)).sure, 'Gym log');
    expect(HaleyNameMatch.score('nite', 'Knight') < HaleyNameMatch.sureScore, isTrue);
    m.ask('shortcut', 'x', ['Gym log'], (n) async => n);
    m.clear();
    expect(await m.reply('yes'), isNull, reason: 'a closed card drops the question');
  });

  group('one "which one?" for everything (owner, Dec 12)', () {
    setUp(() => SharedPreferences.setMockInitialValues({}));

    test('asks and shows once, does the pick, remembers it, and can be put right or asked again', () async {
      final names = HaleyNameMatch();
      final did = <String>[];
      Future<String> go(String said) => names.choose('app', said, ['Clock', 'World Clock', 'Clock Plus'], (n) async { did.add(n); return 'Opening $n.'; });
      expect(await go('that clock thing'), 'Did you mean Clock, World Clock or Clock Plus?');
      expect(names.choices, ['Clock', 'World Clock', 'Clock Plus']);
      expect(await names.reply('the second one'), 'Opening World Clock. Next time I will use that for "that clock thing".');
      expect(names.choices, isEmpty);
      expect(await go('that clock thing'), 'Opening World Clock.');
      expect(await names.reply('no, I meant Clock Plus'), startsWith('Opening Clock Plus.'));
      expect(await go('that clock thing'), 'Opening Clock Plus.');
      expect(did, ['World Clock', 'World Clock', 'Clock Plus', 'Clock Plus']);
      expect(await names.reply('ask me next time'), contains('I will ask which one'));
      expect(await go('that clock thing'), startsWith('Did you mean'));
    });

    test('a pick that failed is not kept, and one that asks again asks plainly', () async {
      final names = HaleyNameMatch();
      await names.choose('app', 'it', ['Alpha', 'Bravo'], (n) async => 'I could not open $n.');
      expect(await names.reply('Alpha'), 'I could not open Alpha.');
      expect(await names.taught('app', 'it'), isNull);
      await names.choose('call', 'sam', ['Sam Lee', 'Samantha Cole'],
          (n) => names.choose('number', n, ['the one ending 1 2', 'the one ending 3 4'], (p) async => 'Calling $p.'));
      expect(await names.reply('Sam Lee'), 'Did you mean the one ending 1 2 or the one ending 3 4?');
      expect(await names.reply('34'), startsWith('Calling the one ending 3 4.'));
      expect(await names.taught('call', 'sam'), 'Sam Lee');
    });

    test('"no, I meant" takes back what the first pick did, or says that it still stands', () async {
      const channel = MethodChannel('haley/undo');
      final bus = TestWidgetsFlutterBinding.ensureInitialized().defaultBinaryMessenger;
      var how = 'done', undone = 0;
      bus.setMockMethodCallHandler(channel, (call) async {
        if (call.method != 'undo') return null;
        undone++;
        expect((call.arguments as Map)['only'], startsWith('one-'), reason: 'only what that pick did');
        return {'how': how, 'say': 'x'};
      });
      addTearDown(() => bus.setMockMethodCallHandler(channel, null));
      final names = HaleyNameMatch();
      Future<String> add() => names.choose('note', 'list', ['Grocery', 'Camping'], (n) async {
            HaleyUndo.instance.did(() async => const Undone.done('back'));
            return 'Added to $n.';
          });
      await add();
      await names.reply('Grocery');
      expect(await names.reply('no, I meant Camping'), isNot(contains('still stands')));
      expect(undone, 1);
      how = 'gone';
      expect(await names.reply('no, I meant the other one'), contains('it still stands'));
      // Something newer was done since: the phone's list refuses (HaleyUndoLogTest, newestIs).
      HaleyUndo.instance.did(() async => const Undone.done('newer'));
      expect(await names.reply('no, I meant the other one'), contains('it still stands'));
      expect(undone, 3);
      // A pick that only opened something has nothing to take back.
      await names.choose('app', 'it', ['Alpha', 'Bravo'], (n) async => 'Opening $n.');
      await names.reply('Alpha');
      expect(await names.reply('no, I meant Bravo'), isNot(contains('still stands')));
      expect(undone, 3);
    });

    test('the name of a choice is that choice, though another one is close (the notes buttons, Dec 12)', () async {
      final names = HaleyNameMatch();
      for (final said in ["Haley's notes", 'haleys notes', 'your notes app']) {
        names.ask('x', 'my notes', ['your notes app', "Haley's notes"], (n) async => n);
        expect(HaleyNameMatch.plain((await names.reply(HaleyHeard.normalize(said)))!), HaleyNameMatch.plain(said));
      }
    });

    test('a wrong direct call is ended before the right one is placed', () async {
      final names = HaleyNameMatch();
      await names.choose('call', 'sam', ['Sam Lee', 'Samantha Cole'], (n) async {
        names.did({'launch': 'tel:$n', 'directCall': true, if (names.endCallFirst) 'endCallFirst': true});
        return 'Calling $n.';
      });
      await names.reply('Sam Lee');
      expect(names.takeDid()!['endCallFirst'], isNull);
      await names.reply('no, I meant Samantha Cole');
      expect(names.takeDid(), {'launch': 'tel:Samantha Cole', 'directCall': true, 'endCallFirst': true});
    });

    test('a choice that is gone is asked again, and the same name twice can be told apart', () async {
      final names = HaleyNameMatch();
      await names.remember('app', 'mail', 'Old Mail');
      expect(await names.choose('app', 'mail', HaleyNameMatch.unique(['Mail', 'Mail']), (n) async => n), 'Did you mean Mail or Mail, number 2?');
      expect(await names.reply('number two'), startsWith('Mail, number 2'));
    });
  });
}
