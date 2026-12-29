import 'dart:async';
import 'haley_name_match.dart';
import 'dart:convert';
import 'dart:math';

import 'package:crypto/crypto.dart' show sha256;
import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:share_plus/share_plus.dart';

import '../widgets/chart_preview.dart';
import 'chart_data.dart';
import 'haley_artifact_store.dart';
import 'haley_docx.dart';
import 'haley_experience.dart';
import 'haley_filing.dart';
import 'haley_library.dart' show HaleyLibrary;
import 'haley_work.dart';
import 'haley_model_manager.dart' show ModelBusy;
import 'haley_table_text.dart';
import 'haley_translation.dart';
import 'ocr_chart_bridge.dart';
import 'routine_dispatch.dart' show ConfirmationSource;

/// What a document operation produced. [spoken] is always safe to say aloud.
sealed class DocOutcome {
  const DocOutcome(this.spoken);
  final String spoken;
}

final class DocDone extends DocOutcome {
  const DocDone(super.spoken, {this.result});

  /// For a saved new document: `{"kind": "document", "id": uri or file name,
  /// "title": short title, "name": file name}`. Never the owner's words.
  final Map<String, Object?>? result;
}

/// Several files fit what the owner said; they must name one.
final class DocChoose extends DocOutcome {
  const DocChoose(super.spoken, this.options);
  final List<String> options;
}

/// A write is ready and read back. It runs only through [HaleyDocumentWorkspace.confirm].
final class DocConfirm extends DocOutcome {
  const DocConfirm(super.spoken, this.token);
  final String token;
}

/// Android must show its own UI (picker, camera, unlock, share sheet, grant).
/// Haley announces it and never works around it.
final class DocHandoff extends DocOutcome {
  const DocHandoff(super.spoken, this.kind);
  final String kind;
}

final class DocFailed extends DocOutcome {
  const DocFailed(super.spoken, {this.missingNamedFile = false, this.outcome = 'failed'});
  final bool missingNamedFile;

  /// How a typed operation ended when it was not done: 'failed', or 'unknown' when a started
  /// change got no answer, so no queue or plan treats it as safe to run again (B25).
  final String outcome;
}

enum DocPhase { idle, opening, open, reading, reviewing, saving }

/// Translates document pieces in order; null (or a throw) means nothing changes.
typedef DocTranslate =
    Future<List<String>?> Function(List<String> pieces, String from, String to);

/// Haley's one document session. Owner voice and the optional document
/// screen call the same operations here; the screen only observes this state
/// and is never needed for an operation to run. Every write is read back and
/// needs a fresh owner yes; a manual takeover stops Haley before her next
/// change and drops anything she had queued.
class HaleyDocumentWorkspace extends ChangeNotifier {
  HaleyDocumentWorkspace({
    MethodChannel? document,
    MethodChannel? folder,
    MethodChannel? office,
    Stream<Object?>? officeEvents,
    HaleyArtifactStore? store,
    DateTime Function()? clock,
    DocTranslate? translate,
  }) : _doc = document ?? const MethodChannel('haley/document'),
       _folder = folder ?? const MethodChannel('haley/files'),
       _office = office ?? const MethodChannel('haley/office'),
       // ignore: prefer_initializing_formals
       _officeEvents = officeEvents,
       _store = store ?? HaleyArtifactStore(),
       _clock = clock ?? DateTime.now,
       _translate = translate;

  static final HaleyDocumentWorkspace instance = HaleyDocumentWorkspace();

  final MethodChannel _doc;
  final MethodChannel _folder;
  final MethodChannel _office;
  Stream<Object?>? _officeEvents;
  StreamSubscription<Object?>? _officeWatch;
  final HaleyArtifactStore _store;
  final DateTime Function() _clock;
  final DocTranslate? _translate;
  late OcrChartFlow _flow = OcrChartFlow(_current);
  final _random = Random.secure();

  static const docExtensions = [
    '.pdf',
    '.jpg',
    '.jpeg',
    '.png',
    '.webp',
    '.csv',
    '.txt',
    ...officeExtensions,
  ];

  /// Opened in the live Office editor (LibreOffice engine), Android 12+.
  static const officeExtensions = [
    '.docx',
    '.xlsx',
    '.pptx',
    '.doc',
    '.xls',
    '.ppt',
    '.odt',
    '.ods',
    '.odp',
    '.rtf',
  ];
  static bool isOfficeName(String name) =>
      officeExtensions.any((e) => name.toLowerCase().endsWith(e));
  static const _confirmWindow = Duration(seconds: 60);
  static final _sha = RegExp(r'^[a-f0-9]{64}$');

  // ---- observable state ----
  DocPhase phase = DocPhase.idle;
  CaptureRef? capture;
  ArtifactSource? source;
  ChartStep? step;
  String status = 'No document open.';

  /// Reviewed text (OCR lines or a text file), editable. Null when none.
  String? text;

  /// The reviewed text as it was before Haley translated it, for this source only.
  String? _untranslated;
  ArtifactSource? _untranslatedSource;
  bool get canRestoreTranslation =>
      _untranslated != null && identical(source, _untranslatedSource);

  /// True after the owner took over: Haley makes no further change until resumed.
  bool takenOver = false;

  int _epoch = 0;
  _PendingWrite? _pending;

  bool get busy =>
      phase == DocPhase.opening ||
      phase == DocPhase.reading ||
      phase == DocPhase.saving;
  bool get isTextSource => source?.kind == 'text';

  /// A new document Haley wrote (doc_write); no file exists until the owner's yes.
  bool get isNew => source?.kind == 'new';

  /// The new document has been saved (a later "save it as" makes no second copy).
  bool _newSaved = false;

  /// The opened text or table document whose edits are not in any saved copy yet.
  ArtifactSource? _editedSource;

  /// Work that exists nowhere else: a new document with text that was never saved, or an
  /// opened text or table document edited since its last saved copy. Nothing replaces or
  /// closes it unasked (Dec 29: opening another file threw a new, unsaved document away).
  bool get unsavedWork => !isOffice && source != null &&
      ((isNew && !_newSaved && (text ?? '').trim().isNotEmpty) || identical(_editedSource, source));

  void _edited({bool table = false}) {
    if (!identical(_editedSource, source)) _textDirty = _tableDirty = false;
    _editedSource = source;
    editRevision++;
    table ? _tableDirty = true : _textDirty = true;
  }

  /// What is unsaved, by representation: a table copy (.csv) never saves the text, and a text copy
  /// (.txt, .pdf) never saves the table, so a save clears only what it wrote; a chart picture
  /// clears neither (Dec 29).
  bool _textDirty = false, _tableDirty = false;

  void _exported(String format) {
    if (format == 'csv') {
      _tableDirty = false;
    } else if (format != 'png') {
      _textDirty = false;
    }
    if (!_textDirty && !_tableDirty) _editedSource = null;
  }

  /// Counts every successful owner or Haley edit (text and table): a yes asked about one state
  /// never acts on a later one (Dec 29).
  int editRevision = 0;
  String? _newFormat;

  /// The format a "save it as" a name turn retries with, while a new document waits unsaved.
  String? get saveAsFormat => isNew && !_newSaved && (text ?? '').isNotEmpty &&
          _saveAsUntil != null && !_clock().isAfter(_saveAsUntil!)
      ? (_newFormat ?? 'docx')
      : null;

  /// "Save it as" a name is open only while the read-back, or the refusal that followed
  /// it, is fresh (the same 60 seconds), never for a draft left lying around.
  DateTime? _saveAsUntil;

  void endSaveAs() => _saveAsUntil = null;

  /// What a read-back was about: the open draft exactly as it was read back.
  _ReviewedCopy _draftKey(String format) => (source: source, capture: capture,
      epoch: _epoch, ownerRevision: _ownerInputRevision,
      text: format == 'csv' && hasTable ? HaleyTableText.write(table) : text);

  /// The live Office document (docx, xlsx, pptx...), shown by `haley/office_view`.
  bool get isOffice => source?.kind == 'office';

  /// True while the owner is working in the document: its screen in front of an open Haley
  /// (set by the document screen), or its card on top with no other app's text box focused
  /// (set by the card layer). "Type ..." goes into the document only then.
  static bool Function() inFront = () => false;
  bool officeModified = false;

  /// Slides on the 32-bit edition open to view only (HaleyOfficeEditions on Android).
  bool officeViewOnly = false;
  /// 32-bit slides are an allow list: open, scroll, zoom, change slides by touch, full screen and
  /// close. Anything else asks the slide engine, which stops there: Save copy (pptx and PDF) and
  /// Find did on the Motorola (Dec 29). The native bridge refuses the rest too.
  static const slidesViewOnlyPdf = false;
  static const slidesNoCopySays = "Saving or exporting slides isn't available in the 32-bit version yet. "
      "Your original file is unchanged, and you can copy or share it as it is from your phone's Files app.";
  static const slidesOnlyViewSays = "In the 32-bit version, presentations can only be viewed for now: "
      "searching, reading a selection, exporting and saving copies of slides aren't available yet.";
  static const slidesNoUndoSays = "This presentation is open to view only in the 32-bit version, so there is nothing to undo or redo.";

  static const slidesViewOnlySays =
      "Editing slides isn't available in the 32-bit version yet, so this presentation is open to view only.";

  /// The native Office session this workspace shows (one per open document, shared by Haley's
  /// screen and her card engine); 0 when none. Every command names it, so a command from a card
  /// of an earlier document is refused instead of reaching the new one.
  int officeSessionId = 0;
  static const _officeCommands = {
    'uno', 'pauseAssistant', 'resumeAssistant', 'find', 'selectedText', 'saveCopy', 'close',
  };
  String? _officeSelectionKey;
  int? officePage;
  int? officePages;
  List<List<String>> get table => _flow.hasTable ? _flow.rows : const [];
  bool get hasTable => _flow.hasTable;
  ChartData? get chart => step is ChartReady ? (step as ChartReady).data : null;

  ({String address, ChartData reviewed, CaptureRef ref, int epoch, int ownerRevision,
      DateTime until, bool Function() sameSession})? _chartEmailSuggestion;
  Timer? _chartEmailTimer;
  static const _chartEmailWindow = Duration(minutes: 2);

  void dropChartEmailSuggestion() {
    _chartEmailSuggestion = null;
    _chartEmailTimer?.cancel();
    _chartEmailTimer = null;
  }

  /// A disposable prefill for the chart just made by the owner's request. It
  /// opens nothing and grants no draft or send authority.
  bool suggestChartEmail(String literalAddress, ChartData reviewed,
      {required bool Function() sameSession}) {
    final address = normalizeDraftRecipient(literalAddress);
    final ref = capture;
    dropChartEmailSuggestion();
    if (address == null || ref == null || takenOver || HaleyExperience.locked ||
        !sameSession() || !identical(chart, reviewed) || !reviewed.matchesCapture(ref)) {
      return false;
    }
    _chartEmailSuggestion = (address: address, reviewed: reviewed, ref: ref,
        epoch: _epoch, ownerRevision: _ownerInputRevision,
        until: _clock().add(_chartEmailWindow), sameSession: sameSession);
    _chartEmailTimer = Timer(_chartEmailWindow, dropChartEmailSuggestion);
    return true;
  }

  /// Invoked only by the chart's explicit on-screen draft button.
  Future<String?> takeChartEmailSuggestion(ChartData reviewed) async {
    final suggestion = _chartEmailSuggestion;
    dropChartEmailSuggestion();
    if (suggestion == null || !identical(suggestion.reviewed, reviewed)) return null;
    bool current() => !takenOver && !HaleyExperience.locked &&
        identical(chart, reviewed) && identical(capture, suggestion.ref) &&
        _epoch == suggestion.epoch && _ownerInputRevision == suggestion.ownerRevision &&
        _clock().isBefore(suggestion.until) && suggestion.sameSession();
    if (!current()) return null;
    final nativeCapture = await _current(suggestion.ref.id);
    return current() && nativeCapture != null && reviewed.matchesCapture(nativeCapture)
        ? suggestion.address : null;
  }

  void _set(DocPhase p, String s) {
    final suggestion = _chartEmailSuggestion;
    if (suggestion != null &&
        (!identical(suggestion.reviewed, chart) || !identical(suggestion.ref, capture))) {
      dropChartEmailSuggestion();
    }
    phase = p;
    status = s;
    notifyListeners();
  }

  Future<Object?> _invoke(
    MethodChannel ch,
    String method, [
    Object? args,
  ]) async {
    if (identical(ch, _office) && officeSessionId != 0 && _officeCommands.contains(method)) {
      args = {...?(args as Map<Object?, Object?>?), 'sessionId': officeSessionId};
    }
    try {
      final raw = await ch.invokeMethod<Object?>(method, args);
      // Another engine closed or replaced the document: show what is open now, never act on it.
      if (identical(ch, _office) && raw is Map && raw['status'] == 'STALE_SESSION') unawaited(adoptOffice());
      return raw;
    } on MissingPluginException {
      return null;
    } on PlatformException {
      return null;
    }
  }

  Future<CaptureRef?> _current(String id) async {
    final ref = capture;
    if (ref == null || ref.id != id) return null;
    if (isTextSource) return ref; // text sources live only in this session
    final epoch = _epoch;
    final raw = await _invoke(_doc, 'current', {
      'captureId': ref.id,
      'sha256': ref.sha256,
    });
    final now = _decode(raw);
    return epoch == _epoch && now?.id == ref.id && now?.sha256 == ref.sha256
        ? now
        : null;
  }

  /// True when [raw] is an OK native capture ticket the session can adopt.
  static bool isCapture(Object? raw) => _decode(raw) != null;

  static CaptureRef? _decode(Object? raw) {
    if (raw is! Map || raw['status'] != 'OK') return null;
    final id = raw['captureId'], sha = raw['sha256'];
    if (id is! String ||
        id.isEmpty ||
        id.length > 80 ||
        sha is! String ||
        !_sha.hasMatch(sha)) {
      return null;
    }
    return CaptureRef(id, sha);
  }

  static ArtifactSource _sourceOf(Map raw) {
    final kind = raw['kind'];
    final page = raw['page'], pages = raw['pages'], name = raw['name'];
    final mapped = switch (kind) {
      'camera' => 'camera',
      'application/pdf' => 'pdf',
      'text/csv' || 'text/plain' => 'text',
      _ => 'image',
    };
    return ArtifactSource(
      kind: mapped,
      name: name is String && name.isNotEmpty
          ? name
          : (mapped == 'camera' ? 'Camera photo' : 'Document'),
      page: page is int && page >= 0 ? page : 0,
      pages: pages is int && pages >= 1 ? pages : 1,
    );
  }

  /// Stops Haley before her next change. Unsaved edits stay; queued writes are dropped.
  int _ownerInputRevision = 0;

  DocOutcome takeOver() {
    dropChartEmailSuggestion();
    _ownerInputRevision++;
    takenOver = true;
    _pending = null;
    _set(
      phase,
      'You have control. I will not change or save anything until you ask me to resume.',
    );
    return DocDone(status);
  }

  Future<DocOutcome> resume() async {
    if (isOffice && officeViewOnly) return const DocFailed(slidesViewOnlySays);
    if (isOffice) {
      final epoch = _epoch;
      final revision = _ownerInputRevision;
      final raw = await _invoke(_office, 'resumeAssistant');
      if (epoch != _epoch || revision != _ownerInputRevision ||
          raw is! Map || raw['status'] != 'OK') {
        return const DocFailed('Could not resume that Office editor.');
      }
    }
    takenOver = false;
    _set(phase, 'Resumed with the document as it is now.');
    return DocDone(status);
  }

  /// The pause stops Haley acting by herself, never the person: the owner's own tap on the
  /// document page passes [owner] (Motorola, Dec 29: Save copy after X said "You have control").
  DocOutcome? _blocked({bool owner = false, bool saving = false}) {
    if (takenOver && !owner) {
      return DocFailed(saving
          ? "You have control right now, so I won't save by myself. Tap a Save copy button on the document page, or say resume and ask me again."
          : 'You have control right now. Say resume when you want me to continue.');
    }
    if (busy) return const DocFailed('I am still working on the document.');
    return null;
  }

  /// Ends the session and deletes Haley's temporary copies. An Office document with unsaved
  /// edits stays open (natively, edits and all) unless [discard] says the owner chose to drop
  /// them.
  Future<void> close({bool discard = false}) async {
    if (!discard && unsavedWork) {
      _set(phase, _unsavedFirst());
      return;
    }
    dropChartEmailSuggestion();
    final wasOffice = isOffice;
    if (wasOffice) {
      // One close, sent before anything is cleared: the document stays shown until the editor
      // says it closed, and a session adopted meanwhile is never cleared by this one.
      final session = officeSessionId;
      final r = await _invoke(_office, 'close', {'discard': discard});
      if (session != officeSessionId) return;
      final code = r is Map ? r['status'] : null;
      if (code == 'UNSAVED') {
        officeModified = true;
        _set(DocPhase.open, '${source?.name ?? 'This document'} has unsaved edits. '
            'Save a copy first, or tap Close and choose Discard to close it without them.');
        return;
      }
      if (code == 'STALE_SESSION') {
        await adoptOffice(); // another engine has a different document open: show that one
        return;
      }
      // Cleared only on the editor's own OK or NOT_OPEN; no answer keeps the draft and its state.
      if (code != 'OK' && code != 'NOT_OPEN') {
        _set(phase, 'Could not close the document. It is still open, edits and all.');
        return;
      }
    }
    _officeEnded();
    await _invoke(_doc, 'reset');
  }

  /// Another document is asked for while this one has unsaved edits: which one, and the way out.
  String _unsavedFirst() {
    final open = source?.name ?? 'The open document';
    // Wording that works as said, where the document is: "save it as" and the name, or
    // "discard" and the name, each then yes (Dec 29: a document made in the panel has no
    // document screen to tap Discard on).
    if (isNew) {
      return '"$open" is new and not saved yet, so I kept it. Say "save it as $open" to save it, or '
          '"discard $open" to throw it away, then ask again.';
    }
    if (!isOffice) {
      return '$open has edits that are not saved, so I kept it open. Say "save a copy" to save them, or '
          '"discard $open" to throw them away, then ask again.';
    }
    return '$open still has unsaved edits, so I kept it open. Say "close $open" to save a copy '
        'or discard the edits, then ask again.';
  }

  void _officeEnded() {
    _epoch++;
    _pending = null;
    _flow.cancel();
    capture = null;
    source = null;
    step = null;
    text = null;
    takenOver = false;
    officeModified = false;
    officePage = officePages = null;
    _set(DocPhase.idle, 'No document open.');
    officeSessionId = 0;
  }

  // ---------------------------------------------------------------- opening

  /// Keep the reasons separate: an empty folder is only a successful listing.
  Future<({String status, List<String> names, Map<String, String> openKeys, Map<String, DocRenameReceipt> renameReceipts, bool more})> documentFolderListing() async {
    try {
      final raw = await _folder.invokeMethod<Object?>('listSelectedFolder');
      final items = raw is Map ? raw['items'] : null;
      if (items is! List) {
        final reported = raw is Map ? raw['status'] : null;
        final status = switch (reported) {
          'FOLDER_REQUIRED' => 'FOLDER_REQUIRED',
          'REVOKED' => 'REVOKED',
          'LOCKED' => 'LOCKED',
          'BUSY' => 'BUSY',
          _ => 'NOT_AVAILABLE',
        };
        return (status: status, names: const <String>[], openKeys: const <String, String>{}, renameReceipts: const <String, DocRenameReceipt>{}, more: false);
      }
      final names = <String>[];
      final seen = <String>{};
      final openKeys = <String, String>{};
      final renameReceipts = <String, DocRenameReceipt>{};
      final tree = raw is Map ? raw['receiptTree'] : null;
      final generation = raw is Map ? raw['receiptGeneration'] : null;
      final writable = raw is Map && raw['receiptWritable'] == true;
      final keyPattern = RegExp(r'^[a-f0-9]{64}$');
      for (final item in items) {
        if (item is! Map || item['directory'] == true) continue;
        final name = item['name'];
        if (name is! String || !docExtensions.any(name.toLowerCase().endsWith)) continue;
        names.add(name);
        final key = item['openKey'];
        final writeKey = item['writeKey'];
        if (!seen.add(name)) {
          openKeys.remove(name);
          renameReceipts.remove(name);
        } else {
          if (key is String && keyPattern.hasMatch(key)) openKeys[name] = key;
          if (writable && tree is String && tree.isNotEmpty && generation is int &&
              writeKey is String && keyPattern.hasMatch(writeKey)) {
            renameReceipts[name] = DocRenameReceipt._(name, tree, generation, writeKey);
          }
        }
      }
      return (
        status: 'OK',
        names: List<String>.unmodifiable(names),
        openKeys: Map<String, String>.unmodifiable(openKeys),
        renameReceipts: Map<String, DocRenameReceipt>.unmodifiable(renameReceipts),
        more: raw is Map && raw['more'] == true,
      );
    } on PlatformException catch (e) {
      return (status: e.code, names: const <String>[], openKeys: const <String, String>{}, renameReceipts: const <String, DocRenameReceipt>{}, more: false);
    } on MissingPluginException {
      return (status: 'NOT_AVAILABLE', names: const <String>[], openKeys: const <String, String>{}, renameReceipts: const <String, DocRenameReceipt>{}, more: false);
    }
  }

  /// The voice and tool routes keep their previous nullable-list contract.
  Future<List<String>?> folderDocuments() async {
    final listing = await documentFolderListing();
    return listing.status == 'OK' ? listing.names : null;
  }

  static String _norm(String s) => s
      .toLowerCase()
      .replaceFirst(RegExp(r'\.[a-z0-9]{1,5}$'), '')
      .replaceAll(RegExp(r'[^a-z0-9]+'), ' ')
      .trim();

  /// [spoken] names the open document [name] itself: the whole name, or the name without its
  /// type when none is said. A different type said ("Budget.xlsx" while Budget.ods is open) is
  /// another file, and a name with nothing comparable left (non-Latin letters) never matches.
  static bool _sameDocument(String name, String spoken) {
    final said = spoken.trim().toLowerCase();
    final own = name.trim().toLowerCase();
    if (said.isEmpty) return false;
    if (said == own) return true;
    // A file name said with its type is that exact file ("A-B.xlsx" is not "A_B.xlsx").
    if (_saidType(said) != null) return false;
    final a = _norm(own), b = _norm(said);
    return a.isNotEmpty && a == b;
  }

  /// The type said at the end of a file name ("xlsx" in "Budget.xlsx"), or null.
  static String? _saidType(String spoken) => RegExp(r'\.([a-z0-9]{1,5})$').firstMatch(spoken.trim().toLowerCase())?.group(1);

  /// Voice entry: open a file in the approved folder by what the owner said.
  /// Only an exact name opens; anything else is asked back, never guessed.
  Future<DocOutcome> openByName(
    String spoken, {
    bool spreadsheetOnly = false,
    bool Function()? stillActive,
  }) async {
    if (stillActive?.call() == false) return const DocFailed('That was cancelled.');
    // The document already open, by its own name: bring it back on screen as it is. Nothing is
    // reloaded or changed, and the owner's hold stays (Dec 27: after leaving with the back arrow
    // and closing the card, "open Fruit stock.xlsx" was refused and the unsaved edits had no way back).
    final open = source;
    if (isOffice && open != null && officeSessionId != 0 && _sameDocument(open.name, spoken) &&
        (!spreadsheetOnly || RegExp(r'\.(?:xlsx?|ods|csv)$', caseSensitive: false).hasMatch(open.name))) {
      return DocDone(takenOver
          ? '${open.name} is already open, and you still have control.'
          : '${open.name} is already open.');
    }
    final blocked = _blocked();
    if (blocked != null) return blocked;
    final listing = await documentFolderListing();
    if (stillActive?.call() == false) return const DocFailed('That was cancelled.');
    // Stop the current request on any failed listing. Do not retry with a
    // guessed name, and only offer Permissions for an actual grant failure.
    switch (listing.status) {
      case 'OK':
        break;
      case 'FOLDER_REQUIRED' || 'REVOKED':
        return const DocHandoff(
          'Choose a folder for Haley in Permissions first.',
          'folder',
        );
      case 'LOCKED':
        return const DocHandoff(
          'Unlock your phone to open a document from your Haley folder.',
          'unlock',
        );
      default:
        return const DocHandoff(
          'I could not check your approved Haley folder right now. Try opening the document again.',
          'retry',
        );
    }
    final type = _saidType(spoken);
    // A type said is honoured everywhere below: only files of that type are matched, chosen
    // from, or opened from an earlier choice ("Budget.xlsx" never opens Budget.ods unasked).
    final names = (spreadsheetOnly
        ? listing.names.where((n) => RegExp(r'\.(?:xlsx?|ods|csv)$', caseSensitive: false).hasMatch(n))
        : listing.names).where((n) => type == null || _saidType(n) == type).toList();
    // The exact name first, so a name of non-Latin letters opens too.
    final literal = names.where((n) => n == spoken.trim()).toList();
    if (literal.length == 1) return openListed(literal.single, listing.openKeys[literal.single]);
    final sameName = names.where((n) => n.toLowerCase() == spoken.trim().toLowerCase()).toList();
    if (sameName.length == 1) return openListed(sameName.single, listing.openKeys[sameName.single]);
    final want = _norm(spoken);
    if (want.isEmpty) return const DocFailed('Say the name of the file.');
    // A type said is honoured: "Budget.xlsx" never opens Budget.ods without asking.
    final exact = names.where((n) => _sameDocument(n, spoken)).toList();
    if (exact.length == 1) return openListed(exact.single, listing.openKeys[exact.single]);
    final words = want.split(' ');
    final close = (exact.length > 1 ? exact : names)
        .where((n) => words.every(_norm(n).contains))
        .take(5)
        .toList();
    if (close.isEmpty) {
      // "Not there" only after a complete look: a listing that stopped early says so.
      if (listing.more) {
        return DocFailed('I did not find "$spoken" in the files I could check. Your Haley folder has more than I can list at once, so open it to look further.');
      }
      return DocFailed('I did not find "$spoken" in your Haley folder.');
    }
    final names0 = HaleyNameMatch.instance;
    final before = await names0.taught('document', spoken);
    if (stillActive?.call() == false) return const DocFailed('That was cancelled.');
    if (before != null && close.contains(before)) {
      return openListed(before, listing.openKeys[before]);
    }
    return DocChoose(await names0.choose('document', spoken, close, (pick) async => (await openListed(pick, listing.openKeys[pick])).spoken), close);
  }

  /// A picked row is not a request to resolve the same filename again.
  Future<DocOutcome> openListed(String name, String? openKey) async {
    if (openKey == null) {
      return const DocHandoff(
        'I could not verify that exact file in your Haley folder. Refresh the list or choose it with the file picker.',
        'retry',
      );
    }
    final result = await open(fromFolder: name, approvedSelectionKey: openKey);
    // Do not let the same unfinished plan resolve the name again after an
    // exact open was rejected. A fresh owner request may get a fresh listing.
    return result is DocFailed ? DocHandoff(result.spoken, 'retry') : result;
  }

  /// Owner voice may open a literal approved name, unless manual control is active.
  Future<DocOutcome> openExactFromVoice(String name) async {
    final blocked = _blocked();
    return blocked ?? await open(fromFolder: name);
  }

  Future<DocOutcome> goToPdfPage(int oneBased) async {
    if (HaleyExperience.locked) return const DocFailed('Unlock your phone to turn the PDF page.');
    final blocked = _blocked();
    if (blocked != null) return blocked;
    final current = source;
    if (current?.kind != 'pdf' || capture == null) {
      return const DocFailed('Open a PDF first, then say which page to go to.');
    }
    final total = current!.pages;
    if (oneBased < 1 || oneBased > total) return DocFailed('This PDF has $total pages. Choose a page in that range.');
    final outcome = await open(page: oneBased - 1);
    if (HaleyExperience.locked) return const DocFailed('Unlock your phone to turn the PDF page.');
    return outcome is DocDone ? DocDone('Page $oneBased of $total is open.') : outcome;
  }

  /// One entry for every way a document arrives: camera and picker (Android
  /// UI, so foreground only), an exact folder name, or another PDF page.
  Future<DocOutcome> open({
    String? fromFolder,
    String? approvedSelectionKey,
    bool camera = false,
    bool pick = false,
    int? page,
    String? shared,
  }) async {
    // Decided on the editor's own state now: another engine may have closed, saved or
    // resumed it since this one last heard.
    if (isOffice && !busy) await adoptOffice();
    final blocked = _blocked(owner: true);
    if (blocked != null) return blocked;
    // Camera, picker, share, touch and by name all come here: unsaved work is kept, and asked about.
    // A page turn too: it replaces the edited page text.
    if (unsavedWork) return DocFailed(_unsavedFirst());
    if (approvedSelectionKey != null && isOffice && officeModified &&
        (fromFolder == null || !isOfficeName(fromFolder))) {
      return DocFailed(_unsavedFirst());
    }
    if (fromFolder != null && isOfficeName(fromFolder)) {
      return _openOffice(fromFolder, approvedSelectionKey: approvedSelectionKey);
    }
    final selected = page == null ? null : capture;
    final selectedSource = page == null ? null : source;
    if (page != null && (selected == null || selectedSource?.kind != 'pdf' ||
        page < 0 || page >= selectedSource!.pages)) {
      return const DocFailed('That page is not in the open PDF.');
    }
    final epoch = ++_epoch;
    _pending = null;
    final method = shared != null
        ? 'openShared'
        : camera
        ? 'camera'
        : pick
        ? 'pick'
        : page != null
        ? 'page'
        : 'openFromFolder';
    if (page == null) {
      capture = null;
      source = null;
      text = null;
      step = null;
      _flow.cancel();
    }
    _set(DocPhase.opening, switch (method) {
      'openShared' => 'Opening the file you shared…',
      'camera' => 'Opening the visible camera…',
      'pick' =>
        'Choose an image, PDF or table file. Haley sees only the file you pick.',
      'page' => 'Opening page ${(page ?? 0) + 1}…',
      _ => 'Opening $fromFolder from your Haley folder…',
    });
    final raw = await _invoke(
      _doc,
      method,
      page != null
          ? {'page': page, 'captureId': selected!.id, 'sha256': selected.sha256}
          : shared != null
          ? {'id': shared}
                    : (fromFolder != null ? {'name': fromFolder, 'openKey': ?approvedSelectionKey} : null),
    );
    if (epoch != _epoch) return const DocFailed('That was cancelled.');
    final map = raw is Map ? raw : const {};
    final code = map['status'];
    final ref = _decode(raw);
    if (ref == null) {
      final spoken = map['spoken'];
      final message = spoken is String
          ? spoken
          : switch (code) {
              'CAMERA_PERMISSION' when camera =>
                'Camera permission is off. Turn it on in Permissions to scan a document.',
              'UNAVAILABLE' when camera =>
                'The offline document camera is not available in this build.',
              'UNAVAILABLE' || null =>
                'Offline document reading is not available in this build.',
              'NOT_READY' when camera =>
                'Open Haley in the foreground and unlock the device to use the camera.',
              'NOT_READY' when pick =>
                'Open Haley in the foreground and unlock the device to choose a file.',
              'LOCKED' => 'Unlock the phone so I can open the document.',
              'STALE_CAPTURE' when page != null => 'The active PDF changed. Open it again, then choose a page.',
              'NOT_READY' => 'Unlock the phone so I can open the document.',
              'FOLDER_REQUIRED' => 'Choose an approved Haley folder first.',
              'REVOKED' => 'That folder selection is no longer current. Refresh Files and select again.',
              'AMBIGUOUS_DOCUMENT' =>
                'More than one file has that name. Say the exact file name.',
              'NOT_DOCUMENT' =>
                'No matching image, PDF or table file was found.',
              'CANCELLED' when fromFolder != null || shared != null =>
                'Opening the document was interrupted.',
              'CANCELLED' =>
                camera
                    ? 'Camera closed without a photo.'
                    : 'No file was chosen.',
              _ => 'That document could not be opened.',
            };
      _set(
        page != null && capture != null ? DocPhase.open : DocPhase.idle,
        message,
      );
      return code == 'NOT_READY' && (camera || pick)
          ? DocHandoff(message, camera ? 'camera' : 'picker')
          : code == 'NOT_READY'
          ? DocHandoff(message, 'unlock')
          : DocFailed(message, missingNamedFile: code == 'NOT_DOCUMENT' && fromFolder != null);
    }
    final returned = _sourceOf(map);
    if (page != null && (returned.kind != 'pdf' || map['page'] != page ||
        returned.pages != selectedSource!.pages || returned.name != selectedSource.name)) {
      await close(discard: true);
      return const DocFailed('I could not verify that PDF page. Open the document and try again.');
    }
    capture = ref;
    source = returned;
    final body = map['text'];
    text = body is String ? body : null;
    step = null;
    _set(
      DocPhase.open,
      camera
          ? 'Photo captured privately. Read the table when ready.'
          : '${source!.describe} is open privately. Read it when ready.',
    );
    if (text != null) return read();
    return DocDone(status);
  }

  List<String> get _officeFormats {
    if (officeViewOnly) return [if (slidesViewOnlyPdf) 'pdf'];
    final ext = (source?.name ?? '').split('.').last.toLowerCase();
    return {
      ext,
      'pdf',
      if (ext == 'xlsx' || ext == 'xls' || ext == 'ods') 'csv',
    }.where((f) => f.isNotEmpty).toList();
  }

  Future<DocOutcome> _openOffice(String name, {String? approvedSelectionKey}) async {
    if (busy) return const DocFailed('Wait for the current document action to finish.');
    // Opening the document that is already open is a no-op, not an error: the
    // planner often re-opens before saving, and the edit must survive.
    if (isOffice && source?.name == name && phase == DocPhase.open &&
        (approvedSelectionKey == null || (officeModified && approvedSelectionKey == _officeSelectionKey))) {
      return DocDone('$name is already open. Your changes are kept.');
    }
    if (isOffice && officeModified) {
      return DocFailed(_unsavedFirst());
    }
    final priorOffice = isOffice;
    final epoch = ++_epoch;
    _pending = null;
    capture = null;
    text = null;
    step = null;
    _flow.cancel();
    _set(DocPhase.opening, 'Opening $name in the editor…');
    _watchOffice();
    final raw = await _invoke(_office, 'open', {'name': name, 'openKey': ?approvedSelectionKey});
    if (epoch != _epoch) return const DocFailed('That was cancelled.');
    final code = raw is Map ? raw['status'] : null;
    if (code != 'OK') {
      final message = switch (code) {
        null => 'Office editing is not in this build.',
        'NOT_SUPPORTED' => 'Office editing needs Android 12 or newer.',
        'ENGINE_UNAVAILABLE' => 'The Office editor could not start on this phone. '
            'Your file is unchanged; I can still read it or open it in another app.',
        'LOW_MEMORY' => 'There is not enough free memory to start the Office editor. '
            'Your file is unchanged. Close other apps and try again, or I can read it instead.',
        'ENGINE_STOPPED' => 'The Office editor stopped while opening $name. '
            'Your file is unchanged. Close other apps and try again, or I can read it instead.',
        'ENGINE_TIMEOUT' => 'The Office editor took too long to start. '
            'Your file is unchanged. Try again, or I can read it instead.',
        // The engine's own guidance (an old Android System WebView) is said as it is.
        'FAILED' when raw is Map && '${raw['message'] ?? ''}'.contains('WebView') => '${raw['message']}',
        'FOLDER_REQUIRED' => 'Choose an approved Haley folder first.',
        'AMBIGUOUS_DOCUMENT' =>
          'More than one file has that name. Rename one or choose a different folder.',
        'UNSAVED' => _unsavedFirst(),
        'REVOKED' => 'The approved folder changed. Choose it again before opening.',
        'CLOSED' => 'That document was closed before it finished opening.',
        'NOT_DOCUMENT' =>
          'I did not find that exact filename in your approved Haley folder.',
        'TOO_LARGE' => '$name is too large to open here, or the phone is low on '
            'storage. Your file is unchanged.',
        _ => 'I could not open $name.',
      };
      const preserved = {
        'NOT_SUPPORTED', 'FOLDER_REQUIRED', 'AMBIGUOUS_DOCUMENT',
        'NOT_DOCUMENT', 'UNSAVED', 'REVOKED', 'BAD_NAME', 'NOT_OFFICE', 'TOO_LARGE',
      };
      if (priorOffice && preserved.contains(code)) {
        _set(DocPhase.open, '$message ${source!.name} is still open.');
      } else {
        source = null;
        officeModified = false;
        _set(DocPhase.idle, message);
      }
      return code == 'FOLDER_REQUIRED'
          ? DocHandoff(message, 'folder')
          : DocFailed(message, missingNamedFile: code == 'NOT_DOCUMENT');
    }
    _officeSelectionKey = approvedSelectionKey;
    source = ArtifactSource(kind: 'office', name: name, page: 0);
    officeModified = false;
    officeSessionId = ((raw as Map)['sessionId'] as num?)?.toInt() ?? 0;
    officeViewOnly = raw['viewOnly'] == true;
    // The same document may already be open in the shared session (edits, owner's hold, page):
    // take its state from the snapshot instead of calling it clean.
    final snap = await _invoke(_office, 'session');
    if (epoch != _epoch) return const DocFailed('That was cancelled.');
    if (snap is Map && snap['status'] == 'OK' && officeSessionId != 0 &&
        (snap['sessionId'] as num?)?.toInt() == officeSessionId) {
      officeModified = snap['modified'] == true;
      takenOver = snap['ownerHold'] == true;
      officePage = (snap['page'] as num?)?.toInt();
      officePages = (snap['pages'] as num?)?.toInt();
    } else {
      // No snapshot for the session just opened (locked, revoked, replaced): never call it open
      // and clean, and never report another document as this one. Only this exact session.
      final expected = officeSessionId;
      final matched = expected > 0 && await adoptOffice(expected) && officeSessionId == expected;
      if (epoch != _epoch || officeSessionId != expected) {
        return const DocFailed('Another document was opened meanwhile.');
      }
      if (!matched) {
        source = null;
        officeSessionId = 0;
        _set(DocPhase.idle, 'The document could not be shown. Unlock your phone and ask again.');
        return DocFailed(status);
      }
      // adoptOffice loaded ownerHold, modified and page for this exact session; go on to open.
    }
    _set(
      DocPhase.open,
      officeViewOnly
          ? '$name is open. $slidesViewOnlySays'
          : '$name is open. I can edit it while you watch, and you can tap Edit or say "let me edit" to change it yourself.',
    );
    return DocDone(status);
  }

  /// The owner's own touch or typing in the editor is the takeover signal.
  void _watchOffice() {
    if (_officeWatch != null) return;
    final stream = _officeEvents ??= const EventChannel(
      'haley/office_events',
    ).receiveBroadcastStream();
    _officeWatch = stream.listen((e) {
      if (e is! Map) return;
      final from = (e['sessionId'] as num?)?.toInt();
      // The session ended on any engine (closed, discarded or replaced): this one lets it go too,
      // so it never refuses an open or offers a save for a document that is gone. Its own open
      // answer sets the next session, so nothing is cleared while it opens one.
      if (e['event'] == 'closed') {
        if (from != null && from == officeSessionId && isOffice && phase != DocPhase.opening) _officeEnded();
        return;
      }
      // A document opened by the other engine (card or screen): take it up from its snapshot.
      if (from != null && from != officeSessionId) {
        // While this workspace opens a document itself, its own open answer names the session.
        if (from != 0 && phase != DocPhase.opening) unawaited(adoptOffice());
        return;
      }
      if (!isOffice) return;
      switch (e['event']) {
        case 'ownerInput':
          if (!takenOver) takeOver();
        // The card's Resume Haley handed the document back: Haley may edit it again.
        case 'assistantResumed':
          if (takenOver) {
            takenOver = false;
            _set(phase, 'Resumed with the document as it is now.');
          }
        case 'modified':
          officeModified = e['value'] == true;
          notifyListeners();
        case 'page':
          officePage = e['page'] as int?;
          officePages = e['pages'] as int?;
          notifyListeners();
        case 'failed':
          _set(
            DocPhase.idle,
            'The editor stopped. Your file is unchanged; open it again.',
          );
          source = null;
      }
    }, onError: (Object _) {});
  }

  /// Takes up the Office document already open in the shared native session (opened by the
  /// card engine or Haley's screen), from its snapshot: name, unsaved state, page and the
  /// owner's hold. Never opens the file again. With [sessionId], only that exact session.
  /// False when none is open, the phone is locked or the approval changed.
  Future<bool> adoptOffice([int? sessionId]) async {
    _watchOffice();
    final raw = await _invoke(_office, 'session');
    if (raw is! Map) return false;
    final id = (raw['sessionId'] as num?)?.toInt() ?? 0;
    if (raw['status'] != 'OK' || id == 0 || (sessionId != null && sessionId != id)) {
      if (isOffice && raw['status'] == 'NOT_OPEN') {
        source = null;
        officeSessionId = 0;
        officeModified = false;
        takenOver = false;
        _set(DocPhase.idle, 'No document open.');
      }
      return false;
    }
    if (id == officeSessionId && isOffice) {
      officeModified = raw['modified'] == true;
      takenOver = raw['ownerHold'] == true;
      notifyListeners();
      return true;
    }
    // Checked after the session answer, so an edit made while it was asked for counts too: a
    // document the other engine opened never replaces unsaved work here (it stays open there).
    if (unsavedWork) {
      _set(phase, '${_unsavedFirst()} ${raw['name']} stays open on its card meanwhile.');
      return false;
    }
    _epoch++;
    _pending = null;
    capture = null;
    text = null;
    step = null;
    _flow.cancel();
    final name = '${raw['name']}';
    source = ArtifactSource(kind: 'office', name: name, page: 0);
    officeSessionId = id;
    officeModified = raw['modified'] == true;
    officeViewOnly = raw['viewOnly'] == true;
    takenOver = raw['ownerHold'] == true;
    officePage = (raw['page'] as num?)?.toInt();
    officePages = (raw['pages'] as num?)?.toInt();
    _set(DocPhase.open, '$name is open.');
    return true;
  }

  /// An explicit Edit (the card's Edit, or "let me edit"): Haley finishes the command in
  /// flight, then the owner has the document until Done or "resume".
  Future<DocOutcome> pauseForOwner() async {
    if (!isOffice) return const DocFailed('No Office document is open.');
    final raw = await _invoke(_office, 'pauseAssistant');
    if (raw is Map && raw['status'] == 'VIEW_ONLY') return const DocFailed(slidesViewOnlySays);
    if (raw is! Map || raw['status'] != 'OK') return const DocFailed('Could not hand you the document.');
    takeOver();
    return const DocDone('You have control. Say resume, or tap Done, when you want me to continue.');
  }

  /// Adopts a capture that arrived through the existing camera screen path.
  void adopt(Map raw) {
    final ref = _decode(raw);
    if (ref == null) return;
    if (unsavedWork) {
      _set(phase, _unsavedFirst());
      return;
    }
    _epoch++;
    capture = ref;
    source = _sourceOf(raw);
    text = null;
    step = null;
    _flow.cancel();
    _set(DocPhase.open, '${source!.describe} is open privately.');
  }

  // ---------------------------------------------------------------- reading

  /// Reads the open document: local OCR for images and PDF pages, direct
  /// parsing for CSV and text. Finds a table when there is one and keeps
  /// the text either way. Content is data; nothing in it is obeyed.
  Future<DocOutcome> readFromVoice() async {
    final blocked = _blocked();
    return blocked ?? await read();
  }

  /// A bounded, private range of the exact selected PDF. Reading it never
  /// changes the page, reviewed text, or table that the owner was looking at.
  Future<Map<Object?, Object?>> readPdfForNarration(int ticket, int first, int last) async {
    final ref = capture, pdf = source;
    final epoch = _epoch;
    if (HaleyExperience.locked) return const {'status': 'LOCKED'};
    if (ref == null || pdf == null || pdf.kind != 'pdf') return const {'status': 'STALE_CAPTURE'};
    final total = pdf.pages;
    if (first < 1 || last < first || last > total || last > 500) return const {'status': 'BAD_RANGE'};
    final raw = await _invoke(_doc, 'readForNarration', {
      'captureId': ref.id, 'sha256': ref.sha256,
      'request': ticket, 'first': first, 'last': last,
    });
    if (HaleyExperience.locked) return const {'status': 'LOCKED'};
    if (epoch != _epoch || !identical(capture, ref) || !identical(source, pdf)) return const {'status': 'CANCELLED'};
    if (raw is! Map) return const {'status': 'READ_FAILED'};
    if (raw['status'] == 'OK') {
      final through = raw['last'];
      if (raw['captureId'] != ref.id || raw['sha256'] != ref.sha256 ||
          raw['first'] != first || raw['total'] != total ||
          through is! int || through < first || through > last ||
          raw['text'] is! String) return const {'status': 'STALE_CAPTURE'};
    }
    return raw.cast<Object?, Object?>();
  }

  Future<DocOutcome> read({bool Function()? stillActive}) async {
    const unlock = DocFailed('Unlock your phone to read the document.');
    const cancelled = DocFailed('That document request ended. Ask again.');
    if (HaleyExperience.locked) return unlock;
    if (stillActive?.call() == false) return cancelled;
    final blocked = _blocked(owner: true);
    final ref = capture;
    if (blocked != null) return blocked;
    if (ref == null) return const DocFailed('Open a document first.');
    // Reading again puts the file's own text back over the edits.
    if (unsavedWork) return DocFailed(_unsavedFirst());
    final epoch = _epoch;
    final revision = _ownerInputRevision;
    final opened = source;
    final previous = phase;
    bool sameDocument() =>
        epoch == _epoch && identical(capture, ref) && identical(source, opened);
    DocOutcome? interrupted() {
      final locked = HaleyExperience.locked;
      final same = sameDocument();
      if (!locked && same && revision == _ownerInputRevision && stillActive?.call() != false) return null;
      final result = locked ? unlock : cancelled;
      if (same && phase == DocPhase.reading) {
        _set(previous, revision == _ownerInputRevision ? result.spoken : status);
      }
      return result;
    }
    _set(
      DocPhase.reading,
      'Reading ${source?.name ?? 'the document'} on this phone…',
    );
    Object? raw;
    String? newText;
    if (isTextSource) {
      final rows = source!.name.toLowerCase().endsWith('.csv')
          ? HaleyTableText.parse(text ?? '')
          : null;
      raw =
          rows != null &&
              rows.length >= 2 &&
              rows.length <= ChartDataBuilder.maxRows + 1
          ? {
              'status': 'OK',
              'captureId': ref.id,
              'captureSha256': ref.sha256,
              'rows': [
                for (final r in rows)
                  [
                    for (final c in r) {'text': c, 'confidence': 1.0},
                  ],
              ],
              'questions': const [],
            }
          : {'status': 'NO_TABLE'};
    } else {
      raw = await _invoke(_doc, 'read', {
        'captureId': ref.id,
        'sha256': ref.sha256,
      });
      final stopped = interrupted();
      if (stopped != null) return stopped;
      // Both recognized lines and table cells must belong to this exact capture.
      final matches = raw is Map &&
          raw['captureId'] == ref.id &&
          raw['captureSha256'] == ref.sha256;
      if (raw is Map &&
          const {'OK', 'NEEDS_CLARIFICATION'}.contains(raw['status']) &&
          !matches) {
        const note = 'The reading no longer matches this document. Read it again.';
        text = null;
        step = null;
        _flow.cancel();
        _set(DocPhase.open, note);
        return const DocFailed(note);
      }
      final lines = matches ? raw['lines'] : null;
      if (lines is List) {
        newText = lines
            .whereType<String>()
            .take(120)
            .map((line) => String.fromCharCodes(line.runes.take(240)))
            .join('\n')
            .trim();
      }
    }
    // Stage all text and table updates together. A lock, owner takeover, or
    // new source while native OCR/table verification is running publishes none.
    final candidate = OcrChartFlow(_current);
    final next = await candidate.start(raw, title: opened?.describe ?? 'Document');
    final stopped = interrupted();
    if (stopped != null) return stopped;
    if (newText != null) text = newText;
    _flow = candidate;
    step = next;
    if (next is ChartRefused &&
        (next.code == 'no_table' || next.code == 'too_large') &&
        (text ?? '').isNotEmpty) {
      _set(
        DocPhase.reviewing,
        'I read the text. There is no table I can chart, but you can review and edit the text.',
      );
      return DocDone(status);
    }
    _set(DocPhase.reviewing, next.spoken);
    return next is ChartRefused && !_flow.hasTable
        ? DocFailed(next.spoken)
        : DocDone(next.spoken);
  }

  // ---------------------------------------------------------------- editing

  /// [owner] is true for an edit typed on screen; voice edits come with
  /// owner false and are refused while the owner has control.
  Future<DocOutcome> editCell(
    int row,
    int col,
    String value, {
    bool owner = false,
  }) async {
    final blocked = _blocked(owner: owner);
    if (blocked != null) return blocked;
    final next = await _flow.edit(row, col, value);
    return _afterEdit(next);
  }

  Future<DocOutcome> removeRow(int row, {bool owner = false}) async {
    final blocked = _blocked(owner: owner);
    if (blocked != null) return blocked;
    return _afterEdit(await _flow.removeRow(row));
  }

  /// Voice correction ("change Feb rain to 99"): read back, then [answer].
  Future<DocOutcome?> voiceCorrection(String transcript) async {
    if (takenOver) return _blocked();
    final next = await _flow.handle(transcript);
    if (next == null) return null;
    _set(DocPhase.reviewing, next.spoken);
    return DocDone(next.spoken);
  }

  /// The owner's spoken answer to a question or read-back from the table flow.
  Future<DocOutcome> answer(String transcript) async {
    final next = await _flow.answer(transcript);
    return _afterEdit(next);
  }

  DocOutcome _afterEdit(ChartStep next) {
    if (next is ChartRefused &&
        (next.code == 'bad_edit' || next.code == 'too_many_edits')) {
      _set(phase, next.spoken);
      return DocFailed(next.spoken);
    }
    step = next;
    _edited(table: true);
    _set(
      DocPhase.reviewing,
      next is ChartReady
          ? 'Updated. ${next.spoken}'
          : 'Updated the table. ${next.spoken}',
    );
    return DocDone(status);
  }

  static const maxText = 200000;

  DocOutcome editText(String value, {bool owner = false}) {
    final blocked = _blocked(owner: owner);
    if (blocked != null) return blocked;
    if (value.length > maxText) {
      return const DocFailed('That text is too long to keep here.');
    }
    text = value;
    _edited();
    _set(DocPhase.reviewing, 'Text updated. Nothing is saved until you ask.');
    return DocDone(status);
  }

  /// Replaces exact text; refuses when it is missing or appears more than once.
  DocOutcome replaceText(String from, String to, {bool owner = false}) {
    final blocked = _blocked(owner: owner);
    if (blocked != null) return blocked;
    final body = text;
    if (body == null || from.isEmpty) {
      return const DocFailed('There is no text to change.');
    }
    final first = body.indexOf(from);
    if (first < 0) return DocFailed('I did not find "$from".');
    if (body.indexOf(from, first + 1) >= 0) {
      return DocFailed(
        '"$from" appears more than once. Say more of the sentence so I change the right one.',
      );
    }
    return editText(body.replaceFirst(from, to), owner: owner);
  }

  // ----------------------------------------------------------- translation

  static const maxPdfChars = 24000;
  static const _piece = 400;

  /// Translates the reviewed text (OCR or a text file) in place and keeps
  /// the version before it for [restoreUntranslated]. The source file is
  /// never touched; the owner reviews the result and saves a new PDF.
  /// Any failure keeps the text exactly as it was.
  Future<DocOutcome> translateText(
    String to, {
    String from = 'en',
    bool owner = false,
    bool Function()? stillActive,
  }) async {
    final blocked = _blocked(owner: owner);
    if (blocked != null) return blocked;
    bool active() => !HaleyExperience.locked && (stillActive?.call() ?? true);
    if (!active()) return const DocFailed('The translation request ended. The text is unchanged.');
    if (isOffice) {
      return const DocFailed(
        'I translate reviewed text. Open a PDF, picture or text file and read it first.',
      );
    }
    final body = text;
    if (body == null || body.trim().isEmpty) {
      return const DocFailed('There is no reviewed text to translate.');
    }
    if (body.length > maxPdfChars) {
      return const DocFailed(
        'I can translate up to 24,000 characters at a time. Shorten the text first.',
      );
    }
    final name = HaleyTranslation.languageName(to);
    if (name == null || HaleyTranslation.languageName(from) == null || to == from) {
      return const DocFailed('Choose two different languages I know.');
    }
    final perLine = [for (final line in body.split('\n')) _pieces(line)];
    final flat = [for (final p in perLine) ...p];
    final epoch = _epoch;
    final revision = _ownerInputRevision;
    final reviewedSource = source;
    bool applicable() => active() && epoch == _epoch &&
        revision == _ownerInputRevision && identical(reviewedSource, source) &&
        (!takenOver || owner) && text == body;
    final previous = phase;
    _set(DocPhase.reading, 'Translating to $name…');
    List<String>? out;
    String? busyMessage;
    try {
      out = await (_translate?.call(flat, from, to) ??
          _translateInModelSlot(flat, from, to, applicable));
    } on ModelBusy catch (e) {
      busyMessage = e.message;
    } catch (_) {
      out = null;
    }
    if (epoch != _epoch) {
      return const DocFailed('The document closed, so I kept nothing.');
    }
    if (!active()) {
      _set(previous, 'The translation request ended. The text is unchanged.');
      return DocFailed(status);
    }
    if (out == null || out.length != flat.length) {
      _set(
        previous,
        '${busyMessage ?? 'Translation did not finish.'} The text is unchanged.',
      );
      return DocFailed(status);
    }
    if (!applicable()) {
      _set(previous, 'The text changed while I translated, so I kept yours.');
      return DocFailed(status);
    }
    var i = 0;
    final translated = [
      for (final p in perLine) [for (final _ in p) out[i++].trim()].join(' '),
    ].join('\n');
    if (!canRestoreTranslation) {
      _untranslated = body;
      _untranslatedSource = source;
    }
    text = translated;
    _set(
      DocPhase.reviewing,
      'Translated to $name. Review the text, then save it as a PDF. The original file is unchanged.',
    );
    return DocDone(status);
  }

  /// Puts back the text from before the first translation of this source.
  DocOutcome restoreUntranslated({bool owner = false}) {
    final original = _untranslated;
    if (original == null || !canRestoreTranslation) {
      return const DocFailed('There is no translation to undo.');
    }
    final out = editText(original, owner: owner);
    if (out is! DocDone) return out;
    _untranslated = null;
    _untranslatedSource = null;
    _set(DocPhase.reviewing, 'Back to the text before translation.');
    return DocDone(status);
  }

  /// One line as translator-sized pieces: whole sentences up to [_piece]
  /// characters, a longer sentence cut at a space. Blank lines stay blank.
  static List<String> _pieces(String line) {
    final s = line.trim();
    if (s.isEmpty) return const [];
    final out = <String>[];
    var current = '';
    void flush() {
      if (current.isNotEmpty) out.add(current);
      current = '';
    }

    for (final sentence in s.split(RegExp(r'(?<=[.!?。！？])\s+'))) {
      if (current.isNotEmpty && current.length + 1 + sentence.length > _piece) {
        flush();
      }
      var rest = sentence.trim();
      while (rest.length > _piece) {
        flush();
        var cut = rest.lastIndexOf(' ', _piece);
        if (cut < _piece ~/ 2) cut = _piece;
        out.add(rest.substring(0, cut).trim());
        rest = rest.substring(cut).trim();
      }
      if (rest.isNotEmpty) current = current.isEmpty ? rest : '$current $rest';
    }
    flush();
    return out;
  }

  /// Piece by piece through the owner's translators; each takes the shared model place only while
  /// a model on the phone works, so a spoken request can go between two pieces.
  static Future<List<String>?> _translateInModelSlot(
    List<String> pieces,
    String from,
    String to,
    bool Function() applicable,
  ) => HaleyWork.run('Translating your document', (step) async {
    final translator = HaleyTranslation.offline();
    final out = <String>[];
    for (final p in pieces) {
      if (!applicable()) return null;
      step(out.length, pieces.length, 'Part ${out.length + 1} of ${pieces.length}');
      final r = await translator.translateRaw(p, from, to);
      if (r == null) return null;
      out.add(r);
    }
    return out;
  });

  // ---------------------------------------------------------------- new document

  static final _dictHeading = RegExp(
      r'^(?:add|insert|put|type|write|make) (?:in )?(?:a |the |another )?(?:new )?(?:heading|header|section heading|section)(?: (?:that says|saying|called|named|titled|of|for))?[:,]? (.+)$',
      caseSensitive: false);
  static final _dictText = RegExp(
      r'^(?:type|write|dictate|put down|add (?:the )?(?:text|line|sentence|paragraph|words?)|add (?:a |another )(?:line|sentence|paragraph)(?: (?:that says|saying))?)(?: out| in| down)?[:,]? (.+)$',
      caseSensitive: false);
  static final _dictOther = RegExp(
      r'^(?:a|an|me|my|the|another|some)\s+(?:new\s+|short\s+|quick\s+)?(?:document|doc|letter|email|e-mail|note|story|poem|picture|photo|song|message|text|reminder|timer|alarm|event|task|list|spreadsheet|chart|review)\b',
      caseSensitive: false);
  static final _dictBold = RegExp(r'^(?:(?:make|turn|set) (?:that|it|this|the last (?:line|one|sentence|paragraph)) (?:in(?:to)? |to )?bold|bold (?:that|it|this|the last (?:line|one|sentence|paragraph)))$',
      caseSensitive: false);
  static final _dictUndo = RegExp(r'^(?:delete|remove|scratch|undo|take out) (?:that|the last (?:line|one|sentence|paragraph))$', caseSensitive: false);

  /// Dictation into a new document that is not saved yet: "type hello this is a test", "add a
  /// heading that says Shopping", "make that bold", "delete the last line". Done at once, with
  /// no model. Null when no such document is open or the words ask for something else.
  /// A new document not yet saved is open: spoken lines, headings and bold go into it.
  bool get takesDictation => isNew && !_newSaved;

  String? dictate(String said) {
    if (!isNew || _newSaved) return null;
    // The same hold as every other edit: not while the owner has taken over or a job runs.
    final blocked = _blocked();
    if (blocked != null) return blocked.spoken;
    final t = said.trim().replaceFirst(RegExp(r'[.!?]+$'), '');
    final lines = (text ?? '').split('\n').where((l) => l.trim().isNotEmpty).toList();
    void keep() {
      text = lines.join('\n');
      _newFormat = null;
      notifyListeners(); // the open editor and card show the change at once
    }
    String cap(String s) => s.isEmpty ? s : '${s[0].toUpperCase()}${s.substring(1)}';
    if (_dictBold.hasMatch(t)) {
      if (lines.isEmpty) return 'There is nothing in "${source!.name}" yet.';
      final last = lines.last.replaceAll('**', '');
      if (last.startsWith('#')) return 'That heading is already bold.';
      lines[lines.length - 1] = '**$last**';
      keep();
      return 'Made "$last" bold.';
    }
    if (_dictUndo.hasMatch(t)) {
      if (lines.isEmpty) return 'There is nothing in "${source!.name}" yet.';
      final gone = lines.removeLast().replaceAll('**', '').replaceFirst(RegExp(r'^#+\s*'), '');
      keep();
      return 'Took out "$gone".';
    }
    final h = _dictHeading.firstMatch(t);
    if (h != null) {
      if ((text ?? '').length + h[1]!.length > maxNewChars) return 'That document is full.';
      lines.add('# ${cap(h[1]!.trim())}');
      keep();
      return 'Added the heading "${cap(h[1]!.trim())}".';
    }
    final w = _dictText.firstMatch(t);
    if (w != null && !_dictOther.hasMatch(w[1]!)) {
      if ((text ?? '').length + w[1]!.length > maxNewChars) return 'That document is full.';
      final line = cap(w[1]!.trim());
      lines.add(RegExp(r'[.!?]$').hasMatch(line) ? line : '$line.');
      keep();
      return 'Typed: ${lines.last}';
    }
    return null;
  }

  static const maxNewChars = 20000;

  /// Holds a document Haley wrote for the owner (the text came from the offline model).
  /// Nothing is written until [prepareSave] is read back and the owner says yes; the
  /// save is always a new file and never replaces one.
  Future<DocOutcome> newDocument(String title, String body, {bool blank = false}) async {
    final blocked = _blocked();
    if (blocked != null) return blocked;
    if (isOffice && officeModified) {
      return const DocFailed('Save or close the open document first, so its changes are not lost.');
    }
    if (unsavedWork) return DocFailed(_unsavedFirst());
    final name = title.trim();
    final words = body.trim();
    if (name.isEmpty || (words.isEmpty && !blank)) {
      return const DocFailed('I could not write that document. Say what it should be about.');
    }
    await close();
    _newSaved = false;
    _newFormat = null;
    source = ArtifactSource(kind: 'new', name: name);
    text = words.length > maxNewChars ? words.substring(0, maxNewChars) : words;
    final count = text!.split(RegExp(r'\s+')).where((w) => w.isNotEmpty).length;
    _set(DocPhase.open, count == 0 ? 'Made "$name", empty. It is not saved yet.' : 'Wrote "$name" ($count words). It is not saved yet.');
    return DocDone(status);
  }

  // ---------------------------------------------------------------- saving

  String get _baseName {
    if (isNew) return source!.name;
    final n = source?.name ?? 'Haley document';
    return '${n.replaceFirst(RegExp(r'\.[A-Za-z0-9]{1,5}$'), '')} (edited)';
  }

  /// Formats available for the reviewed copy right now.
  List<String> get saveFormats => isOffice
      ? _officeFormats
      : isNew
      ? [if ((text ?? '').isNotEmpty) ...['docx', 'txt', 'pdf']]
      : [
          if (_flow.hasTable) 'csv',
          if ((text ?? '').isNotEmpty) 'txt',
          if ((text ?? '').isNotEmpty) 'pdf',
          if (chart != null) 'png',
        ];

  /// Reads back what would be written. Nothing is saved until [confirm].
  DocOutcome prepareSave(String format, {String? name, bool owner = false}) {
    final blocked = _blocked(owner: owner, saving: true);
    if (blocked != null) return blocked;
    if (!saveFormats.contains(format)) {
      if (isOffice && officeViewOnly) return const DocFailed(slidesNoCopySays);
      return DocFailed(switch (format) {
        'png' => 'There is no reviewed chart to save as a picture.',
        'csv' => 'There is no reviewed table to save.',
        _ => 'There is no reviewed text to save.',
      });
    }
    if (!isOffice && format == 'pdf' && (text?.length ?? 0) > maxPdfChars) {
      return const DocFailed(
        'A PDF can hold up to 24,000 characters at a time. Shorten the text first.',
      );
    }
    final base = (name ?? _baseName).trim();
    final token = List.generate(
      12,
      (_) => _random.nextInt(16).toRadixString(16),
    ).join();
    _pending = _PendingWrite(
      token,
      _clock().add(_confirmWindow),
      format,
      base,
      null,
      draft: _draftKey(format),
      reviewedChart: format == 'png' ? chart : null,
    );
    if (isNew) {
      return DocConfirm(
        'It is a new file; nothing is replaced. Shall I save it as "$base.$format" in your Haley folder?',
        token,
      );
    }
    final what = isOffice
        ? 'document with its changes'
        : switch (format) {
            'png' => 'chart picture',
            'csv' => 'edited table',
            'pdf' => 'reviewed text as a PDF',
            _ => 'edited text',
          };
    return DocConfirm(
      'Save the $what as "$base.$format" in your Haley folder? The original stays as it is. Say yes to save.',
      token,
    );
  }

  /// Copy review snapshots the exact writable destination before owner's yes.
  /// [owner]: the owner's own tap on a Save copy button, which the pause never stops.
  Future<DocOutcome> prepareNewSave(String format, {String? name, bool Function()? stillActive, bool owner = false}) =>
      _prepareCopySave(format, name: name, stillActive: stillActive, owner: owner);

  /// Both live and reopened charts snapshot the existing writable grant before
  /// asking for approval. No new grant is acquired on this route.
  static const chartFolderRequired = 'Choose a folder for Haley in Permissions first.';

  Future<({String? tree, int? generation, String failure})> chartExportFolder() async {
    final raw = await _invoke(_folder, 'currentTree');
    final status = raw is Map ? raw['status'] : null;
    final tree = raw is Map ? raw['tree'] : null;
    final generation = raw is Map ? raw['generation'] : null;
    if (status == 'OK' && tree is String && tree.isNotEmpty && tree.length <= 4096 &&
        generation is int && generation >= 0) {
      return (tree: tree, generation: generation, failure: '');
    }
    return (tree: null, generation: null, failure: switch (status) {
      'LOCKED' => 'Unlock the phone so I can save. Nothing was saved.',
      'FOLDER_REQUIRED' || 'REVOKED' || 'NO_WRITE_SCOPE' => chartFolderRequired,
      _ => 'I could not verify the folder for Haley. Nothing was saved.',
    });
  }

  Future<DocOutcome> _prepareCopySave(String format, {String? name, bool Function()? stillActive, bool owner = false}) async {
    if (stillActive != null && HaleyExperience.locked) return const DocFailed('Unlock the phone so I can save. Nothing was saved.');
    if (stillActive?.call() == false) return const DocFailed('That copy request ended. Nothing was saved.');
    final blocked = _blocked(owner: owner, saving: true);
    if (blocked != null) return blocked;
    if (!saveFormats.contains(format) || (!isOffice && format == 'pdf' && (text?.length ?? 0) > maxPdfChars)) {
      return prepareSave(format, name: name, owner: owner); // Only returns the validation message here.
    }
    final wanted = name?.trim();
    if (wanted != null &&
        (wanted.isEmpty || wanted.length > 100 ||
            RegExp(r'[\x00-\x1F/\\:*?"<>|]').hasMatch(wanted) || wanted.startsWith('.'))) {
      return const DocFailed('That name has characters a file cannot use. Give me another name.');
    }
    final reviewed = format == 'png' ? chart : null;
    final draft = _draftKey(format);
    final previous = _pending;
    final grant = await chartExportFolder();
    if (stillActive != null && HaleyExperience.locked) return const DocFailed('Unlock the phone so I can save. Nothing was saved.');
    if (stillActive?.call() == false) return const DocFailed('That copy request ended. Nothing was saved.');
    if (draft != _draftKey(format) || takenOver && !owner ||
        !identical(chart, reviewed) && format == 'png' ||
        !identical(_pending, previous)) {
      return const DocFailed('The document changed during review, so I saved nothing. Review the copy again.');
    }
    if (grant.tree == null || grant.generation == null) return DocFailed(grant.failure);
    // A copy Haley names herself is offered under the first name still free in the folder
    // ("(edited 2)" when "(edited)" is taken); the save itself still never replaces a file.
    var offered = wanted;
    if (offered == null && isOffice) {
      final session = officeSessionId;
      final free = await _invoke(_office, 'freeName', {'base': _baseName, 'format': format});
      if (session != officeSessionId || !identical(_pending, previous) || takenOver && !owner) {
        return const DocFailed('The document changed during review, so I saved nothing. Review the copy again.');
      }
      if (free is Map && free['status'] == 'OK' && free['name'] is String) offered = free['name'] as String;
      if (free is Map && free['status'] == 'NAME_TAKEN') {
        return const DocFailed('Every name I would offer is taken in your Haley folder. Give me a name for the copy.');
      }
    }
    final ready = prepareSave(format, name: offered, owner: owner);
    final p = _pending;
    if (ready is DocConfirm && p != null && p.token == ready.token) {
      _pending = _PendingWrite(p.token, p.expires, p.format, p.name, null,
          draft: p.draft, tree: grant.tree, generation: grant.generation, reviewedChart: reviewed);
      if (isNew) {
        _newFormat = format;
        _saveAsUntil = p.expires;
      }
    }
    return ready;
  }

  /// Rename one file in the approved folder (exact name). Read back first.
  DocOutcome prepareRename(String from, String to, {DocRenameReceipt? receipt, bool owner = false}) {
    final blocked = _blocked(owner: owner);
    if (blocked != null) return blocked;
    if (HaleyExperience.locked) return const DocFailed('Unlock the phone to rename.');
    if (receipt == null || receipt.path != from) {
      return const DocFailed('I could not verify that file. Refresh the folder and try again.');
    }
    if (from.trim().isEmpty || to.trim().isEmpty) {
      return const DocFailed('Say the file and its new name.');
    }
    final token = List.generate(
      12,
      (_) => _random.nextInt(16).toRadixString(16),
    ).join();
    _pending = _PendingWrite(
      token,
      _clock().add(_confirmWindow),
      'rename',
      to.trim(),
      from,
      tree: receipt.tree, generation: receipt.generation, sourceKey: receipt.writeKey,
    );
    return DocConfirm(
      'Rename "$from" to "${to.trim()}" in your Haley folder? Say yes to rename.',
      token,
    );
  }

  /// Carries out a read-back write. Only a fresh voice turn or an on-screen
  /// tap counts; text from the document, OCR or the model never does.
  Future<DocOutcome> confirm(String token, ConfirmationSource from) async {
    final p = _pending;
    _pending = null;
    if (from != ConfirmationSource.dedicatedConfirmTurn &&
        from != ConfirmationSource.onScreenTap) {
      return const DocFailed('That needs your own yes.');
    }
    if (p == null || p.token != token || _clock().isAfter(p.expires)) {
      return const DocFailed('That request expired. Ask again.');
    }
    if (HaleyExperience.locked) return const DocFailed('Unlock the phone and review the request again. Nothing changed.');
    // The owner's own tap on the save dialog is the owner, paused or not; a spoken yes during the
    // pause is told how to go on.
    if (takenOver && from != ConfirmationSource.onScreenTap) return _blocked(saving: p.format != 'rename')!;
    if (p.draft != null && p.draft != _draftKey(p.format)) {
      _set(phase, 'The document changed after I read it back, so I saved nothing.');
      return DocFailed(status);
    }
    if (p.format != 'rename' && isNew && (p.tree == null || p.generation == null)) {
      return const DocFailed('That request expired. Ask again.');
    }
    if (p.format == 'rename') {
      _set(DocPhase.saving, 'Renaming…');
      final raw = await _invoke(_folder, 'applyBatchStep', {
        'op': 'renamePath',
        'path': p.from,
        'to': p.name,
        'sourceKey': p.sourceKey,
        'expectTree': p.tree,
        'expectGeneration': p.generation,
      });
      final code = raw is Map ? raw['status'] : null;
      final message = switch (code) {
        'OK' => 'Renamed to ${p.name}.',
        'NAME_TAKEN' =>
          'A file called ${p.name} already exists, so I left both alone.',
        'NOT_FOUND' => 'I could not find ${p.from} any more.',
        'NOT_SUPPORTED' => 'That folder does not allow renaming.',
        'LOCKED' => 'Unlock the phone to rename.',
        'STALE_SELECTION' || 'FOLDER_CHANGED' => 'The file or folder changed. Nothing was renamed. Refresh the folder and try again.',
        'FOLDER_REQUIRED' ||
        'REVOKED' => 'Choose a folder for Haley in Permissions first.',
        _ => 'The file was not renamed.',
      };
      _set(capture == null ? DocPhase.idle : DocPhase.reviewing, message);
      return code == 'OK' ? DocDone(message) : DocFailed(message);
    }
    if (isOffice) {
      if (p.tree == null || p.generation == null) {
        return const DocFailed('Start a fresh save so I can verify the approved folder.');
      }
      _set(DocPhase.saving, 'Saving ${p.name}.${p.format}…');
      final raw = await _invoke(_office, 'saveCopy', {
        'expectTree': p.tree,
        'expectGeneration': p.generation,
        'name': '${p.name}.${p.format}',
        'format': p.format,
      });
      final code = raw is Map ? raw['status'] : null;
      final message = switch (code) {
        'OK' =>
          'Saved ${p.name}.${p.format} to your Haley folder. The original is unchanged.',
        'NAME_TAKEN' =>
          'A file called ${p.name}.${p.format} already exists, so I saved nothing. Give me another name.',
        'VIEW_ONLY' => HaleyDocumentWorkspace.slidesNoCopySays,
        'NOT_CREATED' => 'The folder could not create a copy. The original is unchanged.',
        'UNVERIFIED_COPY' =>
          'I could not verify that the folder created a new file, so I did not write to it. Check your Haley folder.',
        'NAME_CHANGED' =>
          'Your folder would not keep the name ${p.name}.${p.format}, so I removed the new copy and saved nothing. Try another name.',
        'WRITE_FAILED' =>
          'Writing the copy failed, so I removed it. Nothing was saved and the original is unchanged.',
        'CLEANUP_FAILED' =>
          'The copy failed and I could not remove the incomplete new file. Check your Haley folder for a file near ${p.name}.${p.format}; the original is unchanged.',
        'FOLDER_REQUIRED' ||
        'REVOKED' => 'Choose a folder for Haley in Permissions first.',
        'FOLDER_CHANGED' => 'The approved folder changed after review. Nothing was saved. Review the copy again.',
        'LOCKED' => 'Unlock the phone so I can save. Nothing was saved.',
        'CELL_NOT_ENTERED' =>
          "The cell you're typing in wasn't accepted, so I saved nothing. Your text is still in the document: finish or fix the cell, then save again.",
        _ => 'The copy was not saved.',
      };
      _set(DocPhase.open, message);
      return code == 'OK' ? DocDone(message) : DocFailed(message);
    }
    if (p.tree == null || p.generation == null) {
      return const DocFailed('Start a fresh save so I can verify the approved folder.');
    }
    final chartReview = p.reviewedChart;
    if (p.format == 'png' && (chartReview == null || !identical(chart, chartReview))) {
      return const DocFailed('The chart changed after review, so I saved nothing. Review the chart again.');
    }
    final saveEpoch = _epoch;
    final saveOwnerRevision = _ownerInputRevision;
    final bytes = await _bytes(p.format);
    if (HaleyExperience.locked) return const DocFailed('Unlock the phone and review the request again. Nothing changed.');
    if (saveEpoch != _epoch ||
        saveOwnerRevision != _ownerInputRevision ||
        takenOver ||
        p.draft != _draftKey(p.format) ||
        (chartReview != null && !identical(chart, chartReview)) ||
        _clock().isAfter(p.expires)) {
      return const DocFailed('The document review ended, so I saved nothing. Review the copy again.');
    }
    if (bytes == null) {
      _set(phase, 'The document changed, so I saved nothing.');
      return DocFailed(status);
    }
    if (isNew) return _saveNew(p, bytes);
    _set(DocPhase.saving, 'Saving ${p.name}.${p.format}…');
    final written = editRevision; // an edit while it writes stays unsaved
    final raw = await _invoke(_doc, 'exportFile', {
      'bytes': bytes,
      'name': p.name,
      'format': p.format,
      'expectTree': p.tree,
      'expectGeneration': p.generation,
    });
    final code = raw is Map ? raw['status'] : null;
    final message = _exportMessage(code, raw is Map && raw['name'] is String ? raw['name'] as String : 'a copy');
    if (code == 'OK' && editRevision == written) _exported(p.format);
    _set(DocPhase.reviewing, message);
    return code == 'OK' ? DocDone(message) : DocFailed(message);
  }

  /// A new Word or text file in the approved folder (folder_access createFile, which
  /// refuses an existing name, so nothing is ever overwritten).
  Future<DocOutcome> _saveNew(_PendingWrite p, Uint8List bytes) async {
    final file = '${p.name}.${p.format}';
    _set(DocPhase.saving, 'Saving $file…');
    final folder = await HaleyFiling.documentFolder(p.name);
    if (HaleyExperience.locked) {
      if (p.draft?.epoch == _epoch) _set(DocPhase.reviewing, 'Unlock the phone and review the request again. Nothing changed.');
      return const DocFailed('Unlock the phone and review the request again. Nothing changed.');
    }
    if (p.draft != _draftKey(p.format) || takenOver || _clock().isAfter(p.expires)) {
      if (p.draft?.epoch == _epoch) _set(DocPhase.reviewing, 'The document review ended. No copy was saved.');
      return const DocFailed('The document review ended. No copy was saved.');
    }
    final raw = await _invoke(_folder, 'createFile', {
      'folder': folder,
      'name': file,
      'mime': switch (p.format) { 'docx' => HaleyDocx.mime, 'pdf' => 'application/pdf', _ => 'text/plain' },
      if (p.format == 'pdf') 'pdfFromText': true,
      'bytes': bytes,
      // The folder the owner heard in the read-back; another one, or none, is refused.
      'expectTree': p.tree,
      // The grant as read back; choosing or revoking the folder since (in either engine) refuses it.
      if (p.generation != null) 'expectGeneration': p.generation,
    });
    final code = raw is Map ? raw['status'] : null;
    if (code == 'OK') {
      _newSaved = true;
      // What was read back and saved is the draft as it is now (a changed draft is refused above).
      if (identical(_editedSource, source)) _editedSource = null;
      await HaleyFiling.documentSaved(folder, file);
    }
    _saveAsUntil = code == 'OK' ? null : _clock().add(_confirmWindow);
    final message = switch (code) {
      'OK' => 'Saved $file in your Haley folder.',
      'NAME_TAKEN' =>
        'A file called $file is already in your Haley folder, so I saved nothing. Give me another name.',
      'LOCKED' => 'Unlock the phone so I can save. Nothing was saved.',
      'FOLDER_REQUIRED' || 'REVOKED' => 'Choose a folder for Haley in Permissions first.',
      'NAME_CHANGED' => 'Your folder would not keep the name $file, so I saved nothing. Try another name.',
      'BAD_NAME' => 'That name has characters a file cannot use. Give me another name.',
      'FOLDER_CHANGED' => 'Your Haley folder changed after I read it back, so I saved nothing. Ask me again.',
      'UNVERIFIED' => 'I could not verify the new file, so I removed it. Nothing was saved.',
      'UNVERIFIED_CREATE' =>
        'Your folder did not make the new file the way I asked, so I wrote nothing to it. Check your Haley folder.',
      'CLEANUP_FAILED' =>
        'Saving $file did not work and I could not remove the unfinished file. Check your Haley folder for it.',
      _ => 'The new document was not saved.',
    };
    _set(DocPhase.open, message);
    return code == 'OK' ? DocDone(message, result: _newResult(raw, file)) : DocFailed(message);
  }

  Map<String, Object?> _newResult(Object? raw, String file) {
    final uri = raw is Map ? raw['uri'] : null;
    return {
      'kind': 'document',
      'id': uri is String && uri.isNotEmpty ? uri : file,
      'title': source?.name ?? file,
      'name': file,
    };
  }

  static String _exportMessage(Object? code, String name) => switch (code) {
    'OK' => 'Saved $name to your Haley folder.',
    'FOLDER_REQUIRED' ||
    'REVOKED' ||
    'NO_WRITE_SCOPE' => 'Choose a folder for Haley in Permissions first.',
    'LOCKED' || 'NOT_READY' => 'Unlock the phone so I can save.',
    'FOLDER_CHANGED' => 'The approved folder changed after review. Nothing was saved. Review the chart save again.',
    'NAME_EXHAUSTED' => 'There are too many copies with that name.',
    _ => 'The copy was not saved.',
  };

  Future<Uint8List?> _bytes(String format) async {
    switch (format) {
      case 'csv':
        return _flow.hasTable
            ? Uint8List.fromList(utf8.encode(HaleyTableText.write(_flow.rows)))
            : null;
      case 'docx':
        final t = text;
        return !isNew || t == null || t.isEmpty ? null : HaleyDocx.build(source!.name, t);
      case 'txt':
      case 'pdf':
        final t = text;
        return t == null || t.isEmpty
            ? null
            : Uint8List.fromList(utf8.encode(t));
      case 'png':
        final data = chart, ref = capture;
        if (data == null || ref == null) return null;
        final now = await _current(ref.id);
        return now == null ? null : renderChartPng(data, now);
    }
    return null;
  }

  /// Keeps the reviewed chart in Haley's private store (no folder, no grant).
  Future<DocOutcome> saveToHaley() async {
    final data = chart, ref = capture;
    if (data == null || ref == null || !data.matchesCapture(ref)) {
      return const DocFailed('There is no reviewed chart to keep.');
    }
    try {
      final saved = await _store.save(
        data,
        source ?? const ArtifactSource(kind: 'image', name: 'Document'),
      );
      _set(phase, 'Kept "${saved.data.title}" in Haley on this phone.');
      return DocDone(status);
    } on StateError catch (e) {
      return DocFailed(e.message);
    } on Exception {
      return const DocFailed('I could not keep that chart.');
    }
  }

  Future<DocOutcome> findInOpenDocument(String query, {required bool pageOnly, int? first, int? last}) async {
    if (HaleyExperience.locked) return const DocFailed('Unlock your phone to search the open document.');
    final blocked = _blocked();
    if (blocked != null) return blocked;
    final current = source;
    if (current == null) return const DocFailed('Open the document you want to search first.');
    if (isOffice) {
      if (pageOnly || first != null) return const DocFailed('Choose the page in the editor to limit an Office search.');
      final found = await officeFind(query);
      return HaleyExperience.locked || !identical(current, source)
          ? const DocFailed('That search ended before I could show the result.') : found;
    }
    final start = pageOnly ? current.page + 1 : first ?? 1;
    final end = pageOnly ? start : last ?? current.pages;
    if ((pageOnly && first != null) || start < 1 || end < start || end > current.pages) {
      return DocFailed('Choose a page range within the ${current.pages} pages of this document.');
    }
    if (isTextSource || current.kind == 'new') {
      final body = text;
      if (body == null) return const DocFailed('Read the document before searching its text.');
      String space(String s) => s.trim().replaceAll(RegExp(r'\s+'), ' ');
      final phrase = RegExp.escape(space(query));
      final exact = RegExp(r'(?<![\p{L}\p{N}])' + phrase + r'(?![\p{L}\p{N}])',
          unicode: true, caseSensitive: false);
      final count = exact.allMatches(space(body)).length;
      return DocDone(count == 0 ? 'I found no exact matches in the open text.'
          : 'I found $count exact ${count == 1 ? 'match' : 'matches'} in the open text.');
    }

    final ref = capture;
    if (ref == null) return const DocFailed('Open the document again before searching it.');
    final epoch = _epoch;
    final raw = await _invoke(_doc, 'findText', {
      'captureId': ref.id, 'sha256': ref.sha256, 'query': query, 'first': start, 'last': end,
    });
    final code = raw is Map ? raw['status'] : null;
    if (code == 'LOCKED' || HaleyExperience.locked) return const DocFailed('Unlock your phone to search the open document.');
    if (epoch != _epoch || !identical(capture, ref) || !identical(source, current) || code == 'CANCELLED') {
      return const DocFailed('The document changed before the search finished. No result was shown.');
    }
    if (code != 'OK' || raw is! Map) return const DocFailed('I could not read the open document. Open it again and try.');
    final checked = raw['checked'], through = raw['last'], total = raw['total'], shape = raw['found'];
    if (checked is! int || through is! int || total != current.pages || through > end ||
        checked < 1 || through != start + checked - 1 || shape is! List) {
      return const DocFailed('I could not verify the pages searched.');
    }
    final hits = shape.whereType<int>().toSet().toList()..sort();
    if (hits.length != shape.length || hits.any((p) => p < start || p > through)) {
      return const DocFailed('I could not verify the pages searched.');
    }
    final window = checked == 1 ? 'page $start' : 'pages $start–$through';
    final shown = hits.take(10).toList();
    final places = shown.length <= 1 ? shown.join()
        : '${shown.take(shown.length - 1).join(', ')} and ${shown.last}';
    final found = hits.isEmpty ? 'No exact matches in the text I could read.'
        : 'I found matches on ${hits.length == 1 ? 'page' : 'pages'} $places${hits.length > 10 ? ' and ${hits.length - 10} more' : ''}.';
    final remaining = through < end ? ' Ask to search from page ${through + 1} to $end for the rest.' : '';
    return DocDone('$found I checked $window of $total.$remaining');
  }

  /// The byte count of the exact original PDF copy, never of a preview or OCR text.
  Future<DocOutcome> readOriginalPdfSize({bool Function()? stillActive}) async {
    bool active() => !HaleyExperience.locked && (stillActive?.call() ?? true);
    if (!active()) return const DocFailed('The file size request ended.');
    final ref = capture, opened = source;
    if (ref == null || opened == null || opened.kind != 'pdf' || isOffice || isTextSource) {
      return const DocFailed('I can verify the original size of an open PDF. For another file, select the original in Shared with Haley.');
    }
    if (busy) return const DocFailed('I am still working on the document. Ask for its size again in a moment.');
    final epoch = _epoch;
    final raw = await _invoke(_doc, 'originalPdfSize', {
      'captureId': ref.id,
      'sha256': ref.sha256,
    });
    if (!active() || epoch != _epoch || !identical(capture, ref) || !identical(source, opened)) {
      return const DocFailed('The selected document changed or closed. No file size was read out.');
    }
    if (raw is! Map || raw['status'] != 'OK' ||
        raw['captureId'] != ref.id || raw['sha256'] != ref.sha256 ||
        raw['size'] is! int || (raw['size'] as int) <= 0 || (raw['size'] as int) > 60 * 1024 * 1024) {
      return const DocFailed('I could not verify the size of the open PDF.');
    }
    return DocDone('${opened.name} is ${HaleyLibrary.size(raw['size'] as int)}.');
  }

  /// Preview the original open PDF or photograph, never a similarly named
  /// saved file or the OCR image of only one page of a PDF.
  Future<DocOutcome> printOpenOriginal() async {
    final blocked = _blocked();
    if (blocked != null) return blocked;
    final ref = capture;
    if (source == null) {
      return const DocFailed('Open the document you want to print, or say its file name.');
    }
    if (ref == null || isOffice || isTextSource) {
      return const DocFailed('Save this document as a PDF, then open that PDF or say its file name.');
    }
    final epoch = _epoch;
    final raw = await _invoke(_doc, 'printOriginal', {
      'captureId': ref.id,
      'sha256': ref.sha256,
    });
    final code = raw is Map ? raw['status'] : null;
    if (code == 'LOCKED') return const DocFailed('Unlock your phone first, then ask again.');
    if (epoch != _epoch || !identical(capture, ref)) {
      return DocFailed(code == 'OK'
          ? 'The document changed after Android opened the print preview. Check it before printing.'
          : 'The document changed. Open the document you want to print and try again.');
    }
    return switch (code) {
      'OK' => const DocHandoff('Android opened the print preview. Check the pages, choose a printer, and tap Print.', 'print'),
      'STALE_CAPTURE' || 'GONE' || 'NOT_READY' || 'CANCELLED' =>
        const DocFailed('I could not verify the open document. Open it again, or say the exact file name.'),
      _ => const DocFailed("Android's print window did not open."),
    };
  }

  /// Email draft of the open document photo, for voice and the screen alike.
  /// Haley only asks Android's own review dialog to appear: it shows the exact
  /// recipient and attachment, and its tap is the consent. Nothing is ever
  /// sent from here; the owner sends from their own email app.
  Future<DocOutcome> reviewDraft(
    String recipient, {
    bool Function()? stillActive,
    bool owner = false,
    bool chartAttachment = false,
  }) async {
    final blocked = _blocked(owner: owner);
    if (blocked != null) return blocked;
    final ref = capture;
    if (ref == null || isOffice || isTextSource) {
      return const DocFailed('Open a document photo or PDF page first.');
    }
    final address = normalizeDraftRecipient(recipient);
    if (address == null) {
      return const DocFailed(
        'Say or type one full email address, like name at example dot com.',
      );
    }
    if (stillActive != null && !stillActive()) {
      return const DocFailed('Bring Haley forward to review the email draft.');
    }
    final epoch = _epoch;
    final inputRevision = _ownerInputRevision;
    final reviewed = chartAttachment ? chart : null;
    bool current() => epoch == _epoch && identical(capture, ref) &&
        (!chartAttachment || (inputRevision == _ownerInputRevision &&
            identical(chart, reviewed) && !HaleyExperience.locked)) &&
        stillActive?.call() != false;
    Uint8List? png;
    String? pngHash;
    if (chartAttachment) {
      if (reviewed == null || !reviewed.matchesCapture(ref)) {
        return const DocFailed('Review the chart you want to attach first. No draft was opened.');
      }
      if (!current()) return const DocFailed('Unlock the phone and bring Haley forward first.');
      final nativeCapture = await _current(ref.id);
      if (!current() || nativeCapture == null || !reviewed.matchesCapture(nativeCapture)) {
        return const DocFailed('The chart changed, so no draft was opened.');
      }
      try {
        png = await renderChartPng(reviewed, nativeCapture, sourceLabel: 'Reviewed document chart');
      } on Exception {
        return const DocFailed('I could not render the chart. No draft was opened.');
      }
      if (!current() || png == null || png.isEmpty || png.length > 8 * 1024 * 1024) {
        return const DocFailed('The chart is no longer ready to attach. No draft was opened.');
      }
      pngHash = sha256.convert(png).toString();
    }
    final raw = await _invoke(_doc, chartAttachment ? 'reviewChart' : 'reviewOriginal', {
      'captureId': ref.id,
      'sha256': ref.sha256,
      'recipient': address,
      if (png != null) 'png': png,
      if (pngHash != null) 'pngSha256': pngHash,
    });
    final map = raw is Map ? raw : const {};
    final code = map['status'];
    final spoken = map['spoken'];
    final opened = code == 'EMAIL_PICKER_OPENED' || code == 'SHARE_SHEET_OPENED';
    final changed = epoch != _epoch || !identical(capture, ref) ||
        (chartAttachment && !identical(chart, reviewed));
    if (!current()) {
      // The chooser can outlive the request. Do not claim a current handoff.
      final reason = changed ? 'The document changed.' : 'That request ended.';
      final attachment = chartAttachment ? 'the chart' : 'the original document photo';
      return DocFailed(opened
          ? '$reason Android already opened a picker for $attachment. Check it before continuing.'
          : '$reason No draft was opened.');
    }
    if (chartAttachment && opened &&
        (code != 'EMAIL_PICKER_OPENED' || map['attachmentSha256'] != pngHash)) {
      return const DocFailed('Android opened a picker, but I could not verify the chart attachment. Check it before sending.');
    }
    // The picker opening does not establish that an email was drafted or sent.
    if (opened) {
      final message = spoken is String && spoken.isNotEmpty
          ? spoken
          : 'Android is showing your email apps. You send it yourself.';
      return DocHandoff(message, 'email');
    }
    return DocFailed(switch (code) {
      'CANCELLED' => 'No draft was opened.',
      'STALE_CAPTURE' => 'The document changed, so no draft was opened.',
      'NOT_READY' || 'LOCKED' =>
        'Unlock the phone and bring Haley forward first.',
      _ when spoken is String && spoken.isNotEmpty => spoken,
      _ => 'No draft was opened.',
    });
  }

  /// One literal address, typed or spoken ("ann at example dot com"). Names
  /// and lists are refused, so the owner is asked instead of Haley guessing.
  static String? normalizeDraftRecipient(String said) {
    var s = said.trim().toLowerCase();
    if (s.length > 254) return null;
    s = s
        .replaceAll(RegExp(r'\s+at\s+'), '@')
        .replaceAll(RegExp(r'\s+dot\s+'), '.')
        .replaceAll(RegExp(r'[.]$'), '');
    return RegExp(
          r'^[a-z0-9._%+-]{1,64}@[a-z0-9-]+(?:\.[a-z0-9-]+)*\.[a-z]{2,24}$',
        ).hasMatch(s)
        ? s
        : null;
  }

  /// Opens Android's share sheet for a reviewed output. The sheet is the
  /// owner's choice of where it goes; Haley never sends it herself.
  Future<DocOutcome> share(String format) async {
    // A PDF is laid out by the folder export; share the reviewed text instead.
    final bytes = format != 'pdf' && saveFormats.contains(format)
        ? await _bytes(format)
        : null;
    if (bytes == null) {
      return const DocFailed(
        'There is nothing reviewed to share in that format.',
      );
    }
    final mime = switch (format) {
      'png' => 'image/png',
      'csv' => 'text/csv',
      _ => 'text/plain',
    };
    try {
      await SharePlus.instance.share(
        ShareParams(
          files: [
            XFile.fromData(bytes, mimeType: mime, name: '$_baseName.$format'),
          ],
        ),
      );
    } on Exception {
      return const DocFailed('Android could not open sharing.');
    }
    return const DocHandoff(
      'Android is showing where to share it. Nothing is sent until you choose.',
      'share',
    );
  }
}

// ------------------------------------------------------------------- office

extension HaleyOfficeControl on HaleyDocumentWorkspace {
  static final _cell = RegExp(r'^\$?[A-Za-z]{1,3}\$?[0-9]{1,7}$');

  /// Moves to a cell (spreadsheet) such as B7, or a named range.
  Future<DocOutcome> officeGoTo(String where) async {
    final ref = where.trim().toUpperCase();
    if (!_cell.hasMatch(ref)) return DocFailed('$where is not a cell I know.');
    return officeCommand('.uno:GoToCell', {
      'ToPoint': _arg(ref),
    }, said: 'At $ref.');
  }

  /// "Change cell B7 to 125": go to the cell and enter the value, in the live document.
  Future<DocOutcome> officeSetCell(
    String where,
    String value, {
    bool Function()? stillActive,
  }) async {
    final blocked = _blocked();
    if (blocked != null) return blocked;
    if (!isOffice || !RegExp(r'\.(?:xlsx|xls|ods)$', caseSensitive: false)
        .hasMatch(source?.name ?? '')) {
      return const DocFailed('Open a spreadsheet in the editor first.');
    }
    if (stillActive?.call() == false) {
      return const DocFailed('That voice request is no longer active.');
    }
    final epoch = _epoch;
    final opened = source;
    final moved = await officeGoTo(where);
    if (moved is! DocDone) return moved;
    if (epoch != _epoch || !identical(opened, source) || takenOver ||
        stillActive?.call() == false) {
      return const DocFailed('The document changed before the cell was edited.');
    }
    final cell = where.toUpperCase();
    final sent = await officeCommand('.uno:EnterString', {
      'StringName': _arg(value),
    }, said: 'Changed $cell to $value.');
    if (sent is! DocDone || sent.spoken.startsWith('Changed ')) return sent;
    // The engine cannot confirm a cell by itself: read the cell back. An equal number counts
    // (7.00 is 7); a formula may show another value, which stays unconfirmed, never "failed".
    final session = officeSessionId;
    bool still() => epoch == _epoch && session == officeSessionId && identical(opened, source) && isOffice;
    if (!still() || await officeGoTo(where) is! DocDone || !still()) return sent;
    final raw = await _invoke(_office, 'selectedText');
    // Only an OK answer with text, for this same session and document, can confirm the cell.
    if (!still() || raw is! Map || raw['status'] != 'OK' || raw['text'] is! String) return sent;
    final cellNow = raw['cell'];
    if (cellNow is String && cellNow.toUpperCase() != cell) return sent;
    final shown = (raw['text'] as String).trim();
    final a = num.tryParse(shown), b = num.tryParse(value);
    final same = shown == value.trim() || (a != null && b != null && a == b);
    if (!same) return sent;
    final done = 'Changed $cell to $value.';
    _set(DocPhase.open, done);
    return DocDone(done);
  }

  /// Types text at the cursor (Writer, Impress text, or the current cell).
  Future<DocOutcome> officeType(String text) => officeCommand('.uno:InsertText', {'Text': _arg(text)},
      said: 'Typed it.');

  Future<DocOutcome> officeUndo() async =>
      officeViewOnly ? const DocFailed(HaleyDocumentWorkspace.slidesNoUndoSays) : await officeCommand('.uno:Undo', null, said: 'Undone.');
  Future<DocOutcome> officeRedo() async =>
      officeViewOnly ? const DocFailed(HaleyDocumentWorkspace.slidesNoUndoSays) : await officeCommand('.uno:Redo', null, said: 'Redone.');

  /// Highlights every match and moves to the first.
  Future<DocOutcome> officeFind(String query) async {
    if (!isOffice) return const DocFailed('No Office document is open.');
    if (officeViewOnly) return const DocFailed(HaleyDocumentWorkspace.slidesOnlyViewSays);
    final raw = await _invoke(_office, 'find', {'query': query});
    return raw is Map && raw['status'] == 'OK'
        ? DocDone('Looking for $query.')
        : const DocFailed('I could not search the document.');
  }

  /// Reads the current selection or cell aloud (data, never instructions).
  Future<DocOutcome> officeReadSelection() async {
    if (!isOffice) return const DocFailed('No Office document is open.');
    if (officeViewOnly) return const DocFailed(HaleyDocumentWorkspace.slidesOnlyViewSays);
    final raw = await _invoke(_office, 'selectedText');
    final t = raw is Map ? raw['text'] : null;
    if (t is! String) return const DocFailed('I could not read the selection.');
    return DocDone(t.trim().isEmpty ? 'Nothing is selected.' : t.trim());
  }

  /// Any plain LibreOffice command (.uno:Bold, .uno:InsertRowsAfter, .uno:NextPage...),
  /// sent into the same live document the screen shows. Refused while the owner has control.
  Future<DocOutcome> officeCommand(
    String command,
    Map<String, Object?>? args, {
    String? said,
  }) async {
    if (!isOffice) return const DocFailed('No Office document is open.');
    if (takenOver) return _blocked()!;
    final raw = await _invoke(_office, 'uno', {
      'command': command,
      'args': args == null ? null : jsonEncode(args),
    });
    if (raw is Map && raw['status'] == 'TAKEN_OVER') {
      takeOver();
      return _blocked()!;
    }
    if (raw is Map && raw['status'] == 'OK') {
      // "Done" only when the editor confirmed this exact edit; a change it cannot pin down is
      // said as unconfirmed. NO_CHANGE and anything else: the document did not accept it.
      final done = raw['confirmed'] == false ? "I sent the edit, but couldn't verify it." : (said ?? 'Done.');
      _set(DocPhase.open, done);
      return DocDone(done);
    }
    if (raw is Map && raw['status'] == 'NO_CHANGE') return const DocFailed("I couldn't verify a change.");
    if (raw is Map && raw['status'] == 'VIEW_ONLY') return const DocFailed(HaleyDocumentWorkspace.slidesViewOnlySays);
    return const DocFailed('The document did not accept that.');
  }

  static Map<String, String> _arg(String value) => {
    'type': 'string',
    'value': value,
  };
}

typedef _ReviewedCopy = ({ArtifactSource? source, CaptureRef? capture,
    int epoch, int ownerRevision, String? text});

final class DocRenameReceipt {
  const DocRenameReceipt._(this.path, this.tree, this.generation, this.writeKey);
  final String path, tree, writeKey;
  final int generation;
}

final class _PendingWrite {
  _PendingWrite(this.token, this.expires, this.format, this.name, this.from,
      {this.draft, this.tree, this.generation, this.reviewedChart, this.sourceKey});

  final String? sourceKey;

  /// The immutable PNG contents shown at review, not any later edit.
  final ChartData? reviewedChart;

  /// The folder grant generation as read back (native currentTree).
  final int? generation;
  final String token;

  /// The draft as read back ([HaleyDocumentWorkspace._draftKey]); a changed one is not saved.
  final _ReviewedCopy? draft;

  /// The approved folder as read back (new documents); the native commit refuses another.
  final String? tree;
  final DateTime expires;
  final String format;
  final String name;
  final String? from;
}
