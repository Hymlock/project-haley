import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:private_agent/services/haley_first_slice.dart';
import 'package:private_agent/services/haley_ops.dart';
import 'package:private_agent/services/haley_skill_book.dart';
import 'package:shared_preferences/shared_preferences.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  test('every built skill names what serves it, and everything here serves something', () {
    expect([for (final s in HaleySkillBook.all) if (s.status != SkillStatus.notBuilt && HaleyOps.serving(s).isEmpty) s.id], isEmpty);
    expect(HaleyOps.byId.length, HaleyOps.all.length, reason: 'an id is used twice');
    final skills = {for (final s in HaleySkillBook.all) s.id};
    expect([
      for (final o in HaleyOps.all)
        for (final s in o.skills)
          if (s.endsWith('*') ? !skills.any((id) => id.startsWith(s.substring(0, s.length - 1))) : !skills.contains(s)) '${o.id}: $s',
    ], isEmpty, reason: 'names a skill that is not in the book');
  });

  test('every skill says what it does, once, and nothing is said about a skill that is not there', () {
    expect([for (final s in HaleySkillBook.all) if (s.status != SkillStatus.notBuilt && HaleyOps.effects(s.id).isEmpty) s.id], isEmpty);
    final said = HaleyOps.effectRows;
    expect(said.toSet().length, said.length, reason: 'a skill is in two rows: ${[for (final s in said.toSet()) if (said.where((x) => x == s).length > 1) s]}');
    final skills = {for (final s in HaleySkillBook.all) s.id};
    expect([for (final s in said) if (!skills.contains(s)) s], isEmpty);
  });

  test('what asks first follows what the request would do, not the name of the skill', () {
    bool asks(String skill, String words) => HaleyOps.effectsOf(skill, words).any((e) => e.needsYes);
    for (final (skill, words, want) in [
      ('phone.messages', 'tell Brenda I am late', true),
      ('phone.messages', 'send a text to Brenda', true),
      ('phone.messages', 'read my messages', false),
      ('phone.messages', 'read my texts and reply to Brenda', true),
      ('online.mail_account', 'check my email', false),
      ('online.mail_account', 'email Brenda that I am late', true),
      ('online.drive', 'upload the report to my drive', true),
      ('near.cast', 'print this page', true),
      ('near.cast', 'play this on the tv', false),
      ('phone.do_on_screen', 'order a pizza in the app', true),
      ('phone.do_on_screen', 'turn on dark mode in the app', false),
      ('phone.call', 'ring Brenda', true),
      // Their names or titles say call, shared and delete; what they do does not.
      ('phone.call_answer', 'answer the call', false),
      ('file.shared', 'what files did I share with you', false),
      ('models.selection', 'use the small model for chat', false),
      ('models.selection', 'delete the small model', true),
      ('file.delete', 'delete the report', true),
      ('a skill that never said', 'hello', true),
    ]) {
      expect(asks(skill, words), want, reason: '$skill: $words');
    }
  });

  test('every shared answerer has its id, with the surface it really runs on', () {
    Set<String> named(bool card) => {for (final a in firstSliceAnswerers(withoutScreen: card)) a.answerer.name};
    final screen = named(false), card = named(true);
    expect({for (final o in HaleyOps.all) if (o.answerer) o.id}, {...screen, ...card});
    for (final o in HaleyOps.all.where((o) => o.answerer)) {
      expect(o.place, !screen.contains(o.id) ? OpPlace.cardOnly : card.contains(o.id) ? OpPlace.both : OpPlace.screenOnly, reason: o.id);
    }
  });

  test('two answerers for one request: whose it is, is written down, and the order keeps to it', () {
    SharedPreferences.setMockInitialValues({});
    debugDefaultTargetPlatformOverride = TargetPlatform.android;
    addTearDown(() => debugDefaultTargetPlatformOverride = null);
    final rows = {for (final (a, b, _) in HaleyOps.ties) '$a > $b'};
    final used = <String>{}, unsaid = <String>{};
    for (final card in [false, true]) {
      final all = firstSliceAnswerers(withoutScreen: card);
      for (final line in File('test/coverage/requests.txt').readAsLinesSync()) {
        if (!line.contains('|') || line.startsWith('#')) continue;
        final words = line.substring(line.indexOf('|') + 1).trim();
        final who = {for (final a in all) if (a.wants(words)) a.answerer.name}.toList();
        for (final other in who.skip(1)) {
          final row = '${who.first} > $other';
          rows.contains(row) ? used.add(row) : unsaid.add('$row: $words');
        }
      }
    }
    debugDefaultTargetPlatformOverride = null;
    expect(unsaid, isEmpty, reason: 'say in HaleyOps.ties whose request this is');
    expect(rows.difference(used), isEmpty, reason: 'no request needs these any more');
  });

  test('what needs her screen is listed with its reason, and the list does not grow', () {
    expect({for (final o in HaleyOps.all) if (o.place == OpPlace.screenOnly) o.id}, HaleyOps.needsScreen.keys.toSet());
    expect(HaleyOps.needsScreen.length, lessThanOrEqualTo(12), reason: 'make it run on the card, or have the reason reviewed');
  });

  test('an answer is never read as done from its words, and only an untouched request moves on', () {
    final said = HaleyOutcome.of('files', 'Done. Moved it.', null);
    expect((said.state, said.worked, said.mayTryNext), (TurnState.unreported, false, false));
    expect(HaleyOutcome.of('files', null, null).mayTryNext, isTrue);
    final done = HaleyOutcome.of('learned_meaning', 'Opening it.', {'outcome': 'done', 'launch': 'calendar-app'});
    expect(done.worked, isTrue);
    expect(done.extra, {'launch': 'calendar-app'});
    for (final s in TurnState.values) {
      expect(HaleyOutcome(s).mayTryNext, s == TurnState.notMine);
    }
  });
}
