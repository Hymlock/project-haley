import 'dart:async';
import 'package:flutter/material.dart';
import '../theme/app_theme.dart';
import '../services/voice_service.dart';
import 'package:flutter/services.dart';
import 'package:shared_preferences/shared_preferences.dart';
import '../services/haley_exports.dart';
import '../services/haley_work.dart';
import '../services/haley_app_install.dart';
import '../services/haley_file_drop.dart';
import '../services/haley_approvals.dart';
import '../services/haley_file_actions.dart';
import '../services/haley_files.dart';
import '../services/haley_experience.dart';
import '../services/haley_files_view.dart';
import '../services/haley_pictures.dart';
import '../services/haley_document_workspace.dart';
import 'settings/haley_document_screen.dart';
import '../services/haley_library.dart';

class HaleyFilesScreen extends StatefulWidget {
  const HaleyFilesScreen({
    super.key,
    this.initialPath,
    this.compact = false,
    this.fileService,
  });
  /// Null: where Files was last in this engine (or Files home the first time).
  final String? initialPath;
  final bool compact;
  final HaleyFiles? fileService;
  @override
  State<HaleyFilesScreen> createState() => _FilesState();
}

// Each engine receives only an invalidation signal, never file content. The mounted
// screen owns its transient selected preview; another screen cannot inherit it.
class _FilePreviewFence {
  static final changed = ValueNotifier<int>(0);
  static bool _installed = false;
  static void install() {
    if (_installed) return;
    _installed = true;
    const MethodChannel('haley/filePreview').setMethodCallHandler((call) async {
      if (call.method == 'invalidate') changed.value++;
    });
  }
}

class _FilesState extends State<HaleyFilesScreen> with WidgetsBindingObserver {
  // One view per engine (HaleyFilesView): the shelf screen and the Files card show the same place,
  // tabs, sort and selection. A screen given its own file service (tests) keeps its own view.
  late final HaleyFilesView v = widget.fileService == null
      ? HaleyFilesView.instance
      : HaleyFilesView(files: widget.fileService);
  HaleyFiles get files => v.files;
  List<String> get tabs => v.tabs;
  int get tab => v.tab;
  set tab(int i) => v.tab = i;
  int get generation => v.generation;
  set generation(int g) => v.generation = g;
  final _positions = PageStorageBucket();
  String get path => v.path;
  List<Map<String, Object?>> get rows => v.rows;
  set rows(List<Map<String, Object?>> r) => v.rows = r;
  Set<String> get selected => v.selected;
  int get selectionEpoch => v.selectionEpoch;
  String get accessNote => v.accessNote;
  List<String> get marks => v.marks;
  String get sort => v.sort;
  set sort(String s) => v.setSort(s);
  String get filter => v.filter;
  set filter(String f) => v.filter = f;
  String get problem => v.problem;
  set problem(String p) => v.problem = p;
  bool get waiting => v.waiting;
  bool get access => v.access;
  bool get working => v.working;
  set working(bool on) => v.working = on;
  List<ExportRow> get privateRows => v.privateRows;
  static const approved = HaleyFilesView.approved;

  // One explicit selection; never fetched from a search result or the private shelf.
  int _previewTicket = 0;
  String? _previewRequest;
  ({int listing, int selection, String path, String key})? _previewTarget;
  Map<String, Object?>? _preview;
  Timer? _previewWatch;
  bool _validating = false;
  bool _previewLoading = false;

  bool _frontForPreview() {
    if (!mounted || ModalRoute.of(context)?.isCurrent != true || HaleyExperience.locked) return false;
    if (!widget.compact) return true;
    final front = haleyPictureBoard.front;
    return front != null && front.filesPath != null && !front.minimized &&
        widget.key == ValueKey('files-${front.id}');
  }

  bool _samePreview() {
    final target = _previewTarget;
    return target != null && _frontForPreview() && !waiting &&
        generation == target.listing && selectionEpoch == target.selection &&
        selected.singleOrNull == target.path &&
        v.shown.any((row) => row['path'] == target.path && row['openKey'] == target.key && row['directory'] == false);
  }

  void _dropPreview({bool redraw = true}) {
    _previewTicket++;
    final request = _previewRequest;
    _previewRequest = null;
    if (request != null) unawaited(files.channel.invokeMethod<void>('selectedPreviewCancel', {'request': request}).catchError((Object _) {}));
    _previewWatch?.cancel();
    _previewWatch = null;
    _previewTarget = null;
    // The image remains only in the in-memory widget while it is visible. Evict its
    // decoded image cache entry as well when the owner leaves that selection.
    final image = _preview?['image'];
    if (image is Uint8List) unawaited(MemoryImage(image).evict());
    _preview = null;
    _previewLoading = false;
    if (redraw && mounted) setState(() {});
  }

  void _invalidatePreview() => _dropPreview();
  void _previewBoardChanged() {
    if (_previewTarget != null && !_frontForPreview()) _dropPreview();
  }

  Future<void> _checkPreview() async {
    if (!_samePreview()) { _dropPreview(); return; }
    final data = _preview;
    if (data == null || _validating) return;
    final ticket = _previewTicket;
    _validating = true;
    bool ok = false;
    try {
      ok = await files.channel.invokeMethod<bool>('selectedPreviewValid', {
        'generation': data['generation'], 'epoch': data['epoch'], 'request': _previewRequest,
      }) == true;
    } catch (_) { /* Fail closed if the native grant cannot be checked. */ }
    finally { _validating = false; }
    if (mounted && ticket == _previewTicket && (!ok || !_samePreview())) _dropPreview();
  }

  Future<void> _showSelectedPreview() async {
    _dropPreview(redraw: false);
    final pick = selected.singleOrNull;
    final row = pick == null ? null : v.shown.where((r) => r['path'] == pick && r['directory'] == false).firstOrNull;
    final key = row?['openKey'];
    if (pick == null || row == null || !pick.startsWith('$approved/') ||
        !path.startsWith(approved) || key is! String || !_frontForPreview()) {
      if (mounted) setState(() {});
      return;
    }
    _previewTarget = (listing: generation, selection: selectionEpoch, path: pick, key: key);
    final ticket = _previewTicket;
    final request = '${identityHashCode(this)}:$ticket';
    _previewRequest = request;
    setState(() => _previewLoading = true);
    Map<String, Object?>? data;
    try {
      data = await files.channel.invokeMapMethod<String, Object?>('selectedPreview', {
        'path': pick.substring(approved.length + 1), 'openKey': key, 'request': request,
      });
      if (!mounted || ticket != _previewTicket || !_samePreview()) return;
      if (data != null && await files.channel.invokeMethod<bool>('selectedPreviewValid', {
        'generation': data['generation'], 'epoch': data['epoch'], 'request': request,
      }) != true) { data = null; }
    } catch (_) { data = null; }
    if (!mounted || ticket != _previewTicket || !_samePreview()) return;
    setState(() {
      _preview = data;
      _previewLoading = false;
    });
    if (data != null) _previewWatch = Timer.periodic(const Duration(seconds: 1), (_) => unawaited(_checkPreview()));
  }

  void _changed() {
    if (mounted) {
      if (_previewTarget != null && !_samePreview()) _dropPreview(redraw: false);
      setState(() {});
    }
  }

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    v.addListener(_changed);
    _FilePreviewFence.install();
    _FilePreviewFence.changed.addListener(_invalidatePreview);
    if (widget.compact) haleyPictureBoard.cards.addListener(_previewBoardChanged);
    v.mount(this, () {
      if (!mounted || ModalRoute.of(context)?.isCurrent == false) return false;
      if (!widget.compact) return true;
      final front = haleyPictureBoard.front;
      return front != null && front.filesPath != null && !front.minimized;
    });
    v.onAccessOff = () => unawaited(VoiceService.instance.speak(
          'All-files access is off. Tap Allow all-files access to open Android settings.',
          anyVoice: true,
        ));
    unawaited(v.show(widget.initialPath));
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    v.removeListener(_changed);
    _FilePreviewFence.changed.removeListener(_invalidatePreview);
    if (widget.compact) haleyPictureBoard.cards.removeListener(_previewBoardChanged);
    _dropPreview(redraw: false);
    v.unmount(this);
    super.dispose();
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    _dropPreview();
    if (state == AppLifecycleState.resumed) {
      _load();
    } else {
      v.hidePrivate();
    }
  }

  Future<void> _load() => v.load();

  HaleyExports get exports => v.exports;
  Future<void> privateAction(Future<String> Function() action) async {
    if (working) return;
    setState(() => working = true);
    try {
      final message = await action();
      if (message.isNotEmpty) await _info('Files', message);
    } catch (e) {
      await _info(
        'Files',
        e is PlatformException
            ? e.message ?? 'File unavailable.'
            : 'Check the folder and storage access.',
      );
    } finally {
      if (mounted) setState(() => working = false);
    }
  }

  Widget privateView() => Material(
    child: Column(
      children: [
        SingleChildScrollView(
          scrollDirection: Axis.horizontal,
          child: Row(
            children: [
              IconButton(
                tooltip: 'Library',
                icon: const Icon(Icons.arrow_back),
                onPressed: () => go(exports.lib.base),
              ),
              const Text("Haley's private files"),
              TextButton(
                onPressed: working
                    ? null
                    : () => privateAction(() => exports.export()),
                child: const Text('Export everything'),
              ),
              TextButton(
                onPressed: working
                    ? null
                    : () => privateAction(
                        () => exports.export(
                          confirmPersonal: () async =>
                              mounted && await _yes(HaleyExports.warning),
                        ),
                      ),
                child: const Text('Export encrypted data'),
              ),
            ],
          ),
        ),
        if (waiting || working) const LinearProgressIndicator(),
        if (problem.isNotEmpty) Text(problem),
        Expanded(
          child: waiting
              ? const SizedBox.shrink()
              : ListView.builder(
                  key: PageStorageKey((tab, path)),
                  itemCount: privateRows.length,
                  itemBuilder: (_, i) {
                    final row = privateRows[i], m = row.item;
                    return ListTile(
                      title: Text(row.title),
                      subtitle: Text(
                        [
                          HaleyLibrary.names[m.kind]!,
                          if (m.at != null)
                            m.at!.toLocal().toString().split('.').first,
                        ].join(' · '),
                      ),
                      trailing: PopupMenuButton<String>(
                        enabled: !working,
                        itemBuilder: (_) => [
                          for (final op in [
                            'Copy',
                            'Copy and open',
                            'Copy and share',
                          ])
                            PopupMenuItem(value: op, child: Text(op)),
                        ],
                        onSelected: (op) => privateAction(() async {
                          final folder = await _ask(
                            'Destination folder in shared storage',
                            initial: exports.lib.base,
                          );
                          if (folder == null ||
                              !mounted ||
                              !await _yes('$op ${row.title} in $folder?'))
                            return '';
                          final dest = await exports.copy(row, folder.trim());
                          if (op != 'Copy')
                            await files.execute(
                              op.endsWith('open') ? 'open' : 'share',
                              dest,
                              confirmed: true,
                            );
                          return 'Copied to $dest.';
                        }),
                      ),
                    );
                  },
                ),
        ),
      ],
    ),
  );

  void go(String dest) => v.go(dest);

  Future<String?> _ask(String title, {String? initial}) async {
    var value = initial ?? '';
    return showDialog<String>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: Text(title),
        content: TextFormField(
          initialValue: value,
          autofocus: true,
          onChanged: (s) => value = s,
          onFieldSubmitted: (s) => Navigator.pop(ctx, s),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(ctx),
            child: const Text('Cancel'),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(ctx, value),
            child: const Text('Continue'),
          ),
        ],
      ),
    );
  }

  Future<bool> _yes(String message) async =>
      await showDialog<bool>(
        context: context,
        builder: (ctx) => AlertDialog(
          title: const Text('Confirm file action'),
          content: Text(message),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(ctx, false),
              child: const Text('Cancel'),
            ),
            FilledButton(
              onPressed: () => Navigator.pop(ctx, true),
              child: const Text('Confirm'),
            ),
          ],
        ),
      ) ??
      false;
  Future<void> _info(String title, String message) async {
    if (!mounted) return;
    await showDialog<void>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: Text(title),
        content: SingleChildScrollView(child: SelectableText(message)),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(ctx),
            child: const Text('Close'),
          ),
        ],
      ),
    );
  }

  Map<String, Object?>? get approvedDocument {
    if (selected.length != 1) return null;
    for (final row in rows) {
      final route = row['path'];
      if (route is String &&
          route == selected.single &&
          route.startsWith('$approved/') &&
          row['directory'] == false &&
          row['openKey'] is String &&
          HaleyDocumentWorkspace.docExtensions.any(
            route.toLowerCase().endsWith,
          )) {
        return row;
      }
    }
    return null;
  }

  Future<void> _openApproved() async {
    final row = approvedDocument;
    if (row == null) return;
    final navigator = Navigator.of(context);
    final route = ModalRoute.of(context);
    final listing = generation, selection = selectionEpoch;
    final workspace = HaleyDocumentWorkspace.instance;
    final outcome = await workspace.open(
      fromFolder: (row['path']! as String).substring(approved.length + 1),
      approvedSelectionKey: row['openKey']! as String,
    );
    // A slow Android open cannot take over a different folder, tab, or
    // screen. The shared workspace still owns the completed document.
    if (!mounted ||
        !navigator.mounted ||
        route?.isCurrent != true ||
        listing != generation ||
        selection != selectionEpoch)
      return;
    if (outcome is! DocDone || workspace.source == null) {
      await _info('Open document', outcome.spoken);
      return;
    }
    if (!await HaleyDocumentScreen.present(navigator, workspace) && mounted) {
      await _info(
        'Open document',
        'Go back to Documents to see the selected file.',
      );
    }
  }

  Future<void> act(String op) async {
    if (working || (op == 'search' && waiting)) return;
    setState(() => working = true);
    // The list and selection the action was picked on, taken with the paths.
    final listing = generation, selection = selectionEpoch;
    try {
      _dropPreview(redraw: false);
      final paths = selected.toList();
      if (op == 'openApproved') {
        await _openApproved();
        return;
      }
      if (op == 'codeFolder') {
        final before = generation;
        final code = await exports.sharedCodeFolder();
        if (mounted && generation == before) go(code);
        return;
      }
      if (op == 'came') {
        await showModalBottomSheet<void>(
          context: context,
          isScrollControlled: true,
          showDragHandle: true,
          builder: (_) => const _DropHistory(),
        );
        return;
      }
      if (op == 'receive') {
        if (!await HaleyFileDrop.allowed()) {
          if (!await _yes(
            'Let your computer send files here over your Wi-Fi?',
          )) {
            return;
          }
          await HaleyFileDrop.turn(true);
        }
        final said = await HaleyFileDrop.start();
        if (!HaleyFileDrop.running) await _info('Files', said);
        return;
      }
      if (op == 'install') {
        final found = await HaleyAppInstall.look(paths.single);
        if (found.app == null) return await _info('Files', found.no!);
        if (!await _yes(
          HaleyAppInstall.question(found.app!, 'the file you picked'),
        )) {
          return;
        }
        await _info('Files', await HaleyAppInstall.install(found.app!));
        return;
      }
      if (op == 'approve') {
        final ok = await const MethodChannel(
          'haley/files',
        ).invokeMethod<bool>('chooseFolder');
        if (ok == true) {
          go(approved);
        }
        return;
      }
      if (op == 'access') {
        await _info(
          'Storage access',
          'All-files access: ${access ? 'on' : 'off'}. $accessNote',
        );
        return;
      }
      if (op == 'settings') {
        await files.channel.invokeMethod<void>('settings');
        return;
      }
      if (op == 'bookmark') {
        final prefs = await SharedPreferences.getInstance();
        final saved = {...prefs.getStringList('files.bookmarks') ?? []};
        if (!saved.remove(path)) saved.add(path);
        await prefs.setStringList('files.bookmarks', saved.toList());
        await _load();
        return;
      }
      if (op == 'filter') {
        final text = await _ask('Filter by name', initial: filter);
        if (text != null && mounted) v.setFilter(text);
        return;
      }
      if (op == 'search') {
        final ticket = generation;
        final here = path;
        final q = await _ask('Search names and text below this folder');
        if (!mounted || ticket != generation || here != path || q == null || q.trim().isEmpty) return;
        final answer = await files.execute('search', here, query: q.trim(), contents: true, includeNames: true);
        if (!mounted || ticket != generation || here != path) return;
        final found = answer is Map ? answer['matches'] : answer;
        if (found is! List) throw StateError('Files did not return search results.');
        v.showResults([for (final f in found) if (f is Map) Map<String, Object?>.from(f)],
            incomplete: answer is Map && answer['incomplete'] == true);
        return;
      }
      if (op == 'properties' || op == 'archive' || op == 'history') {
        final target = paths.single;
        final data = op == 'history'
            ? await const MethodChannel(
                'haley/files',
              ).invokeMethod<Object?>('git/log', {
                'root': '/storage/emulated/0/Documents/Haley/Code',
                'dir': '/storage/emulated/0/$target',
              })
            : await files.execute(
                op == 'properties' ? 'stat' : 'archive',
                target,
              );
        await _info(target, data is List ? data.join('\n')
            : op == 'properties' && data is Map ? HaleyFileActions.properties(data, target) : data.toString());
        return;
      }
      String? dest;
      if ({'mkdir', 'rename', 'move', 'copy', 'zip', 'unzip'}.contains(op)) {
        // (checked again after the destination and after the yes, right before anything runs)
        dest = await _ask(
          op == 'mkdir' || op == 'rename'
              ? 'New name'
              : 'Destination path in shared storage',
          initial: op == 'zip' && paths.length == 1
              ? '${paths.single}.zip'
              : null,
        );
        if (dest == null || dest.trim().isEmpty) return;
      }
      if (op == 'mkdir') {
        paths.add(HaleyFiles.child(path, dest!));
      }
      if (paths.isEmpty) return;
      // Touch and voice share one path (B25 step 2): the same steps, the same standing
      // always-allow, the same undo, so a touch action can be undone by voice.
      final steps = <FileAction>[
        for (final source in paths)
          (
            op: op,
            path: source,
            to: op == 'rename'
                ? HaleyFiles.child(HaleyFiles.parent(source), dest!)
                : {'move', 'copy'}.contains(op)
                ? HaleyFiles.child(dest!, source.split('/').last)
                : dest,
          ),
      ];
      final gone = const {'trash', 'delete', 'deleteForever'}.contains(op);
      final always = steps.length > 1
          ? (gone ? 'files.delete_many' : 'files.many')
          : (gone ? 'files.delete' : 'files.change');
      // The list, selection or lock changed while a question was open: nothing is done. Checked
      // after the destination (no yes is asked then), after the yes, and right before running.
      bool stale() => !mounted || listing != generation || selection != selectionEpoch || HaleyExperience.locked;
      Future<void> changed() async {
        if (mounted) await _info('Files', 'The list changed, so I did nothing. Pick the files again.');
      }
      if (stale()) return changed();
      if (op == 'deleteForever' || !HaleyApprovals.instance.isAlways(always)) {
        if (!await _yes(HaleyFileActions.readBack(steps))) return;
      }
      if (stale()) return changed();
      final actions = widget.fileService == null ? HaleyFileActions.instance : HaleyFileActions(files);
      var out = const FileOutcome(FileOutcomeKind.cancelled, '');
      await HaleyWork.run('Working on your files', (step) async {
        if (stale()) return;
        step(0, steps.length, steps.first.path.split('/').last);
        out = await actions.run(steps);
      });
      if (out.kind == FileOutcomeKind.cancelled) return changed();
      if (!out.ok) {
        await _load();
        await _info('Files', out.spoken);
        return;
      }
      final said = out.spoken;
      // Same words as by voice, so the owner hears how to bring it back.
      if (mounted && said.isNotEmpty) {
        ScaffoldMessenger.maybeOf(context)?.showSnackBar(SnackBar(content: Text(said)));
      }
      await _load();
    } catch (e) {
      await _info('Files', e.toString());
    } finally {
      if (mounted) setState(() => working = false);
    }
  }

  Widget _selectedPreviewCard() {
    final image = _preview?['image'];
    final text = _preview?['text'];
    return Padding(
      padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 6),
      child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
        if (_previewLoading) const Text('Opening preview…')
        else if (image is Uint8List && image.isNotEmpty)
          ConstrainedBox(
            constraints: BoxConstraints(maxHeight: widget.compact ? 100 : 180),
            child: Image.memory(image, fit: BoxFit.contain, excludeFromSemantics: true),
          ),
        if (!_previewLoading && text is String && text.isNotEmpty)
          Text(text, maxLines: widget.compact ? 3 : 6, overflow: TextOverflow.ellipsis),
        if (!_previewLoading && (image is! Uint8List || image.isEmpty) && (text is! String || text.isEmpty))
          const Text('Preview unavailable. Open the selected file to view it.'),
      ]),
    );
  }

  @override
  Widget build(BuildContext context) {
    final list = v.shown;
    final ops = <String>[
      'bookmark',
      'filter',
      'approve',
      'access',
      'receive',
      'came',
      if (approvedDocument != null) 'openApproved',
      if (!path.startsWith(approved)) ...[
        'search',
        'codeFolder',
        'mkdir',
        if (selected.isNotEmpty) ...['move', 'copy', 'trash'],
        if (selected.length == 1) ...[
          'properties',
          'rename',
          'zip',
          'unzip',
          'archive',
          'open',
          'share',
          if (selected.single.toLowerCase().endsWith('.apk')) 'install',
          if (HaleyFiles.parent(selected.single) == 'Documents/Haley/Code')
            'history',
          if (HaleyFiles.parent(selected.single) == HaleyFiles.trash) 'restore',
          if (selected.single.startsWith('${HaleyFiles.trash}/'))
            'deleteForever',
        ],
      ],
    ];
    final body = path == HaleyFiles.privatePlace
        ? privateView()
        : Material(
            child: Column(
              children: [
                SingleChildScrollView(
                  scrollDirection: Axis.horizontal,
                  child: Row(
                    children: [
                      PopupMenuButton<String>(
                        tooltip: 'Locations',
                        icon: const Icon(Icons.folder_open),
                        onSelected: go,
                        itemBuilder: (_) => [
                          for (final e in {
                            ...HaleyFiles.shortcuts,
                            'Approved folder': approved,
                          }.entries)
                            PopupMenuItem(value: e.value, child: Text(e.key)),
                          for (final m in marks)
                            PopupMenuItem(value: m, child: Text('★ $m')),
                        ],
                      ),
                      IconButton(
                        tooltip: 'Parent folder',
                        onPressed: path.isEmpty || path == approved
                            ? null
                            : () => go(HaleyFiles.parent(path)),
                        icon: const Icon(Icons.arrow_upward),
                      ),
                      IconButton(
                        tooltip: 'Refresh',
                        onPressed: _load,
                        icon: const Icon(Icons.refresh),
                      ),
                      PopupMenuButton<String>(
                        tooltip: 'Sort',
                        onSelected: v.setSort,
                        itemBuilder: (_) => [
                          for (final s in HaleyFilesView.sorts)
                            PopupMenuItem(value: s, child: Text(s)),
                        ],
                        icon: const Icon(Icons.sort),
                      ),
                      PopupMenuButton<String>(
                        enabled: !working,
                        tooltip: 'File actions',
                        onSelected: act,
                        itemBuilder: (_) => [
                          for (final s in ops)
                            PopupMenuItem(
                              value: s,
                              enabled: s != 'search' || !waiting,
                              child: Text(
                                s == 'openApproved'
                                    ? 'Open'
                                    : s == 'receive'
                                    ? 'Receive from my computer'
                                    : s == 'came'
                                    ? 'What came from my computer'
                                    : s == 'codeFolder'
                                    ? 'Coding projects folder'
                                    : s,
                              ),
                            ),
                        ],
                      ),
                      IconButton(
                        tooltip: 'New tab',
                        onPressed: v.newTab,
                        icon: const Icon(Icons.tab),
                      ),
                      if (tabs.length > 1)
                        PopupMenuButton<int>(
                          onSelected: v.switchTab,
                          itemBuilder: (_) => [
                            for (var i = 0; i < tabs.length; i++)
                              PopupMenuItem(
                                value: i,
                                child: Text('${i + 1}. ${tabs[i]}'),
                              ),
                          ],
                          child: Text('Tab ${tab + 1}'),
                        ),
                      if (tabs.length > 1)
                        IconButton(
                          tooltip: 'Close tab',
                          onPressed: v.closeTab,
                          icon: const Icon(Icons.close),
                        ),
                    ],
                  ),
                ),
                SingleChildScrollView(
                  scrollDirection: Axis.horizontal,
                  child: Row(
                    children: [
                      for (var i = 0; i < path.split('/').length; i++)
                        TextButton(
                          onPressed: () =>
                              go(path.split('/').take(i + 1).join('/')),
                          child: Text(
                            path.split('/')[i].isEmpty
                                ? 'Shared storage'
                                : path.split('/')[i] == approved
                                ? 'Approved folder'
                                : path.split('/')[i],
                          ),
                        ),
                    ],
                  ),
                ),
                const _Receiving(),
                if (waiting || working) const LinearProgressIndicator(),
                if (!access && !path.startsWith(approved))
                  TextButton(
                    onPressed: () => act('settings'),
                    child: const Text(
                      'Allow all-files access in Android settings',
                    ),
                  ),
                if (problem.isNotEmpty) Text(problem),
                if (path.startsWith(approved))
                  const Text('Using the Android folder grant'),
                Expanded(
                  child: waiting
                      ? const SizedBox.shrink()
                      : ListView.builder(
                          key: PageStorageKey((tab, path)),
                          itemCount: list.length,
                          itemBuilder: (_, i) {
                            final f = list[i],
                                name = f['name'].toString(),
                                p = f['path'].toString(),
                                dir = f['directory'] == true;
                            void toggle() {
                              v.toggle(p);
                              unawaited(_showSelectedPreview());
                              // "Install this app" by voice means the one picked here.
                              final one = selected.singleOrNull;
                              unawaited(HaleyAppInstallRoute.pick(
                                  one?.toLowerCase().endsWith('.apk') == true
                                  ? one
                                  : null));
                            }

                            final tile = ListTile(
                              dense: widget.compact,
                              selected: selected.contains(p),
                              leading: Icon(
                                selected.contains(p)
                                    ? Icons.check_box
                                    : dir
                                    ? Icons.folder
                                    : Icons.insert_drive_file,
                              ),
                              title: Text(
                                name,
                                maxLines: 1,
                                overflow: TextOverflow.ellipsis,
                              ),
                              subtitle: dir
                                  ? null
                                  : Text(
                                      HaleyLibrary.size(
                                        (f['size'] as int?) ?? 0,
                                      ),
                                    ),
                              onLongPress: toggle,
                              onTap: () {
                                if (selected.isNotEmpty) {
                                  toggle();
                                } else if (dir) {
                                  go(p);
                                } else {
                                  toggle();
                                }
                              },
                            );
                            return Column(
                              mainAxisSize: MainAxisSize.min,
                              crossAxisAlignment: CrossAxisAlignment.stretch,
                              children: [
                                tile,
                                if (_previewTarget?.path == p && _samePreview()) _selectedPreviewCard()
                                else if (!dir && selected.singleOrNull == p && !p.startsWith('$approved/'))
                                  const Padding(padding: EdgeInsets.symmetric(horizontal: 16, vertical: 4),
                                    child: Text('Choose the file in Approved folder to see a local preview.')),

                              ],
                            );
                          },
                        ),
                ),
              ],
            ),
          );
    final retained = PageStorage(bucket: _positions, child: body);
    return widget.compact
        ? retained
        : Scaffold(
            appBar: AppBar(title: const Text('Files')),
            body: SafeArea(child: retained),
          );
  }
}

/// While the computer can send files here: where to go, the code, what came, and Stop.
class _Receiving extends StatelessWidget {
  const _Receiving();

  @override
  Widget build(BuildContext context) => ValueListenableBuilder(
    valueListenable: HaleyFileDrop.changed,
    builder: (_, _, _) => !HaleyFileDrop.running
        ? const SizedBox.shrink()
        : Card(
            margin: const EdgeInsets.all(HaleyDesign.gutter / 2),
            child: Padding(
              padding: const EdgeInsets.all(HaleyDesign.gutter),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  const Text('Receiving from your computer'),
                  SelectableText(
                    'Open ${HaleyFileDrop.address} in a browser there. Code: ${HaleyFileDrop.code}',
                  ),
                  for (final f in HaleyFileDrop.files.reversed.take(8))
                    _DropRow(f),
                  const TextButton(
                    onPressed: HaleyFileDrop.stop,
                    child: Text('Stop receiving'),
                  ),
                ],
              ),
            ),
          ),
  );
}

/// One file from the computer, the same while it comes and in the history.
class _DropRow extends StatelessWidget {
  const _DropRow(this.file);
  final DropFile file;

  @override
  Widget build(BuildContext context) {
    final look = Theme.of(context), soft = look.colorScheme.onSurfaceVariant;
    final part = file.part, size = file.size < 0 ? '' : HaleyLibrary.size(file.size);
    final said = switch (file.state) {
      'coming' =>
        part == null
            ? '${HaleyLibrary.size(file.come)} so far'
            : '${(part * 100).floor()}%, ${HaleyLibrary.size(file.come)} of $size',
      'here' =>
        file.path == null
            ? 'Arrived. Waiting to be filed. $size'
            : 'Arrived, in ${HaleyFiles.parent(file.path!)}. $size',
      _ => 'Did not arrive. ${file.why} Send it again from your computer.',
    };
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: HaleyDesign.gutter / 4),
      child: Row(
        children: [
          Icon(
            switch (file.state) {
              'coming' => Icons.downloading_rounded,
              'here' => Icons.check_circle_outline_rounded,
              _ => Icons.error_outline_rounded,
            },
            color: file.state == 'failed' ? look.colorScheme.error : look.colorScheme.primary,
          ),
          const SizedBox(width: HaleyDesign.gutter / 2),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(file.name),
                if (file.coming)
                  Padding(
                    padding: const EdgeInsets.symmetric(vertical: HaleyDesign.gutter / 4),
                    child: LinearProgressIndicator(value: part, semanticsLabel: file.name),
                  ),
                Text(said, style: look.textTheme.bodySmall?.copyWith(color: soft)),
              ],
            ),
          ),
          if (file.coming)
            TextButton(
              onPressed: () => file.stop = true,
              child: const Text('Cancel'),
            ),
          if (file.path != null)
            TextButton(
              onPressed: () async {
                final no = await HaleyFileDrop.open(file);
                if (no == null || !context.mounted) return;
                await showDialog<void>(
                  context: context,
                  builder: (c) => AlertDialog(
                    content: Text(no),
                    actions: [
                      TextButton(
                        onPressed: () => Navigator.pop(c),
                        child: const Text('OK'),
                      ),
                    ],
                  ),
                );
              },
              child: const Text('Open'),
            ),
        ],
      ),
    );
  }
}

/// Everything that came from the computer, the newest first.
class _DropHistory extends StatelessWidget {
  const _DropHistory();

  @override
  Widget build(BuildContext context) => SafeArea(
    child: ConstrainedBox(
      constraints: BoxConstraints(
        maxHeight: MediaQuery.sizeOf(context).height * .8,
      ),
      child: ValueListenableBuilder(
        valueListenable: HaleyFileDrop.changed,
        builder: (_, _, _) => FutureBuilder(
          future: HaleyFileDrop.history(),
          builder: (_, got) {
            final coming = HaleyFileDrop.files.where((f) => f.coming).toList();
            final all = [...?got.data, ...coming].reversed.toList();
            return ListView(
              shrinkWrap: true,
              padding: const EdgeInsets.all(HaleyDesign.gutter),
              children: [
                Text(
                  'From your computer',
                  style: Theme.of(context).textTheme.titleMedium,
                ),
                if (got.hasData && all.isEmpty)
                  const Text('Nothing has come from your computer yet.'),
                for (final f in all) _DropRow(f),
                if (got.data?.isNotEmpty ?? false)
                  const TextButton(
                    onPressed: HaleyFileDrop.clearHistory,
                    child: Text('Clear this list (the files stay)'),
                  ),
              ],
            );
          },
        ),
      ),
    ),
  );
}
