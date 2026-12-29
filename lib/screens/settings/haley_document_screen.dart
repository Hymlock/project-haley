import '../../theme/app_theme.dart';
import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart';

import '../../services/haley_work.dart';
import '../../services/chart_data.dart';
import '../../services/haley_artifact_store.dart';
import '../../services/haley_document_voice.dart';
import '../../services/haley_document_workspace.dart';
import '../../services/haley_translation.dart';
import '../../services/ocr_chart_bridge.dart';
import '../../services/routine_dispatch.dart' show ConfirmationSource;
import '../../widgets/chart_preview.dart';
import '../../widgets/glass_widgets.dart';

/// The optional view of Haley's document session. Everything here calls the
/// same [HaleyDocumentWorkspace] operations owner voice uses; the session runs
/// without this screen, and this screen only shows and steers it.
class HaleyDocumentScreen extends StatefulWidget {
  const HaleyDocumentScreen({
    super.key,
    this.initialAction,
    this.initialCapture,
    this.store,
    this.workspace,
  });

  // Use the existing screen for a shared workspace. Do not stack a new
  // editor above the same workspace (including one opened from Permissions).
  static final _workspaceRoutes = Expando<ModalRoute<dynamic>>();

  static Future<bool> present(
    NavigatorState navigator,
    HaleyDocumentWorkspace workspace,
  ) async {
    final existing = _workspaceRoutes[workspace];
    if (existing?.isActive == true) return existing!.isCurrent;
    final route = MaterialPageRoute<void>(
      builder: (_) => HaleyDocumentScreen(workspace: workspace),
    );
    _workspaceRoutes[workspace] = route;
    unawaited(navigator.push<void>(route).whenComplete(() {
      if (identical(_workspaceRoutes[workspace], route)) {
        _workspaceRoutes[workspace] = null;
      }
    }));
    final rendered = await WidgetsBinding.instance.endOfFrame
        .then((_) => true)
        .timeout(const Duration(seconds: 2), onTimeout: () => false);
    return rendered && navigator.mounted && route.isCurrent;
  }

  static const channel = MethodChannel('haley/document');

  /// Haley's existing approved-folder grant (Permissions screen).
  static const folderAccess = MethodChannel('com.local.haley/folder_access');

  /// Set when a visible voice request opened this screen. It runs the same
  /// operation as the matching button, once, after the first frame.
  final HaleyDocumentAction? initialAction;

  /// A native session already opened by an owner voice command (the
  /// open-by-name route). The session adopts its ticket instead of opening
  /// the file again.
  final Map<Object?, Object?>? initialCapture;
  static bool hasCapture(Object? result) =>
      HaleyDocumentWorkspace.isCapture(result);
  final HaleyArtifactStore? store;

  /// The shared session (voice passes [HaleyDocumentWorkspace.instance]).
  /// When null the screen keeps a private session that ends with it.
  final HaleyDocumentWorkspace? workspace;

  static Future<bool> isAvailable() async {
    try {
      return await channel.invokeMethod<bool>('available') ?? false;
    } on MissingPluginException {
      return false;
    } on PlatformException {
      return false;
    }
  }

  @override
  State<HaleyDocumentScreen> createState() => _HaleyDocumentScreenState();
}

class _HaleyDocumentScreenState extends State<HaleyDocumentScreen>
    with WidgetsBindingObserver {
  late final bool _owned = widget.workspace == null && widget.store != null;
  late final HaleyArtifactStore _store = widget.store ?? HaleyArtifactStore();
  late final HaleyDocumentWorkspace _ws =
      widget.workspace ?? (_owned ? HaleyDocumentWorkspace(store: _store) : HaleyDocumentWorkspace.instance);
  final _answer = TextEditingController();
  final _text = TextEditingController();
  final _savedKey = GlobalKey();
  final _chartKey = GlobalKey();
  final _scroll = ScrollController();
  bool _drafting = false;
  String? _savedFor;
  String? _note;
  List<SavedChart> _saved = const [];
  List<String> _folderDocs = const [];
  Map<String, String> _folderOpenKeys = const {};
  Map<String, DocRenameReceipt> _folderRenameReceipts = const {};
  String _folderState = 'loading';
  bool _moreFolderDocs = false;
  int _folderGeneration = 0;
  ChartStep? _lastStep;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    HaleyDocumentWorkspace.inFront = _inFront;
    // Adopt before listening: notifying inside initState must not setState.
    final initial = widget.initialCapture;
    final adopted =
        initial != null && HaleyDocumentWorkspace.isCapture(initial);
    if (adopted) _ws.adopt(initial);
    // The text box starts from what the workspace holds, so coming back never shows (and can
    // never write back) an empty box over unsaved edits (Motorola, Dec 29).
    _fillText(force: true);
    _ws.addListener(_changed);
    unawaited(_loadSaved());
    unawaited(_loadFolder());
    final action = adopted ? null : widget.initialAction;
    if (action != null) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (!mounted) return;
        switch (action) {
          case HaleyDocumentAction.camera:
            unawaited(_run(_ws.open(camera: true)));
          case HaleyDocumentAction.pick:
            unawaited(_run(_ws.open(pick: true)));
          case HaleyDocumentAction.saved:
            _showSaved();
        }
      });
    }
  }

  ModalRoute<dynamic>? _workspaceRoute;

  bool _inFront() => mounted && (_workspaceRoute?.isCurrent ?? false) &&
      WidgetsBinding.instance.lifecycleState == AppLifecycleState.resumed;

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    _workspaceRoute = ModalRoute.of(context);
    if (_workspaceRoute != null && _workspaceRoute!.isCurrent) {
      HaleyDocumentScreen._workspaceRoutes[_ws] = _workspaceRoute;
    }
  }

  @override
  void dispose() {
    if (identical(HaleyDocumentScreen._workspaceRoutes[_ws], _workspaceRoute)) {
      HaleyDocumentScreen._workspaceRoutes[_ws] = null;
    }
    WidgetsBinding.instance.removeObserver(this);
    if (HaleyDocumentWorkspace.inFront == _inFront) HaleyDocumentWorkspace.inFront = () => false;
    _ws.dropChartEmailSuggestion();
    _ws.removeListener(_changed);
    _answer.dispose();
    _text.dispose();
    _textFocus.dispose();
    _scroll.dispose();
    if (_owned) unawaited(_ws.close());
    super.dispose();
  }

  /// A private session keeps the old rule: leaving Haley discards the photo.
  /// The shared session keeps going so voice can continue in the background.
  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (!mounted) return;
    if (state == AppLifecycleState.resumed) {
      unawaited(_loadFolder());
    } else if (state == AppLifecycleState.hidden ||
        state == AppLifecycleState.paused ||
        state == AppLifecycleState.detached) {
      _ws.dropChartEmailSuggestion();
      _folderGeneration++;
      setState(() {
        _folderState = 'loading';
        _folderDocs = const [];
        _folderOpenKeys = const {};
        _folderRenameReceipts = const {};
        _moreFolderDocs = false;
      });
      if (_owned && _ws.phase != DocPhase.opening) _end();
    }
  }

  void _changed() {
    if (!mounted) return;
    final step = _ws.step;
    if (!identical(step, _lastStep)) {
      _lastStep = step;
      if (step is ChartReady) _revealChart();
    }
    _fillText();
    setState(() => _note = null);
  }

  /// The document the text box was filled from: Apply and Translate write the box back only to
  /// that same document, never a box that was never filled or belongs to another document.
  Object? _textFor;
  /// The owner's typing, taken in as their edit when the box belongs to this same document. A
  /// refused edit (locked, or Haley has control) stays in the box and is said, never dropped.
  bool _typingRefused = false;
  void _typed(String value) {
    if (!_textReady || value == _ws.text) return;
    final applied = _ws.editText(value, owner: true);
    _typingRefused = applied is! DocDone;
    if (_typingRefused) setState(() => _note = applied.spoken);
  }

  /// A refused edit is tried again before a save or share; still refused, nothing goes out with
  /// the old text (the refusal is shown).
  bool _typingTaken() {
    if (_typingRefused) _typed(_text.text);
    return !_typingRefused;
  }

  bool get _textReady => _textFor != null && identical(_textFor, _ws.source) && _ws.text != null;

  void _fillText({bool force = false}) {
    final held = _ws.text;
    if (held == null) {
      _textFor = null;
      return;
    }
    final other = !identical(_textFor, _ws.source);
    if (force || other || (_text.text != held && !_textFocus.hasFocus && !_typingRefused)) {
      _typingRefused = false;
      _text.text = held;
      _textFor = _ws.source;
    }
  }

  final _textFocus = FocusNode();

  // The live page stays above the keyboard: it is made shorter while the keyboard is up, and
  // scrolled into view when the keyboard comes up, so the cursor is not hidden under it.
  final _officeKey = GlobalKey();
  double _lastInset = 0;

  double _officeHeight(BuildContext context) {
    final inset = MediaQuery.viewInsetsOf(context).bottom;
    if (inset > 0 && _lastInset == 0) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        final c = _officeKey.currentContext;
        if (mounted && c != null) {
          unawaited(Scrollable.ensureVisible(c, duration: const Duration(milliseconds: 200)));
        }
      });
    }
    _lastInset = inset;
    final h = MediaQuery.sizeOf(context).height;
    return inset > 0 ? ((h - inset) * 0.62).clamp(160.0, h * 0.62) : h * 0.62;
  }

  Future<void> _run(Future<DocOutcome> op) async {
    final before = _ws.status;
    final outcome = await HaleyWork.show('Working on your document', () => op);
    if (!mounted) return;
    // Anything but a plain success is said on screen, unless the workspace already put a newer
    // line up: a refused open, share, read or page turn never fails without a word or leaves an
    // older line that looks like it worked (Motorola, Dec 29).
    final said = outcome is DocChoose || (outcome is! DocDone && _ws.status == before);
    setState(() => _note = said ? outcome.spoken : null);
  }

  /// Close with unsaved edits asks first: save a copy, discard them, or keep the document open.
  /// Only the session the owner was asked about is closed, and discarded only on their choice.
  Future<void> _closeOffice(HaleyDocumentWorkspace ws, List<String> formats) async {
    if (!ws.isOffice) {
      // A new or edited text document asks the same way: its text exists nowhere else.
      final source = ws.source;
      var discard = false;
      if (ws.unsavedWork) {
        final name = source?.name ?? 'This document';
        if (formats.isNotEmpty &&
            await _confirm('$name has text that is not saved. Save it first?', 'Save') == true) {
          if (mounted && identical(ws.source, source)) await _saveCopy(formats.first);
          return;
        }
        if (!mounted || !identical(ws.source, source)) return;
        if (await _confirm('Close $name and discard the text that is not saved?', 'Discard') != true) return;
        if (!mounted || !identical(ws.source, source)) return;
        discard = true;
      }
      await _run(ws.close(discard: discard).then((_) => DocDone(ws.status)));
      return;
    }
    final session = ws.officeSessionId;
    // The editor's own unsaved state, not a stale copy of it; no answer means nothing is closed.
    if (session <= 0 || !await ws.adoptOffice(session)) return;
    if (!mounted || ws.officeSessionId != session) return;
    var discard = false;
    if (ws.officeModified) {
      final name = ws.source?.name ?? 'This document';
      if (formats.isNotEmpty &&
          await _confirm('$name has edits that are not saved. Save a copy first?', 'Save a copy') == true) {
        if (mounted && ws.officeSessionId == session) await _saveCopy(formats.first);
        return;
      }
      if (!mounted || ws.officeSessionId != session) return;
      if (await _confirm('Close $name and discard the unsaved edits?', 'Discard') != true) return;
      if (!mounted || ws.officeSessionId != session) return;
      discard = true;
    }
    await _run(ws.close(discard: discard).then((_) => DocDone(ws.status)));
  }

  Future<void> _discardUnsaved(HaleyDocumentWorkspace ws) async {
    final source = ws.source;
    final name = source?.name ?? 'this document';
    if (await _confirm('Discard $name? The text that is not saved is lost.', 'Discard') != true) return;
    if (!mounted || !identical(ws.source, source)) return;
    await _run(ws.close(discard: true).then((_) => DocDone(ws.status)));
  }

  void _end() {
    _answer.clear();
    _savedFor = null;
    // A live Office document is only hidden (the editor hides it while locked); its draft stays.
    if (_ws.isOffice) return;
    unawaited(_ws.close(discard: true));
  }

  void _revealChart() {
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted || _ws.step is! ChartReady) return;
      final ctx = _chartKey.currentContext;
      final motion = HaleyDesign.motion(context);
      if (ctx != null) {
        unawaited(Scrollable.ensureVisible(ctx, duration: motion));
      } else if (_scroll.hasClients && motion == Duration.zero) {
        _scroll.jumpTo(_scroll.position.minScrollExtent);
      } else if (_scroll.hasClients) {
        // A lazy ListView has not built the result yet. Its section is first,
        // so returning to the start reveals it even on a small screen.
        unawaited(_scroll.animateTo(
          _scroll.position.minScrollExtent,
          duration: motion,
          curve: Curves.easeOut,
        ));
      }
    });
  }

  Future<void> _loadFolder() async {
    final generation = ++_folderGeneration;
    if (mounted && _folderState != 'loading') {
      setState(() {
        _folderState = 'loading';
        _folderDocs = const [];
        _folderOpenKeys = const {};
        _folderRenameReceipts = const {};
        _moreFolderDocs = false;
      });
    }
    final listing = await _ws.documentFolderListing();
    if (!mounted || generation != _folderGeneration) return;
    setState(() {
      _folderDocs = listing.names;
      _folderOpenKeys = listing.openKeys;
      _folderRenameReceipts = listing.renameReceipts;
      _folderState = listing.status;
      _moreFolderDocs = listing.more;
    });
  }

  String get _folderMessage => switch (_folderState) {
    'loading' => 'Checking folder access…',
    'FOLDER_REQUIRED' || 'REVOKED' =>
      'Haley does not have access to a folder. Choose or reapprove one in Permissions.',
    'LOCKED' => 'Unlock the phone to check the approved folder.',
    'BUSY' => 'The folder is still being checked. Try again in a moment.',
    _ => 'Haley could not read the approved folder. Check again.',
  };

  Future<void> _loadSaved() async {
    List<SavedChart> items;
    try {
      items = await _store.list();
    } on Exception {
      items = const [];
    }
    if (mounted) setState(() => _saved = items);
  }

  Future<void> _clarify() async {
    final text = _answer.text.trim();
    if (text.isEmpty || _ws.busy) return;
    _answer.clear();
    _savedFor = null;
    final correction = await _ws.voiceCorrection(text);
    if (correction == null) await _ws.answer(text);
  }

  Future<void> _draft({bool chartAttachment = false}) async {
    final ref = _ws.capture;
    final chart = chartAttachment ? _ws.chart : null;
    if (ref == null || _ws.busy || _ws.isTextSource ||
        (chartAttachment && chart == null)) return;
    final suggested = chart == null ? null : await _ws.takeChartEmailSuggestion(chart);
    if (!mounted || _ws.capture != ref ||
        (chartAttachment && !identical(_ws.chart, chart))) return;
    // An exact spoken recipient appears only in Android's secure review.
    // Without one, keep the existing manual entry flow.
    final address = suggested ?? await _showWorkspaceDialog<String>(
      context: context,
      builder: (_) => const _HaleyRecipientPrompt(),
    );
    if (!mounted || address == null || _ws.capture != ref ||
        (chartAttachment && !identical(_ws.chart, chart))) return;
    setState(() => _drafting = true);
    // Same workspace call as the voice request; Android's dialog is the yes.
    final outcome = await _ws.reviewDraft(
      address,
      stillActive: () => mounted && (!chartAttachment || identical(_ws.chart, chart)),
      owner: true,
      chartAttachment: chartAttachment,
    );
    if (!mounted) return;
    setState(() {
      _drafting = false;
      _note = outcome.spoken;
    });
  }

  Future<void> _keep() async {
    final ref = _ws.capture;
    final outcome = await _ws.saveToHaley();
    if (outcome is DocDone && ref != null) _savedFor = ref.sha256;
    await _loadSaved();
  }

  /// On-screen save: the dialog is the read-back and the tap is the yes.
  Future<void> _saveCopy(String format) async {
    if (!_typingTaken()) return;
    final ready = await _ws.prepareNewSave(format, owner: true);
    if (!mounted) return;
    if (ready is! DocConfirm) {
      setState(() => _note = ready.spoken);
      _tell(ready.spoken);
      return;
    }
    final ok = await _confirm(ready.spoken, 'Save copy');
    if (ok == true) {
      final done = await _ws.confirm(ready.token, ConfirmationSource.onScreenTap);
      if (mounted) {
        setState(() => _note = done.spoken);
        _tell(done.spoken);
      }
      await _loadFolder();
    }
  }

  /// The status line can be scrolled out of sight under the editor, so a save's
  /// outcome (or why it was refused) is also shown where the owner is looking.
  void _tell(String said) {
    if (!mounted || said.isEmpty) return;
    ScaffoldMessenger.maybeOf(context)?.showSnackBar(SnackBar(content: Text(said)));
  }

  /// Manual route for "translate this document": pick a language, then
  /// review the result and save it as a PDF. Source language is English.
  Future<void> _translate() async {
    final names = [
      for (final e in HaleyTranslation.languages.entries)
        if (e.value != 'en') e.key,
    ]..sort();
    final picked = await _showWorkspaceDialog<String>(
      context: context,
      builder: (ctx) => SimpleDialog(
        title: const Text('Translate the text from English to'),
        children: [
          for (final n in names)
            SimpleDialogOption(
              onPressed: () => Navigator.of(ctx).pop(n),
              child: Text(n[0].toUpperCase() + n.substring(1)),
            ),
        ],
      ),
    );
    if (picked == null || !mounted) return;
    _textFocus.unfocus();
    if (_textReady && _text.text != _ws.text) {
      final applied = _ws.editText(_text.text, owner: true);
      if (applied is! DocDone) {
        setState(() => _note = applied.spoken);
        return;
      }
    }
    await _run(
      _ws.translateText(HaleyTranslation.languages[picked]!, owner: true),
    );
  }

  Future<void> _rename(String name) async {
    final receipt = _folderRenameReceipts[name];
    final generation = _folderGeneration;
    if (receipt == null) return;
    final controller = TextEditingController(text: name);
    final to = await _showWorkspaceDialog<String>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('Rename file'),
        content: TextField(
          controller: controller,
          maxLength: 120,
          decoration: const InputDecoration(labelText: 'New name'),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.of(ctx).pop(),
            child: const Text('Cancel'),
          ),
          FilledButton(
            onPressed: () => Navigator.of(ctx).pop(controller.text.trim()),
            child: const Text('Rename'),
          ),
        ],
      ),
    );
    controller.dispose();
    if (!mounted || to == null || to.isEmpty || to == name) return;
    if (generation != _folderGeneration) {
      setState(() => _note = 'The folder changed. Select the file again.');
      return;
    }
    final ready = _ws.prepareRename(name, to, receipt: receipt, owner: true);
    if (ready is DocConfirm) {
      final outcome = await _ws.confirm(ready.token, ConfirmationSource.onScreenTap);
      if (!mounted) return;
      setState(() => _note = outcome.spoken);
      await _loadFolder();
    } else {
      setState(() => _note = ready.spoken);
    }
  }

  bool _officeDialogPending = false;

  Future<T?> _showWorkspaceDialog<T>({
    required BuildContext context,
    required WidgetBuilder builder,
  }) async {
    if (!_ws.isOffice) {
      return showDialog<T>(context: context, builder: builder);
    }
    if (_officeDialogPending) return null;
    final navigator = Navigator.of(context, rootNavigator: true);
    final themes = InheritedTheme.capture(
      from: context, to: navigator.context,
    );
    final route = DialogRoute<T>(context: context, builder: builder, themes: themes);
    _officeDialogPending = true;
    try {
      // Do not push a same-window dialog until native Office input is disabled.
      try {
        await _OfficeSurface._channel.invokeMethod<void>(
          'setSurfaceDialogBlocked', {'blocked': true},
        );
      } on PlatformException {
        if (mounted) setState(() => _note = 'The editor could not be paused for confirmation.');
        return null;
      } on MissingPluginException {
        return null;
      }
      await WidgetsBinding.instance.endOfFrame;
      if (!mounted || !navigator.mounted) return null;
      final result = await navigator.push<T>(route);
      // The push result arrives before the exit fade and barrier are removed.
      await route.completed;
      return result;
    } finally {
      _officeDialogPending = false;
      try {
        await _OfficeSurface._channel.invokeMethod<void>(
          'setSurfaceDialogBlocked', {'blocked': false},
        );
      } on PlatformException {
        // A failed restore never grants input to an unconfirmed dialog.
      } on MissingPluginException {
        // The editor may have been torn down in the meantime.
      }
    }
  }

  Future<bool?> _confirm(String message, String action) => _showWorkspaceDialog<bool>(
    context: context,
    builder: (ctx) => AlertDialog(
      content: Text(message),
      actions: [
        TextButton(
          onPressed: () => Navigator.of(ctx).pop(false),
          child: const Text('Cancel'),
        ),
        FilledButton(
          onPressed: () => Navigator.of(ctx).pop(true),
          child: Text(action),
        ),
      ],
    ),
  );

  Future<void> _editCell(int row, int col, String current) async {
    final controller = TextEditingController(text: current);
    final value = await _showWorkspaceDialog<String>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: Text(row == 0 ? 'Edit heading' : 'Edit cell'),
        content: TextField(
          controller: controller,
          autofocus: true,
          maxLength: ChartDataBuilder.maxCell,
        ),
        actions: [
          if (row > 0)
            TextButton(
              onPressed: () => Navigator.of(ctx).pop('\u0000remove'),
              child: const Text('Remove row'),
            ),
          TextButton(
            onPressed: () => Navigator.of(ctx).pop(),
            child: const Text('Cancel'),
          ),
          FilledButton(
            onPressed: () => Navigator.of(ctx).pop(controller.text),
            child: const Text('Apply'),
          ),
        ],
      ),
    );
    controller.dispose();
    if (value == null) return;
    _savedFor = null;
    if (value == '\u0000remove') {
      await _ws.removeRow(row, owner: true);
    } else {
      await _ws.editCell(row, col, value, owner: true);
    }
  }

  void _showSaved() {
    final ctx = _savedKey.currentContext;
    if (ctx != null) {
      unawaited(Scrollable.ensureVisible(ctx, duration: HaleyDesign.motion(context)));
    }
    setState(
      () => _note = _saved.isEmpty
          ? 'No saved charts yet.'
          : 'You have ${_saved.length} saved chart${_saved.length == 1 ? '' : 's'}.',
    );
  }

  Future<void> _open(SavedChart item) async {
    final removed = await Navigator.of(context).push<bool>(
      MaterialPageRoute(
        builder: (_) => _SavedChartView(item: item, store: _store),
      ),
    );
    if (removed == true) await _loadSaved();
  }

  Future<void> _delete(SavedChart item) async {
    if (await _confirmDelete(context, item) != true) return;
    await _store.delete(item.id);
    await _loadSaved();
  }

  /// The live Office editor: the same document Haley edits by voice. Touching it
  /// hands control to the owner (Haley pauses until "resume").
  Widget _officeEditor(
    BuildContext context,
    HaleyDocumentWorkspace ws,
    List<String> formats,
    bool busy,
  ) {
    final theme = Theme.of(context);
    final page = ws.officePage, pages = ws.officePages;
    return GlassCard(
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Row(
            children: [
              Expanded(
                child: Text(
                  ws.source?.name ?? 'Document',
                  style: theme.textTheme.titleMedium,
                  overflow: TextOverflow.ellipsis,
                ),
              ),
              if (page != null && pages != null) Text('Page $page of $pages'),
              if (ws.officeModified)
                const Padding(
                  padding: EdgeInsets.only(left: 8),
                  child: Icon(
                    Icons.circle,
                    size: 10,
                    semanticLabel: 'Unsaved changes',
                  ),
                ),
              // Paused state is also visible beside the editor itself, so
              // a screenshot of the sheet can distinguish "event not
              // delivered" from "banner off-screen" (seq652 retest).
              if (ws.takenOver)
                const Padding(
                  padding: EdgeInsets.only(left: 8),
                  child: Chip(
                    label: Text('Paused'),
                    visualDensity: VisualDensity.compact,
                  ),
                ),
            ],
          ),
          const SizedBox(height: 8),
          ClipRRect(
            key: _officeKey,
            borderRadius: BorderRadius.circular(HaleyDesign.radius),
            child: SizedBox(
              height: _officeHeight(context),
              child: const _OfficeSurface(),
            ),
          ),
          const SizedBox(height: 8),
          Wrap(
            spacing: 8,
            runSpacing: 8,
            children: [
              // 32-bit slides are view only: no Undo or Redo, and only the copies that work.
              if (!ws.officeViewOnly) ...[
                OutlinedButton.icon(
                  onPressed: busy ? null : () => _run(ws.officeUndo()),
                  icon: const Icon(Icons.undo),
                  label: const Text('Undo'),
                ),
                OutlinedButton.icon(
                  onPressed: busy ? null : () => _run(ws.officeRedo()),
                  icon: const Icon(Icons.redo),
                  label: const Text('Redo'),
                ),
              ],
              if (!ws.officeViewOnly)
                OutlinedButton.icon(
                  onPressed: busy ? null : () => _officeFind(ws),
                  icon: const Icon(Icons.search),
                  label: const Text('Find'),
                ),
              for (final f in formats)
                FilledButton.tonalIcon(
                  onPressed: busy ? null : () => _saveCopy(f),
                  icon: const Icon(Icons.save_alt),
                  label: Text('Save copy .$f'),
                ),
              TextButton.icon(
                onPressed: busy ? null : () => _closeOffice(ws, formats),
                icon: const Icon(Icons.close),
                label: const Text('Close'),
              ),
            ],
          ),
        ],
      ),
    );
  }

  Future<void> _officeFind(HaleyDocumentWorkspace ws) async {
    final controller = TextEditingController();
    final query = await _showWorkspaceDialog<String>(
      context: context,
      builder: (c) => AlertDialog(
        title: const Text('Find in document'),
        content: TextField(controller: controller, autofocus: true),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(c),
            child: const Text('Cancel'),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(c, controller.text),
            child: const Text('Find'),
          ),
        ],
      ),
    );
    controller.dispose();
    if (query != null && query.trim().isNotEmpty) {
      await _run(ws.officeFind(query.trim()));
    }
  }

  Widget _tableEditor(ThemeData theme) {
    final rows = _ws.table;
    final cols = rows.isEmpty ? 0 : rows.first.length;
    return GlassCard(
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Text('Review table', style: theme.textTheme.titleMedium),
          Text(
            'Tap a cell to edit it. Edits are listed on the chart.',
            style: theme.textTheme.bodySmall,
          ),
          const SizedBox(height: 8),
          SingleChildScrollView(
            scrollDirection: Axis.horizontal,
            child: Table(
              defaultColumnWidth: const IntrinsicColumnWidth(),
              border: TableBorder.all(color: theme.dividerColor),
              children: [
                for (var r = 0; r < rows.length; r++)
                  TableRow(
                    children: [
                      for (var c = 0; c < cols; c++)
                        InkWell(
                          onTap: _ws.busy
                              ? null
                              : () => _editCell(
                                  r,
                                  c,
                                  c < rows[r].length ? rows[r][c] : '',
                                ),
                          // A cell is a button: big enough for a finger, and an empty one still has a name.
                          child: Container(
                            constraints: const BoxConstraints(minWidth: HaleyDesign.touch, minHeight: HaleyDesign.touch),
                            alignment: Alignment.centerLeft,
                            padding: const EdgeInsets.symmetric(
                              horizontal: 8,
                              vertical: 6,
                            ),
                            child: Text(
                              c < rows[r].length ? rows[r][c] : '',
                              semanticsLabel: c < rows[r].length && rows[r][c].isNotEmpty ? null : 'Empty cell',
                              style: r == 0
                                  ? const TextStyle(fontWeight: FontWeight.w600)
                                  : null,
                            ),
                          ),
                        ),
                    ],
                  ),
              ],
            ),
          ),
        ],
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final ws = _ws;
    final busy = ws.busy || _drafting;
    final ref = ws.capture;
    final step = ws.step;
    final source = ws.source;
    final theme = Theme.of(context);
    final formats = ws.saveFormats;
    return Scaffold(
      appBar: AppBar(title: const Text('Document chart')),
      body: ListView(
        key: const Key('document-scroll'),
        controller: _scroll,
        padding: const EdgeInsets.all(16),
        children: [
          if (ws.takenOver)
            GlassCard(
              child: Row(
                children: [
                  const Expanded(
                    child: Text('You have control. Haley is paused.'),
                  ),
                  TextButton(
                    onPressed: () async {
                      await ws.resume();
                      if (mounted) setState(() {});
                    },
                    child: const Text('Resume Haley'),
                  ),
                ],
              ),
            ),
          if (step is ChartReady && ref != null) ...[
            KeyedSubtree(
              key: _chartKey,
              child: ChartPreview(
                data: step.data,
                currentCapture: ref,
                embedded: true,
              ),
            ),
            FilledButton.tonalIcon(
              onPressed: busy || _savedFor == ref.sha256 ? null : _keep,
              icon: const Icon(Icons.save_outlined),
              label: Text(
                _savedFor == ref.sha256 ? 'Chart saved' : 'Save chart',
              ),
            ),
          ],
          if (ws.isOffice) ...[
            _officeEditor(context, ws, formats, busy),
            const SizedBox(height: 12),
          ],
          GlassCard(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                const Text(
                  'Take a photo or open an image, PDF, CSV or text file. '
                  'Haley reads it on this device. Nothing is shared unless '
                  'you review and choose to save, share or email it.',
                ),
                const SizedBox(height: 12),
                FilledButton.icon(
                  onPressed: busy ? null : () => _run(ws.open(camera: true)),
                  icon: const Icon(Icons.camera_alt_outlined),
                  label: Text(
                    ref == null ? 'Open document camera' : 'Retake photo',
                  ),
                ),
                const SizedBox(height: 8),
                OutlinedButton.icon(
                  onPressed: busy ? null : () => _run(ws.open(pick: true)),
                  icon: const Icon(Icons.file_open_outlined),
                  label: const Text('Open image or PDF'),
                ),
              ],
            ),
          ),
          if (_folderState == 'OK' || (ref == null && source == null)) ...[
            const SizedBox(height: 12),
            GlassCard(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  Text(
                    'From your Haley folder',
                    style: theme.textTheme.titleMedium,
                  ),
                  if (_folderState != 'OK') ...[
                    Text(_folderMessage),
                    if (_folderState != 'loading')
                      TextButton(onPressed: _loadFolder, child: const Text('Check folder again')),
                  ],
                  if (_moreFolderDocs)
                    const Text('This is a partial listing. Use Open image or PDF to pick another file.'),
                  if (_folderState == 'OK' && _folderDocs.isEmpty && !_moreFolderDocs)
                    const Padding(
                      padding: EdgeInsets.only(top: 8),
                      child: Text('No documents in that folder.'),
                    ),
                  for (final name in _folderDocs)
                    Material(
                      type: MaterialType.transparency,
                      child: ListTile(
                        contentPadding: EdgeInsets.zero,
                        leading: Icon(
                          name.toLowerCase().endsWith('.pdf')
                              ? Icons.picture_as_pdf_outlined
                              : name.toLowerCase().endsWith('.csv') ||
                                    name.toLowerCase().endsWith('.txt')
                              ? Icons.description_outlined
                              : Icons.image_outlined,
                        ),
                        title: Text(name),
                        enabled: !busy,
                        onTap: () => _run(ws.openListed(name, _folderOpenKeys[name])),
                        trailing: IconButton(
                          tooltip: 'Rename $name',
                          onPressed: busy || !_folderRenameReceipts.containsKey(name)
                              ? null : () => _rename(name),
                          icon: const Icon(Icons.drive_file_rename_outline),
                        ),
                      ),
                    ),
                ],
              ),
            ),
          ],
          const SizedBox(height: 12),
          if (ref != null && source != null)
            GlassCard(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  Wrap(
                    spacing: 8,
                    runSpacing: 6,
                    children: [
                      GlassPill(
                        icon: Icon(
                          source.kind == 'pdf'
                              ? Icons.picture_as_pdf_outlined
                              : source.kind == 'text'
                              ? Icons.description_outlined
                              : Icons.image_outlined,
                          size: 14,
                        ),
                        label: source.name,
                      ),
                      if (source.kind == 'pdf')
                        GlassPill(
                          label: 'Page ${source.page + 1} of ${source.pages}',
                        ),
                    ],
                  ),
                  if (source.kind == 'pdf' && source.pages > 1)
                    Row(
                      mainAxisAlignment: MainAxisAlignment.spaceBetween,
                      children: [
                        IconButton(
                          tooltip: 'Previous page',
                          onPressed: busy || source.page == 0
                              ? null
                              : () => _run(ws.open(page: source.page - 1)),
                          icon: const Icon(Icons.chevron_left),
                        ),
                        Text('Page ${source.page + 1}'),
                        IconButton(
                          tooltip: 'Next page',
                          onPressed: busy || source.page + 1 >= source.pages
                              ? null
                              : () => _run(ws.open(page: source.page + 1)),
                          icon: const Icon(Icons.chevron_right),
                        ),
                      ],
                    ),
                  const SizedBox(height: 8),
                  if (!ws.isTextSource)
                    OutlinedButton(
                      onPressed: busy ? null : () => _run(ws.read()),
                      child: const Text('Read table offline'),
                    ),
                  if (ws.chart != null && !ws.isTextSource)
                    OutlinedButton(
                      onPressed: busy ? null : () => _draft(chartAttachment: true),
                      child: const Text('Prepare email with chart'),
                    ),
                  if (!ws.isTextSource)
                    OutlinedButton(
                      onPressed: busy ? null : () => _draft(),
                      child: const Text('Prepare email with original photo'),
                    ),
                ],
              ),
            ),
          if (busy) const LinearProgressIndicator(),
          Padding(
            padding: const EdgeInsets.symmetric(vertical: 8),
            child: Semantics(liveRegion: true, child: Text(_note ?? ws.status)),
          ),
          if (step is ChartAsk || step is ChartReady)
            GlassCard(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  TextField(
                    controller: _answer,
                    enabled: !busy,
                    maxLength: 180,
                    decoration: const InputDecoration(
                      labelText: 'Clarify or correct',
                    ),
                    onSubmitted: (_) => unawaited(_clarify()),
                  ),
                  OutlinedButton(
                    onPressed: busy ? null : _clarify,
                    child: const Text('Apply answer'),
                  ),
                ],
              ),
            ),
          if (ws.hasTable) ...[const SizedBox(height: 8), _tableEditor(theme)],
          if (ws.text != null && ref != null) ...[
            const SizedBox(height: 8),
            GlassCard(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  Text('Text', style: theme.textTheme.titleMedium),
                  TextField(
                    controller: _text,
                    focusNode: _textFocus,
                    // Every keystroke is the workspace's draft at once (in memory, never saved
                    // unasked): Save, Share, PDF, Read, open, close, Back and voice all see what is
                    // in the box, and a notification never puts old text back (Motorola, Dec 29).
                    onChanged: _typed,
                    inputFormatters: [LengthLimitingTextInputFormatter(HaleyDocumentWorkspace.maxText)],
                    minLines: 3,
                    maxLines: 12,
                    enabled: !busy,
                  ),
                  Wrap(
                    spacing: 4,
                    children: [
                      TextButton(
                        onPressed: busy || !_textReady
                            ? null
                            : () {
                                final applied = ws.editText(_text.text, owner: true);
                                if (applied is! DocDone) setState(() => _note = applied.spoken);
                              },
                        child: const Text('Apply text edits'),
                      ),
                      TextButton(
                        onPressed: () =>
                            Clipboard.setData(ClipboardData(text: _text.text)),
                        child: const Text('Copy text'),
                      ),
                      TextButton(
                        onPressed: busy ? null : _translate,
                        child: const Text('Translate'),
                      ),
                      if (ws.canRestoreTranslation)
                        TextButton(
                          onPressed: busy
                              ? null
                              : () => _run(
                                  Future.value(
                                    ws.restoreUntranslated(owner: true),
                                  ),
                                ),
                          child: const Text('Undo translation'),
                        ),
                    ],
                  ),
                ],
              ),
            ),
          ],
          if (formats.isNotEmpty) ...[
            const SizedBox(height: 8),
            Wrap(
              spacing: 8,
              runSpacing: 4,
              children: [
                for (final f in formats) ...[
                  OutlinedButton.icon(
                    onPressed: busy ? null : () => _saveCopy(f),
                    icon: const Icon(Icons.folder_outlined),
                    label: Text(switch (f) {
                      'png' => 'Save picture to Haley folder',
                      'csv' => 'Save edited table',
                      'pdf' => 'Save as PDF',
                      _ => 'Save edited text',
                    }),
                  ),
                  if (f != 'pdf') TextButton.icon(
                    onPressed: busy ? null : () { if (_typingTaken()) _run(ws.share(f)); },
                    icon: const Icon(Icons.share_outlined),
                    label: Text('Share ${f.toUpperCase()}'),
                  ),
                ],
              ],
            ),
          ],
          if (ref != null && !ws.unsavedWork)
            TextButton(
              onPressed: ws.phase == DocPhase.opening ? null : _end,
              child: const Text('End and discard temporary photo'),
            ),
          // The way out the unsaved-work guard names, for every unsaved document: only on the
          // owner's tap, after a yes (the photo button above never discards unsaved edits unasked).
          if (ws.unsavedWork)
            TextButton(
              onPressed: busy ? null : () => _discardUnsaved(ws),
              child: const Text('Discard'),
            ),
          const SizedBox(height: 12),
          GlassCard(
            key: _savedKey,
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                Text('Saved charts', style: theme.textTheme.titleMedium),
                const SizedBox(height: 4),
                Text(
                  'Kept only in Haley\'s private storage on this device.',
                  style: theme.textTheme.bodySmall,
                ),
                if (_saved.isEmpty)
                  const Padding(
                    padding: EdgeInsets.only(top: 8),
                    child: Text('No saved charts yet.'),
                  ),
                for (final item in _saved)
                  Material(
                    type: MaterialType.transparency,
                    child: ListTile(
                      contentPadding: EdgeInsets.zero,
                      leading: const Icon(Icons.bar_chart),
                      key: ValueKey('saved-chart-${item.id}'),
                      title: Text(item.data.title),
                      subtitle: Text(item.source.describe),
                      onTap: () => _open(item),
                      trailing: IconButton(
                        tooltip: 'Delete ${item.data.title}',
                        onPressed: () => _delete(item),
                        icon: const Icon(Icons.delete_outline),
                      ),
                    ),
                  ),
              ],
            ),
          ),
        ],
      ),
    );
  }
}

/// Saves a saved chart's picture through Haley's existing export writer.
/// Asks first every time; returns what to tell the owner, or null if they
/// cancelled. The picture is rendered only while [capture] still matches.
Future<String?> exportChartPicture(
  BuildContext context,
  ChartData data,
  CaptureRef capture,
) async {
  if (!data.matchesCapture(capture)) return 'The chart changed, so no picture was saved.';
  final grant = await HaleyDocumentWorkspace.instance.chartExportFolder();
  if (!context.mounted) return null;
  if (grant.tree == null || grant.generation == null) return grant.failure;
  final ok = await showDialog<bool>(
    context: context,
    builder: (ctx) => AlertDialog(
      title: const Text('Save chart picture?'),
      content: Text(
        '"${data.title}" will be saved as a picture in the folder you '
        'approved for Haley.',
      ),
      actions: [
        TextButton(
          onPressed: () => Navigator.of(ctx).pop(false),
          child: const Text('Cancel'),
        ),
        FilledButton(
          onPressed: () => Navigator.of(ctx).pop(true),
          child: const Text('Save picture'),
        ),
      ],
    ),
  );
  if (ok != true || !context.mounted) return null;
  final png = await renderChartPng(data, capture);
  if (!context.mounted) return null;
  if (png == null) return 'The chart changed, so no picture was saved.';
  Object? raw;
  try {
    raw = await HaleyDocumentScreen.channel
        .invokeMethod<Object?>('exportFile', {
          'bytes': png,
          'name': data.title.isEmpty ? 'Haley chart' : data.title,
          'format': 'png',
          'expectTree': grant.tree,
          'expectGeneration': grant.generation,
        });
  } on MissingPluginException {
    raw = null;
  } on PlatformException {
    raw = null;
  }
  final status = raw is Map ? raw['status'] : null;
  return switch (status) {
    'OK' => 'Saved the chart picture to your Haley folder.',
    'FOLDER_REQUIRED' ||
    'REVOKED' ||
    'NO_WRITE_SCOPE' => 'Choose a folder for Haley in Permissions first.',
    'FOLDER_CHANGED' => 'The approved folder changed after review. No picture was saved.',
    'LOCKED' || 'NOT_READY' => 'Unlock the phone to save.',
    _ => 'The chart picture was not saved.',
  };
}

Future<bool?> _confirmDelete(BuildContext context, SavedChart item) =>
    showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('Delete saved chart?'),
        content: Text('"${item.data.title}" will be removed from this device.'),
        actions: [
          TextButton(
            onPressed: () => Navigator.of(ctx).pop(false),
            child: const Text('Keep'),
          ),
          FilledButton(
            onPressed: () => Navigator.of(ctx).pop(true),
            child: const Text('Delete'),
          ),
        ],
      ),
    );

/// A saved chart reopened from private storage. It shows the reviewed
/// values exactly as saved; the source photo is not kept.
class _SavedChartView extends StatelessWidget {
  const _SavedChartView({required this.item, required this.store});
  final SavedChart item;
  final HaleyArtifactStore store;

  @override
  Widget build(BuildContext context) => Scaffold(
    appBar: AppBar(
      title: Text(item.data.title),
      actions: [
        IconButton(
          tooltip: 'Delete saved chart',
          icon: const Icon(Icons.delete_outline),
          onPressed: () async {
            final nav = Navigator.of(context);
            if (await _confirmDelete(context, item) != true) return;
            await store.delete(item.id);
            nav.pop(true);
          },
        ),
      ],
    ),
    body: ListView(
      padding: const EdgeInsets.all(16),
      children: [
        GlassPill(label: item.source.describe),
        const SizedBox(height: 8),
        Builder(
          builder: (context) => OutlinedButton.icon(
            onPressed: () async {
              final messenger = ScaffoldMessenger.of(context);
              final message = await exportChartPicture(
                context,
                item.data,
                item.data.capture,
              );
              if (message != null) {
                messenger.showSnackBar(SnackBar(content: Text(message)));
              }
            },
            icon: const Icon(Icons.image_outlined),
            label: const Text('Save picture to Haley folder'),
          ),
        ),
        const SizedBox(height: 8),
        ChartPreview(
          data: item.data,
          currentCapture: item.data.capture,
          embedded: true,
        ),
      ],
    ),
  );
}

class _HaleyRecipientPrompt extends StatefulWidget {
  const _HaleyRecipientPrompt();

  @override
  State<_HaleyRecipientPrompt> createState() => _HaleyRecipientPromptState();
}

class _HaleyRecipientPromptState extends State<_HaleyRecipientPrompt> {
  final _recipient = TextEditingController();

  @override
  void dispose() {
    _recipient.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return AlertDialog(
      title: const Text('Prepare document email'),
      content: TextField(
        controller: _recipient,
        keyboardType: TextInputType.emailAddress,
        autocorrect: false,
        enableSuggestions: false,
        maxLength: 254,
        decoration: const InputDecoration(labelText: 'One recipient email'),
      ),
      actions: [
        TextButton(
          onPressed: () => Navigator.of(context).pop(),
          child: const Text('Cancel'),
        ),
        FilledButton(
          onPressed: () {
            final value = _recipient.text.trim();
            if (value.isNotEmpty) {
              FocusScope.of(context).unfocus();
              Navigator.of(context).pop(value);
            }
          },
          child: const Text('Continue to review'),
        ),
      ],
    );
  }
}

/// Hosts the native editor surface (hybrid composition, so the engine's SurfaceView
/// and its touch input work as in a native app).
class _OfficeSurface extends StatefulWidget {
  const _OfficeSurface();
  static const viewType = 'haley/office_view';
  static const _channel = MethodChannel('haley/office');

  @override
  State<_OfficeSurface> createState() => _OfficeSurfaceState();
}

class _OfficeSurfaceState extends State<_OfficeSurface> {
  ModalRoute<dynamic>? _route;
  bool _engaged = true;

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    final route = ModalRoute.of(context);
    if (route != _route) {
      _route?.secondaryAnimation?.removeListener(_onCoverChanged);
      _route = route;
      _route?.secondaryAnimation?.addListener(_onCoverChanged);
    }
    // Same-route dependency changes reevaluate too (seq695).
    _onCoverChanged();
  }

  /// Modal gate (seq684/695): Flutter dialogs render in this same window,
  /// and the elevated remote surface would otherwise cover them and keep
  /// taking touches. While any route covers this page (dialog, sheet, or
  /// another page) the surface is hidden natively; it stays hidden through
  /// the cover's EXIT FADE too — the route is current again during the
  /// reverse animation, so engagement keys on the secondary animation
  /// being fully dismissed and the route being current.
  /// Confirm, cancel, and barrier-dismiss all end there. INVISIBLE keeps
  /// the surface attached: the same Office session resumes.
  void _onCoverChanged() {
    final animation = _route?.secondaryAnimation;
    final covered = (_route != null && !_route!.isCurrent) || (animation != null &&
        (animation.value > 0 || animation.status == AnimationStatus.forward));
    final want = !covered;
    if (want == _engaged || !mounted) return;
    _engaged = want;
    unawaited(_setEngaged(want));
  }

  Future<void> _setEngaged(bool engaged) async {
    try {
      await _OfficeSurface._channel.invokeMethod<void>(
          'setSurfaceEngaged', {'engaged': engaged});
    } on PlatformException {
      // Older builds have no gate; the surface simply stays visible.
    } on MissingPluginException {
      // Builds without Office keep their ordinary behavior.
    }
  }

  @override
  void dispose() {
    _route?.secondaryAnimation?.removeListener(_onCoverChanged);
    // Leaving the page entirely: never leave a later surface hidden.
    unawaited(_setEngaged(true));
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => PlatformViewLink(
    viewType: _OfficeSurface.viewType,
    surfaceFactory: (context, controller) => AndroidViewSurface(
      controller: controller as AndroidViewController,
      gestureRecognizers: <Factory<OneSequenceGestureRecognizer>>{
        Factory<OneSequenceGestureRecognizer>(EagerGestureRecognizer.new),
      },
      hitTestBehavior: PlatformViewHitTestBehavior.opaque,
    ),
    onCreatePlatformView: (params) =>
        PlatformViewsService.initExpensiveAndroidView(
            id: params.id,
            viewType: _OfficeSurface.viewType,
            layoutDirection: TextDirection.ltr,
            creationParamsCodec: const StandardMessageCodec(),
            onFocus: () => params.onFocusChanged(true),
          )
          ..addOnPlatformViewCreatedListener(params.onPlatformViewCreated)
          ..create(),
  );
}
