import 'haley_document_workspace.dart';
import 'haley_folder_ops.dart';

/// One saved document named by its result news (kind "document", id = the new file's uri,
/// or its file name). Found only by its exact path in the approved Haley folder, never by
/// a similar name; a name that fits two files opens neither.
final class DocumentFile {
  const DocumentFile(this.path, this.size);
  final String path;
  final int size;
  String get name => path.split('/').last;
  String get folder => path.contains('/') ? path.substring(0, path.lastIndexOf('/')) : 'your Haley folder';
  String get sizeWords => size < 1024
      ? '$size bytes'
      : size < 1024 * 1024
      ? '${(size / 1024).toStringAsFixed(1)} KB'
      : '${(size / (1024 * 1024)).toStringAsFixed(1)} MB';
}

/// The Home document card's actions inside Haley: open that exact file in the document
/// screen's workspace, and its details (name, folder, size).
class HaleyDocumentResult {
  HaleyDocumentResult({HaleyDocumentWorkspace? workspace, HaleyFolderOps? folder})
    : _ws = workspace ?? HaleyDocumentWorkspace.instance,
      _folder = folder ?? HaleyFolderOps.instance;

  final HaleyDocumentWorkspace _ws;
  final HaleyFolderOps _folder;

  /// The id as a path to compare: the decoded document id of a content uri
  /// ("primary:Documents/Haley/Notes.docx"), or a plain file name.
  static String? _key(String id) {
    final t = id.trim();
    if (t.isEmpty || t.length > 2000) return null;
    String decoded;
    try {
      decoded = Uri.decodeComponent(t);
    } on ArgumentError {
      return null;
    }
    if (decoded.contains('\u0000') || RegExp(r'(?:^|[/:])\.\.(?:[/]|$)').hasMatch(decoded)) return null;
    if (!t.startsWith('content://') && decoded.contains('/')) return null; // plain ids are one name
    return decoded;
  }

  /// The one file in the approved folder this id names, or null.
  Future<({DocumentFile? file, String? why})> find(String id) async {
    final key = _key(id);
    if (key == null) return (file: null, why: 'That document link is not one Haley made.');
    final r = await _folder.list();
    final l = r.listing;
    if (l == null) return (file: null, why: r.why);
    final fits = [
      for (final e in l.files)
        if (key == e.path || key.endsWith('/${e.path}') || key.endsWith(':${e.path}')) e,
    ];
    if (fits.isEmpty) return (file: null, why: 'That document is no longer in your Haley folder.');
    final longest = fits.map((e) => e.path.length).reduce((a, b) => a > b ? a : b);
    final best = fits.where((e) => e.path.length == longest).toList();
    if (best.length != 1) return (file: null, why: 'More than one file fits that document, so I opened neither.');
    return (file: DocumentFile(best.single.path, best.single.size), why: null);
  }

  /// Opens that exact file in Haley's document workspace (the document screen shows it).
  Future<DocOutcome> open(String id) async {
    final found = await find(id);
    final file = found.file;
    if (file == null) return DocFailed(found.why ?? 'I could not find that document.');
    return _ws.open(fromFolder: file.path);
  }

  /// "Houseplant Care.docx", its folder and its size, or why not.
  Future<({String title, String body})> details(String id) async {
    final found = await find(id);
    final file = found.file;
    if (file == null) return (title: 'Document', body: found.why ?? 'I could not find that document.');
    return (title: file.name, body: 'Folder: ${file.folder}\nSize: ${file.sizeWords}');
  }
}