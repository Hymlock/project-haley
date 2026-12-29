// Batch work on many files in the owner's approved Haley folder: rename by a
// pattern, move, copy, delete, sort into folders by type, and set likely
// duplicates aside. Haley never runs generated code for this: the request is
// a small declarative plan built here from the real listing, read back with a
// count and examples, and run one native folder call at a time only after the
// owner's own yes. Nothing is overwritten; a plan with a name clash is refused
// whole, before anything changes.
import 'haley_folder_ops.dart';

enum BatchOp { rename, move, copy, delete, sort, dedupe }

final class BatchSpec {
  const BatchSpec(
    this.op, {
    this.folder = '',
    this.match = '',
    this.name = '',
    this.replace = '',
    this.replaceWith = '',
    this.letterCase = '',
    this.prefix = '',
    this.suffix = '',
    this.toFolder = '',
  });

  final BatchOp op;

  /// The folder to work in ('' is the main Haley folder). Not recursive.
  final String folder;

  /// Which files: '' or "all", a kind ("photos", "pdfs"), an extension or
  /// glob ("*.jpg"), or words that must all appear in the name.
  final String match;

  /// Rename: a new base name; files become "name 01", "name 02", ... in name order.
  final String name;
  final String replace, replaceWith;

  /// Rename: lower, upper or title.
  final String letterCase;
  final String prefix, suffix;

  /// Move or copy: the destination folder path, already resolved.
  final String toFolder;

  static BatchOp? opNamed(String s) => switch (s.trim().toLowerCase()) {
        'rename' || 'number' => BatchOp.rename,
        'move' => BatchOp.move,
        'copy' => BatchOp.copy,
        'delete' || 'remove' => BatchOp.delete,
        'sort' || 'organize' || 'organise' || 'tidy' => BatchOp.sort,
        'dedupe' || 'deduplicate' || 'duplicates' => BatchOp.dedupe,
        _ => null,
      };
}

/// One native folder call, as HaleyFolderOps runs it.
final class BatchStep {
  const BatchStep(this.method, this.args, this.from, this.to);
  final String method;
  final Map<String, Object?> args;
  final String from, to;
}

final class BatchPlan {
  const BatchPlan(this.op, this.steps, this.spoken, {this.files = 0});

  /// A plan that cannot run; [spoken] says why.
  const BatchPlan.refused(this.spoken)
      : op = null,
        steps = const [],
        files = 0;

  final BatchOp? op;
  final List<BatchStep> steps;
  final String spoken;

  /// How many files the plan changes.
  final int files;
  bool get ok => op != null && steps.isNotEmpty;
}

class HaleyBatchFiles {
  HaleyBatchFiles._();

  /// The most files one read-back may cover.
  static const maxFiles = 300;

  static const kinds = <String, Set<String>>{
    'Pictures': {'jpg', 'jpeg', 'png', 'gif', 'webp', 'heic', 'heif', 'bmp', 'tif', 'tiff', 'dng', 'raw'},
    'Videos': {'mp4', 'mkv', 'mov', 'webm', '3gp', 'avi', 'm4v'},
    'Music': {'mp3', 'm4a', 'aac', 'wav', 'flac', 'ogg', 'opus', 'wma', 'amr', 'mid', 'midi'},
    'Documents': {'pdf', 'doc', 'docx', 'odt', 'rtf', 'txt', 'md', 'xls', 'xlsx', 'ods', 'csv', 'ppt', 'pptx', 'odp', 'epub'},
    'Archives': {'zip', '7z', 'rar', 'tar', 'gz'},
  };

  static const _kindWords = <String, Set<String>>{
    'photo': {'Pictures'}, 'photos': {'Pictures'}, 'picture': {'Pictures'}, 'pictures': {'Pictures'},
    'image': {'Pictures'}, 'images': {'Pictures'}, 'screenshots': {'Pictures'},
    'video': {'Videos'}, 'videos': {'Videos'}, 'movies': {'Videos'}, 'clips': {'Videos'},
    'music': {'Music'}, 'songs': {'Music'}, 'audio': {'Music'}, 'recordings': {'Music'}, 'sounds': {'Music'},
    'documents': {'Documents'}, 'docs': {'Documents'}, 'archives': {'Archives'},
  };

  static const _extWords = <String, Set<String>>{
    'pdf': {'pdf'}, 'pdfs': {'pdf'},
    'spreadsheet': {'xls', 'xlsx', 'ods', 'csv'}, 'spreadsheets': {'xls', 'xlsx', 'ods', 'csv'},
    'workbooks': {'xls', 'xlsx', 'ods'}, 'text files': {'txt', 'md'},
    'word documents': {'doc', 'docx'}, 'word files': {'doc', 'docx'},
  };

  static String ext(String name) => name.contains('.') ? name.split('.').last.toLowerCase() : '';
  static String base(String name) => name.contains('.') ? name.substring(0, name.lastIndexOf('.')) : name;
  static String? kindOf(String name) {
    final e = ext(name);
    for (final k in kinds.entries) {
      if (k.value.contains(e)) return k.key;
    }
    return null;
  }

  static String _norm(String s) => s.toLowerCase().replaceAll(RegExp(r'[^a-z0-9]+'), ' ').trim();

  /// The files [match] picks, directly inside [folder], in name order.
  static List<FolderEntry> select(FolderListing l, String folder, String match) {
    final inFolder = l.files.where((e) => e.parent == folder).toList()
      ..sort((a, b) => _natural(a.name, b.name));
    final m = match.trim().toLowerCase().replaceAll(RegExp(r'^(?:all |every |the |my )+'), '').replaceAll(RegExp(r' files?$'), '');
    if (const {'', 'all', 'everything', 'files', 'file'}.contains(m)) return inFolder;
    final kind = _kindWords[m];
    if (kind != null) return inFolder.where((e) => kind.contains(kindOf(e.name))).toList();
    final exts = _extWords[m] ?? (RegExp(r'^\.?[a-z0-9]{1,5}$').hasMatch(m) && kindOf('x.${m.replaceFirst('.', '')}') != null
        ? {m.replaceFirst('.', '')}
        : null);
    if (exts != null) return inFolder.where((e) => exts.contains(ext(e.name))).toList();
    if (m.contains('*') || m.contains('?')) {
      final re = RegExp('^${RegExp.escape(m).replaceAll(r'\*', '.*').replaceAll(r'\?', '.')}\$', caseSensitive: false);
      return inFolder.where((e) => re.hasMatch(e.name)).toList();
    }
    final words = _norm(m).split(' ').where((w) => w.isNotEmpty).toList();
    if (words.isEmpty) return inFolder.where((e) => e.name.toLowerCase().contains(m)).toList();
    return inFolder.where((e) {
      final n = ' ${_norm(e.name)} ';
      return words.every((w) => n.contains(' $w') || n.contains(w));
    }).toList();
  }

  /// Name order that puts "img 2" before "img 10".
  static int _natural(String a, String b) {
    final re = RegExp(r'(\d+)|(\D+)');
    final x = re.allMatches(a.toLowerCase()).toList(), y = re.allMatches(b.toLowerCase()).toList();
    for (var i = 0; i < x.length && i < y.length; i++) {
      final p = x[i].group(0)!, q = y[i].group(0)!;
      final c = (x[i].group(1) != null && y[i].group(1) != null)
          ? BigInt.parse(p).compareTo(BigInt.parse(q))
          : p.compareTo(q);
      if (c != 0) return c;
    }
    return x.length.compareTo(y.length);
  }

  static String _where(String folder) => folder.isEmpty ? 'your Haley folder' : 'the $folder folder';

  static String _title(String s) => s.replaceAllMapped(RegExp(r"[A-Za-z][A-Za-z']*"),
      (m) => '${m[0]![0].toUpperCase()}${m[0]!.substring(1).toLowerCase()}');

  /// The new name for one file, or null when the spec says nothing to change.
  static String newName(BatchSpec s, String old, int index, int count) {
    var b = base(old);
    final e = old.contains('.') ? '.${old.split('.').last}' : '';
    if (s.name.trim().isNotEmpty) {
      final width = count.toString().length < 2 ? 2 : count.toString().length;
      b = '${s.name.trim()} ${(index + 1).toString().padLeft(width, '0')}';
    }
    if (s.replace.isNotEmpty) {
      b = b.replaceAll(RegExp(RegExp.escape(s.replace), caseSensitive: false), s.replaceWith);
    }
    b = switch (s.letterCase.trim().toLowerCase()) {
      'lower' || 'lowercase' => b.toLowerCase(),
      'upper' || 'uppercase' || 'capitals' => b.toUpperCase(),
      'title' || 'title case' => _title(b),
      _ => b,
    };
    b = '${s.prefix}$b${s.suffix}'.trim();
    return '$b$e';
  }

  static String _examples(List<BatchStep> steps, {bool arrows = true}) {
    final shown = steps.where((s) => s.method != 'createFolder').take(3).toList();
    final parts = [for (final s in shown) arrows ? '${s.from} to ${s.to}' : s.from];
    final text = parts.length < 2 ? parts.join() : '${parts.sublist(0, parts.length - 1).join(', ')} and ${parts.last}';
    return text;
  }

  static String _plural(int n, String one) => '$n ${n == 1 ? one : '${one}s'}';

  /// Builds the plan from the current listing. Refuses with a reason when
  /// nothing matches, it is too big, or any new name would clash.
  static BatchPlan plan(FolderListing l, BatchSpec s) {
    final picked = select(l, s.folder, s.match);
    final where = _where(s.folder);
    if (picked.isEmpty) {
      final what = s.match.trim().isEmpty ? 'files' : 'files matching "${s.match.trim()}"';
      return BatchPlan.refused('I found no $what in $where.');
    }
    if (picked.length > maxFiles) {
      return BatchPlan.refused('That is ${picked.length} files; I do at most $maxFiles at a time. Narrow it down, for example by type or a word in the names.');
    }
    final siblings = {for (final e in l.entries.where((e) => e.parent == s.folder)) e.name.toLowerCase()};
    String full(String folder, String name) => folder.isEmpty ? name : '$folder/$name';

    switch (s.op) {
      case BatchOp.rename:
        final steps = <BatchStep>[];
        final targets = <String>{};
        final sources = {for (final e in picked) e.name.toLowerCase()};
        for (final (i, e) in picked.indexed) {
          final to = newName(s, e.name, i, picked.length);
          if (to == e.name) continue;
          if (to.isEmpty || to.startsWith('.') || to.contains('/')) return BatchPlan.refused('"$to" is not a usable file name, so I changed nothing.');
          final low = to.toLowerCase();
          if (!targets.add(low)) return BatchPlan.refused('Two files would both become "$to", so I changed nothing. Try numbering them instead.');
          if (siblings.contains(low) && low != e.name.toLowerCase()) {
            return BatchPlan.refused(sources.contains(low)
                ? '"$to" is already the name of another file in this batch, so I changed nothing. Pick a different new name.'
                : 'A file called "$to" is already in $where, so I changed nothing.');
          }
          steps.add(BatchStep('renamePath', {'path': e.path, 'to': to}, e.name, to));
        }
        if (steps.isEmpty) return const BatchPlan.refused('Those names would not change.');
        return BatchPlan(BatchOp.rename, steps,
            'Rename ${_plural(steps.length, 'file')} in $where, for example ${_examples(steps)}? Say yes to rename ${steps.length == 1 ? 'it' : 'all ${steps.length}'}.',
            files: steps.length);

      case BatchOp.move:
      case BatchOp.copy:
        if (s.toFolder == s.folder) return BatchPlan.refused('Those files are already in ${_where(s.toFolder)}.');
        final there = {for (final e in l.entries.where((e) => e.parent == s.toFolder)) e.name.toLowerCase()};
        final go = picked.where((e) => !there.contains(e.name.toLowerCase())).toList();
        final skipped = picked.length - go.length;
        if (go.isEmpty) return BatchPlan.refused('All of those are already in ${_where(s.toFolder)}, so there is nothing to do.');
        final move = s.op == BatchOp.move;
        final steps = [for (final e in go) BatchStep(move ? 'movePath' : 'copyPath', {'path': e.path, 'toFolder': s.toFolder}, e.name, s.toFolder)];
        final skip = skipped == 0 ? '' : ' ${_plural(skipped, 'file')} with the same name ${skipped == 1 ? 'is' : 'are'} already there, so I will leave ${skipped == 1 ? 'it' : 'those'}.';
        final verb = move ? 'Move' : 'Copy';
        return BatchPlan(s.op, steps,
            '$verb ${_plural(steps.length, 'file')} from $where to ${_where(s.toFolder)}, including ${_examples(steps, arrows: false)}?$skip${move ? '' : ' The originals stay.'} Say yes to ${verb.toLowerCase()} them.',
            files: steps.length);

      case BatchOp.delete:
        final steps = [for (final e in picked) BatchStep('deletePath', {'path': e.path}, e.name, '')];
        return BatchPlan(BatchOp.delete, steps,
            'Delete ${_plural(steps.length, 'file')} from $where, including ${_examples(steps, arrows: false)}? This cannot be undone. Say yes to delete ${steps.length == 1 ? 'it' : 'all ${steps.length}'}.',
            files: steps.length);

      case BatchOp.sort:
        final steps = <BatchStep>[];
        final made = <String>{};
        final counts = <String, int>{};
        var left = 0;
        for (final e in picked) {
          final k = kindOf(e.name);
          if (k == null) {
            left++;
            continue;
          }
          final dest = full(s.folder, k);
          final destEntry = l.entries.where((x) => x.path.toLowerCase() == dest.toLowerCase());
          if (destEntry.isNotEmpty && !destEntry.first.directory) return BatchPlan.refused('There is a file called $k where I would make the $k folder, so I changed nothing.');
          final destPath = destEntry.isNotEmpty ? destEntry.first.path : dest;
          if (l.entries.any((x) => x.parent.toLowerCase() == destPath.toLowerCase() && x.name.toLowerCase() == e.name.toLowerCase())) {
            left++;
            continue;
          }
          if (destEntry.isEmpty && made.add(k)) steps.add(BatchStep('createFolder', {'folder': s.folder, 'name': k}, k, ''));
          steps.add(BatchStep('movePath', {'path': e.path, 'toFolder': destPath}, e.name, destPath));
          counts[k] = (counts[k] ?? 0) + 1;
        }
        final moves = counts.values.fold(0, (a, b) => a + b);
        if (moves == 0) return BatchPlan.refused('Nothing in $where needs sorting.');
        final into = counts.entries.map((c) => '${c.value} into ${c.key}').join(', ');
        final newFolders = made.isEmpty ? '' : ' I will make the ${made.join(', ')} ${made.length == 1 ? 'folder' : 'folders'} first.';
        final rest = left == 0 ? '' : ' ${_plural(left, 'file')} I will leave where ${left == 1 ? 'it is' : 'they are'}.';
        return BatchPlan(BatchOp.sort, steps,
            'Sort ${_plural(moves, 'file')} in $where by type: $into?$newFolders$rest Say yes to sort them.',
            files: moves);

      case BatchOp.dedupe:
        // Same size and the same name once copy marks are removed: likely the same file.
        String key(FolderEntry e) =>
            '${e.size}|${_norm(base(e.name).replaceAll(RegExp(r'(?:\s*\(\d+\)|[\s_-]+copy(?:\s*\d+)?|[\s_-]+\d)$', caseSensitive: false), ''))}|${ext(e.name)}';
        final groups = <String, List<FolderEntry>>{};
        for (final e in picked) {
          (groups[key(e)] ??= []).add(e);
        }
        final extras = [
          for (final g in groups.values.where((g) => g.length > 1))
            ...(g..sort((a, b) => a.name.length != b.name.length ? a.name.length.compareTo(b.name.length) : _natural(a.name, b.name))).skip(1),
        ];
        if (extras.isEmpty) return BatchPlan.refused('I found no likely duplicates in $where.');
        final dupes = full(s.folder, 'Duplicates');
        final hasFolder = l.entries.any((x) => x.directory && x.path.toLowerCase() == dupes.toLowerCase());
        final steps = [
          if (!hasFolder) BatchStep('createFolder', {'folder': s.folder, 'name': 'Duplicates'}, 'Duplicates', ''),
          for (final e in extras)
            if (!l.entries.any((x) => x.parent.toLowerCase() == dupes.toLowerCase() && x.name.toLowerCase() == e.name.toLowerCase()))
              BatchStep('movePath', {'path': e.path, 'toFolder': dupes}, e.name, dupes),
        ];
        final n = steps.where((x) => x.method == 'movePath').length;
        if (n == 0) return BatchPlan.refused('The likely duplicates are already in the Duplicates folder.');
        return BatchPlan(BatchOp.dedupe, steps,
            'I found ${_plural(n, 'likely duplicate')} in $where (same size, same name apart from copy marks), including ${_examples(steps, arrows: false)}. Move ${n == 1 ? 'it' : 'them'} into a Duplicates folder so you can check before deleting? Nothing is deleted. Say yes to move ${n == 1 ? 'it' : 'them'}.',
            files: n);
    }
  }

  /// What a finished (or stopped) batch tells the owner.
  static String finished(BatchOp op, int done, int total, String? stopReason) {
    final verb = switch (op) {
      BatchOp.rename => 'Renamed',
      BatchOp.move => 'Moved',
      BatchOp.copy => 'Copied',
      BatchOp.delete => 'Deleted',
      BatchOp.sort => 'Sorted',
      BatchOp.dedupe => 'Set aside',
    };
    if (stopReason == null) return '$verb ${_plural(done, 'file')}.';
    if (done == 0) return '$stopReason Nothing was changed.';
    return '$verb $done of $total, then stopped: $stopReason The other ${total - done} are unchanged.';
  }
}
