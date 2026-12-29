import 'dart:convert';
import 'package:flutter/foundation.dart'
    show debugDefaultTargetPlatformOverride;
import 'package:archive/archive.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:private_agent/services/haley_slides.dart';
import 'package:private_agent/services/haley_document_tools.dart';
import 'package:private_agent/services/haley_first_slice.dart';
import 'package:private_agent/services/haley_headless_turn.dart';
import 'package:private_agent/services/haley_questions.dart';
import 'support/haley_both_ways.dart';

void main() {
  final binding = TestWidgetsFlutterBinding.ensureInitialized();
  test('append then rename by presentation order and preserve the rest', () {
    final deck = Archive();
    void add(String path, String xml) =>
        deck.addFile(ArchiveFile.bytes(path, utf8.encode(xml)));
    add(
      'ppt/presentation.xml',
      '<p:presentation xmlns:p="urn:p"><p:sldIdLst/></p:presentation>',
    );
    add('ppt/_rels/presentation.xml.rels', '<Relationships/>');
    add('[Content_Types].xml', '<Types/>');
    add('ppt/slideLayouts/slideLayout1.xml', '<layout/>');
    add('ppt/slides/slide1.xml', '<unused/>');
    final first = HaleySlides.revise(
      ZipEncoder().encodeBytes(deck),
      HaleySlides.match('add a slide about Sales')!,
    );
    final second = HaleySlides.revise(
      first,
      HaleySlides.match("change slide 1's title to Sales & Costs")!,
    );
    final zip = ZipDecoder().decodeBytes(second);
    String read(String name) => utf8.decode(zip.findFile(name)!.content);
    expect(read('ppt/slides/slide2.xml'), contains('Sales &amp; Costs'));
    expect(read('ppt/slides/slide1.xml'), '<unused/>');
    expect(read('[Content_Types].xml'), contains('/ppt/slides/slide2.xml'));
    expect(
      () => HaleySlides.revise(
        first,
        HaleySlides.match('change the title on slide 2 to Sales')!,
      ),
      throwsRangeError,
    );
  });
  test('bullet and larger text change only their target slide copy', () {
    final deck = Archive();
    void add(String path, String xml) =>
        deck.addFile(ArchiveFile.bytes(path, utf8.encode(xml)));
    add(
      'ppt/presentation.xml',
      '<p:presentation xmlns:p="urn:p"><p:sldIdLst/></p:presentation>',
    );
    add('ppt/_rels/presentation.xml.rels', '<Relationships/>');
    add('[Content_Types].xml', '<Types/>');
    add('ppt/slideLayouts/slideLayout1.xml', '<layout/>');
    var original = ZipEncoder().encodeBytes(deck);
    for (final title in ['North', 'South', 'West']) {
      original = HaleySlides.revise(
        original,
        HaleySlides.match('add a slide about $title')!,
      );
    }
    final untouched = List<int>.of(original);
    final edit = HaleySlides.match('add a bullet to slide 2 saying Q3 & Q4')!;
    final withBullet = HaleySlides.revise(original, edit);
    final afterSize = HaleySlides.revise(
      withBullet,
      HaleySlides.match("make slide 3's text bigger")!,
    );
    String part(List<int> bytes, int slide) => utf8.decode(
      ZipDecoder()
          .decodeBytes(bytes)
          .findFile('ppt/slides/slide$slide.xml')!
          .content,
    );
    expect(original, untouched);
    expect(part(afterSize, 1), part(original, 1));
    expect(part(afterSize, 2), part(withBullet, 2));
    expect(part(afterSize, 2), contains('Q3 &amp; Q4'));
    expect(part(afterSize, 2), contains('a:buChar'));
    expect(part(original, 2), isNot(contains('Q3')));
    expect(part(afterSize, 3), contains('sz="4320"'));
    expect(part(afterSize, 3), contains('West'));
    expect(part(original, 3), isNot(contains('sz=')));
    expect(
      () => HaleySlides.revise(
        original,
        HaleySlides.match('make slide 4’s text bigger')!,
      ),
      throwsRangeError,
    );
  });
  testWidgets('real card and app routes for owner commands', (tester) async {
    final h = (await tester.runAsync(
      () => HaleyBothWays.start(binding, standIn: false),
    ))!;
    final chosen = <Object?>[];
    h.answers['com.local.haley/local_voice.voices'] = (_) => [
      {'label': 'George (British, male)', 'available': true, 'id': 'voice1'},
    ];
    h.answers['com.local.haley/local_voice.setVoice'] = (id) {
      chosen.add(id);
      return true;
    };
    h.answers['haley/files.chosenFolder'] = (_) => null;
    await tester.runAsync(() async {
      await h.card('use a deeper voice', unlocked: false);
      expect(chosen, isEmpty);
      for (final request in [
        'use a deeper voice',
        'change your voice to George',
        'nearest pharmacy',
        'how far is Boston',
        'add a slide about costs',
        "change slide 3's title to Results",
        'add a bullet to slide 2 saying Q3 & Q4',
        "make slide 3's text bigger",
        'set my ringtone to Rain',
      ]) {
        for (final card in [true, false]) {
          final said = card ? await h.card(request) : await h.screen(request);
          final reason = '$request card=$card $said ${h.spoken}';
          if (request.contains('slide'))
            expect(said, 'haley/files.chosenFolder', reason: reason);
          if (request.contains('pharmacy') || request.contains('Boston'))
            expect(h.spoken.toLowerCase(), contains('online'), reason: reason);
          if (request.contains('ringtone')) {
            if (card) {
              expect(h.result['launch'], 'haley-app');
              expect(h.result['words'], request);
            } else {
              expect(h.spoken, contains('Permissions'), reason: reason);
            }
          }
        }
      }
      expect(chosen, ['voice1', 'voice1', 'voice1', 'voice1']);
      var folder = 'Documents/Test decks';
      var reads = 0;
      h.answers['haley/files.chosenFolder'] = (_) => folder;
      h.answers['haley/files.list'] = (_) => [
        {
          'directory': false,
          'name': 'Test deck.pptx',
          'path': '$folder/Test deck.pptx',
        },
      ];
      h.answers['haley/files.readPresentation'] = (args) {
        expect((args as Map)['path'], '$folder/Test deck.pptx');
        reads++;
        return null;
      };
      for (final card in [true, false]) {
        if (card) {
          await h.card('add a bullet to slide 2 saying Test only');
        } else {
          await h.screen('add a bullet to slide 2 saying Test only');
        }
        expect(
          h.spoken,
          contains('Say yes to save the copy'),
          reason: 'card=$card',
        );
        HaleyQuestions.instance.clear();
        HaleyHeadlessTurn.cardUnlocked = true;
        Future<String> request(String words) async {
          final route = firstSliceAnswerers(withoutScreen: card).firstWhere(
            (r) => r.answerer.name == 'owner_actions' && r.wants(words),
          );
          final answer = await route.answerer.answer(words);
          return answer!.spoken;
        }

        Future<void> reply(String words) async {
          final docs = HaleyDocumentTools.instance;
          docs.markDelivered();
          expect(await docs.ownerReply(words), isNotNull);
        }

        final before = reads;
        expect(
          await request('add a bullet to slide 2 saying Test only'),
          contains('Say yes to save the copy'),
        );
        expect(reads, before);
        await reply('no');
        expect(reads, before);
        expect(
          await request("make slide 3's text bigger"),
          contains('Say yes to save the copy'),
        );
        expect(reads, before);
        await reply('yes');
        expect(reads, before + 1);
        await request("make slide 3's text bigger");
        folder = '$folder changed';
        await reply('yes');
        expect(reads, before + 1);
      }
    });
    debugDefaultTargetPlatformOverride = null;
  });
}
