import 'dart:convert';
import 'dart:typed_data';
import 'package:archive/archive.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:flutter/foundation.dart'
    show debugDefaultTargetPlatformOverride;
import 'package:private_agent/services/haley_report_copies.dart';
import 'package:private_agent/services/haley_document_tools.dart';
import 'package:private_agent/services/haley_first_slice.dart';
import 'package:private_agent/services/haley_headless_turn.dart';
import 'package:private_agent/services/haley_questions.dart';
import 'support/haley_both_ways.dart';

void main() {
  final binding = TestWidgetsFlutterBinding.ensureInitialized();
  Uint8List bytes(String text) => Uint8List.fromList(utf8.encode(text));
  test(
    'text edits preserve the source and do not replace link or Markdown code',
    () {
      final source = bytes("Teh enviroment.\r\n`teh` https://teh.example/\r\n");
      final corrections = HaleyReportCopies.revise(source, 'md');
      expect(
        utf8.decode(corrections.bytes),
        "The environment.\r\n`teh` https://teh.example/\r\n",
      );
      expect(corrections.corrections, {
        'teh': 'the',
        'enviroment': 'environment',
      });
      final addition = HaleyReportCopies.revise(
        source,
        'md',
        paragraph: 'A separate paragraph.',
      );
      expect(
        utf8.decode(addition.bytes),
        "${utf8.decode(source)}\r\nA separate paragraph.\r\n",
      );
    },
  );
  test(
    'docx revisions preserve its formatting, other parts and section footer',
    () {
      final deck = Archive();
      deck.addFile(
        ArchiveFile.bytes(
          'word/document.xml',
          bytes(
            '<w:document xmlns:w="http://schemas.openxmlformats.org/wordprocessingml/2006/main">'
            '<w:body><w:p><w:r><w:rPr><w:b/></w:rPr><w:t>Teh report</w:t></w:r></w:p>'
            '<w:sectPr/></w:body></w:document>',
          ),
        ),
      );
      deck.addFile(ArchiveFile.bytes('word/media/synthetic.bin', [1, 2, 3]));
      final original = ZipEncoder().encodeBytes(deck);
      final snapshot = original.toList();
      final fixed = HaleyReportCopies.revise(original, 'docx');
      final after = HaleyReportCopies.revise(
        fixed.bytes,
        'docx',
        paragraph: 'Costs & dates.',
      );
      final zip = ZipDecoder().decodeBytes(after.bytes);
      final xml = utf8.decode(zip.findFile('word/document.xml')!.content);
      expect(original, snapshot);
      expect(xml, contains('The report'));
      expect(xml, contains('<w:b/>'));
      expect(
        xml.indexOf('Costs &amp; dates.'),
        lessThan(xml.indexOf('<w:sectPr')),
      );
      expect(zip.findFile('word/media/synthetic.bin')!.content, [1, 2, 3]);
    },
  );
  testWidgets('both owner surfaces review exact corrections before any copy', (
    tester,
  ) async {
    final h = (await tester.runAsync(
      () => HaleyBothWays.start(binding, standIn: false),
    ))!;
    h.answers['haley/files.chosenFolder'] = (_) => 'Documents/Test reports';
    h.answers['haley/files.list'] = (_) => [
      {
        'directory': false,
        'name': 'Report.docx',
        'path': 'Documents/Test reports/Report.docx',
      },
      {
        'directory': false,
        'name': 'Report.txt',
        'path': 'Documents/Test reports/Report.txt',
      },
    ];
    var reads = 0;
    var body = 'Teh private test report.';
    h.answers['haley/files.readReport'] = (args) {
      expect((args as Map)['path'], 'Documents/Test reports/Report.txt');
      reads++;
      return bytes(body);
    };
    await tester.runAsync(() async {
      for (final card in [true, false]) {
        final before = reads;
        if (card) {
          await h.card('fix the spelling in my report');
        } else {
          await h.screen('fix the spelling in my report');
        }
        expect(
          h.spoken,
          contains('More than one report'),
          reason: 'card=$card',
        );
        expect(reads, before);
        if (card) {
          await h.card('fix the spelling in my report.txt');
        } else {
          await h.screen('fix the spelling in my report.txt');
        }
        expect(h.spoken, contains('"teh" to "the"'), reason: 'card=$card');
        expect(h.spoken, contains('Say yes to save an edited copy'));
        expect(reads, before + 1);
        HaleyQuestions.instance.clear();
        HaleyHeadlessTurn.cardUnlocked = true;
        final handler = firstSliceAnswerers(withoutScreen: card).firstWhere(
          (r) =>
              r.answerer.name == 'owner_actions' &&
              r.wants('fix the spelling in my report.txt'),
        );
        await handler.answerer.answer('fix the spelling in my report.txt');
        expect(reads, before + 2);
        body = 'Teh report changed after preview number $reads.';
        HaleyDocumentTools.instance.markDelivered();
        expect(
          (await HaleyDocumentTools.instance.ownerReply('yes'))?.spoken,
          contains('original changed'),
        );
        expect(reads, before + 3);
        expect(h.asked, isEmpty);
      }
      var drafted = 0;
      h.answers['com.local.haley/embedded_chat.chat'] = (args) {
        expect('$args', contains('delivery milestones'));
        expect('$args', isNot(contains(body)));
        drafted++;
        return 'The delivery milestones help track what still needs to be finished.';
      };
      await h.card(
        'add a paragraph about delivery milestones to my report.txt',
      );
      expect(h.spoken, contains('The delivery milestones help track'));
      expect(h.spoken, contains('Say yes to save an edited copy'));
      await h.screen(
        'add a paragraph about delivery milestones to my report.txt',
      );
      expect(h.spoken, contains('The delivery milestones help track'));
      expect(h.spoken, contains('Say yes to save an edited copy'));
      expect(drafted, 2);
      HaleyQuestions.instance.clear();
    });
    debugDefaultTargetPlatformOverride = null;
  });
}
