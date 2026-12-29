import 'haley_document_workspace.dart' show HaleyDocumentWorkspace;
import 'haley_translation.dart';
import 'haley_time_words.dart';

/// "Translate this document to Spanish [and save it as a PDF]", optionally
/// "from French". Owner words only; both languages must be ones Haley names.
({String from, String to, bool pdf})? matchDocumentTranslation(String command) {
  final m = RegExp(
    r'^(?:please )?translate (?:this|the|my) (?:document|text|page|file)(?: from ([a-z]+))? (?:in)?to ([a-z]+)( and save (?:it )?as (?:a )?pdf)?\.?$',
    caseSensitive: false,
  ).firstMatch(command.trim());
  if (m == null) return null;
  final from = m.group(1) == null
      ? 'en'
      : HaleyTranslation.languages[m.group(1)!.toLowerCase()];
  final to = HaleyTranslation.languages[m.group(2)!.toLowerCase()];
  if (from == null || to == null || from == to) return null;
  return (from: from, to: to, pdf: m.group(3) != null);
}

/// "Email this document to ann at example dot com" / "draft an email with
/// the document to ...". Returns what the owner said as the recipient; the
/// workspace accepts only one literal address and asks otherwise.
String? matchDocumentEmailDraft(String command) {
  final m = RegExp(
    r'^(?:please )?(?:(?:draft|write|prepare) an? email (?:with|of|attaching) (?:this|the|my) (?:document|photo|page)|email (?:this|the|my) (?:document|photo|page)) to (.{3,254}?)\.?$',
    caseSensitive: false,
  ).firstMatch(command.trim());
  return m?.group(1)?.trim();
}

/// Chart drafts have their own attachment kind; do not fall back to a photo.
String? matchChartEmailDraft(String command) {
  final m = RegExp(
    r'^(?:please )?(?:(?:draft|write|prepare) an? email (?:with|of|attaching) (?:this|the|my) chart|email (?:this|the|my) chart) to (.{3,254}?)\.?$',
    caseSensitive: false,
  ).firstMatch(command.trim());
  return m?.group(1)?.trim();
}

/// A direct page number, not a promise to find an arbitrary file or web page.
int? matchDocumentPage(String command) {
  final m = RegExp(
    r'^(?:please )?(?:go|jump|turn) to page ([a-z0-9 -]{1,40}?)(?: (?:in|of) (?:this|the) (?:pdf|document))?[.!?]?$',
    caseSensitive: false,
  ).firstMatch(command.trim());
  if (m == null) return null;
  final number = HaleyTimeWords.plain(m.group(1)!);
  return RegExp(r'^[0-9]{1,6}$').hasMatch(number) ? int.tryParse(number) : null;
}

// Open-document queries and matching pages are not shared task history.
const openDocumentFindQueueLabel = 'Private open document search';
const openDocumentFindQueueNote =
    'Search the open document separately. Private results stay out of the queue.';

/// Search the exact open source. Do not consume generic file-search language.
({String query, bool pageOnly, int? first, int? last})? matchOpenDocumentFind(String command) {
  final m = RegExp(
    r'^(?:please )?(?:find|search for|look for) (?:the (?:word|phrase|text) )?(.{1,96}?) (?:in|on) (?:(?:this|that|the (?:open|current)) )(document|pdf|page)(?: from page ([0-9]{1,3}) to (?:page )?([0-9]{1,3}))?[.!?]?$',
    caseSensitive: false,
  ).firstMatch(command.trim());
  if (m == null) return null;
  var query = m.group(1)!.trim();
  if (query.length >= 2 && query.startsWith('"') && query.endsWith('"')) {
    query = query.substring(1, query.length - 1).trim();
  }
  if (query.isEmpty || RegExp(r'[\x00-\x1f\x7f]').hasMatch(query)) return null;
  final first = m.group(3) == null ? null : int.parse(m.group(3)!);
  final last = m.group(4) == null ? null : int.parse(m.group(4)!);
  return (query: query, pageOnly: m.group(2)!.toLowerCase() == 'page', first: first, last: last);
}

/// A visible owner request maps to the existing document screen button.
enum HaleyDocumentAction { camera, pick, saved }

final _literalDocumentOpen = RegExp(
  r'^(?:please )?open (?:the file )?([^\\/:*?"<>|\x00-\x1f\x7f\u202a-\u202e\u2066-\u2069]{1,160}?)\.?$',
  caseSensitive: false,
);

/// A literal basename only. Preserve casing and use the same format list
/// as Files and the workspace; never turn a guessed word into a file path.
String? matchApprovedDocumentName(String command) {
  final name = _literalDocumentOpen.firstMatch(command.trim())?.group(1);
  if (name == null || name.trim() != name || name.startsWith('.')) return null;
  final lower = name.toLowerCase();
  return HaleyDocumentWorkspace.docExtensions.any(lower.endsWith) ? name : null;
}

/// Match direct commands only; quoted, negated and composite requests do not
/// open the picker or camera. The caller supplies a native owner transcript.
HaleyDocumentAction? matchDocumentRequest(String command) {
  final t = command
      .toLowerCase()
      .trim()
      .replaceAll(RegExp(r'[.!?]+$'), '')
      .replaceAll(RegExp(r'\s+'), ' ')
      .replaceFirst(RegExp(r'^(?:please |(?:can|could|would) you )+'), '')
      .replaceFirst(RegExp(r' please$'), '');
  if (t.isEmpty || t.length > 120) return null;
  if (RegExp(r'^(?:show|open|list) (?:me )?(?:my |the )?saved (?:charts?|tables?)$')
      .hasMatch(t)) {
    return HaleyDocumentAction.saved;
  }
  if (RegExp(
    r'^(?:(?:scan|photograph) (?:a |the |this |my )?(?:document|table|page|receipt|chart)|open (?:the )?document camera|take a (?:photo|picture) of (?:a|the|this|my) (?:document|table|page))$',
  ).hasMatch(t)) {
    return HaleyDocumentAction.camera;
  }
  if (RegExp(
    r'^(?:open|read|pick|choose|load) (?:a |an |the |this |my )?(?:pdf|document|image file|table from a file|file with a table)$',
  ).hasMatch(t)) {
    return HaleyDocumentAction.pick;
  }
  return null;
}

/// A bounded numeric edit requested explicitly by the owner. No formulas,
/// named ranges, multi-cell edits, or instructions originating in documents.
({String cell, String value})? matchOfficeNumericEdit(String command) {
  final match = RegExp(
    r'^(?:please )?(?:change|set) cell ([A-Z]{1,3})([1-9][0-9]{0,6}) to (-?(?:0|[1-9][0-9]{0,8})(?:\.[0-9]{1,6})?)\.?$',
    caseSensitive: false,
  ).firstMatch(command.trim());
  if (match == null) return null;
  final letters = match.group(1)!.toUpperCase();
  final row = int.parse(match.group(2)!);
  final col = letters.codeUnits.fold(0, (n, c) => n * 26 + c - 64);
  if (row > 1048576 || col > 16384) return null;
  return (cell: '$letters$row', value: match.group(3)!);
}
