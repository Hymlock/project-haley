// Pipeline Studio: Haley's node workflow editor, in Haley's own glass look.
// The canvas is fl_nodes_v2 (pan, pinch zoom, wire, undo, minimap, groups,
// comments, copy/paste); ComfyUI habits carry over: double-tap the canvas to
// search for a node, widgets on the cards, wires colored by type, bypass and
// collapse, a run queue and a history of runs. Results open in Haley's one
// picture viewer. Haley's voice drives this same session (studio_voice.dart).
import '../../theme/app_theme.dart';
import 'dart:async';
import 'dart:convert';

import 'package:fl_nodes_v2/fl_nodes_v2.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:share_plus/share_plus.dart';

import '../../pipeline_studio/studio_nodes.dart';
import '../../pipeline_studio/studio_services.dart';
import '../../pipeline_studio/studio_session.dart';
import '../../pipeline_studio/studio_triggers.dart';
import '../../pipeline_studio/studio_templates.dart';
import '../../widgets/glass_widgets.dart';
import '../../widgets/haley_picture_viewer.dart';
import '../../theme/haley_look.dart';

/// Haley's highlight colour: the classic cyan, or the phone's under "Match my phone's theme".
Color get _cyan => haleyAccent;
const _red = AppTheme.danger;

class PipelineStudioScreen extends StatelessWidget {
  const PipelineStudioScreen({super.key, this.session, this.onCanvasReady});
  final StudioSession? session;
  final VoidCallback? onCanvasReady;

  @override
  Widget build(BuildContext context) => HaleyDark(child: _Studio(session: session, onCanvasReady: onCanvasReady));
}

class _Studio extends StatefulWidget {
  const _Studio({this.session, this.onCanvasReady});
  final StudioSession? session;
  final VoidCallback? onCanvasReady;

  @override
  State<_Studio> createState() => _PipelineStudioScreenState();
}

class _PipelineStudioScreenState extends State<_Studio> {
  late final StudioSession s = widget.session ?? StudioSession.instance;
  final _input = TextEditingController();
  bool _showLog = false;
  late final _settingsChanged = _SettingsListenable(s);
  DateTime _lastTap = DateTime(2000);
  Offset _lastTapAt = Offset.zero;

  ModalRoute<dynamic>? _canvasRoute;

  @override
  void initState() {
    super.initState();
    s.attachCanvas(this, () => mounted && _canvasRoute?.isCurrent == true);
    s.load();
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted) widget.onCanvasReady?.call();
    });
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    _canvasRoute = ModalRoute.of(context);
  }

  @override
  void dispose() {
    s.detachCanvas(this);
    _settingsChanged.dispose();
    _input.dispose();
    super.dispose();
  }

  NodeEditorTheme get _theme {
    final base = NodeEditorTheme.dark(accent: _cyan);
    return base.copyWith(
      background: AppTheme.slate950,
      showGrid: !s.settings.lightCanvas,
      gridLine: AppTheme.slate900,
      gridLineMajor: AppTheme.slate800,
      connectionColor: typeColors[null],
      selectionColor: _cyan,
    );
  }

  /// fl_nodes reports single canvas taps; two close together are ComfyUI's double-click search.
  void _canvasTap(Offset scene) {
    final now = DateTime.now();
    final twice = now.difference(_lastTap) < const Duration(milliseconds: 380) && (scene - _lastTapAt).distance < 40;
    _lastTap = twice ? DateTime(2000) : now;
    _lastTapAt = scene;
    if (twice) _addNode(at: scene);
  }

  @override
  Widget build(BuildContext context) {
    return LiquidGlassScaffold(
      isJarvis: true,
      appBar: AppBar(
        backgroundColor: Colors.transparent,
        title: ListenableBuilder(
          listenable: s,
          builder: (_, _) => Text(s.name, style: const TextStyle(fontWeight: FontWeight.w800, letterSpacing: 0.4)),
        ),
        actions: [
          IconButton(tooltip: 'Undo', icon: Icon(Icons.undo_rounded, color: _cyan), onPressed: () => s.controller.history.undo()),
          IconButton(tooltip: 'Redo', icon: Icon(Icons.redo_rounded, color: _cyan), onPressed: () => s.controller.history.redo()),
          IconButton(tooltip: 'Run history', icon: Icon(Icons.history_rounded, color: _cyan), onPressed: _history),
          IconButton(tooltip: 'Workflows and templates', icon: Icon(Icons.folder_open_rounded, color: _cyan), onPressed: _workflows),
          IconButton(tooltip: 'Studio settings', icon: Icon(Icons.tune_rounded, color: _cyan), onPressed: _settings),
        ],
      ),
      body: Column(
        children: [
          Expanded(
            child: Stack(
              children: [
                LayoutBuilder(builder: (_, box) {
                  s.viewSize = box.biggest;
                  return const SizedBox.shrink();
                }),
                ListenableBuilder(
                  // Only settings changes rebuild the editor itself.
                  listenable: _settingsChanged,
                  builder: (_, _) => Semantics(label: 'Workflow canvas', child: NodeEditor(
                    controller: s.controller,
                    theme: _theme,
                    canvasDragBehavior: CanvasDragBehavior.pan,
                    autofocus: false,
                    minimap: s.settings.minimap && !s.settings.lightCanvas ? const MinimapConfig() : null,
                    connectionAppearance: (c, from, to) => ConnectionAppearance(color: typeColors[from.dataType ?? to.dataType]),
                    onCanvasTap: _canvasTap,
                    contextMenus: NodeEditorMenus(
                      createOnDrop: true,
                      build: (request, defaults) => [
                        ...defaults,
                        if (request.target case NodeMenuNodeTarget(:final node)) ...[
                          NodeMenuEntry(label: 'Run from here', onSelected: () => s.enqueue(input: _input.text, fromNode: node.id)),
                          NodeMenuEntry(label: s.isBypassed(node) ? 'Stop bypassing' : 'Bypass', onSelected: () => s.toggleBypass(node.id)),
                          NodeMenuEntry(label: s.isCollapsed(node) ? 'Expand' : 'Collapse', onSelected: () => s.toggleCollapse(node.id)),
                        ],
                      ],
                    ),
                    portTooltip: (node, port) => port.label ?? port.dataType ?? 'anything',
                    onNodeTap: (node) => _editNode(node.id),
                    nodeBuilder: (context, node, state) => _StudioNodeCard(session: s, node: node, state: state, onEdit: () => _editNode(node.id)),
                  )),
                ),
                Positioned(
                  right: 14,
                  top: 10,
                  child: FloatingActionButton.small(
                    heroTag: 'studio-add',
                    tooltip: 'Add step (or double-tap the canvas)',
                    backgroundColor: _cyan,
                    foregroundColor: AppTheme.slate950,
                    onPressed: _addNode,
                    child: const Icon(Icons.add_rounded),
                  ),
                ),
                Positioned(
                  right: 14,
                  top: 62,
                  child: FloatingActionButton.small(
                    heroTag: 'studio-fit',
                    tooltip: 'Show everything',
                    backgroundColor: _scheme.surfaceContainerHighest,
                    foregroundColor: _cyan,
                    onPressed: s.fit,
                    child: const Icon(Icons.fit_screen_rounded),
                  ),
                ),
              ],
            ),
          ),
          ListenableBuilder(listenable: s, builder: (_, _) => _runPanel()),
        ],
      ),
    );
  }

  ColorScheme get _scheme => Theme.of(context).colorScheme;

  Widget _runPanel() {
    final running = s.running;
    final waiting = s.queue.length;
    final quiet = TextStyle(fontSize: HaleyDesign.small, color: _scheme.onSurfaceVariant);
    return GlassCard(
      margin: const EdgeInsets.fromLTRB(10, 6, 10, 10),
      padding: const EdgeInsets.fromLTRB(12, 10, 12, 10),
      borderColor: _cyan.withValues(alpha: 0.25),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Row(children: [
            Expanded(
              child: TextField(
                controller: _input,
                maxLength: 1200,
                decoration: const InputDecoration(isDense: true, counterText: '', hintText: 'Words for the Start step (optional)', border: InputBorder.none),
              ),
            ),
            if (waiting > 0)
              InkWell(
                onTap: _queueSheet,
                child: Container(
                  constraints: const BoxConstraints(minWidth: HaleyDesign.touch, minHeight: HaleyDesign.touch),
                  alignment: Alignment.center,
                  padding: const EdgeInsets.symmetric(horizontal: 6),
                  child: Text('$waiting queued', style: TextStyle(fontSize: HaleyDesign.small, color: _cyan, fontWeight: FontWeight.w700)),
                ),
              ),
            _pill(Icons.save_outlined, 'Save', running ? null : _saveAs),
          ]),
          // The run buttons keep their own line beside what is happening, each a full finger wide.
          Row(children: [
            Expanded(
              child: Semantics(
                liveRegion: true,
                button: true,
                hint: _showLog ? 'Hides the run log' : 'Shows the run log',
                child: InkWell(
                  onTap: () => setState(() => _showLog = !_showLog),
                  child: ConstrainedBox(
                    constraints: const BoxConstraints(minHeight: HaleyDesign.touch),
                    child: Row(children: [
                      if (running) Padding(padding: const EdgeInsets.only(right: 8), child: SizedBox(width: 12, height: 12, child: CircularProgressIndicator(strokeWidth: 2, color: _cyan))),
                      Expanded(child: Text(s.status, style: quiet)),
                      Icon(_showLog ? Icons.expand_more_rounded : Icons.expand_less_rounded, size: 18, color: _scheme.onSurfaceVariant),
                    ]),
                  ),
                ),
              ),
            ),
            if (!running) ...[
              _pill(Icons.play_arrow_rounded, 'Run', () => s.enqueue(input: _input.text)),
              _pill(Icons.skip_next_rounded, 'Step', () => s.run(input: _input.text, step: true)),
            ] else ...[
              if (s.stepping) _pill(Icons.skip_next_rounded, 'Step', s.stepNext) else _pill(Icons.pause_rounded, 'Pause', s.pause),
              if (s.stepping) _pill(Icons.fast_forward_rounded, 'Continue', s.resume),
              _pill(Icons.queue_rounded, 'Queue', () => s.enqueue(input: _input.text)),
              _pill(Icons.stop_rounded, 'Stop', s.cancel, danger: true),
            ],
          ]),
          if (s.results.isNotEmpty) ...[
            const SizedBox(height: 8),
            SizedBox(height: 112, child: _results(s.results)),
          ],
          if (_showLog && s.log.isNotEmpty)
            Container(
              margin: const EdgeInsets.only(top: 8),
              constraints: const BoxConstraints(maxHeight: 150),
              child: ListView(
                reverse: true,
                children: [for (final l in s.log.reversed) Text(l, style: quiet.copyWith(fontFamily: 'monospace'))],
              ),
            ),
        ],
      ),
    );
  }

  static List<StudioImage> _picsOf(Object? v) => v is StudioImage ? [v] : v is List ? v.whereType<StudioImage>().toList() : const [];

  Widget _results(List<StudioResult> results) {
    final images = [for (final r in results) ..._picsOf(r.value).map((p) => p.bytes)];
    var imageAt = 0;
    final tiles = <Widget>[];
    for (final r in results) {
      final pics = _picsOf(r.value);
      if (pics.isNotEmpty) {
        for (final _ in pics) {
          tiles.add(Padding(padding: const EdgeInsets.only(right: 8), child: HaleyPicture(images: images, index: imageAt++, width: 112)));
        }
        continue;
      }
      final sounds = r.value is StudioAudio ? [r.value as StudioAudio] : r.value is List ? (r.value as List).whereType<StudioAudio>().toList() : const <StudioAudio>[];
      if (sounds.isNotEmpty) {
        for (final a in sounds) {
          tiles.add(_SoundTile(sound: a, onPlay: () => s.play(a)));
        }
        continue;
      }
      tiles.add(Container(
        width: 220,
        margin: const EdgeInsets.only(right: 8),
        padding: const EdgeInsets.all(8),
        decoration: BoxDecoration(color: _scheme.onSurface.withValues(alpha: 0.05), borderRadius: BorderRadius.circular(HaleyDesign.radius), border: Border.all(color: _scheme.outline)),
        child: SingleChildScrollView(
          child: SelectableText('${r.label}\n${r.spoken}', style: const TextStyle(fontSize: HaleyDesign.small)),
        ),
      ));
    }
    return ListView(scrollDirection: Axis.horizontal, children: tiles);
  }

  Widget _pill(IconData icon, String label, VoidCallback? onTap, {bool danger = false}) => Padding(
        padding: const EdgeInsets.only(left: 6),
        child: Tooltip(
          message: label,
          child: Material(
            color: (danger ? _red : _cyan).withValues(alpha: onTap == null ? 0.06 : 0.16),
            shape: const StadiumBorder(),
            child: InkWell(
              customBorder: const StadiumBorder(),
              onTap: onTap,
              child: ConstrainedBox(
                constraints: const BoxConstraints(minWidth: HaleyDesign.touch, minHeight: HaleyDesign.touch),
                child: Padding(
                  padding: const EdgeInsets.symmetric(horizontal: 10),
                  child: Row(mainAxisSize: MainAxisSize.min, mainAxisAlignment: MainAxisAlignment.center, children: [
                    Icon(icon, size: 18, color: danger ? _red : _cyan),
                    // Names beside the icons only where they fit at this text size.
                    if (MediaQuery.sizeOf(context).width > MediaQuery.textScalerOf(context).scale(420)) ...[const SizedBox(width: 4), Text(label, style: const TextStyle(fontSize: HaleyDesign.small))],
                  ]),
                ),
              ),
            ),
          ),
        ),
      );

  /// The node search (ComfyUI's double-click box): type to filter, or browse by category.
  Future<void> _addNode({Offset? at}) async {
    final type = await showModalBottomSheet<String>(
      context: context,
      isScrollControlled: true,
      showDragHandle: true,
      builder: (ctx) => DraggableScrollableSheet(
        expand: false,
        initialChildSize: 0.7,
        maxChildSize: 0.95,
        builder: (_, scroll) => _NodeSearch(scroll: scroll, onPick: (t) => Navigator.pop(ctx, t)),
      ),
    );
    if (type == null || !mounted) return;
    final id = s.addNode(type, at: at);
    if (id == null) {
      _say('The workflow is full.');
      return;
    }
    if (at == null) s.focus(id);
  }

  Future<void> _editNode(String id) async {
    final node = s.controller.graph.nodes[id];
    final spec = node == null ? null : studioSpecs[node.type];
    if (node == null || spec == null) return;
    final texts = {
      for (final f in spec.fields.where((f) => f.kind != StudioFieldKind.choice && f.kind != StudioFieldKind.toggle))
        f.key: TextEditingController(text: '${node.data[f.key] ?? f.defaultValue}')
    };
    final choices = {for (final f in spec.fields.where((f) => f.kind == StudioFieldKind.choice)) f.key: '${node.data[f.key] ?? f.defaultValue}'};
    final toggles = {for (final f in spec.fields.where((f) => f.kind == StudioFieldKind.toggle)) f.key: (node.data[f.key] ?? f.defaultValue) == true};
    final error = s.nodeErrors[id];
    final action = await showModalBottomSheet<String>(
      context: context,
      isScrollControlled: true,
      showDragHandle: true,
      builder: (ctx) => Padding(
        padding: EdgeInsets.fromLTRB(20, 0, 20, MediaQuery.viewInsetsOf(ctx).bottom + 20),
        child: StatefulBuilder(
          builder: (ctx, setSheet) => SingleChildScrollView(
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                Row(children: [
                  Icon(spec.icon, color: categoryColors[spec.category]),
                  const SizedBox(width: 10),
                  Expanded(child: Text('Step ${s.numberOf(id)} · ${spec.label}', style: const TextStyle(fontSize: HaleyDesign.title, fontWeight: FontWeight.w700))),
                ]),
                const SizedBox(height: 6),
                Text(spec.description, style: TextStyle(fontSize: HaleyDesign.small, color: _scheme.onSurfaceVariant)),
                if (error != null) ...[
                  const SizedBox(height: 8),
                  Text('Last run: $error', style: const TextStyle(fontSize: HaleyDesign.small, color: _red)),
                ],
                const SizedBox(height: 12),
                for (final f in spec.fields)
                  Padding(
                    padding: const EdgeInsets.only(bottom: 10),
                    child: switch (f.kind) {
                      StudioFieldKind.choice => DropdownButtonFormField<String>(
                          initialValue: f.options.contains(choices[f.key]) ? choices[f.key] : f.options.first,
                          isExpanded: true,
                          decoration: InputDecoration(labelText: f.label),
                          items: [for (final o in f.options) DropdownMenuItem(value: o, child: Text(o, overflow: TextOverflow.ellipsis))],
                          onChanged: (v) => setSheet(() => choices[f.key] = v ?? f.options.first),
                        ),
                      StudioFieldKind.toggle => SwitchListTile(
                          contentPadding: EdgeInsets.zero,
                          title: Text(f.label),
                          value: toggles[f.key]!,
                          onChanged: (v) => setSheet(() => toggles[f.key] = v),
                        ),
                      _ => TextField(
                          controller: texts[f.key],
                          keyboardType: const {StudioFieldKind.number, StudioFieldKind.slider, StudioFieldKind.seed}.contains(f.kind)
                              ? TextInputType.number
                              : TextInputType.text,
                          maxLines: f.kind == StudioFieldKind.multiline ? 4 : 1,
                          minLines: 1,
                          maxLength: f.key == 'text' || f.key == 'items' ? 20000 : 1200,
                          decoration: InputDecoration(labelText: f.label, counterText: ''),
                        ),
                    },
                  ),
                Wrap(spacing: 8, runSpacing: 8, children: [
                  if (spec.fields.isNotEmpty) FilledButton(onPressed: () => Navigator.pop(ctx, 'save'), child: const Text('Apply')),
                  OutlinedButton(onPressed: () => Navigator.pop(ctx, 'run'), child: const Text('Run from here')),
                  OutlinedButton(onPressed: () => Navigator.pop(ctx, 'bypass'), child: Text(s.isBypassed(node) ? 'Stop bypassing' : 'Bypass')),
                  OutlinedButton(onPressed: () => Navigator.pop(ctx, 'collapse'), child: Text(s.isCollapsed(node) ? 'Expand' : 'Collapse')),
                  OutlinedButton(onPressed: () => Navigator.pop(ctx, 'duplicate'), child: const Text('Duplicate')),
                  TextButton(onPressed: () => Navigator.pop(ctx, 'delete'), child: const Text('Delete', style: TextStyle(color: _red))),
                ]),
              ],
            ),
          ),
        ),
      ),
    );
    if (!mounted) return;
    switch (action) {
      case 'save':
        s.controller.history.beginTransaction();
        for (final f in spec.fields) {
          final value = switch (f.kind) {
            StudioFieldKind.choice => choices[f.key]!,
            StudioFieldKind.toggle => toggles[f.key]! ? 'on' : 'off',
            _ => texts[f.key]!.text,
          };
          final why = s.setField(id, f.key, value);
          if (why != null) _say(why);
        }
        s.controller.history.commitTransaction();
      case 'run':
        s.enqueue(input: _input.text, fromNode: id);
      case 'bypass':
        s.toggleBypass(id);
      case 'collapse':
        s.toggleCollapse(id);
      case 'duplicate':
        s.duplicateNode(id);
      case 'delete':
        s.removeNode(id);
    }
    // The fields are not disposed here: the sheet still draws them while it slides away.
  }

  Future<String?> _askName(String title, String initial, String button) async {
    final ctrl = TextEditingController(text: initial);
    final name = await showDialog<String>(
      context: context,
      builder: (ctx) => AlertDialog(
        scrollable: true,
        title: Text(title),
        content: TextField(controller: ctrl, autofocus: true, maxLength: 60, decoration: const InputDecoration(labelText: 'Name')),
        actions: [
          TextButton(onPressed: () => Navigator.pop(ctx), child: const Text('Cancel')),
          FilledButton(onPressed: () => Navigator.pop(ctx, ctrl.text), child: Text(button)),
        ],
      ),
    );
    // Not disposed here: the dialog still draws its field while it fades out.
    return name;
  }

  Future<void> _saveAs() async {
    final name = await _askName('Save workflow', s.name, 'Save');
    if (name == null) return;
    final said = await s.save(name);
    if (mounted) _say(said);
  }

  Future<void> _workflows() async {
    Widget head(String t) => Padding(
          padding: const EdgeInsets.fromLTRB(20, 14, 20, 4),
          child: Text(t, style: TextStyle(fontSize: HaleyDesign.small, fontWeight: FontWeight.w800, color: _cyan)),
        );
    final pick = await showModalBottomSheet<String>(
      context: context,
      isScrollControlled: true,
      showDragHandle: true,
      builder: (ctx) => DraggableScrollableSheet(
        expand: false,
        initialChildSize: 0.65,
        maxChildSize: 0.95,
        builder: (_, scroll) => ListView(
          controller: scroll,
          children: [
            Wrap(alignment: WrapAlignment.center, spacing: 8, runSpacing: 4, children: [
              ActionChip(avatar: const Icon(Icons.add_rounded, size: 18), label: const Text('New'), onPressed: () => Navigator.pop(ctx, '\u0000new')),
              ActionChip(avatar: const Icon(Icons.copy_all_rounded, size: 18), label: const Text('Duplicate'), onPressed: () => Navigator.pop(ctx, '\u0000dup')),
              ActionChip(avatar: const Icon(Icons.ios_share_rounded, size: 18), label: const Text('Share file'), onPressed: () => Navigator.pop(ctx, '\u0000share')),
              ActionChip(avatar: const Icon(Icons.content_copy_rounded, size: 18), label: const Text('Copy JSON'), onPressed: () => Navigator.pop(ctx, '\u0000copy')),
              ActionChip(avatar: const Icon(Icons.content_paste_go_rounded, size: 18), label: const Text('Import from clipboard'), onPressed: () => Navigator.pop(ctx, '\u0000import')),
              ActionChip(avatar: const Icon(Icons.image_search_rounded, size: 18), label: const Text('Import from a picture'), onPressed: () => Navigator.pop(ctx, '\u0000png')),
            ]),
            head('Saved'),
            for (final n in s.savedNames)
              ListTile(
                leading: const Icon(Icons.account_tree_outlined),
                title: Text(n),
                onTap: () => Navigator.pop(ctx, n),
                trailing: Row(mainAxisSize: MainAxisSize.min, children: [
                  IconButton(tooltip: 'Rename', icon: const Icon(Icons.drive_file_rename_outline, size: 18), onPressed: () => Navigator.pop(ctx, '\u0000ren$n')),
                  IconButton(tooltip: 'Delete', icon: const Icon(Icons.delete_outline, size: 18), onPressed: () => Navigator.pop(ctx, '\u0000del$n')),
                ]),
              ),
            if (s.savedNames.isEmpty) const ListTile(title: Text('No saved workflows yet.')),
            head('Templates'),
            for (final t in studioTemplates)
              ListTile(
                leading: Icon(Icons.auto_awesome_mosaic_outlined, color: _cyan),
                title: Text(t.name),
                subtitle: Text(t.description, style: const TextStyle(fontSize: HaleyDesign.small)),
                onTap: () => Navigator.pop(ctx, '\u0000tpl${t.name}'),
              ),
          ],
        ),
      ),
    );
    if (pick == null || !mounted) return;
    if (pick == '\u0000new') {
      s.newWorkflow(starter: true);
    } else if (pick == '\u0000dup') {
      _say(await s.duplicate());
    } else if (pick == '\u0000copy') {
      await Clipboard.setData(ClipboardData(text: s.exportJson()));
      if (mounted) _say('Copied ${s.name} as JSON.');
    } else if (pick == '\u0000share') {
      final safe = s.name.replaceAll(RegExp(r'[^A-Za-z0-9 _-]'), '').trim();
      try {
        await SharePlus.instance.share(ShareParams(files: [
          XFile.fromData(utf8.encode(s.exportJson()), mimeType: 'application/json', name: '${safe.isEmpty ? 'workflow' : safe}.json'),
        ]));
      } on Exception {
        if (mounted) _say('Android could not open sharing.');
      }
    } else if (pick == '\u0000png') {
      try {
        final pics = await s.services.pickPictures(1);
        if (mounted) _say(s.importPicture(pics.first.bytes));
      } on StudioNodeError catch (e) {
        if (mounted) _say(e.message);
      }
    } else if (pick == '\u0000import') {
      final text = (await Clipboard.getData(Clipboard.kTextPlain))?.text ?? '';
      if (mounted) _say(s.importJson(text));
    } else if (pick.startsWith('\u0000tpl')) {
      final t = findTemplate(pick.substring(4));
      if (t != null) _say(applyTemplate(s, t));
    } else if (pick.startsWith('\u0000ren')) {
      final from = pick.substring(4);
      final to = await _askName('Rename $from', from, 'Rename');
      if (to != null && mounted) _say(await s.renameSaved(from, to));
    } else if (pick.startsWith('\u0000del')) {
      final n = pick.substring(4);
      final ok = await showDialog<bool>(
        context: context,
        builder: (ctx) => AlertDialog(
          scrollable: true,
          title: Text('Delete $n?'),
          actions: [
            TextButton(onPressed: () => Navigator.pop(ctx, false), child: const Text('Keep')),
            FilledButton(onPressed: () => Navigator.pop(ctx, true), child: const Text('Delete')),
          ],
        ),
      );
      if (ok == true) {
        final said = await s.deleteSaved(n);
        if (mounted) _say(said);
      }
    } else {
      _say(s.open(pick));
    }
  }

  Future<void> _queueSheet() async {
    await showModalBottomSheet<void>(
      context: context,
      showDragHandle: true,
      builder: (ctx) => ListenableBuilder(
        listenable: s,
        builder: (_, _) => ListView(shrinkWrap: true, children: [
          if (s.running) ListTile(leading: Icon(Icons.play_circle_outline, color: _cyan), title: Text('Running: ${s.name}')),
          for (var i = 0; i < s.queue.length; i++)
            ListTile(
              leading: Text('${i + 1}', style: TextStyle(color: _cyan, fontWeight: FontWeight.w800)),
              title: Text(s.queue[i].name),
              subtitle: s.queue[i].input.isEmpty ? null : Text(s.queue[i].input, maxLines: 1, overflow: TextOverflow.ellipsis),
              trailing: IconButton(tooltip: 'Remove', icon: const Icon(Icons.close_rounded), onPressed: () => s.removeQueued(i)),
            ),
          if (s.queue.isEmpty) const ListTile(title: Text('Nothing is waiting.')),
          Padding(
            padding: const EdgeInsets.all(12),
            child: Wrap(spacing: 8, children: [
              OutlinedButton(onPressed: s.queue.isEmpty ? null : s.clearQueue, child: const Text('Clear queue')),
              TextButton(onPressed: s.running || s.queue.isNotEmpty ? () => s.clearQueue(andCurrent: true) : null, child: const Text('Stop all', style: TextStyle(color: _red))),
            ]),
          ),
        ]),
      ),
    );
  }

  Future<void> _confirmClearHistory() async {
    final reviewed = s.history.toList();
    if (reviewed.isEmpty) return;
    final approved = await showDialog<bool>(
      context: context,
      builder: (dialog) => AlertDialog(
        scrollable: true,
        title: const Text('Clear Studio run history?'),
        content: Text(
          'Remove ${reviewed.length} recorded runs and their preview copies. '
          'Saved workflows and exported files stay.',
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(dialog, false),
            child: const Text('Keep'),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(dialog, true),
            child: const Text('Clear reviewed runs'),
          ),
        ],
      ),
    );
    if (approved == true && mounted) await s.clearHistory(reviewed);
  }

  Future<void> _history() async {
    final pick = await showModalBottomSheet<int>(
      context: context,
      isScrollControlled: true,
      showDragHandle: true,
      builder: (ctx) => DraggableScrollableSheet(
        expand: false,
        initialChildSize: 0.6,
        maxChildSize: 0.95,
        builder: (_, scroll) => ListenableBuilder(
          listenable: s,
          builder: (_, _) => ListView(controller: scroll, children: [
            if (s.history.isEmpty) const ListTile(title: Text('No runs yet. Every run is kept here, up to 30.')),
            for (var i = 0; i < s.history.length; i++) _historyTile(ctx, i),
            if (s.history.isNotEmpty)
              Padding(
                padding: const EdgeInsets.all(12),
                child: Align(alignment: Alignment.centerLeft, child: TextButton(onPressed: _confirmClearHistory, child: const Text('Clear Studio history'))),
              ),
          ]),
        ),
      ),
    );
    if (pick == null || !mounted) return;
    final said = await s.openHistory(pick);
    if (mounted) _say(said);
  }

  Widget _historyTile(BuildContext ctx, int i) {
    final h = s.history[i];
    final ok = h.status.startsWith('Finished');
    final when = MaterialLocalizations.of(ctx).formatTimeOfDay(TimeOfDay.fromDateTime(h.when));
    final day = MaterialLocalizations.of(ctx).formatShortMonthDay(h.when);
    return ExpansionTile(
      leading: Icon(ok ? Icons.check_circle_outline : Icons.error_outline, color: ok ? AppTheme.success : _red),
      title: Text(h.name),
      subtitle: Text('$day $when · ${h.status}', maxLines: 1, overflow: TextOverflow.ellipsis, style: const TextStyle(fontSize: HaleyDesign.small)),
      onExpansionChanged: (open) async {
        if (open && h.loaded == null && h.pictures.isNotEmpty) {
          await s.historyPictures(i);
          s.refresh();
        }
      },
      children: [
        if (h.results.isNotEmpty || h.pictures.isNotEmpty || h.sounds.isNotEmpty)
          Padding(
            padding: const EdgeInsets.symmetric(horizontal: 12),
            child: SizedBox(
              height: 112,
              child: _results([
                ...h.results.where((r) => !RegExp(r'^(a picture of |a sound: |\d+ pictures$)').hasMatch('${r.value}')),
                if (h.loaded case final pics? when pics.isNotEmpty) StudioResult('', 'Pictures', [for (final b in pics) StudioImage(b, h.name)]),
                for (final a in h.sounds) StudioResult('', 'Sound', a),
              ]),
            ),
          ),
        Align(
          alignment: Alignment.centerRight,
          child: TextButton(onPressed: () => Navigator.pop(ctx, i), child: const Text('Load this workflow')),
        ),
      ],
    );
  }

  Future<void> _settings() async {
    await showModalBottomSheet<void>(
      context: context,
      showDragHandle: true,
      isScrollControlled: true,
      builder: (ctx) => ListenableBuilder(
        listenable: s,
        builder: (_, _) {
          final st = s.settings;
          return ListView(shrinkWrap: true, padding: const EdgeInsets.fromLTRB(16, 0, 16, 20), children: [
            GlassSwitchTile(
              title: 'Light canvas',
              subtitle: 'No grid or minimap. Smoother on weaker phones.',
              value: st.lightCanvas,
              onChanged: (v) => s.saveSettings(st.copyWith(lightCanvas: v)),
            ),
            GlassSwitchTile(
              title: 'Minimap',
              subtitle: 'A small map of the whole workflow in the corner.',
              value: st.minimap,
              onChanged: (v) => s.saveSettings(st.copyWith(minimap: v)),
            ),
            GlassSwitchTile(
              title: 'Reuse unchanged results',
              subtitle: 'Model steps whose settings and inputs did not change give their last result again instead of running.',
              value: st.reuse,
              onChanged: (v) => s.saveSettings(st.copyWith(reuse: v)),
            ),
            GlassSwitchTile(
              title: 'Allow Script steps',
              subtitle: 'Script steps run your JavaScript in a sealed worker that sees only its input text: no files, apps or network.',
              value: st.scripts,
              onChanged: (v) => s.saveSettings(st.copyWith(scripts: v)),
            ),
            GlassSliderRow(
              label: 'Model steps per run',
              value: st.maxHeavy.toDouble(),
              min: 1,
              max: 50,
              divisions: 49,
              displayValue: '${st.maxHeavy}',
              onChanged: (v) => s.saveSettings(st.copyWith(maxHeavy: v.round())),
            ),
            GlassSliderRow(
              label: 'Most node runs per workflow',
              value: st.maxSteps.toDouble(),
              min: 16,
              max: 1024,
              divisions: 63,
              displayValue: '${st.maxSteps}',
              onChanged: (v) => s.saveSettings(st.copyWith(maxSteps: v.round())),
            ),
            Align(alignment: Alignment.centerLeft, child: TextButton(onPressed: s.clearCache, child: const Text('Redo every step on the next run'))),
            const Padding(
              padding: EdgeInsets.fromLTRB(4, 12, 4, 4),
              child: Text('Automatic starts (each off until you turn it on)', style: TextStyle(fontWeight: FontWeight.w600)),
            ),
            ListenableBuilder(
              listenable: StudioTriggers.instance,
              builder: (_, _) => Column(children: [
                for (final k in StudioTriggerKind.values)
                  GlassSwitchTile(
                    title: k.title,
                    subtitle: !StudioTriggers.instance.connected && k != StudioTriggerKind.schedule && k != StudioTriggerKind.wake
                        ? 'This is not working in this version of Haley, so it will not start anything.'
                        : StudioTriggers.instance.isOn(k) && StudioTriggers.instance.device[k.name] == false
                        ? 'Android is not letting Haley use this. Turn it off and on to be asked again.'
                        : k.detail,
                    value: StudioTriggers.instance.isOn(k),
                    onChanged: (v) async {
                      if (!await StudioTriggers.instance.setOn(k, v) && mounted) _say('Android did not allow it, so it stays off.');
                    },
                  ),
                if (StudioTriggers.instance.recent.isNotEmpty)
                  Align(
                    alignment: Alignment.centerLeft,
                    child: Text('Last automatic start: ${StudioTriggers.instance.recent.first}', style: const TextStyle(fontSize: HaleyDesign.small)),
                  ),
              ]),
            ),
          ]);
        },
      ),
    );
  }

  void _say(String text) => ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(text)));
}

/// The searchable node list.
class _NodeSearch extends StatefulWidget {
  const _NodeSearch({required this.scroll, required this.onPick});
  final ScrollController scroll;
  final ValueChanged<String> onPick;

  @override
  State<_NodeSearch> createState() => _NodeSearchState();
}

class _NodeSearchState extends State<_NodeSearch> {
  String q = '';

  Widget _tile(StudioNodeSpec spec) => ListTile(
        dense: true,
        leading: Icon(spec.icon, color: categoryColors[spec.category]),
        title: Text(spec.label, style: const TextStyle(fontWeight: FontWeight.w600)),
        subtitle: Text(spec.description, maxLines: 2, overflow: TextOverflow.ellipsis, style: const TextStyle(fontSize: HaleyDesign.small)),
        trailing: q.isEmpty ? null : Text(spec.category, style: TextStyle(fontSize: HaleyDesign.small, color: categoryColors[spec.category])),
        onTap: () => widget.onPick(spec.type),
      );

  @override
  Widget build(BuildContext context) {
    final words = q.toLowerCase().split(RegExp(r'\s+')).where((w) => w.isNotEmpty).toList();
    final hits = words.isEmpty
        ? const <StudioNodeSpec>[]
        : (studioCatalog.where((sp) {
            final hay = '${sp.label} ${sp.category} ${sp.description}'.toLowerCase();
            return words.every(hay.contains);
          }).toList()
          ..sort((a, b) => (a.label.toLowerCase().startsWith(words.first) ? 0 : 1).compareTo(b.label.toLowerCase().startsWith(words.first) ? 0 : 1)));
    return Column(children: [
      Padding(
        padding: const EdgeInsets.fromLTRB(16, 0, 16, 6),
        child: TextField(
          autofocus: true,
          decoration: const InputDecoration(prefixIcon: Icon(Icons.search_rounded), hintText: 'Search steps', isDense: true),
          onChanged: (v) => setState(() => q = v),
          onSubmitted: (_) {
            if (hits.isNotEmpty) widget.onPick(hits.first.type);
          },
        ),
      ),
      Expanded(
        child: ListView(
          controller: widget.scroll,
          children: words.isNotEmpty
              ? [
                  for (final sp in hits) _tile(sp),
                  if (hits.isEmpty) const ListTile(title: Text('No step matches.')),
                ]
              : [
                  for (final cat in studioCategories) ...[
                    Padding(
                      padding: const EdgeInsets.fromLTRB(20, 12, 20, 4),
                      child: Text(cat.toUpperCase(), style: TextStyle(fontSize: HaleyDesign.small, fontWeight: FontWeight.w800, color: categoryColors[cat])),
                    ),
                    for (final spec in studioCatalog.where((x) => x.category == cat)) _tile(spec),
                  ],
                ],
        ),
      ),
    ]);
  }
}

/// Notifies only when Studio settings change, so the editor is not rebuilt per run tick.
class _SettingsListenable extends ChangeNotifier {
  _SettingsListenable(this.s) {
    _last = s.settings;
    s.addListener(_check);
  }
  final StudioSession s;
  late StudioSettings _last;
  void _check() {
    if (!identical(_last, s.settings)) {
      _last = s.settings;
      notifyListeners();
    }
  }

  @override
  void dispose() {
    s.removeListener(_check);
    super.dispose();
  }
}

class _StudioNodeCard extends StatelessWidget {
  const _StudioNodeCard({required this.session, required this.node, required this.state, required this.onEdit});
  final StudioSession session;
  final GraphNode node;
  final NodeRenderState state;
  final VoidCallback onEdit;

  @override
  Widget build(BuildContext context) {
    final spec = studioSpecs[node.type];
    if (spec == null) return const SizedBox(width: StudioCard.width, height: 60, child: Card(child: Center(child: Text('Unknown step'))));
    final color = categoryColors[spec.category] ?? _cyan;
    final scheme = Theme.of(context).colorScheme;
    // A card's size is fixed by its ports, and the canvas zooms: its letters keep one size.
    return MediaQuery.withNoTextScaling(child: _card(context, spec, color, scheme));
  }

  Widget _card(BuildContext context, StudioNodeSpec spec, Color color, ColorScheme scheme) {
    final quiet = TextStyle(fontSize: HaleyDesign.small, color: scheme.onSurfaceVariant);
    if (spec.compact) {
      return ListenableBuilder(
        listenable: session,
        builder: (context, _) => Semantics(
          label: 'Step ${session.numberOf(node.id)}, reroute',
          child: Container(
            width: StudioCard.widthOf(spec),
            height: StudioCard.height(spec),
            alignment: Alignment.center,
            decoration: BoxDecoration(
              color: scheme.surface,
              borderRadius: BorderRadius.circular(HaleyDesign.radius),
              border: Border.all(color: state.isSelected ? _cyan : color.withValues(alpha: 0.6), width: 1.2),
            ),
            child: Text('${session.numberOf(node.id)}', style: TextStyle(fontSize: HaleyDesign.small, color: color, fontWeight: FontWeight.w800)),
          ),
        ),
      );
    }
    return ListenableBuilder(
      listenable: session,
      builder: (context, _) {
        final run = session.controller.runner.stateOf(node.id);
        final paused = session.pausedAt == node.id;
        final bypassed = session.isBypassed(node);
        final collapsed = session.isCollapsed(node);
        final error = session.nodeErrors[node.id];
        final border = paused
            ? AppTheme.warning
            : switch (run) {
                NodeRunState.running => _cyan,
                NodeRunState.failed => _red,
                NodeRunState.done => AppTheme.success,
                _ => state.isSelected ? _cyan : color.withValues(alpha: 0.45),
              };
        final rows = StudioCard.rows(spec);
        final preview = StudioCard.hasPreview(spec) ? _preview(spec, error, scheme) : null;
        final header = Container(
          height: StudioCard.header,
          padding: const EdgeInsets.only(left: 10, right: 2),
          decoration: BoxDecoration(
            color: (bypassed ? const Color(0xFF9B59B6) : color).withValues(alpha: bypassed ? 0.3 : 0.16),
            borderRadius: BorderRadius.vertical(top: const Radius.circular(13), bottom: Radius.circular(collapsed ? 13 : 0)),
          ),
          child: Row(children: [
            Icon(error != null ? Icons.error_outline : spec.icon, size: 16, color: error != null ? _red : color),
            const SizedBox(width: 6),
            Expanded(
              child: Text(bypassed ? '${spec.label} (bypassed)' : spec.label,
                  maxLines: 1, overflow: TextOverflow.ellipsis, style: const TextStyle(fontSize: HaleyDesign.label, fontWeight: FontWeight.w700)),
            ),
            if (run == NodeRunState.running)
              ValueListenableBuilder<Map<String, (int, int)>>(
                valueListenable: session.nodeProgress,
                builder: (_, all, _) {
                  final p = all[node.id];
                  if (p == null) return const SizedBox.shrink();
                  return Padding(
                    padding: const EdgeInsets.only(right: 6),
                    child: Row(mainAxisSize: MainAxisSize.min, children: [
                      SizedBox(
                        width: 12,
                        height: 12,
                        child: CircularProgressIndicator(strokeWidth: 2, value: (p.$1 + 0.5) / p.$2, color: _cyan),
                      ),
                      const SizedBox(width: 4),
                      Text('${p.$1 + 1}/${p.$2}', style: TextStyle(fontSize: HaleyDesign.small, color: _cyan, fontWeight: FontWeight.w700)),
                    ]),
                  );
                },
              ),
            Text('${session.numberOf(node.id)}', style: TextStyle(fontSize: HaleyDesign.small, color: color, fontWeight: FontWeight.w800)),
            SizedBox(
              width: 28,
              child: IconButton(
                padding: EdgeInsets.zero,
                iconSize: 16,
                tooltip: collapsed ? 'Expand' : 'Collapse',
                icon: Icon(collapsed ? Icons.unfold_more_rounded : Icons.unfold_less_rounded, color: scheme.onSurfaceVariant),
                onPressed: () => session.toggleCollapse(node.id),
              ),
            ),
          ]),
        );
        return Semantics(
          label: 'Step ${session.numberOf(node.id)}, ${spec.label}. ${run.name}${bypassed ? ', bypassed' : ''}${error == null ? '' : '. $error'}',
          child: Opacity(
            opacity: bypassed ? 0.6 : 1,
            child: Container(
              width: StudioCard.width,
              height: StudioCard.height(spec, collapsed: collapsed),
              decoration: BoxDecoration(
                color: scheme.surface,
                borderRadius: BorderRadius.circular(HaleyDesign.radius),
                border: Border.all(color: border, width: run == NodeRunState.running || paused ? 2 : 1.2),
                boxShadow: session.settings.lightCanvas
                    ? null
                    : [BoxShadow(color: border.withValues(alpha: run == NodeRunState.running ? 0.45 : 0.12), blurRadius: 14)],
              ),
              child: collapsed
                  ? header
                  : Column(
                      crossAxisAlignment: CrossAxisAlignment.stretch,
                      children: [
                        header,
                        for (var i = 0; i < rows; i++)
                          SizedBox(
                            height: StudioCard.row,
                            child: Padding(
                              padding: const EdgeInsets.symmetric(horizontal: 12),
                              child: Row(children: [
                                Expanded(child: Text(i < spec.inputs.length ? spec.inputs[i].label : '', style: quiet)),
                                Text(i < spec.outputs.length ? spec.outputs[i].label : '', style: quiet),
                              ]),
                            ),
                          ),
                        for (final f in spec.fields.take(StudioCard.widgets(spec)))
                          SizedBox(height: StudioCard.widgetRow, child: _widget(context, f)),
                        if (preview != null) SizedBox(height: StudioCard.preview, child: preview),
                        const Spacer(),
                      ],
                    ),
            ),
          ),
        );
      },
    );
  }

  /// ComfyUI-style widgets right on the card. Long text opens the step sheet.
  Widget _widget(BuildContext context, StudioField f) {
    final v = node.data[f.key] ?? f.defaultValue;
    final scheme = Theme.of(context).colorScheme;
    final label = TextStyle(fontSize: HaleyDesign.small, color: scheme.onSurfaceVariant);
    final value = TextStyle(fontSize: HaleyDesign.small, color: scheme.onSurface);
    Widget box(Widget child) => Container(
          margin: const EdgeInsets.fromLTRB(8, 2, 8, 2),
          padding: const EdgeInsets.symmetric(horizontal: 8),
          decoration: BoxDecoration(color: scheme.scrim.withValues(alpha: 0.26), borderRadius: BorderRadius.circular(8), border: Border.all(color: scheme.outline.withValues(alpha: 0.5))),
          child: child,
        );
    int cur() => v is num ? v.toInt() : int.tryParse('$v') ?? 0;
    void setNum(int n) => session.setValue(node.id, f.key, n.clamp(f.min, f.max));
    Widget stepper() => Row(children: [
          Text(f.label, style: label),
          const Spacer(),
          InkWell(onTap: () => setNum(cur() - 1), child: Icon(Icons.chevron_left_rounded, size: 18, color: _cyan, semanticLabel: 'Lower ${f.label}')),
          Text('${cur()}', style: value),
          InkWell(onTap: () => setNum(cur() + 1), child: Icon(Icons.chevron_right_rounded, size: 18, color: _cyan, semanticLabel: 'Raise ${f.label}')),
        ]);
    return box(switch (f.kind) {
      StudioFieldKind.toggle => Row(children: [
          Expanded(child: Text(f.label, style: label)),
          SizedBox(
            height: 22,
            child: FittedBox(child: Switch(value: v == true, activeThumbColor: _cyan, onChanged: (b) => session.setValue(node.id, f.key, b))),
          ),
        ]),
      StudioFieldKind.choice => DropdownButtonHideUnderline(
          child: DropdownButton<String>(
            isDense: true,
            isExpanded: true,
            value: f.options.contains('$v') ? '$v' : f.options.first,
            style: value,
            items: [for (final o in f.options) DropdownMenuItem(value: o, child: Text('${f.label}: $o', overflow: TextOverflow.ellipsis))],
            onChanged: (o) {
              if (o != null) session.setValue(node.id, f.key, o);
            },
          ),
        ),
      StudioFieldKind.slider => Row(children: [
          Text(f.label, style: label),
          Expanded(
            child: SliderTheme(
              data: SliderTheme.of(context).copyWith(trackHeight: 2, thumbShape: const RoundSliderThumbShape(enabledThumbRadius: 6), overlayShape: SliderComponentShape.noOverlay),
              child: Slider(
                min: f.min.toDouble(),
                max: f.max.toDouble(),
                value: cur().clamp(f.min, f.max).toDouble(),
                activeColor: _cyan,
                onChanged: (d) => setNum(d.round()),
              ),
            ),
          ),
          Text('${cur()}', style: value),
        ]),
      StudioFieldKind.number => stepper(),
      StudioFieldKind.seed => Row(children: [
          Expanded(child: stepper()),
          InkWell(
            onTap: () => setNum(DateTime.now().microsecondsSinceEpoch % f.max),
            child: Padding(padding: const EdgeInsets.only(left: 4), child: Icon(Icons.casino_outlined, size: 16, color: _cyan, semanticLabel: 'Random ${f.label}')),
          ),
        ]),
      _ => InkWell(
          onTap: onEdit,
          child: Row(children: [
            Text('${f.label} ', style: label),
            Expanded(child: Text('$v'.replaceAll('\n', ' '), maxLines: 1, overflow: TextOverflow.ellipsis, style: value)),
          ]),
        ),
    });
  }

  Widget _preview(StudioNodeSpec spec, String? error, ColorScheme scheme) {
    if (error != null) {
      return Padding(
        padding: const EdgeInsets.symmetric(horizontal: 10),
        child: Container(
          decoration: BoxDecoration(color: _red.withValues(alpha: 0.12), borderRadius: BorderRadius.circular(8)),
          padding: const EdgeInsets.all(6),
          child: Text(error, maxLines: 5, overflow: TextOverflow.fade, style: const TextStyle(fontSize: HaleyDesign.small, color: Color(0xFFFCA5A5))),
        ),
      );
    }
    final last = session.controller.runner.lastRun;
    Object? v;
    if (last != null) {
      final port = spec.outputs.any((p) => p.id == 'pic') ? 'pic' : spec.outputs.any((p) => p.id == 'sound') ? 'sound' : spec.outputs.any((p) => p.id == 'out') ? 'out' : 'done';
      v = last.valueAt(PortRef(node.id, port));
    }
    final pics = v is StudioImage ? [v] : v is List ? v.whereType<StudioImage>().toList() : const <StudioImage>[];
    if (pics.isNotEmpty) {
      return Padding(
        padding: const EdgeInsets.symmetric(horizontal: 8),
        child: HaleyPicture(images: [for (final p in pics) p.bytes], width: StudioCard.width - 16),
      );
    }
    final sounds = v is StudioAudio ? [v] : v is List ? v.whereType<StudioAudio>().toList() : const <StudioAudio>[];
    if (sounds.isNotEmpty) {
      return ListView(
        scrollDirection: Axis.horizontal,
        padding: const EdgeInsets.symmetric(horizontal: 8),
        children: [for (final a in sounds) _SoundTile(sound: a, onPlay: () => session.play(a), width: StudioCard.width - 24)],
      );
    }
    final text = v == null ? '' : (v is String ? v : v is List ? v.join('\n') : '$v');
    return Padding(
      padding: const EdgeInsets.symmetric(horizontal: 10),
      child: Container(
        decoration: BoxDecoration(color: scheme.scrim.withValues(alpha: 0.26), borderRadius: BorderRadius.circular(8)),
        padding: const EdgeInsets.all(6),
        child: Text(text.isEmpty ? 'Run to see a preview' : text, maxLines: 5, overflow: TextOverflow.fade, style: TextStyle(fontSize: HaleyDesign.small, color: scheme.onSurfaceVariant)),
      ),
    );
  }
}

/// A sound result: tap to play it on the phone speaker.
class _SoundTile extends StatelessWidget {
  const _SoundTile({required this.sound, required this.onPlay, this.width = 180});
  final StudioAudio sound;
  final VoidCallback onPlay;
  final double width;

  @override
  Widget build(BuildContext context) => Semantics(
        button: true,
        label: 'Play sound: ${sound.label}',
        child: Container(
          width: width,
          margin: const EdgeInsets.only(right: 8),
          decoration: BoxDecoration(color: categoryColors['Sound']!.withValues(alpha: 0.12), borderRadius: BorderRadius.circular(HaleyDesign.radius), border: Border.all(color: Theme.of(context).colorScheme.outline)),
          child: InkWell(
            borderRadius: BorderRadius.circular(HaleyDesign.radius),
            onTap: onPlay,
            child: Padding(
              padding: const EdgeInsets.all(8),
              child: Row(children: [
                Icon(Icons.play_circle_fill_rounded, color: categoryColors['Sound'], size: 30),
                const SizedBox(width: 8),
                Expanded(child: Text(sound.label, maxLines: 3, overflow: TextOverflow.ellipsis, style: const TextStyle(fontSize: HaleyDesign.small))),
              ]),
            ),
          ),
        ),
      );
}