// Card commands are the same for every kind of card (owner, Dec 11), done at once with no queue card.
import 'package:flutter_test/flutter_test.dart';
import 'package:private_agent/services/haley_card_talk.dart';

void main() {
  // Opened in this order; the document is in front.
  const table = [
    CardRef('l:1', 'picture', layer: true),
    CardRef('p:1', 'sound'),
    CardRef('l:2', 'picture', layer: true),
    CardRef('p:2', 'code'),
    CardRef('p:3', 'sound', docked: true, folded: true),
    CardRef('p:4', 'chart'),
    CardRef('p:5', 'recording'),
    CardRef('p:6', 'document'),
  ];
  var now = DateTime(2026, 12, 11, 18);
  late CardTalk talk;
  setUp(() => talk = CardTalk(now: () => now));
  String? said(String words, {List<CardRef> cards = table, String front = 'p:6'}) {
    final p = talk.plan(words, cards, front);
    if (p == null) return null;
    if (p.jobs.isEmpty) return p.say;
    return [for (final j in p.jobs) '${j.act.name}${j.edge == null ? '' : ' ${j.edge}'} ${CardTalk.names(j.cards, cards)}'].join('; ');
  }

  test('several cards of any kind', () {
    for (final (words, want) in [
      ('Close pictures one and two', 'close pictures 1 and 2'),
      ('Close sounds one and two.', 'close sounds 1 and 2'),
      ('close sound one and picture two', 'close sound 1 and picture 2'),
      ('close the document and the chart', 'close chart 1 and document 1'),
      ('close the first and second sound', 'close sounds 1 and 2'),
      ('close these two sounds', 'close sounds 1 and 2'),
      ('dock all two pictures on the left', 'dock left pictures 1 and 2'),
      ('get rid of the last two', 'close recording 1 and document 1'),
      ('close cards 2 through 4', 'close sound 1, picture 2 and code 1'),
      ('close the first, third and fifth cards', 'close pictures 1 and 2 and sound 2'),
      ('dismiss all the sounds except sound two', 'close sound 1'),
      ('close everything but the document', 'close pictures 1 and 2, sounds 1 and 2, code 1, chart 1 and recording 1'),
      ('close the recording', 'close recording 1'),
      ('close it', 'close document 1'),
      ('close this card', 'close document 1'),
      ('please close the last one', 'close document 1'),
      ('dock the recording and the code on the right', 'dock right code 1 and recording 1'),
      ('move the chart to the left', 'dock left chart 1'),
      ('move both sounds to the bottom edge', 'dock bottom sounds 1 and 2'),
      ('put sound one at the bottom', 'dock bottom sound 1'),
      ('stick the chart at the top of the screen', 'dock top chart 1'),
      ('undock sound two', 'undock sound 2'),
      ('make sound one and the chart a little bigger', 'bigger sound 1 and chart 1'),
      ('shrink the document', 'smaller document 1'),
      ('bring the code to the front', 'front code 1'),
      ('send the document to the back', 'back document 1'),
      ('fold the chart and the recording', 'fold chart 1 and recording 1'),
      ('unfold the second sound', 'unfold sound 2'),
      ('make the document normal size', 'reset document 1'),
      ('open sound two', 'open sound 2'),
      ('duplicate picture one', 'duplicate picture 1'),
    ]) {
      expect(said(words), want, reason: words);
    }
  });

  test('organize and play use proven song and effect kinds, not titles', () {
    const mixed = [
      CardRef('p:1', 'sound'),
      CardRef('p:2', 'song'),
      CardRef('p:3', 'recording'),
      CardRef('p:4', 'audio'),
      CardRef('l:1', 'picture', layer: true),
    ];
    List<String>? ids(String words) =>
        talk.plan(words, mixed, 'l:1')?.jobs.single.cards.map((c) => c.key).toList();
    expect(ids('organize my songs'), ['p:2']);
    expect(ids('organize my sounds'), ['p:1']);
    expect(ids('organize my audio'), ['p:1', 'p:2', 'p:3', 'p:4']);
    expect(ids('organize audio cards'), ['p:1', 'p:2', 'p:3', 'p:4']);
    expect(ids('organize sound cards'), ['p:1']);
    expect(ids('organize recording cards'), ['p:3']);
    expect(ids('play song one'), ['p:2']);
    expect(ids('play sound one'), ['p:1']);
    expect(ids('organize all'), ['p:1', 'p:2', 'p:3', 'p:4', 'l:1']);
  });

  test('organize only the requested Office subtype and known PDF, never unrelated cards', () {
    const mixed = [
      CardRef('p:word', 'office', subtype: 'word'),
      CardRef('p:excel', 'office', subtype: 'excel'),
      CardRef('p:ppt', 'office', subtype: 'powerpoint'),
      CardRef('p:unknown', 'office'),
      CardRef('p:pdf', 'document', subtype: 'pdf'),
      CardRef('p:doc', 'document'),
      CardRef('l:1', 'picture', layer: true),
    ];
    List<String>? ids(String words) =>
        talk.plan(words, mixed, 'l:1')?.jobs.expand((job) => job.cards).map((c) => c.key).toList();
    expect(ids('organize office cards'), ['p:word', 'p:excel', 'p:ppt', 'p:unknown']);
    expect(ids('organize word cards'), ['p:word']);
    expect(ids('organize excel cards'), ['p:excel']);
    expect(ids('organize powerpoint cards'), ['p:ppt']);
    expect(ids('organize pdf cards'), ['p:pdf']);
    expect(ids('organize document cards'), ['p:word', 'p:excel', 'p:ppt', 'p:unknown', 'p:pdf', 'p:doc']);
    // A live Office card is a document card too (owner, Dec 27: "close the document" closes it).
    expect(ids('close document cards'), ['p:word', 'p:excel', 'p:ppt', 'p:unknown', 'p:pdf', 'p:doc']);
    expect(talk.plan('close the document', const [CardRef('p:word', 'office', subtype: 'word'), CardRef('l:1', 'picture', layer: true)], 'l:1')
        ?.jobs.single.cards.single.key, 'p:word');
    expect(ids('organize all cards by type'), mixed.map((c) => c.key).toList());
    // Named as cards, the typed cards take every card command (owner, Dec 11-12: every command
    // on every card); "close the Word document" without "card" stays the document's own.
    expect(ids('close word cards'), ['p:word']);
    expect(ids('close the word document'), isNull);
    expect(talk.plan('organize word cards', [mixed[1]], 'p:excel')?.jobs, isEmpty);
  });

  test('typed Office/PDF aliases resize only their exact cards', () {
    const mixed = [
      CardRef('p:word', 'office', subtype: 'word'),
      CardRef('p:excel', 'office', subtype: 'excel'),
      CardRef('p:ppt', 'office', subtype: 'powerpoint'),
      CardRef('p:unknown', 'office'),
      CardRef('p:pdf', 'document', subtype: 'pdf'),
      CardRef('p:doc', 'document'),
      CardRef('l:1', 'picture', layer: true),
    ];
    for (final (words, act, keys) in [
      ('make the Office card bigger', CardAct.bigger, ['p:unknown']),
      ('make the Office cards bigger', CardAct.bigger, ['p:word', 'p:excel', 'p:ppt', 'p:unknown']),
      ('make the Word card smaller', CardAct.smaller, ['p:word']),
      ('make the Excel card bigger', CardAct.bigger, ['p:excel']),
      ('make the PowerPoint card normal size', CardAct.reset, ['p:ppt']),
      ('make the PDF card bigger', CardAct.bigger, ['p:pdf']),
      ('make the PDF card smaller', CardAct.smaller, ['p:pdf']),
      ('make the PDF card normal size', CardAct.reset, ['p:pdf']),
    ]) {
      final job = talk.plan(words, mixed, 'l:1')!.jobs.single;
      expect(job.act, act, reason: words);
      expect(job.cards.map((c) => c.key).toList(), keys, reason: words);
    }
    // Named as cards, they take every card command too, as every card does.
    for (final (words, act, keys) in [
      ('close Word cards', CardAct.close, ['p:word']),
      ('dock PDF card', CardAct.dock, ['p:pdf']),
    ]) {
      final job = talk.plan(words, mixed, 'l:1')!.jobs.single;
      expect(job.act, act, reason: words);
      expect(job.cards.map((c) => c.key).toList(), keys, reason: words);
    }
    // Without "card", the words are about the file itself.
    for (final words in ['close the Word document', 'open Excel', 'duplicate the PDF']) {
      expect(talk.plan(words, mixed, 'l:1'), isNull, reason: words);
    }
    final missing = talk.plan('make the Word card bigger', [mixed[1], mixed[4]], 'p:excel')!;
    expect(missing.jobs, isEmpty);
    expect(missing.say, 'There is no word card open.');
  });

  test('several commands in one breath', () {
    for (final (words, want) in [
      ('close the first one and make the second bigger', 'close picture 1; bigger sound 1'),
      ('dock sound one on the left and dock the chart on the right', 'dock left sound 1; dock right chart 1'),
      ('close pictures one and two, then bring the code to the front', 'close pictures 1 and 2; front code 1'),
      ('bring the recording to the front and make it bigger', 'front recording 1; bigger recording 1'),
    ]) {
      expect(said(words), want, reason: words);
    }
  });

  test('"Which one?" is finished by the next words, for any kind', () {
    for (final (ask, reply, want) in [
      ('close a sound', 'the second', 'close sound 2'),
      ('close one of the sounds', 'one', 'close sound 1'),
      ('make a card bigger', 'the chart', 'bigger chart 1'),
      ('dock a picture on the right', 'the first and second', 'dock right pictures 1 and 2'),
      ('close one', 'both sounds', 'close sounds 1 and 2'),
      ('close a sound', 'picture two', 'close picture 2'),
    ]) {
      expect(said(ask), CardTalk.askWhich, reason: ask);
      expect(talk.wants(reply, table, 'p:6'), isTrue, reason: reply);
      expect(said(reply), want, reason: ask);
      expect(talk.waiting, isFalse);
    }
    // Other words drop the question, and so does time.
    expect(said('close a sound'), CardTalk.askWhich);
    expect(said('what time is it'), isNull);
    expect(said('the second'), isNull);
    expect(said('close a sound'), CardTalk.askWhich);
    now = now.add(const Duration(minutes: 1));
    expect(said('the second'), isNull);
    // With only one it could be, there is nothing to ask.
    expect(said('close a chart'), 'close chart 1');
  });

  test('"Which one?" takes several', () {
    expect(said('close a sound'), CardTalk.askWhich);
    expect(said('The first and second'), 'close sounds 1 and 2');
  });

  test('"Which one?" keeps to the cards she asked about', () {
    const three = [CardRef('a', 'sound'), CardRef('b', 'sound'), CardRef('c', 'sound')];
    expect(said('close a sound', cards: three, front: 'c'), CardTalk.askWhich);
    // The first one closed and another opened before the answer: the second is still b.
    final p = talk.plan('the second', const [CardRef('b', 'sound', docked: true), CardRef('c', 'sound'), CardRef('d', 'sound')], 'd')!;
    expect(p.jobs.single.cards.single.key, 'b');
    expect(p.jobs.single.cards.single.docked, isTrue);
    expect(said('close a sound', cards: three, front: 'c'), CardTalk.askWhich);
    final gone = talk.plan('the first', const [CardRef('b', 'sound'), CardRef('c', 'sound')], 'c')!;
    expect(gone.jobs, isEmpty);
    expect(gone.say, contains('not open any more'));
  });

  test('numbers that are not there', () {
    expect(said('close sounds two and three'), 'There are only 2 sounds open.');
    expect(said('close chart 4'), 'There is only one chart card open.');
    expect(said('close the chart and the video'), 'There is no video card open.');
  });

  test('everything else is left alone', () {
    for (final words in [
      'close picture one and text Mom',
      'set an alarm for two and three',
      'close the calculator',
      'close Spotify and open the camera',
      'close everything',
      'delete the recording',
      'delete document one and two',
      'copy the document',
      'restore the document',
      'open document two',
      'open the second one and read it',
      'show my pictures',
      'show my last picture',
      'show my last two pictures',
      'send picture one to Mom',
      'send the document to Dana and the chart to Lee',
      'make a picture of a cat and a dog',
      'make two pictures of a barn',
      'turn the volume down',
      'move my meeting from two to three',
      'clear the queue',
      'hide the dock',
      'take a picture',
      'open my email',
      'close the door to the garage and turn off the light',
      'one and two',
      'the second one',
      'close the video',
      'put the last two on my calendar',
    ]) {
      expect(said(words), isNull, reason: words);
    }
    expect(CardTalk().plan('close it', const [], null), isNull);
  });

  test("the panel's cards alone leave \"open the second one\" to what she just listed", () {
    const own = [CardRef('p:1', 'sound'), CardRef('p:2', 'document')];
    expect(said('open the second one', cards: own, front: 'p:2'), isNull);
    expect(said('open the second card', cards: own, front: 'p:2'), 'open document 1');
    expect(said('close the second one', cards: own, front: 'p:2'), 'close document 1');
  });

  test('what she says back', () {
    String tell(String words) => CardTalk.tell(talk.plan(words, table, 'p:6')!.jobs, table);
    expect(tell('close sounds one and two'), 'Closed sounds 1 and 2.');
    expect(tell('close all the cards'), 'Closed them.');
    expect(tell('dock the code and the chart at the top'), 'Docked code 1 and chart 1 at the top.');
    expect(tell('bring the code to the front'), 'Code 1 is in front.');
    expect(tell('close the first one and make the second bigger'), 'Closed picture 1. Bigger: sound 1.');
  });
}
