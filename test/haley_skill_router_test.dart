// The skill router: a short list from the skill book, the model's pick read back, and a
// question first for anything that sends, deletes or spends.
import 'dart:async';

import 'package:flutter_test/flutter_test.dart';
import 'package:private_agent/services/device_semantic_scorer.dart';
import 'package:private_agent/services/haley_skill_book.dart';
import 'package:private_agent/services/haley_skill_router.dart';
import 'package:private_agent/services/haley_skill_run.dart';

void main() {
  List<String> ids(String said, {List<String> on = const []}) =>
      [for (final s in HaleySkillRouter.shortlist(said, onScreen: on)) s.id];

  test('the right skill is on the short list for loosely worded requests', () {
    const wanted = {
      'pull up whatever is in my drive': ['online.drive'],
      'got any snaps of my dog on here': ['media.photo_search', 'media.phone_photos'],
      'give me ten minutes on the clock': ['plan.timer', 'plan.alarm'],
      'wake me at half six tomorrow': ['plan.alarm'],
      'jot down that the furnace filter is 16 by 25': ['plan.notes', 'memory.save'],
      'what do I have going on friday': ['plan.calendar'],
      'shoot alary a message saying dinner is at six': ['phone.messages'],
      'is my wifi on': ['phone.settings', 'phone.status'],
    };
    final missed = <String>[];
    wanted.forEach((said, any) {
      final got = ids(said);
      if (!any.any(got.contains)) missed.add('$said -> $got');
    });
    expect(missed, isEmpty, reason: missed.join('\n'));
  });

  test('a skill near in meaning joins the list; without the small model the words alone do', () async {
    const said = 'my screen is blinding me';
    List<String> names(List<HaleySkill> l) => [for (final s in l) s.id];
    expect(ids(said), isNot(contains('phone.settings')));
    Future<List<double>> near(String q, List<String> keys, List<String> lines) async =>
        [for (final k in keys) k == 'skill:phone.settings' ? 0.1 : 0.0];
    expect(names((await HaleySkillRouter.candidates(said, rank: near)).of), containsAll([...ids(said), 'phone.settings']));
    // Nothing in common and near nothing: plain talk, and no router is asked.
    Future<List<double>> all(double v, List<String> keys) async => [for (final _ in keys) v];
    expect(ids('I feel lonely tonight'), isEmpty);
    expect((await HaleySkillRouter.candidates('I feel lonely tonight', rank: (q, k, l) => all(0.35, k))).of, isEmpty);
    expect((await HaleySkillRouter.candidates('I feel lonely tonight', rank: (q, k, l) => all(0.44, k))).of, isNotEmpty);
    for (final rank in <SemanticBatch>[
      (q, k, l) async => throw StateError('no model'),
      (q, k, l) async => const [1],
      (q, k, l) => Completer<List<double>>().future,
    ]) {
      expect(names((await HaleySkillRouter.candidates(said, rank: rank, wait: const Duration(milliseconds: 20))).of), ids(said));
    }
  });

  test('what is on screen is always offered', () {
    expect(ids('go to the one after this', on: ['media.picture_board']), contains('media.picture_board'));
  });

  test('the reply is read: a listed skill, chat, or nothing', () {
    final short = HaleySkillRouter.shortlist('give me ten minutes on the clock');
    final timer = short.firstWhere((s) => s.id.startsWith('plan.'));
    final pick = HaleySkillRouter.parse('SKILL: ${timer.id}\nREQUEST: "set a timer for 10 minutes"', short);
    expect(pick!.skill, timer);
    expect(pick.request, 'set a timer for 10 minutes');
    expect(HaleySkillRouter.parse('SKILL: chat\nREQUEST: tell me', short)!.skill, isNull);
    expect(HaleySkillRouter.parse('SKILL: made.up\nREQUEST: do it', short), isNull);
    expect(HaleySkillRouter.parse('I am not sure.', short, fallback: timer), isNull);
    expect(HaleySkillRouter.parse('REQUEST: set a timer for 10 minutes', short, fallback: timer)!.skill, timer);
  });

  test('sending, deleting and spending are asked about first', () {
    final by = {for (final s in HaleySkillBook.all) s.id: s};
    expect(HaleySkillRouter.confirmFirst(by['phone.messages']!, 'text Brenda that I am late'), isTrue);
    expect(HaleySkillRouter.confirmFirst(by['plan.timer']!, 'cancel the timer'), isFalse);
    expect(HaleySkillRouter.confirmFirst(by['media.phone_photos']!, 'show my photos'), isFalse);
  });

  test('the router names a skill; its title never takes the place of the owner\'s words', () {
    final status = HaleySkillBook.all.firstWhere((s) => s.id == 'models.status');
    final pick = HaleySkillRouter.parse('SKILL: models.status\nREQUEST: ${status.title}', [status], said: 'pull up my models');
    expect(pick!.request, 'pull up my models');
  });

  test('a question about the world is asked of no router; one about the owner or the phone is', () {
    for (final said in ['Why is the sky blue?', 'how does a rainbow form', 'who invented the telephone', "what's the capital of Peru"]) {
      expect(aboutTheWorld(said), isTrue, reason: said);
    }
    for (final said in ['why is my phone so slow', "what's that song", 'what is on the screen', 'how do I share this', 'what did Sam say to me', 'pull up my models page']) {
      expect(aboutTheWorld(said), isFalse, reason: said);
    }
  });

  test('a page of hers named in any words is one of the choices, and a title is never the request', () {
    for (final said in ['pull up my models page', 'lemme peek at the wake settings', 'i wanna see model selection']) {
      expect(HaleySkillRouter.shortlist(said).map((s) => s.id), contains('app.open_page'), reason: said);
    }
    final status = HaleySkillBook.all.firstWhere((s) => s.id == 'models.status');
    expect(HaleySkillRouter.onlyTitle('List installed models files', status), isTrue);
    expect(HaleySkillRouter.onlyTitle('which models are ready for pictures', status), isFalse);
  });
}
