import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'haley_exports.dart';
import 'haley_files.dart';
import 'haley_files_access.dart';
import 'haley_folder_ops.dart';

/// What the Files screen or card shows, held once per engine (B25, plan step 1):
/// the place, tabs, sort, filter, the list in the order shown and the selection. The shelf
/// screen and the in-app Files card read the same one; the wake card's engine has its own.
/// Place, tabs and sort are saved, so Files opened in the other engine resumes there; the
/// selection is not carried across engines.
class HaleyFilesView extends ChangeNotifier {
  HaleyFilesView({HaleyFiles? files, HaleyExports? exports})
      : _files = files,
        _exports = exports;

  static HaleyFilesView? _shared;
  static HaleyFilesView get instance => _shared ??= HaleyFilesView()..restore();
  @visibleForTesting
  static set instanceForTest(HaleyFilesView? v) => _shared = v;

  final HaleyFiles? _files;
  final HaleyExports? _exports;
  HaleyFiles get files => _files ?? HaleyFiles.instance;
  HaleyExports get exports => _exports ?? HaleyExports.instance;

  static const approved = '@approved';
  static const _saved = 'files.view.v1';
  static const sorts = ['name', 'size', 'modified'];

  final tabs = <String>[HaleyFiles.home];
  int tab = 0, generation = 0, selectionEpoch = 0;
  String get path => tabs[tab];
  var rows = <Map<String, Object?>>[];
  List<ExportRow> privateRows = [];
  final selected = <String>{};
  var marks = <String>[];
  String sort = 'name', filter = '', problem = '', accessNote = '';
  bool waiting = true, access = true, working = false;

  /// Set by the screen: said once when all-files access is off and the list is empty.
  bool accessExplained = false;
  void Function()? onAccessOff;

  /// The place meaning "where Files was last": plain "open my files" and the shelf entry resume there.
  static const resume = '@resume';

  /// Each mounted Files screen or card says whether it is in front right now: the top route,
  /// and for the card, the front card on the board and not folded.
  final _fronts = <Object, bool Function()>{};
  void mount(Object who, bool Function() inFront) => _fronts[who] = inFront;
  void unmount(Object who) => _fronts.remove(who);
  @visibleForTesting
  void pretendInFront(bool on) => on ? _fronts[#test] = () => true : _fronts.remove(#test);

  /// A Files screen or card of this engine is in front: "go up", "file 3" and "sort by date" mean it.
  static bool get showing => _shared?._fronts.values.any((f) => f()) ?? false;

  bool _restored = false;
  Future<void>? _restoring;

  /// The rows in the order they are shown: folders first, then by [sort], after [filter].
  List<Map<String, Object?>> get shown => rows
      .where((f) => f['name'].toString().toLowerCase().contains(filter.toLowerCase()))
      .toList()
    ..sort((a, b) {
      if (a['directory'] != b['directory']) return a['directory'] == true ? -1 : 1;
      if (sort == 'name') {
        return a['name'].toString().toLowerCase().compareTo(b['name'].toString().toLowerCase());
      }
      return ((b[sort] as int?) ?? 0).compareTo((a[sort] as int?) ?? 0);
    });

  /// Brings back the place, tabs and sort saved by either engine.
  Future<void> restore() => _restoring ??= () async {
        try {
          final prefs = await SharedPreferences.getInstance();
          // The other engine may have saved since this one started: read the disk, not the cache.
          await prefs.reload();
          final raw = prefs.getStringList(_saved);
          if (raw != null && raw.length >= 3) {
            final at = int.tryParse(raw[0]) ?? 0;
            final s = raw[1];
            final saved = raw.sublist(2);
            if (saved.isNotEmpty) {
              tabs
                ..clear()
                ..addAll(saved);
              tab = at.clamp(0, tabs.length - 1);
            }
            if (sorts.contains(s)) sort = s;
          }
        } on Object {
          // Nothing saved yet, or no preferences in this build: home.
        }
        _restored = true;
      }();

  Future<void> _save() async {
    try {
      final prefs = await SharedPreferences.getInstance();
      await prefs.setStringList(_saved, ['$tab', sort, ...tabs]);
    } on Object {
      // The view still works; only resuming in the other engine is lost.
    }
  }

  /// Opens [initial], or where Files was last when it is null or [resume]; restores first.
  /// A second screen or card of this engine attaching to the place already shown keeps the
  /// list and the selection; with none showing, the other engine's latest saved place wins.
  Future<void> show(String? initial) async {
    if (!_restored) await restore();
    final attaching = _fronts.length > 1 && _loaded == path && !waiting;
    if (initial != null && initial != resume) {
      if (initial == path && attaching) return;
      tabs[tab] = initial;
      filter = '';
    } else if (attaching) {
      return;
    } else if (_fronts.length <= 1) {
      await _reread();
    }
    await load();
  }

  String? _loaded;

  /// Takes the place, tabs and sort the other engine saved last (it may have moved since).
  Future<void> _reread() async {
    _restoring = null;
    _restored = false;
    await restore();
  }

  /// Shows [dest] in this tab, after the saved place is restored so it cannot overwrite it.
  void go(String dest) => unawaited(() async {
        if (!_restored) await restore();
        if (dest == resume) {
          // Nothing of Files in front here: take the latest saved place before showing (and saving) it.
          if (!_fronts.values.any((f) => f())) await _reread();
          return load();
        }
        tabs[tab] = dest;
        filter = '';
        await load();
      }());

  void setSort(String s) {
    if (!sorts.contains(s)) return;
    sort = s;
    unawaited(_save());
    notifyListeners();
  }

  void setFilter(String f) {
    filter = f;
    notifyListeners();
  }

  void toggle(String p) {
    if (!selected.remove(p)) selected.add(p);
    selectionEpoch++;
    notifyListeners();
  }

  void newTab() {
    tabs.add(path);
    tab = tabs.length - 1;
    unawaited(load());
  }

  void switchTab(int i) {
    if (i < 0 || i >= tabs.length) return;
    tab = i;
    unawaited(load());
  }

  void closeTab() {
    if (tabs.length < 2) return;
    tabs.removeAt(tab);
    tab = 0;
    unawaited(load());
  }

  void setWorking(bool on) {
    working = on;
    notifyListeners();
  }

  /// Search results replace the list until the next load.
  void showResults(List<Map<String, Object?>> found, {bool incomplete = false}) {
    rows = found;
    problem = incomplete ? 'Some files could not be fully searched.' : '';
    selected.clear();
    selectionEpoch++;
    notifyListeners();
  }

  /// Leaving the screen with the private place showing: nothing of it stays on screen.
  void hidePrivate() {
    if (path != HaleyFiles.privatePlace) return;
    generation++;
    privateRows = [];
    notifyListeners();
  }

  void fail(String why) {
    problem = why;
    notifyListeners();
  }

  Future<void> load() async {
    final ticket = ++generation;
    final here = path;
    unawaited(_save());
    selected.clear();
    selectionEpoch++;
    problem = '';
    waiting = true;
    if (here == HaleyFiles.privatePlace) {
      // Never listed from saved state: the private catalog itself needs the phone unlocked.
      privateRows = [];
      notifyListeners();
      final failed = <String>[];
      try {
        final result = await exports.catalog(failed);
        if (ticket != generation) return;
        privateRows = result;
        if (failed.isNotEmpty) problem = 'Unavailable: ${failed.join(', ')}';
      } catch (_) {
        if (ticket != generation) return;
        problem = 'Unlock the phone to use private files.';
      }
      waiting = false;
      notifyListeners();
      return;
    }
    rows = [];
    notifyListeners();
    try {
      final prefs = await SharedPreferences.getInstance();
      final status = await files.channel.invokeMapMethod<String, Object?>('access');
      final granted = status?['allFiles'] == true;
      final detail = HaleyFilesAccess.describe(await HaleyFilesAccess.status());
      if (ticket != generation) return;
      access = granted;
      accessNote = detail;
      notifyListeners();
      List<Map<String, Object?>> list = [];
      if (here == approved || here.startsWith('$approved/')) {
        final sub = here == approved ? '' : here.substring(approved.length + 1);
        final result = await HaleyFolderOps.instance.list(folder: sub);
        if (result.listing == null) {
          // The folder grant was withdrawn: back to home, and say so.
          if (ticket != generation) return;
          tabs[tab] = HaleyFiles.home;
          await load();
          if (path == HaleyFiles.home) {
            problem = 'That folder is no longer shared with Haley, so this is Files home. ${result.why ?? ''}'.trim();
            notifyListeners();
          }
          return;
        }
        list = [
          for (final e in result.listing!.entries.where((e) => e.parent == sub))
            {'path': '$approved/${e.path}', 'name': e.name, 'directory': e.directory, 'size': e.size, 'openKey': e.openKey},
        ];
      } else if (granted || (status?['trees'] as List?)?.isNotEmpty == true) {
        list = await files.entries(here);
      }
      if (ticket != generation) return;
      if (granted) accessExplained = false;
      if (!granted && !here.startsWith(approved) && list.isEmpty && !accessExplained) {
        accessExplained = true;
        onAccessOff?.call();
      }
      rows = list;
      _loaded = here;
      marks = prefs.getStringList('files.bookmarks') ?? [];
    } catch (e) {
      if (ticket == generation) {
        problem = e is HaleyFilesProblem ? e.message : "Files couldn't open this folder. Try again, or go up a folder.";
      }
    } finally {
      if (ticket == generation) {
        waiting = false;
        notifyListeners();
      }
    }
  }

  // ---- Voice on the list that is showing (B25 step 4) ----

  static const _ordinals = {
    'first': 1, 'second': 2, 'third': 3, 'fourth': 4, 'fifth': 5, 'sixth': 6, 'seventh': 7,
    'eighth': 8, 'ninth': 9, 'tenth': 10, 'one': 1, 'two': 2, 'three': 3, 'four': 4, 'five': 5,
    'six': 6, 'seven': 7, 'eight': 8, 'nine': 9, 'ten': 10,
  };
  static int? _n(String w) => int.tryParse(w) ?? _ordinals[w.toLowerCase()];
  static const _num = r'(\d{1,3}|one|two|three|four|five|six|seven|eight|nine|ten)';
  static const _ord = r'(first|second|third|fourth|fifth|sixth|seventh|eighth|ninth|tenth|last)';

  /// The list item words name, as "#3" or "#last", or null. "card 3" is never the list; a bare
  /// "the third one" is the list only when [bareOne] (open and select, with Files showing).
  static String? item(String w, {bool bareOne = false}) {
    final t = w.trim().toLowerCase();
    var m = RegExp('^(?:the )?(?:file|item|folder|number|row) (?:number )?$_num\$').firstMatch(t);
    if (m != null) return '#${_n(m[1]!)}';
    m = RegExp('^(?:the )?$_ord (?:file|item|folder|row)\$').firstMatch(t);
    if (m != null) return m[1] == 'last' ? '#last' : '#${_n(m[1]!)}';
    if (bareOne) {
      m = RegExp('^(?:the )?$_ord one\$').firstMatch(t);
      if (m != null) return m[1] == 'last' ? '#last' : '#${_n(m[1]!)}';
    }
    return null;
  }

  /// Words that act on the Files list showing now, as one view action; null when they don't.
  /// Only called while [showing].
  static String? words(String said) {
    final t = said.trim().toLowerCase().replaceFirst(RegExp(r'[.!?]+$'), '');
    if (RegExp(r'^(?:go )?up(?: one)?(?: a)?(?: folder| level)?$|^(?:go to |open )?(?:the )?parent folder$|^go back (?:a|one) folder$').hasMatch(t)) return 'up';
    var m = RegExp(r'^sort (?:the (?:files|list) )?by (name|date|newest|modified|size|biggest|largest)$').firstMatch(t);
    if (m != null) {
      return 'sort:${switch (m[1]) { 'name' => 'name', 'size' || 'biggest' || 'largest' => 'size', _ => 'modified' }}';
    }
    if (RegExp(r'^(?:clear|remove) (?:the )?filter$|^show (?:all|everything)(?: again)?$').hasMatch(t)) return 'filter:';
    m = RegExp(r'^(?:filter (?:by|for)|show only(?: files)?(?: named| called| with)?) (.{1,60})$').firstMatch(t);
    if (m != null) return 'filter:${m[1]!.trim()}';
    m = RegExp(r'^(?:go into|open|go to) (?:the )?folder (?:called |named )?(.{1,80})$|^go into (?:the )?(.{1,80})$').firstMatch(t);
    if (m != null) {
      final name = (m[1] ?? m[2])!.trim();
      return item('folder $name') != null || RegExp('^$_num\$').hasMatch(name) ? 'open:${item('folder $name') ?? '#${_n(name)}'}' : 'into:$name';
    }
    m = RegExp(r'^open (.{1,40})$').firstMatch(t);
    if (m != null) {
      final it = item(m[1]!, bareOne: true);
      if (it != null) return 'open:$it';
    }
    if (RegExp(r'^(?:clear|cancel) (?:the )?selection$|^select (?:none|nothing)$|^unselect (?:all|everything)$').hasMatch(t)) return 'select:';
    m = RegExp(r'^select (?:all )?(?:the )?(text|pdf|picture|photo|image|video|song|music|zip|word|apk) files$').firstMatch(t);
    if (m != null) return 'select:type:${m[1]}';
    if (RegExp(r'^select (?:all|everything)(?: here)?$').hasMatch(t)) return 'select:all';
    m = RegExp(r'^select (.{1,80})$').firstMatch(t);
    if (m != null) {
      final parts = m[1]!.split(RegExp(r',? and |, '));
      final items = [for (final p in parts) item(p, bareOne: true) ?? (RegExp('^$_num\$').hasMatch(p.trim()) ? '#${_n(p.trim())}' : null)];
      if (items.every((i) => i != null)) return 'select:${items.join(',')}';
      if (parts.length == 1 && RegExp(r'\.[a-z0-9]{2,5}$').hasMatch(m[1]!)) return 'select:name:${m[1]!.trim()}';
      return null;
    }
    if (RegExp(r'^(?:open |make )?(?:a )?new tab$').hasMatch(t)) return 'tab:new';
    if (RegExp(r'^close (?:this |the )?tab$').hasMatch(t)) return 'tab:close';
    m = RegExp('^(?:switch|go) to tab $_num\$').firstMatch(t);
    if (m != null) return 'tab:${_n(m[1]!)}';
    if (RegExp(r'^bookmark (?:this|the) folder$|^add (?:a )?bookmark(?: here)?$').hasMatch(t)) return 'bookmark';
    m = RegExp(r'^search (?:this|the) folder for (.{1,80})$|^find (.{1,80}) in this folder$').firstMatch(t);
    if (m != null) return 'search:${(m[1] ?? m[2])!.trim()}';
    m = RegExp(r'^(?:show |what is )?(?:the )?(?:git )?history (?:of|for) (.{1,60})$').firstMatch(t);
    if (m != null) {
      final it = item(m[1]!, bareOne: true) ?? (RegExp(r'^(?:it|this|that|this file|that file|the selected file)$').hasMatch(m[1]!) ? 'selected' : null);
      if (it != null) return 'history:$it';
    }
    m = RegExp(r'^(?:show )?(?:the )?(?:properties|details|info) (?:of|for) (.{1,40})$').firstMatch(t);
    if (m != null) {
      final it = item(m[1]!, bareOne: true);
      if (it != null) return 'stat:$it';
    }
    return null;
  }

  /// The row an item word names, in the order shown, or null.
  Map<String, Object?>? row(String it) {
    final list = shown;
    if (list.isEmpty) return null;
    if (it == '#last') return list.last;
    final n = int.tryParse(it.substring(1));
    if (n == null || n < 1 || n > list.length) return null;
    return list[n - 1];
  }

  String _name(String p) => p.isEmpty ? 'shared storage' : p == approved ? 'your approved folder' : p.split('/').last;

  /// Runs a view action. Returns what to say, or a FileRequest-shaped hand-off
  /// ('open', path) / ('stat', path) for the shared file path to finish.
  Future<({String said, String? op, String? path})> act(String action) async {
    ({String said, String? op, String? path}) say(String s) => (said: s, op: null, path: null);
    // Moving around needs no list; naming what is in it does.
    final needsList = !RegExp(r'^(?:up|sort|tab|bookmark)').hasMatch(action);
    if (waiting && needsList) return say('Files is still loading. Ask again in a moment.');
    if (path == HaleyFiles.privatePlace && action != 'up' && !action.startsWith('tab')) {
      return say("Haley's private files are listed on the screen; open one from there.");
    }
    final colon = action.indexOf(':');
    final verb = colon < 0 ? action : action.substring(0, colon);
    final arg = colon < 0 ? '' : action.substring(colon + 1);
    switch (verb) {
      case 'up':
        if (path.isEmpty || path == approved) return say('This is already the top folder.');
        final up = path.startsWith('$approved/') && !path.substring(approved.length + 1).contains('/') ? approved : HaleyFiles.parent(path);
        go(up);
        return say('Up to ${_name(up)}.');
      case 'sort':
        setSort(arg);
        return say('Sorted by ${arg == 'modified' ? 'date, newest first' : arg == 'size' ? 'size, biggest first' : 'name'}. Folders stay at the top.');
      case 'filter':
        setFilter(arg);
        if (arg.isEmpty) return say('Showing everything in ${_name(path)}.');
        final n = shown.length;
        return say(n == 0 ? 'Nothing here has $arg in its name.' : 'Showing $n item${n == 1 ? '' : 's'} with $arg in the name.');
      case 'into':
        final want = arg.toLowerCase();
        final hits = [for (final r in shown) if (r['directory'] == true && r['name'].toString().toLowerCase() == want) r];
        if (hits.isEmpty) return say('There is no folder called $arg here.');
        go(hits.first['path'].toString());
        return say('Opened ${hits.first['name']}.');
      case 'open':
        final r = row(arg);
        if (r == null) return say(_noItem(arg));
        if (r['directory'] == true) {
          go(r['path'].toString());
          return say('Opened ${r['name']}.');
        }
        return (said: '', op: 'open', path: r['path'].toString());
      case 'stat':
        final r = row(arg);
        if (r == null) return say(_noItem(arg));
        return (said: '', op: 'stat', path: r['path'].toString());
      case 'select':
        return say(_select(arg));
      case 'tab':
        if (arg == 'new') {
          newTab();
          return say('Opened a new tab, tab ${tabs.length}.');
        }
        if (arg == 'close') {
          if (tabs.length < 2) return say('This is the only tab.');
          closeTab();
          return say('Closed the tab. This is tab 1.');
        }
        final i = int.tryParse(arg) ?? 0;
        if (i < 1 || i > tabs.length) return say('There ${tabs.length == 1 ? 'is 1 tab' : 'are ${tabs.length} tabs'}.');
        switchTab(i - 1);
        return say('Tab $i, ${_name(path)}.');
      case 'bookmark':
        final prefs = await SharedPreferences.getInstance();
        final saved = {...prefs.getStringList('files.bookmarks') ?? []};
        final added = !saved.remove(path);
        if (added) saved.add(path);
        await prefs.setStringList('files.bookmarks', saved.toList());
        marks = saved.toList();
        notifyListeners();
        return say(added ? 'Bookmarked ${_name(path)}.' : 'Removed the bookmark for ${_name(path)}.');
      case 'search':
        if (path.startsWith(approved)) return say('Search inside the approved folder by asking for a file by name.');
        final ticket = generation, here = path;
        final answer = await files.execute('search', here, query: arg, contents: true, includeNames: true);
        if (ticket != generation || here != path) return say('The folder changed, so I stopped that search.');
        final found = answer is Map ? answer['matches'] : answer;
        if (found is! List) return say('Files did not return search results.');
        final incomplete = answer is Map && answer['incomplete'] == true;
        showResults([for (final f in found) if (f is Map) Map<String, Object?>.from(f)], incomplete: incomplete);
        final n = rows.length;
        return say('${n == 0 ? 'Nothing' : '$n item${n == 1 ? '' : 's'}'} in ${_name(here)} matched $arg.${incomplete ? ' Some files could not be fully searched.' : ''}');
      case 'history':
        final target = arg == 'selected' ? (selected.length == 1 ? selected.single : null) : row(arg)?['path']?.toString();
        if (target == null) return say(arg == 'selected' ? 'Select one file first.' : _noItem(arg));
        if (HaleyFiles.parent(target) != 'Documents/Haley/Code') return say('History is kept only for files in your coding projects folder.');
        final data = await files.channel.invokeMethod<Object?>('git/log', {
          'root': '/storage/emulated/0/Documents/Haley/Code',
          'dir': '/storage/emulated/0/$target',
        });
        final lines = data is List ? data.map((e) => '$e').toList() : ['$data'];
        return say(lines.isEmpty ? 'No history for ${target.split('/').last} yet.' : 'History of ${target.split('/').last}:\n${lines.take(15).join('\n')}');
    }
    return say('I could not do that with the Files list.');
  }

  String _noItem(String it) {
    final n = shown.length;
    return n == 0 ? '${_name(path)} is empty.' : 'There ${n == 1 ? 'is 1 item' : 'are $n items'} here, so I cannot find ${it == '#last' ? 'the last one' : 'number ${it.substring(1)}'}.';
  }

  static const _types = {
    'text': ['txt', 'md'], 'pdf': ['pdf'], 'word': ['doc', 'docx'], 'zip': ['zip'], 'apk': ['apk'],
    'picture': ['jpg', 'jpeg', 'png', 'webp', 'gif', 'heic'], 'photo': ['jpg', 'jpeg', 'png', 'heic', 'webp'],
    'image': ['jpg', 'jpeg', 'png', 'webp', 'gif', 'heic'], 'video': ['mp4', 'mkv', 'webm', 'mov', '3gp'],
    'song': ['mp3', 'm4a', 'flac', 'ogg', 'wav', 'opus'], 'music': ['mp3', 'm4a', 'flac', 'ogg', 'wav', 'opus'],
  };

  String _select(String arg) {
    final list = shown;
    final picked = <Map<String, Object?>>[];
    if (arg.isEmpty) {
      // nothing: clears
    } else if (arg == 'all') {
      picked.addAll(list.where((r) => r['directory'] != true));
    } else if (arg.startsWith('type:')) {
      final ends = _types[arg.substring(5)] ?? const <String>[];
      picked.addAll(list.where((r) => r['directory'] != true && ends.any((e) => r['name'].toString().toLowerCase().endsWith('.$e'))));
    } else if (arg.startsWith('name:')) {
      final want = arg.substring(5).toLowerCase();
      picked.addAll(list.where((r) => r['name'].toString().toLowerCase() == want));
      if (picked.isEmpty) return 'There is no ${arg.substring(5)} here. I only select an exact name.';
    } else {
      for (final it in arg.split(',')) {
        final r = row(it);
        if (r == null) return _noItem(it);
        if (!picked.contains(r)) picked.add(r);
      }
    }
    selected
      ..clear()
      ..addAll([for (final r in picked) r['path'].toString()]);
    selectionEpoch++;
    notifyListeners();
    if (picked.isEmpty) return arg.isEmpty ? 'Nothing is selected now.' : 'Nothing here matches that.';
    final names = [for (final r in picked.take(5)) r['name'].toString()];
    final more = picked.length > 5 ? ' and ${picked.length - 5} more' : '';
    return 'Selected ${picked.length}: ${names.join(', ')}$more. Say copy them to a folder, move them, zip them or trash them.';
  }
}
