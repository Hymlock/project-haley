import 'dart:async';
// The coding workspace on screen, live page first (vibe coding): the page with
// Undo and tap-to-target; then the open file with syntax colours, line
// numbers, search and touch editing (Save keeps a version), the proposed change as a coloured diff
// with Keep and Discard, the version list with Go back, and the live preview.
// It shows only after a coding request and closes with X; voice and touch
// drive the same workspace. The editor is CodeMirror 5 (MIT) from the app's
// assets in a WebView; the preview is a WebView on the phone-only server.
import '../theme/app_theme.dart';
import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:url_launcher/url_launcher.dart';
import 'package:webview_flutter/webview_flutter.dart';
import 'package:webview_flutter_android/webview_flutter_android.dart';

import '../services/haley_code.dart';
import '../services/haley_code_voice.dart';
import '../services/haley_code_workspace.dart';
import 'haley_loading.dart';

class HaleyCodePanel extends StatelessWidget {
  const HaleyCodePanel({super.key});

  @override
  Widget build(BuildContext context) => ValueListenableBuilder<HaleyCodeVoice?>(
        valueListenable: haleyCodeCurrent,
        builder: (context, voice, _) => voice == null
            ? const SizedBox.shrink()
            : ValueListenableBuilder<CodeView?>(
                valueListenable: voice.view,
                builder: (context, view, _) =>
                    view == null ? const SizedBox.shrink() : _Panel(voice: voice, view: view),
              ),
      );
}

class _Panel extends StatelessWidget {
  const _Panel({required this.voice, required this.view});
  final HaleyCodeVoice voice;
  final CodeView view;

  HaleyCodeWorkspace get ws => voice.ws;

  @override
  Widget build(BuildContext context) {
    final h = MediaQuery.sizeOf(context).height;
    return SafeArea(
      child: Align(
        alignment: Alignment.bottomCenter,
        child: Padding(
          padding: const EdgeInsets.all(8),
          child: Card(
            elevation: 8,
            clipBehavior: Clip.antiAlias,
            child: ConstrainedBox(
              constraints: BoxConstraints(maxWidth: 720, maxHeight: h * 0.75),
              child: Column(
                mainAxisSize: MainAxisSize.min,
                children: [
                  ListTile(
                    dense: true,
                    title: Text(ws.project ?? 'Coding'),
                    subtitle: Text(view == CodeView.diff ? 'Proposed change' : ws.currentFile),
                    trailing: IconButton(
                      tooltip: 'Close the coding panel',
                      icon: const Icon(Icons.close),
                      onPressed: () async { if (await voice.leaveCode()) voice.view.value = null; },
                    ),
                  ),
                  // The tabs slide sideways when large text makes them wider than the panel.
                  SingleChildScrollView(scrollDirection: Axis.horizontal, child: SegmentedButton<CodeView>(
                    showSelectedIcon: false,
                    segments: [
                      // Vibe coding: the live page first; the code is one tap away.
                      const ButtonSegment(value: CodeView.preview, label: Text('Page')),
                      const ButtonSegment(value: CodeView.code, label: Text('Code')),
                      if (ws.pending != null) const ButtonSegment(value: CodeView.diff, label: Text('Change')),
                      const ButtonSegment(value: CodeView.history, label: Text('Versions')),
                    ],
                    selected: {view},
                    onSelectionChanged: (s) async { if (await voice.leaveCode()) voice.view.value = s.first; },
                  )),
                  const SizedBox(height: 4),
                  Flexible(
                    child: switch (view) {
                      CodeView.code => _CodeEditor(key: ValueKey('${ws.project}/${ws.currentFile}'), voice: voice),
                      CodeView.diff => _Diff(voice: voice),
                      CodeView.history => _History(voice: voice),
                      CodeView.preview => _Preview(voice: voice),
                    },
                  ),
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }
}

/// Typing not yet saved, by project folder and file. It is filled before any save on close and
/// cleared only when that save succeeds, so a failed save, a project swapped meanwhile or a closed
/// view never loses it: it comes back the next time that file opens in the code view.
final Map<String, String> _keptTyping = {};
/// Which keeping of that typing is the latest: only the save of that one may clear it.
final Map<String, int> _keptMark = {};
int _keptMarks = 0;
String _keptKey(String project, String file) => '$project\u0000$file';

/// Every write of one project's file runs after the one before it, across editor views too: a view
/// closed mid-save and the same file opened again never write out of order.
final Map<String, Future<void>> _fileWrites = {};
Future<T> _inOrder<T>(String key, Future<T> Function() write) {
  final next = (_fileWrites[key] ?? Future<void>.value()).then((_) => write());
  _fileWrites[key] = next.then((_) {}, onError: (Object _) {});
  return next;
}

const _mono = TextStyle(fontFamily: 'monospace', fontSize: HaleyDesign.label, height: 1.35);

class _CodeEditor extends StatefulWidget {
  const _CodeEditor({super.key, required this.voice});
  final HaleyCodeVoice voice;

  @override
  State<_CodeEditor> createState() => _CodeEditorState();
}

/// CodeMirror (syntax colours, search, brackets, touch editing) in a WebView
/// loaded from the app's own assets; Save keeps a version.
class _CodeEditorState extends State<_CodeEditor> {
  WebViewController? _web;
  bool _failed = false;
  List<String> _files = const [];
  bool _dirty = false;
  String? _note;
  /// The typed text as the editor last sent it, and the file it belongs to (pinned when it loaded):
  /// leaving the code view any way at all (X, another tab, another file, by voice) keeps it as a
  /// new version, never drops it (Dec 28: no card with changes closes without saving).
  String? _typed;
  String? _typedFile;
  String? _typedProject;
  Future<bool>? _saving;
  /// Counts every change the editor sends: a save clears the typing only if nothing newer came in.
  int _rev = 0;

  HaleyCodeWorkspace get ws => widget.voice.ws;

  @override
  void initState() {
    super.initState();
    widget.voice.beforeLeave = _finish;
    widget.voice.lockCode = _lockForChange;
    widget.voice.unlockCode = _unlockAfterChange;
    _shownWs = ws..shown.addListener(_reshow);
    unawaited(_open());
  }

  HaleyCodeWorkspace? _shownWs;

  /// While the shown project or file changes, nothing can be typed (the keyboard's word was already
  /// ended by the leave); the editor is reloaded, or unlocked as it was if nothing new is shown.
  bool _lockedReady = false;
  Future<bool> _lockForChange() async {
    final web = _web;
    if (web == null || !_ready) return !_dirty; // nothing shown yet: nothing to lose
    _lockedReady = true;
    _ready = false;
    try {
      // Locked first, then looked at: typing that came in after the leave refuses the change.
      await web.runJavaScript('haleyLock()').timeout(const Duration(seconds: 3));
      final now = await _peek();
      if (now != null && !now.composing && now.text == _baseline && !_dirty) return true;
    } on Object {
      // Not confirmed: refused below.
    }
    _unlockAfterChange();
    return false;
  }

  void _unlockAfterChange() {
    if (!mounted || !_lockedReady) return;
    _lockedReady = false;
    _ready = true;
    unawaited(_web?.runJavaScript('haleyUnlock()'));
  }

  /// Another project or file, or files Haley wrote: every way in goes through
  /// [HaleyCodeVoice.showFile], which has already left safely. The editor reloads, unless typing came
  /// in since (then it stays on screen, still unsaved, and goes to the file it was typed in).
  void _reshow() => unawaited(_reshowNow().catchError((Object _) {
        if (mounted) setState(() => _failed = true);
      }));

  Future<void> _reshowNow() async {
    if (!mounted || _web == null) return;
    if (_ready) {
      final now = await _peek();
      if (!mounted) return;
      if (now == null || now.composing || now.text != _baseline || _dirty) {
        setState(() => _note = 'The files changed while you were typing, so your typing stays here, still unsaved. Save keeps it in ${_typedFile ?? ws.currentFile}.');
        return;
      }
    }
    setState(() => _showFiles = false);
    await _load();
  }

  /// Each load supersedes any earlier one still reading: only the newest shows and pins its file.
  int _loadGen = 0;

  /// Before anything leaves or reads the code (X, a tab, a file, Haley's own words): typing is
  /// saved, the word being composed included. False keeps the code view open.
  /// The editor is always asked (a word being composed may not have reached [_dirty] yet), and
  /// what it holds is compared with what was last loaded or saved (Dec 29). Asking
  /// never ends the word; only a save does, through the keyboard itself ([_endedText]).
  Future<bool> _finish() async {
    // Before the file is shown and pinned (or when the editor never opened) nothing can have been
    // typed: there is nothing to save, and the blank editor is never written over the file
    // (Dec 29).
    if (!_ready) return !_dirty;
    for (var i = 0; i < 3; i++) {
      final now = await _peek();
      if (now == null) return false;
      if (!now.composing && now.text == _baseline && !_dirty) return true;
      if (!await _save()) return false;
    }
    return false;
  }

  /// The text in the document, and whether the keyboard still has a word open; null if the page
  /// could not say. Nothing on the page changes.
  Future<({String text, bool composing})?> _peek() async {
    final web = _web;
    if (web == null) return _dirty ? null : (text: _baseline ?? '', composing: false);
    try {
      var got = await web.runJavaScriptReturningResult('haleyPeek()').timeout(const Duration(seconds: 3));
      if (got is String && got.startsWith('"')) got = jsonDecode(got);
      final m = jsonDecode('$got') as Map;
      return (text: m['text'] as String, composing: m['composing'] == true);
    } on Object {
      return null;
    }
  }

  final Map<int, Completer<String>> _ending = {};
  int _endings = 0;

  /// The text once the keyboard has ended any word it has open (the editor loses the focus and
  /// waits for the page's own compositionend); null if that did not happen within 3 seconds.
  Future<String?> _endedText() async {
    final web = _web;
    if (web == null) return null;
    final id = ++_endings;
    final done = _ending[id] = Completer<String>();
    try {
      await web.runJavaScript('haleyEnd($id)');
      return await done.future.timeout(const Duration(seconds: 3));
    } on Object {
      return null;
    } finally {
      _ending.remove(id);
    }
  }

  /// The text as last loaded or saved: anything else in the editor is unsaved typing.
  String? _baseline;

  /// True once the shown file, its project and its text are pinned ([_load]); false while one is
  /// read in. Nothing is saved, and the editor's messages count for nothing, until then.
  bool _ready = false;

  /// The project's files, shown in the panel when the file name is tapped.
  bool _showFiles = false;

  /// Each setup step is awaited in order; a failure says so and offers Try again,
  /// never an endless wait. Nothing about the failure is logged.
  int _attempt = 0;

  Future<void> _open() async {
    final attempt = ++_attempt;
    bool current() => mounted && attempt == _attempt;
    try {
      final web = haleyWebViewController();
      await web.setJavaScriptMode(JavaScriptMode.unrestricted);
      await web.setNavigationDelegate(NavigationDelegate(
        // The page can finish before _web is set: load into this attempt's own controller.
        onPageFinished: (_) => unawaited(_load(web, current).catchError((Object _) {
          if (current()) setState(() => _failed = true);
        })),
        // The editor page never leaves the app's assets.
        onNavigationRequest: (r) =>
            r.url.startsWith('file:///android_asset/') ? NavigationDecision.navigate : NavigationDecision.prevent,
      ));
      await web.addJavaScriptChannel('HaleyEditor', onMessageReceived: (m) {
        if (!current()) return;
        if (!_ready && !m.message.startsWith('ended:')) return;
        if (m.message.startsWith('ended:')) {
          final rest = m.message.substring(6);
          final colon = rest.indexOf(':');
          final c = colon < 0 ? null : _ending[int.tryParse(rest.substring(0, colon)) ?? -1];
          if (c != null && !c.isCompleted) c.complete(rest.substring(colon + 1));
          return;
        }
        // Only a different text is newer: the one the keyboard's own ending of a word sends is not.
        if (m.message.startsWith('text:')) {
          final now = m.message.substring(5);
          if (now != _typed) { _typed = now; _rev++; }
        }
        if (m.message == 'typing') _rev++; // the text is read when it is needed (haleyEnd)
        if ((m.message == 'changed' || m.message == 'typing' || m.message.startsWith('text:')) && !_dirty) setState(() => _dirty = true);
      });
      await web.loadFlutterAsset('assets/code_editor/editor.html');
      if (current()) setState(() => _web = web);
    } catch (_) {
      if (current()) setState(() => _failed = true);
    }
  }

  Future<void> _load([WebViewController? into, bool Function()? isCurrent]) async {
    final web = into ?? _web;
    if (web == null) return;
    final gen = ++_loadGen;
    _lockedReady = false;
    bool current() => mounted && gen == _loadGen && (isCurrent?.call() ?? identical(web, _web));
    _ready = false;
    await web.runJavaScript('haleyLock()');
    final file = ws.currentFile;
    final project = ws.projectDir?.path ?? '';
    final kept = _keptTyping[_keptKey(project, file)];
    final text = kept ?? await ws.read(file) ?? '';
    final files = await ws.files();
    // A newer load, or another file or project chosen meanwhile, wins: this one shows nothing.
    if (!current() || !mounted || file != ws.currentFile || project != (ws.projectDir?.path ?? '')) return;
    final dark = Theme.of(context).brightness == Brightness.dark;
    await web.runJavaScript('haleyTheme($dark); haleySet(${jsonEncode(file)}, ${jsonEncode(text)});');
    if (!current()) return;
    _typed = kept;
    _baseline = text;
    _typedFile = file;
    _typedProject = project;
    _ready = true;
    setState(() {
      _files = files;
      _dirty = kept != null;
      if (kept != null) _note = 'Your unsaved typing is back. Save to keep it.';
    });
  }

  /// One save at a time: a second asks wait for the first and share its answer.
  Future<bool> _save() => _saving ??= _saveOnce().whenComplete(() => _saving = null);

  Future<bool> _saveOnce() async {
    final web = _web;
    if (web == null || !_ready) return false;
    // Project and file are pinned before any wait: a switch meanwhile never writes this text elsewhere.
    final file = _typedFile ?? ws.currentFile;
    final project = _typedProject ?? ws.projectDir?.path ?? '';
    bool ok = false, uncertain = false;
    final rev = _rev;
    String? savedText;
    final key = _keptKey(project, file);
    final mark = _keptMark[key];
    final workspace = ws;
    final preview = widget.voice.preview;
    try {
      // The file's place in the write order is taken now, before reading the editor: a close that
      // comes while the text is being read is written after this save, never before it.
      ok = await _inOrder(key, () async {
        // A word still open is ended by the keyboard first, or the save would miss it.
        final text = await _endedText();
        if (text == null) throw StateError('the keyboard did not end the word');
        if (mounted && _rev == rev) _typed = text;
        savedText = text;
        return workspace.saveTyped(file, text, inProject: project);
      });
    } on Object {
      // Once the text was handed over, a failure may come after the file was written.
      uncertain = savedText != null;
      ok = false;
    }
    // Typing that came in during the save is newer than what was saved: it stays, still unsaved.
    final saved = ok;
    // Only a text that differs from the saved one is newer: the save's own ending of the word, and
    // the keyboard's reply to it, send messages that are not.
    // The editor is asked with the word being composed ended, so a new one begun during the write
    // is never taken as saved; a read that fails keeps the typing unsaved.
    var newer = false;
    if (ok) {
      final now = await _peek();
      newer = now == null || now.composing || now.text != savedText;
      if (now != null && newer) _typed = now.text;
      if (!newer) _baseline = savedText;
    }
    if (ok && !newer) {
      _typed = null;
      if (_keptMark[key] == mark) { _keptTyping.remove(key); _keptMark.remove(key); }
    }
    if (ok && newer) ok = false;
    preview?.changed();
    if (!mounted) return ok;
    setState(() {
      _dirty = !ok;
      _note = ok ? 'Saved as a new version.' : saved && newer ? 'Saved, but you kept typing: save again to keep the rest.' : uncertain
              ? "I couldn't confirm the save. Your typing is still here: check Versions, then tap Save again if it's missing."
              : 'Nothing was saved. Your typing is still here: tap Save to try again.';
    });
    return ok;
  }

  @override
  void dispose() {
    if (widget.voice.beforeLeave == _finish) widget.voice.beforeLeave = null;
    if (widget.voice.lockCode == _lockForChange) widget.voice.lockCode = null;
    if (widget.voice.unlockCode == _unlockAfterChange) widget.voice.unlockCode = null;
    _shownWs?.shown.removeListener(_reshow);
    final typed = _typed, file = _typedFile, project = _typedProject;
    if (_dirty && typed != null && file != null && project != null) {
      final key = _keptKey(project, file);
      _keptTyping[key] = typed; // kept first: cleared only by a save that worked
      final mark = _keptMark[key] = ++_keptMarks;
      final preview = widget.voice.preview;
      final workspace = ws;
      // Queued after any write of this file still running, so the newest typing is written last.
      unawaited(_inOrder(key, () => workspace.saveTyped(file, typed,
          label: 'Kept your typing in $file when the code view closed', inProject: project)).then((ok) {
        if (ok && _keptMark[key] == mark) { _keptTyping.remove(key); _keptMark.remove(key); preview?.changed(); }
      }, onError: (Object _) {}));
    }
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final web = _web;
    if (_failed) {
      return HaleyWebViewFailed('The code view could not open.', retry: () {
        setState(() {
          _failed = false;
          _web = null;
        });
        unawaited(_open());
      });
    }
    if (web == null) return const HaleyLoading('Opening the code');
    return Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          Padding(
            padding: const EdgeInsets.symmetric(horizontal: 8),
            child: Row(
              children: [
                // A list in the panel itself, not a dropdown: the coding panel sits above the app's
                // Navigator, so a dropdown's menu never opened by touch (Motorola, Dec 29).
                Expanded(child: TextButton.icon(
                  style: TextButton.styleFrom(alignment: Alignment.centerLeft),
                  icon: Icon(_showFiles ? Icons.arrow_drop_up : Icons.arrow_drop_down),
                  // The file the editor holds (and saves to), never one still loading.
                  label: Text(_typedFile ?? ws.currentFile, overflow: TextOverflow.ellipsis),
                  onPressed: () => setState(() => _showFiles = !_showFiles),
                )),
                IconButton(tooltip: 'Find in this file', icon: const Icon(Icons.search), onPressed: () => web.runJavaScript('haleyFind()')),
                FilledButton(onPressed: _dirty ? _save : null, child: const Text('Save')),
              ],
            ),
          ),
          if (_showFiles)
            ConstrainedBox(
              constraints: const BoxConstraints(maxHeight: 180),
              child: ListView(shrinkWrap: true, children: [
                for (final f in _files)
                  ListTile(
                    dense: true,
                    selected: f == _typedFile,
                    title: Text(f, overflow: TextOverflow.ellipsis),
                    // Nothing else can be chosen while a file is loading.
                    onTap: !_ready ? null : () async {
                      if (f == _typedFile && f == ws.currentFile) { setState(() => _showFiles = false); return; }
                      // The same way in as voice and chat: typing is saved first; if it cannot be, the file stays.
                      await widget.voice.showFile(() { ws.select(f); return true; });
                      // Already the workspace's file (shown here is another, kept typing's): show it.
                      if (mounted && ws.currentFile == f && _typedFile != f) _reshow();
                    },
                  ),
              ]),
            ),
          if (_note != null) Text(_note!, style: Theme.of(context).textTheme.bodySmall),
          Flexible(child: SizedBox(height: 420, child: WebViewWidget(controller: web))),
        ],
      );
  }
}

class _Diff extends StatelessWidget {
  const _Diff({required this.voice});
  final HaleyCodeVoice voice;

  Future<void> _answer(BuildContext context, String word) async {
    final said = await voice.answer(word);
    if (said != null && context.mounted) {
      ScaffoldMessenger.maybeOf(context)?.showSnackBar(SnackBar(content: Text(said)));
    }
  }

  @override
  Widget build(BuildContext context) {
    final change = voice.ws.pending;
    if (change == null) return const Padding(padding: EdgeInsets.all(HaleyDesign.gutter), child: Text('No change waiting.'));
    final scheme = Theme.of(context).colorScheme;
    return Column(
      mainAxisSize: MainAxisSize.min,
      children: [
        Padding(
          padding: const EdgeInsets.symmetric(horizontal: 12),
          child: Text('"${change.request}"', style: Theme.of(context).textTheme.bodyMedium),
        ),
        Flexible(
          child: ListView(
            shrinkWrap: true,
            padding: const EdgeInsets.all(8),
            children: [
              for (final MapEntry(key: file, value: lines) in change.diff.entries) ...[
                Text(file, style: Theme.of(context).textTheme.titleSmall),
                for (final l in lines)
                  Container(
                    color: l.startsWith('+')
                        ? scheme.primaryContainer
                        : l.startsWith('-')
                            ? scheme.errorContainer
                            : null,
                    child: Text(l, style: _mono),
                  ),
                const SizedBox(height: 8),
              ],
            ],
          ),
        ),
        OverflowBar(
          alignment: MainAxisAlignment.end,
          spacing: 8,
          children: [
            TextButton(onPressed: () => _answer(context, 'no'), child: const Text('Discard')),
            FilledButton(onPressed: () => _answer(context, 'yes'), child: const Text('Keep')),
          ],
        ),
      ],
    );
  }
}

class _History extends StatelessWidget {
  const _History({required this.voice});
  final HaleyCodeVoice voice;

  @override
  Widget build(BuildContext context) => FutureBuilder<List<CodeVersion>>(
        future: voice.ws.history(),
        builder: (context, snap) {
          final h = snap.data;
          if (h == null) return const HaleyLoading('Opening versions');
          if (h.isEmpty) return const Padding(padding: EdgeInsets.all(HaleyDesign.gutter), child: Text('No versions yet.'));
          final newest = h.reversed.toList();
          return ListView.builder(
            shrinkWrap: true,
            itemCount: newest.length,
            itemBuilder: (context, i) {
              final v = newest[i];
              return ListTile(
                dense: true,
                title: Text('Version ${v.number}: ${v.note}'),
                subtitle: Text('${v.at.toLocal()}'.split('.').first),
                trailing: i == 0
                    ? const Text('Now')
                    : TextButton(
                        onPressed: () async {
                          final said = await voice.answer(i == 1 ? 'undo that' : 'go back $i versions');
                          if (said != null && context.mounted) {
                            ScaffoldMessenger.maybeOf(context)?.showSnackBar(SnackBar(content: Text(said)));
                          }
                          voice.view.value = null;
                          voice.view.value = CodeView.history;
                        },
                        child: const Text('Go back'),
                      ),
              );
            },
          );
        },
      );
}

class _Preview extends StatefulWidget {
  const _Preview({required this.voice});
  final HaleyCodeVoice voice;

  @override
  State<_Preview> createState() => _PreviewState();
}

/// The live page inside Haley, served on this phone only; it reloads itself
/// after each change and is fully touchable. It cannot browse away.
class _PreviewState extends State<_Preview> {
  WebViewController? _web;
  Uri? _url;

  @override
  void initState() {
    super.initState();
    _start();
  }

  bool _failed = false;
  int _attempt = 0;

  /// Each setup step is awaited in order; a failure says so and offers Try again,
  /// never an endless "Opening the page". Nothing about the failure is logged.
  Future<void> _start() async {
    final attempt = ++_attempt;
    bool current() => mounted && attempt == _attempt;
    try {
      final preview = widget.voice.preview;
      if (preview != null && !preview.running) await preview.start();
      final url = preview?.url, open = preview?.openUrl;
      if (url == null || open == null) throw StateError('no preview');
      if (!current()) return;
      final web = haleyWebViewController();
      await web.setJavaScriptMode(JavaScriptMode.unrestricted);
      await web.setNavigationDelegate(NavigationDelegate(
        onNavigationRequest: (r) =>
            r.url.startsWith(url.toString()) ? NavigationDecision.navigate : NavigationDecision.prevent,
        // A main-frame error after the load also offers Try again; nothing is logged.
        onWebResourceError: (e) {
          if (e.isForMainFrame != false && current()) setState(() => _failed = true);
        },
      ));
      await web.loadRequest(open);
      if (!current()) return;
      setState(() {
        _web = web;
        _url = open;
      });
    } catch (_) {
      if (current()) setState(() => _failed = true);
    }
  }

  @override
  Widget build(BuildContext context) {
    final web = _web;
    if (_failed) {
      return HaleyWebViewFailed('The page could not open.', retry: () {
        setState(() {
          _failed = false;
          _web = null;
        });
        unawaited(_start());
      });
    }
    if (web == null) return const HaleyLoading('Opening the page');
    return Column(
      mainAxisSize: MainAxisSize.min,
      children: [
        Row(
          mainAxisAlignment: MainAxisAlignment.end,
          children: [
            Expanded(
              child: Text('Tap something, then say "change this".', style: Theme.of(context).textTheme.bodySmall),
            ),
            IconButton(
              tooltip: 'Undo the last change',
              icon: const Icon(Icons.undo),
              onPressed: () async {
                final said = await widget.voice.answer('undo that');
                if (said != null && context.mounted) {
                  ScaffoldMessenger.maybeOf(context)?.showSnackBar(SnackBar(content: Text(said)));
                }
              },
            ),
            IconButton(tooltip: 'Reload the page', icon: const Icon(Icons.refresh), onPressed: web.reload),
            IconButton(
              tooltip: 'Open in the browser',
              icon: const Icon(Icons.open_in_browser),
              onPressed: () => launchUrl(_url!, mode: LaunchMode.externalApplication),
            ),
          ],
        ),
        Flexible(child: SizedBox(height: 420, child: WebViewWidget(controller: web))),
      ],
    );
  }
}

/// A WebView controller with Android's WebView implementation in place. Flutter registers
/// it at start, but a 64-bit release on Android 14 was seen without it (the controller
/// threw before anything was drawn), so it is set here if missing; nothing else changes.
WebViewController haleyWebViewController() {
  if (WebViewPlatform.instance == null) AndroidWebViewPlatform.registerWith();
  return WebViewController();
}

/// What a code card's WebView shows when it could not open: a plain line and Try again.
class HaleyWebViewFailed extends StatelessWidget {
  const HaleyWebViewFailed(this.message, {super.key, required this.retry});
  final String message;
  final VoidCallback retry;

  @override
  Widget build(BuildContext context) => Padding(
        padding: const EdgeInsets.all(16),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Semantics(liveRegion: true, child: Text(message)),
            const SizedBox(height: 12),
            FilledButton(onPressed: retry, child: const Text('Try again')),
          ],
        ),
      );
}
