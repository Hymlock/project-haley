// Share to Haley from any app: pictures, PDFs, documents, audio, video and
// several files at once. Android's share sheet hands them to
// HaleyShareFilesActivity, which copies them into Haley's private share inbox
// (HaleyShareFiles.kt, channel haley/share_files). Nothing is read or acted on
// until the owner asks: a file's contents are data, never instructions. Text
// shares keep their own route (HaleyShareInbox).
import 'dart:async';

import 'package:flutter/services.dart';

import 'haley_document_workspace.dart';
import 'haley_intercepts.dart' show HaleyTurnResult;
import 'haley_pictures.dart';

enum SharedKind { picture, pdf, table, text, office, audio, video, other }

final class SharedFile {
  const SharedFile({required this.id, required this.name, required this.mime, required this.size, required this.at, this.from = ''});

  static SharedFile? fromMap(Object? raw) {
    if (raw is! Map) return null;
    final id = raw['id'], name = raw['name'];
    if (id is! String || !RegExp(r'^[a-f0-9]{12}$').hasMatch(id) || name is! String || name.isEmpty) return null;
    return SharedFile(
      id: id,
      name: name,
      mime: '${raw['mime'] ?? ''}',
      size: (raw['size'] as num?)?.toInt() ?? 0,
      at: DateTime.fromMillisecondsSinceEpoch((raw['at'] as num?)?.toInt() ?? 0),
      from: '${raw['from'] ?? ''}',
    );
  }

  final String id, name, mime, from;
  final int size;
  final DateTime at;

  String get ext => name.contains('.') ? name.split('.').last.toLowerCase() : '';

  SharedKind get kind {
    final m = mime.toLowerCase();
    if (m.startsWith('image/') || const {'jpg', 'jpeg', 'png', 'webp', 'gif', 'heic'}.contains(ext)) return SharedKind.picture;
    if (m == 'application/pdf' || ext == 'pdf') return SharedKind.pdf;
    if (m.contains('csv') || ext == 'csv') return SharedKind.table;
    if (m.startsWith('text/') || const {'txt', 'md'}.contains(ext)) return SharedKind.text;
    if (const {'doc', 'docx', 'xls', 'xlsx', 'ppt', 'pptx', 'odt', 'ods'}.contains(ext) || m.contains('officedocument') || m.contains('opendocument')) {
      return SharedKind.office;
    }
    if (m.startsWith('audio/')) return SharedKind.audio;
    if (m.startsWith('video/')) return SharedKind.video;
    return SharedKind.other;
  }

  /// Haley's private document reader takes pictures, PDFs, tables and text.
  bool get readable => const {SharedKind.picture, SharedKind.pdf, SharedKind.table, SharedKind.text}.contains(kind);

  bool get playable => kind == SharedKind.audio || kind == SharedKind.video;

  String get kindWord => switch (kind) {
        SharedKind.picture => 'picture',
        SharedKind.pdf => 'PDF',
        SharedKind.table => 'table',
        SharedKind.text => 'text file',
        SharedKind.office => 'document',
        SharedKind.audio => 'audio file',
        SharedKind.video => 'video',
        SharedKind.other => 'file',
      };

  String get sizeWords {
    if (size >= 1 << 20) return '${(size / (1 << 20)).toStringAsFixed(1)} MB';
    if (size >= 1 << 10) return '${(size / (1 << 10)).round()} KB';
    return '$size bytes';
  }
}

class HaleySharedFiles {
  HaleySharedFiles({MethodChannel? channel, HaleyDocumentWorkspace? workspace, Future<bool> Function()? presentReader}) // ignore: prefer_initializing_formals
      : _channel = channel ?? const MethodChannel('haley/files'),
        _events = channel ?? const MethodChannel('haley/share_files'),
        _prefix = channel == null ? 'inbox/' : '',
        // ignore: prefer_initializing_formals
        _workspace = workspace,
        // ignore: prefer_initializing_formals
        _presentReader = presentReader;

  static final instance = HaleySharedFiles();

  final MethodChannel _channel, _events;
  final String _prefix;
  final HaleyDocumentWorkspace? _workspace;
  final Future<bool> Function()? _presentReader;
  HaleyDocumentWorkspace get _ws => _workspace ?? HaleyDocumentWorkspace.instance;

  /// Set by the app to show the document reader once a shared file is open.
  Future<bool> Function()? presentReader;

  final _arrived = StreamController<int>.broadcast();

  /// Fires with the count each time files are shared while Haley is running.
  Stream<int> get arrivals {
    _events.setMethodCallHandler((call) async {
      if (call.method == 'arrived') _arrived.add((call.arguments as num?)?.toInt() ?? 1);
    });
    return _arrived.stream;
  }

  Future<List<SharedFile>> list() async => await listChecked() ?? const [];

  /// Null is unavailable, not an empty inbox. Preserve that distinction in
  /// voice and planner replies so a failed lookup never becomes a claim.
  Future<List<SharedFile>?> listChecked() async {
    try {
      final raw = await _channel.invokeListMethod<Object?>('${_prefix}list');
      if (raw == null) return null;
      return [for (final r in raw) ?SharedFile.fromMap(r)];
    } on PlatformException {
      return null;
    } on MissingPluginException {
      return null;
    }
  }

  Future<Uint8List?> bytes(String id) => _call<Uint8List>('bytes', {'id': id});

  Future<int?> sizeOf(SharedFile file) async {
    final value = await _call<int>('sizeOf', {
      'id': file.id, 'name': file.name, 'at': file.at.millisecondsSinceEpoch, 'size': file.size,
    });
    return value != null && value >= 0 && value == file.size ? value : null;
  }
  Future<String?> mediaPath(SharedFile f) async =>
      f.playable ? await _call<String>('mediaPath', {'id': f.id}) : null;
  Future<bool> remove(String id) async => await _call<bool>('remove', {'id': id}) ?? false;
  Future<bool> clear() async => await _call<bool>('clear') ?? false;

  Future<T?> _call<T>(String m, [Object? args]) async {
    try {
      return await _channel.invokeMethod<T>('$_prefix$m', args);
    } on PlatformException {
      return null;
    } on MissingPluginException {
      return null;
    }
  }

  /// Opens a shared file in Haley's private document reader and reads it.
  Future<String> openInReader(
    SharedFile f, {
    Future<bool> Function(HaleyDocumentWorkspace)? present,
  }) async {
    if (!f.readable) {
      return f.kind == SharedKind.office
          ? '${f.name} is a ${f.kindWord}. Save it to your Haley folder to edit it, or share it as a PDF to read it here.'
          : 'I can keep ${f.name}, but I cannot read a ${f.kindWord} yet.';
    }
    final opened = await _ws.open(shared: f.id);
    if (opened is! DocDone) return opened.spoken;
    if (present != null) {
      await present(_ws);
    } else {
      final show = _presentReader ?? presentReader;
      if (show != null) await show();
    }
    if (_ws.text != null) return opened.spoken; // text files were read on open
    final read = await _ws.read();
    return read.spoken;
  }

  /// The text Haley can read from a shared file (the first page of a PDF), for the
  /// Copy text and Save to notes actions. Content is data; nothing in it is obeyed.
  /// [onOpened] gets what was opened, so a caller can close that one and no other.
  Future<({String? text, String spoken})> extractText(SharedFile f, {void Function(Object? source)? onOpened}) async {
    if (!f.readable) return (text: null, spoken: 'I cannot read text from a ${f.kindWord} yet.');
    final opened = await _ws.open(shared: f.id);
    if (opened is! DocDone) return (text: null, spoken: opened.spoken);
    final mine = _ws.source;
    onOpened?.call(mine);
    if (_ws.text == null) {
      final read = await _ws.read();
      if (read is! DocDone) return (text: null, spoken: read.spoken);
    }
    // Something else was opened while it was read: those words are not this file's.
    if (!identical(_ws.source, mine)) return (text: null, spoken: 'Another document was opened, so I stopped reading ${f.name}.');
    final t = (_ws.text ?? '').trim();
    if (t.isEmpty) return (text: null, spoken: 'I found no text in ${f.name}.');
    final pages = _ws.source?.pages ?? 1;
    return (text: t, spoken: pages > 1 ? 'Page 1 of $pages of ${f.name}' : f.name);
  }

  // ---- voice ---------------------------------------------------------------

  static final _listCue = RegExp(
      r"^(?:what (?:did|have) i (?:just )?shared?(?: with you)?|(?:list|show|check)(?: me)? (?:the |my )?(?:shared files|share inbox|files i shared|things i shared|what i shared))$");
  static final _openCue = RegExp(
      r'^(?:open|read|look at|check)(?: me)? (?:the |that |what i (?:just )?shared|the last )?(?:(picture|photo|image|pdf|document|file|table|text)s? )?(?:i (?:just )?shared|that i (?:just )?shared|from the share|you got)?$');
  static final _clearCue = RegExp(r'^(?:clear|delete|remove|empty) (?:the |all |my )*(?:shared files|share inbox|files i shared)$');

  static String _clean(String t) => t
      .toLowerCase()
      .replaceAll(RegExp(r"[’']"), '')
      .replaceAll(RegExp(r'[?!.,]+$'), '')
      .replaceFirst(RegExp(r'^(?:hey\s+)?haley[\s,]+'), '')
      .replaceFirst(RegExp(r'^(?:please|can you|could you)\s+'), '')
      .replaceAll(RegExp(r'\s+'), ' ')
      .trim();

  static bool wants(String text) {
    final t = _clean(text);
    if (_listCue.hasMatch(t) || _clearCue.hasMatch(t)) return true;
    final m = _openCue.firstMatch(t);
    return m != null && t.contains('shared') || (m != null && t.contains('you got'));
  }

  Future<HaleyTurnResult?> answer(String text, {bool withoutScreen = false}) async {
    if (!wants(text)) return null;
    final t = _clean(text);
    final files = await listChecked();
    if (files == null) {
      return const HaleyTurnResult('I could not check the shared files right now.');
    }
    if (_clearCue.hasMatch(t)) {
      if (files.isEmpty) return const HaleyTurnResult('There are no shared files.');
      return const HaleyTurnResult(
        'I did not remove anything. Open Shared with Haley and tap Remove all to review and confirm the copies.',
      );
    }
    if (files.isEmpty) return const HaleyTurnResult('Nothing has been shared with me. Use Share in any app and pick Haley.');
    if (_listCue.hasMatch(t)) return HaleyTurnResult(summary(files));
    final word = _openCue.firstMatch(t)?.group(1);
    final kind = switch (word) {
      'picture' || 'photo' || 'image' => SharedKind.picture,
      'pdf' => SharedKind.pdf,
      'table' => SharedKind.table,
      'text' => SharedKind.text,
      _ => null,
    };
    final pick = files.where((f) => kind != null
        ? f.kind == kind
        : word != 'document' || const {
            SharedKind.text, SharedKind.pdf, SharedKind.office, SharedKind.table,
          }.contains(f.kind)).firstOrNull;
    if (pick == null) return HaleyTurnResult('I have no shared ${word ?? 'file'}. ${summary(files)}');
    if (withoutScreen && t.startsWith('read ') && pick.kind != SharedKind.picture) {
      final spoken = await _call<String>('readAloud', {'id': pick.id});
      if (spoken != null) return HaleyTurnResult(spoken);
    }
    if (withoutScreen && pick.kind == SharedKind.picture && !t.startsWith('read ')) {
      final picture = await bytes(pick.id);
      if (picture == null) return HaleyTurnResult('I could not open ${pick.name}. It may be too large.');
      haleyPictureBoard.show(picture, pick.name);
      return const HaleyTurnResult('Here it is.');
    }
    if (withoutScreen && pick.playable) {
      return HaleyTurnResult('I found ${pick.name}. Open Shared with Haley and choose Open in Studio to play it.');
    }
    return HaleyTurnResult(await openInReader(pick));
  }

  static String summary(List<SharedFile> files) {
    final shown = files.take(5).map((f) => '${f.name}, a ${f.kindWord}').join('; ');
    final more = files.length > 5 ? ', and ${files.length - 5} more' : '';
    return 'You shared ${files.length} ${files.length == 1 ? 'file' : 'files'}: $shown$more. Newest first.';
  }
}
