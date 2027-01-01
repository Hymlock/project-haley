import 'package:flutter/services.dart';
import 'haley_files_view.dart';
import 'haley_files.dart';
import 'haley_name_match.dart';
import 'haley_files_access.dart';
import 'haley_library.dart';
import 'haley_storage.dart';
import 'haley_batch_files.dart';
import 'haley_folder_ops.dart';
import 'haley_pictures.dart';
import 'haley_undo.dart';

typedef FileAction = ({String op, String path, String? to});

/// How a Files operation ended (B25 step 3): one shape for voice, touch, the app and the
/// wake card, so no caller has to read it out of the words.
/// [uncertain]: a change was started and its end is unknown, so it is never retried on its own.
/// [denied]: Android or the owner's access settings refused it; nothing widens access.
enum FileOutcomeKind { done, partly, waiting, denied, failed, cancelled, uncertain }

final class FileOutcome {
  const FileOutcome(this.kind, this.spoken, {this.count = 0, this.total = 0, this.complete, this.found});
  final FileOutcomeKind kind;
  final String spoken;

  /// For a change: how many steps finished, of how many.
  final int count, total;

  /// For a search: true when every file was searched, false when some could not be.
  final bool? complete;

  /// The one file the answer named, made "that file" only by a caller whose turn is current.
  final String? found;
  bool get ok => kind == FileOutcomeKind.done;
}

/// No file has the spoken name, but [close] ones sound or spell like it.
class FileNameNotFound extends StateError {
  FileNameNotFound(this.name, this.close) : super('I could not find a file named $name.');
  final String name;
  final List<String> close;
}

class FileRequest {
  const FileRequest(
    this.op,
    this.path, {
    this.to,
    this.query,
    this.extension,
    this.latest,
    this.contents = false,
    this.approvedFolderOnly = false,
    this.named = false,
    this.exactName = false,
    this.sort,
    this.paths,
    this.viewEpoch,
  });
  final String op, path;

  /// The exact files selected on the Files list ("copy them to Notes"), and the selection they
  /// were taken from: if it changes before the yes, nothing is done (B25 step 5).
  final List<String>? paths;
  final int? viewEpoch;

  /// [path] (and for rename, [to]) are a spoken file name, not a path yet: Haley finds it
  /// in shared storage first ([HaleyFileActions.resolve]).
  final bool named;

  /// Only a file with exactly this name may be used: never a single similar hit.
  final bool exactName;

  /// 'recent' (changed in a requested date range) or 'big' (largest first) for a
  /// search over every file.
  final String? sort;
  final String? to, query, extension;
  final int? latest;
  final bool contents, approvedFolderOnly;
  static Map<String, String> get locations => {
    ...haleyLibraryVoice.lib.known, // the owner's own folders in Haley's library
    for (final e in HaleyFiles.shortcuts.entries) e.key.toLowerCase(): e.value,
    'private files': HaleyFiles.privatePlace,
    'songs': haleyLibraryVoice.lib.placeNow(LibraryKind.songs),
    'files': haleyLibraryVoice.lib.base,
    'download': 'Download',
    'file manager': haleyLibraryVoice.lib.base,
    'haley library': haleyLibraryVoice.lib.base,
  };
  static String location(String s) {
    if(s.contains('/')) return s.trim();
    final name = s
        .trim()
        .replaceFirst(RegExp(r'^(?:the |my )', caseSensitive: false), '')
        .replaceFirst(RegExp(r' folder$', caseSensitive: false), '');
    return locations[name.toLowerCase()] ?? s.trim();
  }

  /// Looking or opening only: nothing is moved, renamed, made or shared.
  bool get looksOnly => const {'list', 'stat', 'storage', 'search', 'archive', 'browse', 'space', 'access', 'open', 'openPicker', 'view'}.contains(op);

  bool get privateLookup => HaleyFiles.privateLookupOps.contains(op);
  static bool privateLookupWords(String words) => parse(words)?.privateLookup == true;
  static const privateQueueLabel = 'Private file lookup';
  static const privateQueueNote = 'Ask for file details separately. Private results stay out of the queue.';

  /// The request without what only makes it polite ("Haley, can you please ... for me?"), so
  /// every file verb below hears the same words however they are asked (owner, Dec 19).
  static String plainAsk(String words, {bool keepLiteralEnd = false}) {
    var s = words.trim();
    if (!keepLiteralEnd) s = s.replaceFirst(RegExp(r'[.!?]+$'), '').trim();
    final lead = RegExp(r"^(?:(?:hey |ok |okay )?(?:haley|hailey|hayley)[,:]? |please |(?:can|could|would|will) you (?:please )?|i(?:'d| would) like to know |i want to know |do you know |let me know |tell me )",
        caseSensitive: false);
    for (var m = lead.firstMatch(s); m != null; m = lead.firstMatch(s)) {
      s = s.substring(m.end).trimLeft();
    }
    // Trailing politeness goes only from reads: in a request that carries words or a name of its
    // own ("a note that says please wait for me") the end belongs to that payload.
    if (keepLiteralEnd || _payload.hasMatch(s)) return s;
    return s.replaceFirst(RegExp(r'(?:,? (?:please|for me|on (?:my|this) phone))+$', caseSensitive: false), '').trim();
  }

  static final _payload = RegExp(
      r'^(?:create|make|write|save|new|rename|move|copy|put|add|append|type|note)\b|\b(?:says?|saying|reads|containing|with the (?:words?|text)|called|named)\b',
      caseSensitive: false);

  /// The search window for a spoken period: calendar weeks are distinct from the last seven days.
  static String _period(String said) => switch (said.toLowerCase()) {
        'this week' => 'this-week',
        'last week' => 'last-week',
        'the last week' => 'week',
        final other => other,
      };

  static FileRequest? parse(String words) {
    // Do not strip sentence punctuation from the actual body of an explicitly dictated file.
    final literal = _newText(plainAsk(words, keepLiteralEnd: true));
    if (literal?.query != null) return literal;
    final s = plainAsk(words);
    // The Files list showing now: "go up", "file 3", "sort by date", "copy them to Notes" (B25).
    if (HaleyFilesView.showing) {
      final v = HaleyFilesView.words(s);
      if (v != null) return FileRequest('view', '', query: v);
      final picked = HaleyFilesView.instance.selected;
      if (picked.isNotEmpty) {
        final them = RegExp(r'^(copy|move|zip|trash|delete|put) (?:them|these|those|the selected (?:files|items)|the selection)(?: in the trash)?(?: (?:to|into) (.{1,80}))?$', caseSensitive: false).firstMatch(s);
        if (them != null) {
          var op = them[1]!.toLowerCase();
          if (op == 'delete' || (op == 'put' && s.toLowerCase().contains('trash'))) op = 'trash';
          if (op == 'put') op = 'move';
          final to = them[2];
          if ((op == 'copy' || op == 'move') && to == null) return null;
          return FileRequest(op, '', to: to == null ? null : location(to), paths: picked.toList(), viewEpoch: HaleyFilesView.instance.selectionEpoch);
        }
      }
    }
    RegExpMatch? match(String pattern) =>
        RegExp(pattern, caseSensitive: false).firstMatch(s);
    // "Open wikipedia.org" is a web address for the browser, never a file name (Dec 9).
    if (match(r'^(?:(?:open|launch) (?:my |the )?(?:chrome|firefox|edge|browser|web browser|internet)(?: browser| app)? and )?(?:open|go to|visit|load|pull up|show me)(?: the)?(?: website| site| web ?page| page)? '
            r'(?:https?://)?(?:www\.)?[a-z0-9-]+(?:\.[a-z0-9-]+)*\.(?:com|org|net|edu|gov|io|co|uk|ca|de|fr|app|dev|tv|me|info|us|ai)(?:/\S*)?$') !=
        null) {
      return null;
    }
    if (match(
          r'^(?:what|which) (?:file|storage) access (?:is active|do you have)$',
        ) !=
        null) {
      return const FileRequest('access', '');
    }
    if(match(r'^(?:please )?export (?:everything|all (?:my |haley.s )?files)[.!]?$')!=null) {
      return const FileRequest('exportAll','');
    }
    var m = match(r'^(?:show|open|browse|pull up|bring up)(?: me)? (.+)$');
    if (m != null && locations.containsValue(location(m[1]!))) {
      // Plain "open my files": back where Files was last (B25), Files home the first time.
      // Only showing Files resumes; every other request on "my files" means Haley's library.
      final plain = RegExp(r'^(?:the |my )?(?:files|file manager)$', caseSensitive: false).hasMatch(m[1]!.trim());
      return FileRequest('browse', plain ? HaleyFilesView.resume : location(m[1]!));
    }
    m = match(r'^how much (?:space|storage) (?:are|is) (.+?) using$');
    if (m != null && locations.containsValue(location(m[1]!))) {
      return FileRequest('storage', location(m[1]!));
    }
    // Filename-only lookup inside the approved tree, never a wider search.
    final localName = match(r'^(?:please )?(?:find|search for) (?:the |my )?file (?:named|called) ([^/\\\x00-\x1f]{1,120}?) in (?:my |the )?(?:approved |chosen |haley )?folder$');
    final resume = match(r'^(?:please )?(?:where is|find|search for) my (r[ée]sum[ée]|cv)$');
    if (localName != null || resume != null) {
      final name = localName?[1]?.trim() ??
          (resume![1]!.toLowerCase() == 'cv' ? 'cv' : 'resume');
      return FileRequest('search', '', query: name, approvedFolderOnly: true);
    }
    m = match(
      r'^(?:find|search for) (?:the |my |a )?(pdf|text file|file) (?:about|named|containing) (.+)$',
    );
    if (m != null) {
      return FileRequest(
        'search',
        'Documents',
        query: m[2],
        extension: m[1]!.toLowerCase() == 'pdf' ? 'pdf' : null,
        contents: true,
      );
    }
    // "Extract the audio from this video" is the studio's.
    m = match(r'^(zip|unzip|extract(?! (?:the )?(?:audio|sound|soundtrack|music)\b)) (.+)$');
    if (m != null) {
      final p = location(m[2]!);
      return FileRequest(
        m[1]!.toLowerCase() == 'zip' ? 'zip' : 'unzip',
        p,
        to: m[1]!.toLowerCase() == 'zip' ? '$p.zip' : '$p extracted',
      );
    }
    m = match(
      r'^(move|copy) (?:the |my )?(?:last|latest|newest) (\d+|one|two|three|four|five) (pictures|songs|sounds|recordings|videos) to (.+)$',
    );
    if (m != null) {
      const nums = ['', 'one', 'two', 'three', 'four', 'five'];
      final n = int.tryParse(m[2]!) ?? nums.indexOf(m[2]!.toLowerCase());
      return FileRequest(
        m[1]!.toLowerCase(),
        location(m[3]!),
        to: location(m[4]!),
        latest: n,
      );
    }
    if (match(r'^undo (?:that|the last file (?:change|action|move|delete)|that (?:file )?(?:move|delete|rename))$') != null) return const FileRequest('undo', '');
    return _general(spokenNames(s));
  }

  // A spoken file: a name with an extension ("report.pdf", "my taxes 2025.xlsx"), or one
  // named as a file ("the file called taxes", "that file", "it" right after one was named).
  static const _ext = r'[\w ()\-]+\.[a-z0-9]{2,5}';
  static final _thatFile = RegExp(r'^(?:that|this|the) (?:file|folder)$|^it$', caseSensitive: false);
  static String _file(String raw) => raw
      .trim()
      .replaceFirst(RegExp(r'^(?:the |my )?(?:file|folder|document) (?:called |named )?', caseSensitive: false), '')
      .replaceFirst(RegExp(r'^(?:the |my )', caseSensitive: false), '')
      .trim();
  /// "that file" / "it" mean a file only while one was just found or acted on by voice,
  /// so "rename it" in the studio and "move this file" in an approved folder keep their tools.
  static bool get _recentFile =>
      HaleyFileActions.instance.lastFile != null &&
      DateTime.now().difference(HaleyFileActions.instance.lastFileAt) < const Duration(minutes: 2);
  static bool _isFile(String raw) =>
      RegExp('^(?:the |my )?(?:$_ext)(?: (?:in|from|inside) .+)?\$', caseSensitive: false).hasMatch(raw.trim()) ||
      RegExp(r'^(?:the |my )?(?:file|folder) (?:called |named )?\S', caseSensitive: false).hasMatch(raw.trim()) ||
      (_thatFile.hasMatch(raw.trim()) && _recentFile);

  /// Every file verb in general words (owner, Dec 8: "manipulate anything we need to by
  /// voice"). Things Haley made by voice ("delete that song") stay with the library.
  /// Speech gives "report pdf" or "report dot pdf" for report.pdf (and the panel drops
  /// dots): a known extension after a name word becomes part of the name.
  static const _exts = 'pdf|txt|docx?|xlsx?|csv|pptx?|jpe?g|png|gif|webp|heic|mp3|m4a|wav|ogg|aac|mp4|mov|mkv|zip|7z|rar|apk|json|md|html?';

  /// Every file ending Haley's file words know, and the Office ones: the one list for whether
  /// words name a file. The panel keeps the same list (HaleyAssistantSessionService.FILE_ENDINGS).
  static const fileEndings = '$_exts|odt|ods|odp|rtf';
  static final _namesFile = RegExp(r'^.+?(?:\.| dot | )(?:' + fileEndings + r')[.!?]*$', caseSensitive: false);

  /// "Garden photos.zip", "garden photos zip", "garden photos dot zip": a file by its own name,
  /// never an app or a website ("Booking.com" ends in none of these).
  static bool namesFile(String name) => _namesFile.hasMatch(name.trim());
  static final _spokenExt = RegExp(r'\b(?!(?:the|a|an|my|any|all|that|this|your|of|for|about|big|large|recent|new|old)\b)([\w()\-]+) (?:dot )?(' + _exts + r')\b',
      caseSensitive: false);
  static String spokenNames(String s) => s.replaceAllMapped(_spokenExt, (m) => '${m[1]}.${m[2]!.toLowerCase()}');

  static FileRequest? _newText(String s) {
    // A new text file: "create a file called groceries that says milk and eggs". Other kinds are the document tools'.
    final m = RegExp(r'^(?:create|make|write|start)(?: me)? (?:a |an )?(?:new |blank |empty )*(?:text |txt )?file(?: (?:called|named) (.+?))?(?:(?: in it)?,? (?:that says|which says|saying|containing|with the (?:words?|text)|and (?:write|put)(?: in it)?) (.+))?$', caseSensitive: false, dotAll: true).firstMatch(s);
    if (m != null && !RegExp(r'\.(?!(?:txt|md)$)[a-z0-9]{2,5}$', caseSensitive: false).hasMatch(m[1] ?? '')) {
      return FileRequest('newtext', m[1]?.trim() ?? '', query: m[2]?.trim());
    }
    return null;
  }

  static FileRequest? _general(String s) {
    RegExpMatch? match(String pattern) => RegExp(pattern, caseSensitive: false).firstMatch(s);
    // List a folder: "list my DCIM folder", "what's in my downloads", "show me what is in Documents".
    var m = match(r"^(?:(?:find out |see |show me |check )?what(?:'s| is| do i have| have i got)(?: (?:in|inside))?|list|go through|check|look (?:at|in|through)|open up) (?:the |my )?(.+?)(?: folder| directory)?$");
    if (m != null && (locations.containsValue(location(m[1]!)) || m[1]!.contains('/'))) {
      return FileRequest('list', location(m[1]!));
    }
    // "List the files in my downloads", "what files are in Documents", "files in my Download folder".
    m = match(r'^(?:(?:list|show|see|read|what|which)(?: me)? )?(?:all )?(?:the |my )?files (?:(?:are|do i have) )?(?:there )?(?:in|inside) (?:the |my )?(.+?)(?: folder)?$');
    if (m != null && locations.containsValue(location(m[1]!))) return FileRequest('list', location(m[1]!));
    final newText = _newText(s);
    if (newText != null) return newText;
    // List headers only; no extraction or picking an unnamed recent archive.
    m = match(r"^(?:list|show|read)(?: me)? (?:the )?(?:contents|entries) (?:of|in) (.+)$");
    if (m != null) {
      final subject = m[1]!.trim();
      if (RegExp(r'^(?:(?:an?|the|this|that|my) )?(?:archive|zip(?: file)?)$', caseSensitive: false).hasMatch(subject)) {
        return const FileRequest('archive', '');
      }
      final named = _file(subject);
      if (RegExp(r'^[\w ./()\-]+\.(?:zip|7z|rar|tar|tgz|tar\.gz|tar\.xz|tar\.bz2)(?: (?:in|from|inside) [\w ()/\-]+)?$', caseSensitive: false).hasMatch(named)) {
        return FileRequest('archive', named, named: true);
      }
    }
    // The same, however it is asked, whenever a named archive is the subject (owner, Dec 19):
    // "what's in photos.zip", "list the files in photos.zip", "what does photos.zip contain".
    const arch = r'(.+?\.(?:zip|7z|rar|tar|tgz|tar\.gz|tar\.xz|tar\.bz2))(?: (?:file|archive))?';
    m = match("^(?:list|show(?: me)?|read|tell me|check|look|peek|go through|what(?:'s|s| is| are)|which files are)\\b.*?\\b(?:in|inside|of|into|within) (?:the |my |this |that )?$arch(?: (?:contains?|holds?|has))?\$") ??
        match("^what (?:does|do) (?:the |my |this |that )?$arch (?:contain|hold|have)(?: inside| in it)?\$");
    if (m != null) {
      final named = _file(m[1]!.trim());
      if (RegExp(r'^[\w ./()\-]+$').hasMatch(named)) return FileRequest('archive', named, named: true);
    }
    // These are timestamps in shared Downloads, not a device-wide transfer log.
    // Any question about what was downloaded on a day: "what did I download today", "show me
    // yesterday's downloads", "list the files I downloaded this week", "any new downloads today".
    m = match(r"^(?:what|which|show|list|find|any|are there|did i|have i)\b.*\bdownload(?:s|ed|ing)?\b.*?\b(today|yesterday|this week|last week|the last week)\b(?: folder)?$") ??
        match(r"^(?:what|which|show|list|find)\b.*?\b(today|yesterday)(?:'s)? downloads?$");
    if (m != null) {
      final day = m[1]!.toLowerCase();
      return FileRequest('search', 'Download', query: _period(day), sort: 'recent');
    }
    // Recent or large files: "find files from yesterday", "what files did I get today", "find big files".
    m = match(r'^(?:find|show|list|what are|which are)(?: me)? (?:my |the )?(?:(big|biggest|large|largest|huge) files|(?:new |recent |latest )?files (from|since|changed|added|made|downloaded)? ?(?:in )?(yesterday|today|this week|last week|the last week))$');
    if (m != null) {
      if (m[1] != null) return const FileRequest('search', '', query: '.', sort: 'big');
      final day = m[3]!.toLowerCase();
      return FileRequest('search', '', query: day.contains('week') ? _period(day)
          : day == 'yesterday' && m[2]?.toLowerCase() == 'since' ? 'since-yesterday' : day, sort: 'recent');
    }
    m = match(r'^(?:show|list|what are)(?: me)? (?:my |the )?(?:newest|latest|recent|most recent) files$');
    if (m != null) return const FileRequest('search', '', query: 'week', sort: 'recent');
    // Said the way people say it (role-play, Dec 9): "find the invoice I just downloaded",
    // "where did that PDF go", "find a file with the words blue heron inside it",
    // "look in my Haley folder for anything with garden in the name", "open last month's budget sheet".
    m = match(r"^(?:find|where(?:'s| is)|look for|locate|search for|get|pull up)(?: me)? (?:the |my |a |that |this )?(.+?) (?:i|we|you) (?:just )?(?:downloaded|saved|got|received)(?: (yesterday|today|this week|last week))?$");
    if (m != null) {
      final q = m[1]!.replaceFirst(RegExp(r'^(?:file|document) ', caseSensitive: false), '');
      return FileRequest('search', '', query: q);
    }
    m = match(r'^where did (?:that|the|my) (pdf|file|document|download|spreadsheet|zip|text file)s? go$');
    if (m != null) {
      final ext = {'pdf': 'pdf', 'spreadsheet': 'xlsx', 'zip': 'zip', 'text file': 'txt'}[m[1]!.toLowerCase()];
      return FileRequest('search', '', query: 'week', extension: ext, sort: 'recent');
    }
    m = match(r"^(?:find|search for|look for)(?: me)? (?:a |any |the )?(?:file|files|document|documents|pdf|pdfs) (?:with|containing|that (?:has|have|says?|mentions?)) (?:the (?:words?|phrase|text) )?(.+?)(?: (?:inside|in) (?:it|them))?$");
    if (m != null) return FileRequest('search', '', query: m[1]!.replaceAll(RegExp(r'''^["']|["']$'''), ''), contents: true);
    m = match(r'^look (?:in|through) (?:the |my )?(.+?) folder for (?:anything|any files?|files?|something) (?:with|called|named|about) (.+?)(?: in (?:the|its|their) names?)?$');
    if (m != null && locations.containsValue(location(m[1]!))) return FileRequest('search', location(m[1]!), query: m[2]!);
    // "Open the budget document" stays the document workspace's; only a dated "open" searches.
    m = match(r"^(?:find|show me|pull up) (?:my |the )?(?:last (?:month|week|year)'s |yesterday's |this (?:month|week)'s |latest |newest )?(.+?) (sheet|spreadsheet|document|doc|pdf|file|presentation|slides)$")
        ?? match(r"^open (?:my |the )?(?:last (?:month|week|year)'s |yesterday's |this (?:month|week)'s )(.+?) (sheet|spreadsheet|document|doc|pdf|file|presentation|slides)$");
    if (m != null && !_isFile(m[1]!) && m[1]!.split(' ').length <= 4 && !RegExp(r'^(?:a|an|new|blank|empty)(?: |$)', caseSensitive: false).hasMatch(m[1]!)) {
      final ext = {'sheet': 'xlsx', 'spreadsheet': 'xlsx', 'pdf': 'pdf', 'presentation': 'pptx', 'slides': 'pptx'}[m[2]!.toLowerCase()];
      return FileRequest('search', '', query: m[1]!, extension: ext);
    }
    // Search: "search my files for invoice", "find the file called taxes", "find report.pdf", "where is report.pdf".
    m = match(r'^(?:search|look through) (?:my |the )?(?:files|storage|phone|downloads|documents)(?: for)? (.+)$');
    if (m != null) return FileRequest('search', '', query: _file(m[1]!));
    m = match('^(?:find|search for|look for|where is|where\'s|locate) (?:the |my |a )?(?:file|files|folder) (?:called |named |about |with )?(.+)\$');
    if (m != null) return FileRequest('search', '', query: _file(m[1]!));
    m = match('^(?:find|search for|look for|where is|where\'s|locate) (?:the |my )?($_ext)\$');
    if (m != null) return FileRequest('search', '', query: m[1]!.trim());
    // Rename: "rename report.pdf to taxes.pdf", "rename that file to taxes", "call it taxes".
    m = match(r'^(?:rename|change the name of) (.+?) to (.+)$');
    if (m != null && _isFile(m[1]!)) return FileRequest('rename', _file(m[1]!), to: _file(m[2]!), named: true);
    m = match(r'^(?:call|name) (?:it|that file|this file) (.+)$');
    if (m != null && _recentFile) return FileRequest('rename', 'it', to: _file(m[1]!), named: true);
    // Move or copy one file: "move report.pdf to Documents", "copy that file to my downloads".
    m = match(r'^(move|copy) (.+?) (?:to|into|over to) (?:the |my )?(.+?)(?: folder)?$');
    if (m != null && _isFile(m[2]!)) {
      return FileRequest(m[1]!.toLowerCase(), _file(m[2]!), to: location(m[3]!), named: true);
    }
    // New folder: "make a folder called Taxes in Documents", "create a new folder named Work".
    m = match(r'^(?:make|create|add|new)(?: me)? (?:a )?(?:new )?folder (?:called |named )?(.+?)(?: (?:in|inside|under) (?:the |my )?(.+?)(?: folder)?)?$');
    if (m != null) {
      final parent = m[2] == null ? 'Documents' : location(m[2]!);
      return FileRequest('mkdir', HaleyFiles.child(parent, _file(m[1]!)));
    }
    // For good, and only from her trash: "permanently delete report.pdf", "delete report.pdf forever".
    m = match(r'^(?:permanently (?:delete|remove|erase) (.+?)|(?:delete|remove|erase) (.+?) (?:permanently|forever|for good|for ever))(?:,? (?:from|in|out of) (?:the |my |haley.s )?(?:trash|bin|recycle bin))?$');
    final gone = m?[1] ?? m?[2];
    if (gone != null && (_isFile(gone) || RegExp(r'^(?:a|one) file$', caseSensitive: false).hasMatch(gone))) {
      return FileRequest('deleteForever', _file(gone), named: true);
    }
    // To the trash (reversible): "delete report.pdf", "put that file in the trash", "throw away notes.txt".
    m = match(r'^(?:delete|trash|remove|throw away|get rid of|put|move) (.+?)(?: (?:in|into|to) the (?:trash|bin|recycle bin))?$');
    if (m != null && _isFile(m[1]!) && (!s.toLowerCase().startsWith('put') && !s.toLowerCase().startsWith('move') || RegExp(r'trash|bin', caseSensitive: false).hasMatch(s))) {
      return FileRequest('trash', _file(m[1]!), named: true);
    }
    m = match(r'^(?:restore|bring back|undelete|recover) (.+)$');
    if (m != null && _isFile(m[1]!)) return FileRequest('restore', _file(m[1]!), named: true);
    // An explicit app chooser uses only the named file, not an app name or planner goal.
    m = match(r'^open (.+?) (?:in|with|using) (?:another|a different) app$');
    if (m != null && _isFile(m[1]!)) {
      return FileRequest('openPicker', _file(m[1]!), named: true);
    }
    // Open, share, details: "open report.pdf", "share that file", "show properties for notes.txt".
    m = match(r'^(open|share|send) (.+)$');
    if (m != null && _isFile(m[2]!)) {
      return FileRequest(m[1]!.toLowerCase() == 'open' ? 'open' : 'share', _file(m[2]!), named: true);
    }
    m = match(r'^(?:show |give me |what are )?(?:the )?(?:properties|details|info|information|size) (?:for|of|on|about) (.+)$');
    if (m != null && _isFile(m[1]!)) return FileRequest('stat', _file(m[1]!), named: true);
    // Whole-phone breakdown: "what is taking up space", "where did my storage go".
    m = match(r"^(?:what(?:'s| is) (?:taking|using|eating) (?:up )?(?:all )?(?:the |my )?(?:space|storage|room)(?: on my phone)?|where did (?:all )?my (?:space|storage) go|(?:phone |my )?storage breakdown|what(?:'s| is) using my (?:space|storage)|what folders? (?:are|is) (?:the )?biggest)$");
    if (m != null) return const FileRequest('space', '');
    // Space a folder takes: "how big is my DCIM folder".
    m = match(r'^how (?:big|large) is (?:the |my )?(.+?)(?: folder)?$');
    if (m != null && locations.containsValue(location(m[1]!))) return FileRequest('storage', location(m[1]!));
    return null;
  }

  static FileRequest planner(Map<String, dynamic> args) {
    final op = args['op'];
    if (op is! String ||
        !{
          ...HaleyFiles.reads,
          ...HaleyFiles.writes,
          'browse',
          'undo',
          'access',
        }.contains(op)) {
      throw const FormatException('Unknown Files operation');
    }
    final path = args['path'];
    if (path is! String && op != 'undo' && op != 'access') {
      throw const FormatException('Specify a shared-storage path');
    }
    return FileRequest(
      op,
      location(path as String? ?? ''),
      to: args['to'] is String ? location(args['to']) : null,
      query: args['query'] as String?,
      extension: args['extension'] as String?,
      contents: args['contents'] == true,
      latest: args['latest'] as int?,
    );
  }
}

class HaleyFileActions {
  HaleyFileActions(this.files);
  final HaleyFiles files;
  static final instance = HaleyFileActions(HaleyFiles.instance);
  List<FileAction> _undo = [];

  static const trashFolder = 'Documents/Haley/.trash';

  /// The last file a spoken request found or acted on, so "that file" and "it" mean it.
  String? get lastFile => _lastFile;
  set lastFile(String? path) {
    _lastFile = path;
    lastFileAt = DateTime.now();
  }

  String? _lastFile;
  DateTime lastFileAt = DateTime(2000);

  /// The read-back in plain words, without paths (the card and the voice both say it):
  /// "Rename report.pdf to taxes.pdf, in Download?", "Move 3 files to Documents?".
  static String readBack(List<FileAction> steps) {
    String name(String p) => p.split('/').last;
    String folder(String p) {
      final f = HaleyFiles.parent(p);
      return f.isEmpty ? 'storage' : f.split('/').last;
    }
    final s = steps.first;
    final many = steps.length > 1;
    final what = many ? '${steps.length} files' : name(s.op == 'deleteForever' ? s.to ?? s.path : s.path);
    return switch (s.op) {
      'rename' => 'Rename ${name(s.path)} to ${name(s.to ?? '')}, in ${folder(s.path)}?',
      'move' || 'copy' => '${s.op == 'move' ? 'Move' : 'Copy'} $what from ${folder(s.path)} to ${folder(s.to ?? '')}?',
      'mkdir' => 'Make a folder called ${name(s.path)} in ${folder(s.path)}?',
      'trash' => 'Put $what from ${folder(s.path)} in the trash? You can bring it back.',
      'restore' => many
          ? 'Bring back $what from the trash?'
          : s.to == null ? 'Bring that back from the trash?' : 'Bring back ${name(s.to!)} to ${folder(s.to!)}?',
      'zip' => 'Zip $what into ${name(s.to ?? '${s.path}.zip')}?',
      'unzip' => 'Unzip $what into ${folder(s.to ?? s.path)}?',
      'deleteForever' => 'Delete $what for good? This cannot be undone.',
      _ => '${s.op} $what?',
    };
  }

  /// What was done, in plain words: "Done. notes.txt is in the trash; say restore notes.txt to bring it back."
  static String done(List<FileAction> steps, int count) {
    String name(String p) => p.split('/').last;
    String folder(String p) {
      final f = HaleyFiles.parent(p);
      return f.isEmpty ? 'storage' : f.split('/').last;
    }
    final s = steps.first;
    final what = count == 1 ? name(s.op == 'deleteForever' ? s.to ?? s.path : s.path) : '$count files';
    return switch (s.op) {
      'rename' when count == 1 => 'Done. It is called ${name(s.to ?? '')} now.',
      'move' => 'Done. Moved $what to ${folder(s.to ?? '')}.',
      'copy' => 'Done. Copied $what to ${folder(s.to ?? '')}.',
      'mkdir' => 'Done. Made the folder ${name(s.path)} in ${folder(s.path)}.',
      'trash' => count == 1 ? 'Done. $what is in the trash; say restore $what to bring it back.' : 'Done. $what are in the trash; say undo that to bring them back.',
      'restore' => count == 1 && s.to != null ? 'Done. ${name(s.to!)} is back in ${folder(s.to!)}.' : 'Done. Brought back $what.',
      'zip' => 'Done. Zipped into ${name(s.to ?? '')}.',
      'unzip' => 'Done. Unzipped into ${folder(s.to ?? s.path)}.',
      'deleteForever' => 'Done. $what deleted for good.',
      _ => 'Done: ${s.op} for $count ${count == 1 ? 'item' : 'items'}.',
    };
  }

  /// Finds a spoken file name in shared storage. One match is used; none or several are
  /// said back, never guessed.
  Future<FileRequest> resolve(FileRequest r) async {
    if (!r.named) return r;
    Future<String> find(String name) async {
      if (name.contains('/')) return name;
      if (FileRequest._thatFile.hasMatch(name) || name == 'it') {
        final last = lastFile;
        if (last == null) throw StateError('Which file? Say its name.');
        return last;
      }
      // "report.pdf in Downloads": search only that folder.
      final within = RegExp(r'^(.+?) (?:in|from|inside) (?:the |my )?(.+?)(?: folder)?$', caseSensitive: false).firstMatch(name);
      final folder = within == null ? '' : FileRequest.location(within[2]!);
      if (within != null) name = within[1]!.trim();
      final hits = [
        for (final h in (await files.execute('search', folder, query: name)) as List)
          Map<String, Object?>.from(h as Map),
      ].where((h) {
        final p = '${h['path']}';
        // App data and hidden folders are not the owner's files.
        return !p.startsWith('Android/') && !p.split('/').any((part) => part.startsWith('.'));
      }).toList();
      final exact = hits.where((h) => '${h['name']}'.toLowerCase() == name.toLowerCase()).toList();
      final pick = const {'archive', 'openPicker'}.contains(r.op) || r.exactName || exact.isNotEmpty ? exact : hits;
      if (pick.isEmpty) {
        // Close names are only said back, never acted on (a file op on a guess could be a
        // delete): files that hold one of the words, ranked by spelling and sound.
        final seen = <String>{};
        for (final w in HaleyNameMatch.plain(name).split(' ').where((w) => w.length >= 4).take(3)) {
          try {
            for (final h in (await files.execute('search', folder, query: w)) as List) {
              final n = '${(h as Map)['name']}';
              final p = '${h['path']}';
              if (!p.startsWith('Android/') && seen.length < 300) seen.add(n);
            }
          } on Object {
            break;
          }
        }
        String bare(String n) => n.replaceFirst(RegExp(r'\.[A-Za-z0-9]{1,5}$'), '');
        final close = HaleyNameMatch.rank(bare(name), [for (final n in seen) bare(n)])
            .where((r) => r.$2 >= 0.8)
            .take(3)
            .map((r) => seen.firstWhere((n) => bare(n) == r.$1))
            .toList();
        throw FileNameNotFound(name, close);
      }
      if (pick.length > 1) {
        final folders = {for (final h in pick) HaleyFiles.parent('${h['path']}').split('/').last}.where((f) => f.isNotEmpty).take(3).toList();
        throw StateError('I found ${pick.length} files named like $name'
            '${folders.isEmpty ? '' : ', in ${folders.join(' and ')}'}. Say the folder too, like $name in ${folders.isEmpty ? 'Downloads' : folders.first}.');
      }
      return '${pick.first['path']}';
    }

    if (r.op == 'deleteForever' && RegExp(r'^(?:a|one) file$', caseSensitive: false).hasMatch(r.path)) {
      throw StateError('Which file in the trash? Say its name.');
    }
    if ((r.op == 'restore' || r.op == 'deleteForever') && !r.path.contains('/')) {
      // Newest first: the last time that name went to the trash.
      final name = r.path.toLowerCase();
      final hit = (await HaleyFiles.trashed()).reversed.where((t) {
        final origin = '${t['origin']}'.toLowerCase();
        return origin.split('/').last == name || origin.split('/').last.contains(name);
      }).firstOrNull;
      if (hit == null) {
        throw StateError(r.op == 'restore'
            ? '${r.path} is not in the trash.'
            : '${r.path} is not in the trash. I only delete for good from there, so put it in the trash first.');
      }
      return FileRequest(r.op, '${hit['ticket']}', to: '${hit['origin']}');
    }
    final path = await find(r.path);
    String? to = r.to;
    if (r.op == 'rename' && to != null && !to.contains('/')) {
      final ext = RegExp(r'\.[A-Za-z0-9]{2,5}$').firstMatch(path)?.group(0) ?? '';
      final name = RegExp(r'\.[A-Za-z0-9]{2,5}$').hasMatch(to) ? to : '$to$ext';
      to = HaleyFiles.child(HaleyFiles.parent(path), name);
    } else if ((r.op == 'move' || r.op == 'copy') && to != null) {
      to = HaleyFiles.child(to, path.split('/').last);
    }
    return FileRequest(r.op, path, to: to, query: r.query, extension: r.extension, contents: r.contents);
  }
  /// "taxes.pdf in Documents": a file said without its path.
  /// A file's or folder's properties in words, the same on her screen and in her voice (review
  /// Dec 30, #33: the Files screen showed the raw reading).
  static String properties(Map<Object?, Object?> result, String path) {
    final kind = result['directory'] == true ? 'Folder' : 'File';
    final size = result['size'] is int && (result['size'] as int) >= 0 ? ', ${HaleyLibrary.size(result['size'] as int)}' : '';
    final when = result['modified'] is int
        ? ', changed ${_when(DateTime.fromMillisecondsSinceEpoch(result['modified'] as int).toLocal())}'
        : '';
    return '$kind ${_where('${result['path'] ?? path}')}$size$when.';
  }

  static String _when(DateTime t) {
    const months = ['Jan', 'Feb', 'Mar', 'Apr', 'May', 'Jun', 'Jul', 'Aug', 'Sep', 'Oct', 'Nov', 'Dec'];
    final h = t.hour % 12 == 0 ? 12 : t.hour % 12;
    return '${months[t.month - 1]} ${t.day} at $h:${t.minute.toString().padLeft(2, '0')} ${t.hour < 12 ? 'AM' : 'PM'}';
  }

  static String _where(String path) {
    final folder = HaleyFiles.parent(path);
    return folder.isEmpty ? path : '${path.split('/').last} in ${folder.split('/').last}';
  }

  /// The main shared folders by size, biggest first; a folder Haley cannot read is skipped.
  static const spaceFolders = ['DCIM', 'Pictures', 'Download', 'Documents', 'Movies', 'Music', 'Recordings', 'Android/media', 'Podcasts', 'Audiobooks'];
  /// A storage result: known bytes, and whether some files could not be counted (size
  /// left out by the provider, or a folder Android would not open). Older builds sent bytes.
  static ({int bytes, bool partial}) measured(Object? result) {
    if (result is int) return (bytes: result, partial: false);
    final m = result is Map ? result : const {};
    final bytes = m['bytes'] is int ? m['bytes'] as int : 0;
    final unknown = (m['unknown'] is int ? m['unknown'] as int : 0) + (m['skipped'] is int ? m['skipped'] as int : 0);
    return (bytes: bytes, partial: unknown > 0 || m['bytes'] is! int);
  }

  Future<String> _space() async {
    // Known size, real zero, sizes left out and unreadable folders stay apart;
    // only shared folders are measured, so the answer says so and points to
    // Android's Storage settings for apps and system.
    final sizes = <String, int>{};
    final unreadable = <String>[];
    var found = 0, partial = false;
    for (final f in spaceFolders) {
      try {
        await files.execute('stat', f);
      } on PlatformException catch (e) {
        final why = '${e.code} ${e.message}'.toLowerCase();
        if (why.contains('missing') || why.contains('not found') || why.contains('no such')) {
          continue; // not on this phone
        }
        unreadable.add(_spaceName(f));
        continue;
      } catch (_) {
        unreadable.add(_spaceName(f));
        continue;
      }
      found++;
      try {
        final m = measured(await files.execute('storage', f));
        partial = partial || m.partial;
        if (m.bytes > 0) sizes[f] = m.bytes;
      } on StateError {
        return 'I could not measure your folders just now. Ask me again.';
      } catch (_) {
        unreadable.add(_spaceName(f));
      }
    }
    if (found == 0 && unreadable.isEmpty) return 'I could not see your shared folders. Allow all-files access for Haley in Permissions.';
    if (found == 0) return 'I could not read your shared folders. Allow all-files access for Haley in Permissions.';
    final skipped = unreadable.isEmpty ? '' : ' I could not read ${unreadable.join(' and ')}.';
    final some = partial ? ' Some files could not be counted, so these are at least that big.' : '';
    const rest = " Apps and system files are not counted; Android's Storage settings show those.";
    if (sizes.isEmpty) {
      return partial
          ? 'I could not count the sizes in your shared folders.$skipped$rest'
          : 'Your shared folders I could read are empty.$skipped$rest';
    }
    final top = sizes.entries.toList()..sort((a, b) => b.value.compareTo(a.value));
    final named = top.take(4).map((e) => '${_spaceName(e.key)} ${HaleyLibrary.size(e.value)}');
    final total = sizes.values.fold(0, (a, b) => a + b);
    return 'Largest shared folders I could measure: ${named.join(', ')}.${total >= 1 << 20 ? ' ' : ''}'
        '${total >= 1 << 20 ? 'Together ${HaleyLibrary.size(total)}.' : ''}$some$skipped$rest Say find big files for the largest single files.';
  }

  static String _spaceName(String f) => f == 'Android/media' ? 'app media' : f;

  Future<String> read(FileRequest r) async => (await readFound(r)).spoken;

  /// The answer, and the one file it named (a single search hit, a file's details) as data:
  /// the caller makes it "that file" only once it knows the turn is still current.
  Future<FileOutcome> readFound(FileRequest r) async {
    String? found = r.op == 'stat' ? r.path : null;
    bool? complete;
    final spoken = await _read(r, (p) => found = p, (all) => complete = all);
    return FileOutcome(FileOutcomeKind.done, spoken, complete: complete, found: found);
  }

  Future<String> _read(FileRequest r, void Function(String) onFound, [void Function(bool)? searched]) async {
    if (r.op == 'access') {
      final access = await files.channel.invokeMapMethod<String, Object?>(
        'access',
      );
      return 'All-files access is ${access?['allFiles'] == true ? 'on' : 'off'}. ${HaleyFilesAccess.describe(await HaleyFilesAccess.status())}';
    }
    if (r.op == 'space') return _space();
    if (r.op == 'archive' && r.path.isEmpty) return 'Which archive? Say its exact file name.';
    if (r.op == 'browse') {
      haleyPictureBoard.showFiles(r.path);
      if (r.path == HaleyFiles.privatePlace) return "Opened Haley's private files.";
      if (r.path == HaleyFilesView.resume) return 'Opened Files.';
      return 'Opened Files at ${r.path}.';
    }
    // Unlike a name search for a dot, listing includes extensionless files
    // and does not truncate the candidate list before the date filter.
    final downloadsByDate = r.sort == 'recent' && r.path == 'Download';
    final result = await files.execute(
      downloadsByDate ? 'list' : r.op,
      r.path,
      query: downloadsByDate ? null : r.sort == null ? r.query : '.',
      extension: r.extension,
      contents: r.contents,
    );
    if (r.op == 'archive') {
      if (result is! List || result.any((row) => row is! String)) {
        return 'I could not read the archive list. Nothing was extracted.';
      }
      if (result.isEmpty) return 'The archive has no entries.';
      final shown = result.cast<String>().take(15).map((name) =>
          name.replaceAll(RegExp(r'[\x00-\x1f\x7f]'), ' '));
      return [
        'The archive has ${result.length} entr${result.length == 1 ? 'y' : 'ies'}:',
        ...shown,
        if (result.length > 15) 'Showing the first 15 entries.',
      ].join('\n');
    }
    if (r.op == 'storage') {
      final m = measured(result);
      final partial = m.partial ? ' at least; some files could not be counted' : '';
      return '${r.path} uses ${HaleyLibrary.size(m.bytes)}$partial.';
    }
    if (r.op == 'stat' && result is Map) return properties(result, r.path);
    final contentResult = r.op == 'search' && r.contents && result is Map ? result : null;
    final searchIncomplete = contentResult?['incomplete'] == true;
    if (r.op == 'search') searched?.call(!searchIncomplete);
    final entries = contentResult == null ? result : contentResult['matches'];
    const skippedContent = ' Some files could not be fully searched.';
    if (entries is List) {
      final rows = [for (final v in entries) v is Map ? Map<String, Object?>.from(v) : {'path': '$v', 'name': '$v'}]
          .where((v) => !'${v['path']}'.split('/').any((p) => p.startsWith('.')) && (r.sort == null || !'${v['path']}'.startsWith('Android/')))
          .toList();
      if (r.sort == 'big') {
        rows.removeWhere((v) => v['directory'] == true);
        rows.sort((a, b) => ((b['size'] as int?) ?? 0).compareTo((a['size'] as int?) ?? 0));
        return rows.isEmpty
            ? 'I found no files.'
            : ['Your biggest files:', for (final v in rows.take(10)) '${_where('${v['path']}')}, ${HaleyLibrary.size((v['size'] as int?) ?? 0)}'].join('\n');
      }
      if (r.sort == 'recent') {
        final now = DateTime.now();
        final today = DateTime(now.year, now.month, now.day);
        final previousDay = DateTime(now.year, now.month, now.day - 1);
        // Calendar windows use local midnights rather than 24-hour offsets.
        final (start, end, period) = switch (r.query) {
          'today' => (today, now, 'today'),
          'yesterday' => (previousDay, today, 'yesterday'),
          'since-yesterday' => (previousDay, now, 'since yesterday'),
          // Calendar weeks start on Monday at local midnight; "the last week" is the last seven days.
          'this-week' => (DateTime(now.year, now.month, now.day - (now.weekday - 1)), now, 'this week'),
          'last-week' => (DateTime(now.year, now.month, now.day - (now.weekday - 1) - 7),
              DateTime(now.year, now.month, now.day - (now.weekday - 1)), 'last week'),
          _ => (now.subtract(const Duration(days: 7)), null, 'in the last seven days'),
        };
        final where = r.path == 'Download' ? ' in Downloads' : '';
        final since = start.millisecondsSinceEpoch;
        final before = end?.millisecondsSinceEpoch;
        rows
          ..removeWhere((v) {
            final modified = v['modified'] as int?;
            return v['directory'] == true || modified == null || modified < since ||
                (r.path == 'Download' && !'${v['path']}'.startsWith('Download/')) ||
                (before != null && modified >= before);
          })
          ..sort((a, b) => (b['modified'] as int).compareTo(a['modified'] as int));
        return rows.isEmpty
            ? 'No files changed $period$where.'
            : ['${rows.length} file${rows.length == 1 ? '' : 's'} changed $period$where:', for (final v in rows.take(15)) _where('${v['path']}')].join('\n');
      }
      if (rows.isEmpty) {
        return r.op == 'search' ? (r.contents ? 'I found no match in the files I could search.${searchIncomplete ? skippedContent : ''}' : 'I found no files named like ${r.query}.') : '${r.path.isEmpty ? 'That folder' : r.path} is empty.';
      }
      if (r.op == 'search' && rows.length == 1 && !searchIncomplete) onFound('${rows.first['path']}');
      final head = r.op == 'search'
          ? 'Found ${rows.length} file${rows.length == 1 ? '' : 's'} ${r.contents ? 'with ${r.query} inside' : 'named like ${r.query}'}:'
          : '${r.path.isEmpty ? 'Storage' : r.path} has ${rows.length} item${rows.length == 1 ? '' : 's'}:';
      final lines = rows.take(40).map((v) => r.op == 'search' ? _where('${v['path']}') : '${v['name']}${v['directory'] == true ? '/' : ''}');
      return [head, ...lines, if (searchIncomplete) skippedContent.trim()].join('\n');
    }
    return result.toString();
  }

  Future<List<FileAction>> prepare(FileRequest r) async {
    if (r.op == 'undo') {
      if (_undo.isNotEmpty) return [..._undo];
      final ticket = await HaleyFiles.lastTrash();
      if (ticket == null) throw StateError('No recoverable file action.');
      return [(op: 'restore', path: ticket, to: null)];
    }
    if (r.paths != null) {
      if (r.paths!.isEmpty || r.paths!.length > HaleyBatchFiles.maxFiles) throw const FormatException('Invalid file selection.');
      if (r.op == 'zip' && r.paths!.length > 1) throw StateError('I zip one selected item at a time. Select one, or put them in a folder and zip that.');
      return [
        for (final p in r.paths!)
          (
            op: r.op,
            path: p,
            to: {'move', 'copy'}.contains(r.op)
                ? HaleyFiles.child(r.to!, p.split('/').last)
                : r.op == 'zip'
                ? (r.to ?? '$p.zip')
                : r.to,
          ),
      ];
    }
    if (r.latest == null) return [(op: r.op, path: r.path, to: r.to)];
    if (!{'move', 'copy'}.contains(r.op) ||
        r.latest! < 1 ||
        r.latest! > HaleyBatchFiles.maxFiles ||
        r.to == null) {
      throw const FormatException('Invalid file selection.');
    }
    final rows = await files.entries(r.path)
      ..sort((a, b) => (b['modified'] as int).compareTo(a['modified'] as int));
    FolderEntry entry(Map<String, Object?> f) =>
        FolderEntry(f['path'] as String, directory: f['directory'] == true);
    final selected = rows
        .where((f) => f['directory'] != true)
        .take(r.latest!)
        .map(entry)
        .toList();
    final dest = await files.entries(r.to!);
    final listing = FolderListing([
      ...selected,
      ...dest.map(entry),
    ], selected.length + dest.length);
    final plan = HaleyBatchFiles.plan(
      listing,
      BatchSpec(
        r.op == 'move' ? BatchOp.move : BatchOp.copy,
        folder: r.path,
        toFolder: r.to!,
      ),
    );
    if (!plan.ok) throw StateError(plan.spoken);
    return [
      for (final s in plan.steps)
        (
          op: r.op,
          path: s.args['path'] as String,
          to: HaleyFiles.child(r.to!, s.from),
        ),
    ];
  }

  /// Runs approved steps; a failure part-way is thrown with how many finished.
  Future<String> confirmed(List<FileAction> steps) async {
    final out = await run(steps);
    if (!out.ok) throw StateError(out.spoken);
    return out.spoken;
  }

  /// Runs approved steps and says how it ended: done, partly done, or failed with nothing done.
  Future<FileOutcome> run(List<FileAction> steps) async {
    try {
      return FileOutcome(FileOutcomeKind.done, await _run(steps), count: steps.length, total: steps.length);
    } on _Stopped catch (e) {
      final kind = e.unsure
          ? FileOutcomeKind.uncertain
          : e.count > 0
          ? FileOutcomeKind.partly
          : e.why.contains('all-files access') || e.denied
          ? FileOutcomeKind.denied
          : FileOutcomeKind.failed;
      final said = e.unsure
          ? '${e.count} of ${steps.length} completed, and I could not tell whether ${steps[e.count].path.split('/').last} changed. Check it before asking again.'
          : '${e.count} of ${steps.length} completed. ${e.why}'.trim();
      return FileOutcome(kind, said, count: e.count, total: steps.length);
    }
  }

  Future<String> _run(List<FileAction> steps) async {
    final reverse = <FileAction>[];
    var count = 0;
    try {
      for (final s in steps) {
        final result = await files.execute(
          s.op,
          s.path,
          to: s.op == 'deleteForever' ? null : s.to, // there it is only the name it had
          confirmed: true,
        );
        if (s.op == 'trash') {
          reverse.add((op: 'restore', path: result as String, to: null));
        }
        if (s.op == 'move' || s.op == 'rename') {
          reverse.add((op: 'move', path: s.to!, to: s.path));
        }
        count++;
      }
    } on PlatformException catch (e) {
      throw _Stopped(count, e.message ?? '', denied: e.code == 'LOCKED');
    } on Object {
      // No answer from Android for a step it was given: its end is unknown.
      throw _Stopped(count, '', unsure: true);
    } finally {
      final back = _undo = reverse.reversed.toList();
      if (back.isNotEmpty) {
        HaleyUndo.instance.did(() async {
          if (!identical(_undo, back)) return const Undone.gone();
          try {
            for (final s in [...back]) {
              await files.execute(s.op, s.path, to: s.to, confirmed: true);
            }
          } on Object {
            return const Undone.failed('I could not put that file back. Something may have changed there.');
          }
          _undo = [];
          return Undone.done(back.length == 1 ? 'The file is back where it was.' : 'All ${back.length} files are back where they were.');
        }, kind: back.any((s) => s.op == 'restore') ? HaleyUndo.closed : null);
      } else if (steps.any((s) => s.op == 'deleteForever')) {
        HaleyUndo.instance.cannot('That was deleted for good, so I cannot bring it back.');
      }
    }
    // "That file" is now what this change left: the renamed, moved or restored file.
    if (steps.length == 1) {
      final s = steps.first;
      lastFile = switch (s.op) {
        'rename' || 'move' || 'copy' || 'restore' => s.to,
        'trash' || 'deleteForever' => null,
        _ => lastFile,
      };
    }
    return done(steps, count);
  }
}

class _Stopped implements Exception {
  const _Stopped(this.count, this.why, {this.unsure = false, this.denied = false});
  final int count;
  final String why;
  final bool unsure, denied;
}
