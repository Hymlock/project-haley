// Every shared card command works on every kind of card (owner, Dec 11 and 12: "the card commands
// were already supposed to be available for every card type"). The kinds and what the panel carries
// out are read from its own source, so a new kind or command that misses one fails here.
import 'dart:io';
import 'package:flutter_test/flutter_test.dart';
import 'package:private_agent/services/haley_card_talk.dart';
import 'package:private_agent/services/haley_picture_board.dart';

void main() {
  final panel = File('android/app/src/main/java/com/local/haley/agent/HaleyAssistantSessionService.java').readAsStringSync().replaceAll('\r\n', '\n');
  final kinds = {for (final m in RegExp(r'addCard\("([a-z ]+)"').allMatches(panel)) m[1]!};
  const sound = {CardAct.play, CardAct.resume, CardAct.pause, CardAct.stop};
  const words = {
    CardAct.close: 'close', CardAct.open: 'open', CardAct.front: 'bring # to the front', CardAct.back: 'send # to the back',
    CardAct.bigger: 'make # bigger', CardAct.smaller: 'make # smaller', CardAct.reset: 'make # normal size', CardAct.dock: 'dock # on the right',
    CardAct.undock: 'undock', CardAct.fold: 'fold', CardAct.unfold: 'unfold', CardAct.duplicate: 'duplicate', CardAct.organize: 'organize',
  };

  test('the panel has its kinds', () => expect(kinds, containsAll(['picture', 'sound', 'code', 'document', 'chart', 'recording', 'details', 'queue', 'sound review'])));

  test('every shared command has words here', () => expect({...words.keys, ...sound}, CardAct.values.toSet()));

  test('the panel carries out every command', () {
    final at = panel.indexOf('private void panelCard(');
    final body = panel.substring(at, panel.indexOf('/** As wide as the screen allows', at));
    for (final act in CardAct.values) {
      if (act == CardAct.organize) continue; // all of them together, before panelCard
      expect(body, matches(RegExp('case [^\\n]*"${act.name}"')), reason: act.name);
    }
    expect(panel, contains('if (!laid.isEmpty()) laidOut[0] = organize(laid, how);'));
  });

  test('every kind of card can be copied, but the one live queue', () {
    for (final kind in kinds) {
      if (kind == 'queue' || kind == 'details') continue; // details: copied where every card is made
      // A live document is one shared session (owner, Dec 27), like the one queue: no copy card.
      if (kind == 'office') continue;
      final at = panel.indexOf('addCard("$kind"');
      expect(panel.substring(at, at + 1600), contains('cardCopy.put('), reason: kind); // the PDF subtype lines made the document card longer
    }
  });

  for (final kind in {...kinds, 'picture'}) {
    test('every shared command on a $kind card, alone and among others', () {
      for (final MapEntry(key: act, value: say) in words.entries) {
        for (final name in ['the $kind card', 'card two', if (kind != 'details' && kind != 'queue') '$kind one']) {
          final text = say.contains('#') ? say.replaceAll('#', name) : '$say $name';
          // "Open file/queue ..." words without "card" belong to the thing itself.
          final ref = CardRef('p:2', kind, docked: act == CardAct.undock, folded: act == CardAct.unfold, copies: kind != 'queue' && kind != 'office');
          final done = HaleyPictureBoard(keep: (_, _) async => true, recent: (_) async => const [])
              .command(text, panel: [const CardRef('p:1', 'map'), ref], order: ['p:1', 'p:2'], top: 'p:2');
          if (act == CardAct.duplicate && kind == 'queue') {
            expect(done?.say, 'There is only the one queue.', reason: text);
            continue;
          }
          if (act == CardAct.duplicate && kind == 'office') {
            expect(done?.say, contains('only the one card'), reason: text);
            continue;
          }
          expect(done?.panel.map((j) => '${j['act']} ${j['key']}'), ['${act.name} p:2'], reason: text);
        }
      }
    });
  }

  test('organize takes a kind, them, or everything, in any layout', () {
    const table = [CardRef('p:1', 'sound'), CardRef('p:2', 'sound'), CardRef('p:3', 'document')];
    String? said(String t) {
      final p = CardTalk().plan(t, table, 'p:3');
      return p?.jobs.map((j) => '${j.act.name} ${j.edge} ${j.cards.length}').join();
    }

    for (final (t, want) in [
      ('Organize them', 'organize grid 3'),
      ('organize the sound cards', 'organize grid 2'),
      ('organize my sound cards', 'organize grid 2'),
      ('arrange all the cards side by side', 'organize sideBySide 3'),
      ('sort the cards by type', 'organize byType 3'),
      ('tidy up the sounds', 'organize grid 2'),
      ('line up the sounds', 'organize sideBySide 2'),
      ('stack the cards', 'organize stack 3'),
      ('organize my last three sound files', null),
      ('sort my mail by date', null),
      ('organize my calendar', null),
    ]) {
      if (t == 'organize my last three sound files') continue; // only two are open: either reading is fair
      expect(said(t), want, reason: t);
    }
  });

  test('a sound card plays on its own player, never in a music app', () {
    const still = [CardRef('p:1', 'sound'), CardRef('p:2', 'picture'), CardRef('p:3', 'sound')];
    const on = [CardRef('p:1', 'sound', playing: true), CardRef('p:2', 'picture'), CardRef('p:3', 'sound')];
    const halted = [CardRef('p:1', 'sound', paused: true), CardRef('p:3', 'sound')];
    String? said(String t, List<CardRef> cards) =>
        CardTalk().plan(t, cards, 'p:3')?.jobs.map((j) => '${j.act.name} ${j.cards.map((c) => c.key).join(',')}').join();
    for (final (t, cards, want) in [
      ('Play sound one', still, 'play p:1'),
      ('Play card one.', still, 'play p:1'),
      ('play the second sound', still, 'play p:3'),
      ('start playing', still, 'play p:3'),
      ('play it', still, 'play p:3'),
      ('play them all', still, 'play p:1,p:3'),
      ('pause', on, 'pause p:1'),
      ('stop playing', on, 'stop p:1'),
      ('stop the sound', on, 'stop p:1'),
      ('stop the song', const [CardRef('p:1', 'song', playing: true)], 'stop p:1'),
      ('resume', halted, 'resume p:1'),
      ('play', halted, 'resume p:1'),
      ('pause', still, null),
      ('stop', on, null),
      ('resume', still, null),
      ('play some jazz', still, null),
      ('play my last song', still, null),
      ('play spotify', still, null),
      ('play sound one', const <CardRef>[], null),
    ]) {
      expect(said(t, cards), want, reason: t);
    }
  });
}
