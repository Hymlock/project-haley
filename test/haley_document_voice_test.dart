import 'package:private_agent/services/haley_document_workspace.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:private_agent/services/haley_document_voice.dart';

void main() {
  test('named voice open keeps the exact filename, excluding punctuation', () {
    expect(matchApprovedDocumentName('Open the file Budget 2026.PDF.'),
        'Budget 2026.PDF');
    expect(matchApprovedDocumentName('open photo.webp'), 'photo.webp');
    expect(matchApprovedDocumentName('open workbook.xlsx'), 'workbook.xlsx');
    expect(matchApprovedDocumentName('Open the file Minutes.DOCX.'), 'Minutes.DOCX');
    expect(matchApprovedDocumentName('open Agenda.pptx'), 'Agenda.pptx');
    expect(matchApprovedDocumentName('open Agenda.pptx and share it'), isNull);
  });

  test('every Files format has the same exact voice open', () {
    for (final suffix in HaleyDocumentWorkspace.docExtensions) {
      final name = 'File Exemple${suffix.toUpperCase()}';
      expect(matchApprovedDocumentName('Please open the file $name.'), name);
    }
    expect(matchApprovedDocumentName('open notes.rtf and share it'), isNull);
    expect(matchApprovedDocumentName('open unknown.exe'), isNull);
    expect(matchApprovedDocumentName('open report\u202e.pdf'), isNull);
  });

  test('named voice open does not act on paths, URLs, or inactive wording', () {
    for (final command in [
      "Don't open Budget.pdf",
      'Say open Budget.pdf',
      'open ../Budget.pdf',
      'open https://example.invalid/Budget.pdf',
      r'open C:\Budget.pdf',
      'open .hidden.pdf',
      'open ../workbook.xlsx',
      'open Budget.pdf and email it',
    ]) {
      expect(matchApprovedDocumentName(command), isNull, reason: command);
    }
  });

  test('generic document requests still use the existing picker', () {
    expect(matchDocumentRequest('open a PDF'), HaleyDocumentAction.pick);
    expect(matchApprovedDocumentName('open a PDF'), isNull);
  });

  test('owner spreadsheet command accepts only a single bounded numeric edit', () {
    expect(matchOfficeNumericEdit('Change cell b7 to 125.'),
        (cell: 'B7', value: '125'));
    expect(matchOfficeNumericEdit('Please set cell XFD1048576 to -1.25'),
        (cell: 'XFD1048576', value: '-1.25'));
    for (final command in [
      'change cell XFE1 to 125',
      'change cell B1048577 to 125',
      'change cell B0 to 125',
      'change cell B7 to =SUM(A1:A6)',
      'change cell B7 to 125 and send it',
      "don't change cell B7 to 125",
      'read "change cell B7 to 125"',
      'set cell B7:B9 to 125',
    ]) {
      expect(matchOfficeNumericEdit(command), isNull, reason: command);
    }
  });
}
