// Voice for Haley's library: "how much space is Haley using", "where are my
// files", "find the picture I made of a sunset", "clean up my storage" (a
// suggestion, then a yes moves files to Haley's trash, which can be undone by
// hand), "what's in Haley's trash", "empty Haley's trash" (a fresh yes, then
// permanent). Nothing is moved or deleted without the owner's yes.
import 'haley_library.dart';
import 'haley_library_subjects.dart';
import 'haley_questions.dart';

/// The newest thing Haley made, from her private catalogs: what it is, its bytes, extension and prompt.
typedef LatestMade = Future<({LibraryKind kind, List<int> bytes, String ext, String prompt, String source})?> Function(
    String? kindWord);

class HaleyLibraryVoice {
  HaleyLibraryVoice(this.lib, {this.latestMade, DateTime Function()? clock}) : _now = clock ?? DateTime.now;
  final DateTime Function() _now;
  final HaleyLibrary lib;

  /// Reads the newest generated picture or audio; null when the host has no catalogs (tests, other platforms).
  final LatestMade? latestMade;

  // "save that picture to my library", "keep that song", "put it in Haley's library".
  static final _keep = RegExp(
      r"^(?:save|keep|put|add|store) (?:that|this|it|the last|my last|the) ?(picture|image|photo|song|sound|clip|audio|music)? ?"
      r"(?:you (?:just )?made )?(?:to|in|into) (?:my |the |haley's )?(?:library|haley library|haley folder)$|"
      r"^keep (?:that|this|the last) (picture|image|photo|song|sound|clip|audio|music)$");

  // One question at a time. A cleanup approval must never be interpreted
  // as approval for a previous permanent deletion (or vice versa).
  ({DateTime at, List<LibraryItem> items, bool cleanup, String? emptyStamp})? _pending;
  static const pendingTtl = Duration(seconds: 90);

  bool get _pendingLive {
    final pending = _pending;
    if (pending == null) return false;
    final age = _now().difference(pending.at);
    if (!age.isNegative && age <= pendingTtl) return true;
    _pending = null;
    return false;
  }

  /// The copy already in the library of the newest thing she made.
  Future<LibraryItem?> Function(String? kindWord)? filedCopy;

  /// Why things cannot be filed just now, when they cannot.
  String? Function()? trouble;

  /// What the last search found, newest first (for the screen to show).
  List<LibraryItem> lastFound = const [];

  static String _clean(String text) => text
      .toLowerCase()
      .replaceAll(RegExp(r"[^a-z0-9' ]"), ' ')
      .replaceAll(RegExp(r'\s+'), ' ')
      .trim()
      .replaceFirst(RegExp(r'^(?:hey |ok |okay )?(?:haley|hailey|hayley)\s+'), '')
      .replaceFirst(RegExp(r'^(?:please |can you |could you )+'), '');

  static final _overview = RegExp(r"\b(?:how much (?:space|storage|room)|what(?:'s| is) (?:taking|using) (?:up )?(?:space|storage|room)|storage overview|how full is (?:my )?(?:phone|storage))\b");
  static final _where = RegExp(r"^(?:where (?:are|do you (?:keep|put|save)) my (?:files|things|stuff|pictures|songs|recordings|documents)|open (?:my |the )?haley (?:folder|library)|show (?:me )?(?:my |the )?haley (?:folder|library))\b");
  static final _find = RegExp(r"^(?:find|search for|look for|where(?:'s| is)) (?:the |my |that )?(picture|image|photo|song|sound|recording|document|video|chart|workflow|coding project|code project|file)s? (?:i |you |we )?(?:made |created |generated |recorded |saved )?(?:of |about |with |called |named |from )?(.+)$");
  static final _cleanup = RegExp(r"\b(?:clean up|tidy up|free up)\b.*\b(?:storage|space|files|library|phone)\b|^(?:clean up|free up space)$");
  static final _trashInfo = RegExp(r"^what(?:'s| is) in (?:haley's |the |my )?trash\b");
  static final _emptyTrash = RegExp(r"^(?:empty|clear) (?:haley's |the |my )?trash\b");
  // Deleting the real files (owner, Dec 6): one thing, a whole folder, or everything older
  // than a time. Always read back as a count and a folder, then a spoken yes; to the trash.
  static const _kindPattern = r'(picture|image|photo|song|sound|recording|document|video)s?';
  static final _deleteThat = RegExp(
      '^(?:delete|remove|trash|get rid of|throw away) (?:that|this|the last|the latest|the newest|my last|my latest) $_kindPattern\$');
  static final _deleteFolder = RegExp(
      '^(?:clear out|clean out|empty|delete everything in|delete all(?: of)?|remove all(?: of)?|wipe) (?:the |my |this |all (?:the |my )?)?(?:$_kindPattern|folder)(?: folder| library)?\$');
  static final _deleteOlder = RegExp(
      '^(?:delete|remove|clear out|trash|get rid of) (?:everything|all|anything|all (?:the |my )?files|all (?:the |my )?$_kindPattern|(?:the |my )?$_kindPattern)'
      r" (?:that is |that are |that's |from )?(?:older than|longer than|more than|over) (a|an|one|two|three|four|five|six|seven|eight|nine|ten|twelve|\d+) (day|week|month|year)s?(?: ago| old)?$");
  static const _numbers = {'a': 1, 'an': 1, 'one': 1, 'two': 2, 'three': 3, 'four': 4, 'five': 5, 'six': 6, 'seven': 7, 'eight': 8, 'nine': 9, 'ten': 10, 'twelve': 12};
  static const _unitDays = {'day': 1, 'week': 7, 'month': 30, 'year': 365};

  // The owner's own order, by voice (owner, Dec 13): "rename the animals folder to wildlife", "move the
  // picture of the deer to favourites", "put my songs about rain in the Sleep folder", "rename the
  // picture of the deer to Christmas deer", "move that to family".
  static const _any = r'(picture|image|photo|song|sound|recording|document|video|chart|workflow)';
  static final _renameFolder = RegExp(r'^(?:rename|change the name of) (?:the |my )?(.+?) folder (?:to|as) (.+?)(?: folder)?$');
  static final _renameItem = RegExp('^(?:rename|change the name of) (?:the |my )?$_any (?:of|about|with) (.+?) (?:to|as) (.+)\$');
  static final _moveItem = RegExp('^(?:move|put|file) (all )?(?:of )?(?:the |my )?$_any(s)? (?:of|about|with) (.+?) (?:to|into|in|under) (?:the |my |a (?:new )?folder (?:called |named )?)?(.+?)(?: folder)?\$');
  static final _moveThat = RegExp('^(?:move|put|file) (?:it|that|this)(?: $_any)? (?:to|into|in|under) (?:the |my |a (?:new )?folder (?:called |named )?)(.+?)(?: folder)\$');

  Future<String?> _order(String t) async {
    try {
      final folder = _renameFolder.firstMatch(t);
      if (folder != null) {
        final to = await lib.renameFolder(folder[1]!, folder[2]!);
        return to == null ? null : 'Done. The ${folder[1]} folder is called ${to.split('/').last} now, and new things for it go there.';
      }
      final item = _renameItem.firstMatch(t);
      if (item != null) {
        final found = await lib.search(item[2]!, kind: _kindWords[item[1]], limit: 1);
        if (found.isEmpty) return null;
        lastFound = found;
        return 'Done. "${found.first.name}" is called "${await lib.renameItem(found.first, HaleySubjects.title(item[3]!))}" now.';
      }
      final that = _moveThat.firstMatch(t), move = that == null ? _moveItem.firstMatch(t) : null;
      if (that == null && move == null) return null;
      final found = that != null
          ? lastFound.take(1).toList()
          : await lib.search(move![4]!, kind: _kindWords[move[2]], limit: move[1] != null || move[3] != null ? 500 : 1);
      if (found.isEmpty) return null;
      final to = await lib.moveItems(found, that?[2] ?? move![5]!);
      lastFound = const [];
      return 'Done. ${found.length == 1 ? '"${found.first.name}" is' : '${found.length} files are'} in $to now.';
    } on StateError catch (e) {
      return '${e.message} Nothing was changed.';
    } on Object {
      return 'I could not change that. Check all-files access for Haley in Permissions.';
    }
  }

  static const _verbs = {'move', 'delete', 'empty'};

  String _ask(String words, String always) => HaleyQuestions.instance.ask('library', words,
      waiting: () => _pendingLive,
      drop: () {
        _pending = null;
      },
      verbs: _verbs,
      always: always);

  static const _kindWords = {
    'picture': LibraryKind.pictures, 'image': LibraryKind.pictures, 'photo': LibraryKind.pictures,
    'song': LibraryKind.songs, 'sound': LibraryKind.sounds, 'recording': LibraryKind.recordings,
    'document': LibraryKind.documents, 'video': LibraryKind.videos, 'chart': LibraryKind.charts, 'workflow': LibraryKind.workflows,
    'coding project': LibraryKind.code, 'code project': LibraryKind.code,
  };

  bool wants(String text) {
    final t = _clean(text);
    if (_pendingLive && HaleyReply.read(text, verbs: _verbs) != null) return true;
    if (latestMade != null && _keep.hasMatch(t)) return true;
    if (_deleteThat.hasMatch(t) || _deleteFolder.hasMatch(t) || _deleteOlder.hasMatch(t)) return true;
    if (_renameFolder.hasMatch(t) || _renameItem.hasMatch(t) || _moveItem.hasMatch(t) || (lastFound.isNotEmpty && _moveThat.hasMatch(t))) return true;
    return _overview.hasMatch(t) || _where.hasMatch(t) || _find.hasMatch(t) || _cleanup.hasMatch(t) ||
        _trashInfo.hasMatch(t) || _emptyTrash.hasMatch(t);
  }

  Future<String?> answer(String text) async {
    final t = _clean(text);
    if (_pendingLive) {
      if (HaleyReply.isNo(text, verbs: _verbs)) {
        _pending = null;
        return 'Okay, I left everything where it is.';
      }
      if (HaleyReply.isYes(text, verbs: _verbs)) {
        final pending = _pending!;
        _pending = null;
        if (pending.emptyStamp != null) {
          if ((await lib.reviewTrash()).stamp != pending.emptyStamp) {
            return 'The trash changed. Nothing was deleted. Ask me to review it again.';
          }
          final n = await lib.emptyTrash();
          return "Emptied Haley's trash: $n ${n == 1 ? 'file is' : 'files are'} gone for good.";
        }
        final items = pending.items;
        if (pending.cleanup) {
          final stillSuggested = {
            for (final group in await lib.cleanupSuggestions())
              for (final item in group.items) (item.file.path, item.bytes, item.modified),
          };
          if (items.any((i) => !stillSuggested.contains((i.file.path, i.bytes, i.modified)))) {
            return 'The files changed. Nothing was moved. Ask me to check again.';
          }
        }
        final n = await lib.moveToTrash(items);
        if (n != items.length) return 'Moved $n of ${items.length} files. The others changed or disappeared.';
        return 'Moved $n ${n == 1 ? 'file' : 'files'} to Haley\'s trash. They stay there until you say empty Haley\'s trash.';
      }
    }
    final keep = latestMade == null ? null : _keep.firstMatch(t);
    if (keep != null) {
      final word = keep.group(1) ?? keep.group(2);
      // Filed already, like everything she makes: say where it is.
      final there = await filedCopy?.call(word);
      if (there != null) return 'It is in your library already: "${there.name}" in ${lib.folderOf(there)}.';
      final made = await latestMade!(word);
      if (made == null) {
        return word == null
            ? 'I have not made anything yet to keep.'
            : 'I have not made a $word yet to keep.';
      }
      final item = await lib.save(made.kind, made.bytes, made.ext, prompt: made.prompt, source: made.source);
      return 'Kept it as "${item.name}" in ${lib.folderOf(item)}.';
    }
    final ordered = await _order(t);
    if (ordered != null) return ordered;
    if (_overview.hasMatch(t)) return _overviewText();
    if (_where.hasMatch(t)) {
      await lib.ensureFolders();
      final why = trouble?.call();
      return 'Everything I make goes into ${lib.base} by itself, sorted by type and subject: pictures, videos, music, sounds, '
          'recordings, charts, documents and workflows. Code is in ${lib.placeNow(LibraryKind.code)}. '
          'Rename or move anything you like and I will keep track of it.${why == null ? '' : ' $why'}';
    }
    if (_trashInfo.hasMatch(t)) {
      final (n, b) = await lib.trashSize();
      return n == 0 ? 'Haley\'s trash is empty.' : 'Haley\'s trash holds $n ${n == 1 ? 'file' : 'files'}, ${HaleyLibrary.size(b)}.';
    }
    if (_emptyTrash.hasMatch(t)) {
      _pending = null;
      final review = await lib.reviewTrash();
      final n = review.count, b = review.bytes;
      if (n == 0) return "Haley's trash is already empty.";
      _pending = (at: _now(), items: const <LibraryItem>[], cleanup: false, emptyStamp: review.stamp);
      return _ask('Haley\'s trash holds $n ${n == 1 ? 'file' : 'files'}, ${HaleyLibrary.size(b)}. Emptying it deletes them for good. Say yes to empty it.', 'library.empty');
    }
    if (_cleanup.hasMatch(t)) {
      _pending = null;
      final s = await lib.cleanupSuggestions();
      if (s.isEmpty) return 'Haley\'s library looks tidy: no duplicates, leftovers or old large files.';
      final items = [for (final x in s) ...x.items];
      final bytes = s.fold(0, (a, x) => a + x.bytes);
      _pending = (at: _now(), items: items, cleanup: true, emptyStamp: null);
      final parts = s.map((x) => '${x.items.length} ${x.reason}').join(', ');
      return _ask('I found $parts, ${HaleyLibrary.size(bytes)} in all. Say yes to move them to Haley\'s trash, where you can still get them back.', 'library.delete');
    }
    final that = _deleteThat.firstMatch(t);
    if (that != null) {
      final kind = _kindWords[that.group(1)]!;
      final recent = lastFound.where((i) => i.kind == kind).toList();
      final all = recent.isNotEmpty ? recent.take(1).toList() : (await lib.items(kind)
        ..sort((a, b) => b.modified.compareTo(a.modified)));
      // No library document: the request may mean a file in the owner's own folders (file_delete).
      if (all.isEmpty && kind == LibraryKind.documents) return null;
      if (all.isEmpty) {
        return 'There is no ${that.group(1)} in Haley\'s library to delete. Things I made that you did not keep are on their own page in Haley.';
      }
      return _askDelete([all.first], 'the ${that.group(1)} "${all.first.name}"');
    }
    final folder = _deleteFolder.firstMatch(t);
    if (folder != null) {
      final kind = _kindWords[folder.group(1)];
      if (kind == null) {
        return 'Which folder? Say pictures, videos, songs, sounds, recordings or documents.';
      }
      final all = await lib.items(kind);
      if (all.isEmpty) return 'Your ${lib.placeNow(kind)} folder is already empty.';
      return _askDelete(all, 'everything');
    }
    final older = _deleteOlder.firstMatch(t);
    if (older != null) {
      final kindWord = older.group(1) ?? older.group(2);
      final kind = _kindWords[kindWord];
      final count = _numbers[older.group(3)] ?? int.tryParse(older.group(3)!) ?? 1;
      final cutoff = _now().subtract(Duration(days: count * _unitDays[older.group(4)]!));
      final all = (await lib.items(kind)).where((i) => i.modified.isBefore(cutoff)).toList();
      final span = '$count ${older.group(4)}${count == 1 ? '' : 's'}';
      if (all.isEmpty) {
        return 'Nothing in Haley\'s library is older than $span${kindWord == null ? '' : ' among your ${kindWord}s'}.';
      }
      return _askDelete(all, 'everything older than $span');
    }
    final f = _find.firstMatch(t);
    if (f != null) {
      final kind = _kindWords[f.group(1)];
      final found = await lib.search(f.group(2)!, kind: kind);
      lastFound = found;
      if (found.isEmpty) return 'I could not find a ${f.group(1)} about ${f.group(2)} in Haley\'s library.';
      final first = found.first;
      final more = found.length > 1 ? ' I found ${found.length - 1} more like it.' : '';
      return 'Found "${first.name}" in ${lib.folderOf(first)}.$more';
    }
    return null;
  }

  /// The read-back before any delete: how many, which folders, how big, and where they go.
  String _askDelete(List<LibraryItem> items, String what) {
    _pending = (at: _now(), items: items, cleanup: false, emptyStamp: null);
    final bytes = items.fold(0, (a, i) => a + i.bytes);
    final folders = {for (final i in items) lib.folderOf(i)}.toList()..sort();
    final where = folders.length == 1 ? folders.single : '${folders.length} folders (${folders.join(', ')})';
    final n = items.length;
    return _ask('That is $what: $n ${n == 1 ? 'file' : 'files'} in $where, ${HaleyLibrary.size(bytes)}. '
        'Say yes to move ${n == 1 ? 'it' : 'them'} to Haley\'s trash, or no to leave ${n == 1 ? 'it' : 'them'}.', 'library.delete');
  }

  Future<String> _overviewText() async {
    final o = await lib.overview();
    if (o.isEmpty) return 'Haley\'s library is empty so far.';
    final total = o.values.fold(0, (a, v) => a + v.$2);
    final parts = (o.entries.toList()..sort((a, b) => b.value.$2.compareTo(a.value.$2)))
        .take(4)
        .map((e) => '${HaleyLibrary.spokenKinds[e.key]} ${HaleyLibrary.size(e.value.$2)}')
        .join(', ');
    return 'Haley\'s library uses ${HaleyLibrary.size(total)}: $parts.';
  }
}
