import '../../widgets/haley_loading.dart';
import 'dart:convert';

import 'package:fl_nodes_v2/fl_nodes_v2.dart';
import 'package:flutter/material.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../pipeline_studio/pipeline_studio_screen.dart';

enum HaleyDraftStep {
  reviewImage('Review generated image'),
  chooseFolder('Choose a destination folder'),
  exportCopy('Review and copy image'),
  captureDocument('Capture document'),
  reviewChart('Review extracted chart'),
  reviewDraft('Review original-photo email draft');

  const HaleyDraftStep(this.label);
  final String label;
}

class HaleyWorkflowDraft {
  HaleyWorkflowDraft(Iterable<HaleyDraftStep> steps)
    : steps = List.unmodifiable(steps.take(9)) {
    if (this.steps.length > 8) throw const FormatException('Too many steps');
  }

  final List<HaleyDraftStep> steps;

  static HaleyWorkflowDraft decode(String? raw) {
    if (raw == null) return HaleyWorkflowDraft(const []);
    if (raw.length > 512) throw const FormatException('Draft too large');
    final value = jsonDecode(raw);
    if (value is! Map<String, dynamic> ||
        value.length != 2 ||
        value['version'] != 1 ||
        value['steps'] is! List ||
        (value['steps'] as List).length > 8) {
      throw const FormatException('Unsupported draft');
    }
    final steps = <HaleyDraftStep>[];
    for (final value in value['steps'] as List) {
      if (value is! String ||
          !HaleyDraftStep.values.any((step) => step.name == value)) {
        throw const FormatException('Unknown step');
      }
      steps.add(HaleyDraftStep.values.byName(value));
    }
    return HaleyWorkflowDraft(steps);
  }

  String encode() => jsonEncode({
    'version': 1,
    'steps': steps.map((step) => step.name).toList(),
  });

  NodeGraph toGraph() => NodeGraph(
    nodes: [
      for (var i = 0; i < steps.length; i++)
        GraphNode(
          id: 'step-$i',
          type: steps[i].name,
          position: Offset(24, 32 + (i * 102)),
          data: {'title': '${i + 1}. ${steps[i].label}'},
          ports: [
            if (i > 0) const NodePort.input(id: 'in'),
            if (i < steps.length - 1) const NodePort.output(id: 'out'),
          ],
        ),
    ],
    connections: [
      for (var i = 1; i < steps.length; i++)
        NodeConnection(
          id: 'step-link-$i',
          from: PortRef('step-${i - 1}', 'out'),
          to: PortRef('step-$i', 'in'),
        ),
    ],
  );
}

abstract interface class HaleyWorkflowDraftStore {
  Future<String?> load();
  Future<void> save(String snapshot);
}

class _PreferencesDraftStore implements HaleyWorkflowDraftStore {
  final _prefs = SharedPreferencesAsync();
  @override
  Future<String?> load() =>
      _prefs.getString(HaleyWorkflowDraftScreen.storageKey);
  @override
  Future<void> save(String snapshot) =>
      _prefs.setString(HaleyWorkflowDraftScreen.storageKey, snapshot);
}

class HaleyWorkflowDraftScreen extends StatefulWidget {
  const HaleyWorkflowDraftScreen({super.key, this.store});
  final HaleyWorkflowDraftStore? store;

  static const storageKey = 'haley_workflow_planning_draft_v1';

  @override
  State<HaleyWorkflowDraftScreen> createState() =>
      _HaleyWorkflowDraftScreenState();
}

class _HaleyWorkflowDraftScreenState extends State<HaleyWorkflowDraftScreen> {
  late final _store = widget.store ?? _PreferencesDraftStore();
  final _controller = NodeEditorController(graph: NodeGraph());
  var _draft = HaleyWorkflowDraft(const []);
  bool _loading = true;
  bool _restoreFailed = false;
  bool _saving = false;
  bool _dirty = false;
  bool _exitPromptOpen = false;
  String? _status;

  @override
  void initState() {
    super.initState();
    _restore();
  }

  Future<void> _restore() async {
    try {
      final draft = HaleyWorkflowDraft.decode(await _store.load());
      if (!mounted) return;
      _controller.replaceGraph(draft.toGraph());
      setState(() {
        _draft = draft;
        _restoreFailed = false;
      });
    } catch (_) {
      if (mounted) {
        setState(() {
          _restoreFailed = true;
          _status = 'Could not read the saved draft. Retry before making changes.';
        });
      }
    } finally {
      if (mounted) setState(() => _loading = false);
    }
  }

  void _retryRestore() {
    if (_loading || !_restoreFailed) return;
    setState(() {
      _loading = true;
      _status = null;
    });
    _restore();
  }

  Future<void> _save() async {
    if (_loading || _restoreFailed || _saving || !_dirty) return;
    final snapshot = _draft.encode();
    setState(() {
      _saving = true;
      _status = null;
    });
    try {
      await _store.save(snapshot);
      final check = await _store.load();
      if (check != snapshot) throw StateError('Draft write not confirmed');
      if (mounted) {
        setState(() {
          _dirty = false;
          _status = 'Draft saved on this device.';
        });
      }
    } catch (_) {
      if (mounted) setState(() => _status = 'I could not verify the save. Your edits are still here.');
    } finally {
      if (mounted) setState(() => _saving = false);
    }
  }

  void _replace(Iterable<HaleyDraftStep> steps) {
    if (_loading || _restoreFailed || _saving) return;
    final next = HaleyWorkflowDraft(steps);
    _controller.replaceGraph(next.toGraph());
    setState(() {
      _draft = next;
      _dirty = true;
      _status = null;
    });
  }

  Future<void> _confirmExit() async {
    if (!_dirty || _saving || _exitPromptOpen) return;
    final route = ModalRoute.of(context);
    final navigator = Navigator.of(context);
    _exitPromptOpen = true;
    try {
      final discard = await showDialog<bool>(
        context: context,
        builder: (context) => AlertDialog(
          title: const Text('Leave without saving?'),
          content: const Text('Your unsaved edits will be lost. Your saved draft will not change.'),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(context, false),
              child: const Text('Keep editing'),
            ),
            TextButton(
              onPressed: () => Navigator.pop(context, true),
              child: const Text('Discard edits'),
            ),
          ],
        ),
      );
      if (discard == true && mounted && !_saving && route?.isCurrent == true) {
        navigator.pop();
      }
    } finally {
      _exitPromptOpen = false;
    }
  }

  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final enabled = !_loading && !_restoreFailed && !_saving;
    return PopScope<void>(
      canPop: !_dirty && !_saving,
      onPopInvokedWithResult: (didPop, _) {
        if (!didPop) _confirmExit();
      },
      child: _buildDraft(context, enabled),
    );
  }

  Widget _buildDraft(BuildContext context, bool enabled) {
    return Scaffold(
      appBar: AppBar(title: const Text('Workflow draft')),
      body: SafeArea(
        // With large text the words and buttons scroll in the top of the page, and the draft keeps the rest.
        child: LayoutBuilder(builder: (context, page) => Column(
          children: [
            ConstrainedBox(
              constraints: BoxConstraints(maxHeight: page.maxHeight * 0.6),
              child: SingleChildScrollView(child: Column(children: [
                const Padding(
                  padding: EdgeInsets.all(12),
                  child: Text(
                    'Plan steps here. This draft does not run actions or grant access.',
                  ),
                ),
                Wrap(
                  spacing: 8,
                  crossAxisAlignment: WrapCrossAlignment.center,
                  children: [
                    OutlinedButton(
                      onPressed: () => Navigator.of(context).push<void>(
                        MaterialPageRoute<void>(
                          builder: (_) => const PipelineStudioScreen(),
                        ),
                      ),
                      child: const Text('Open Pipeline Studio'),
                    ),
                    PopupMenuButton<HaleyDraftStep>(
                      enabled: enabled && _draft.steps.length < 8,
                      tooltip: 'Add step',
                      onSelected: (step) => _replace([..._draft.steps, step]),
                      itemBuilder: (_) => [
                        for (final step in HaleyDraftStep.values)
                          PopupMenuItem(value: step, child: Text(step.label)),
                      ],
                      icon: const Icon(Icons.add_task),
                    ),
                    TextButton(
                      onPressed: enabled && _draft.steps.isNotEmpty
                          ? () =>
                                _replace(_draft.steps.take(_draft.steps.length - 1))
                          : null,
                      child: const Text('Remove last'),
                    ),
                    FilledButton(
                      onPressed: enabled && _dirty ? _save : null,
                      child: const Text('Save draft'),
                    ),
                  ],
                ),
                if (_saving)
                  Semantics(liveRegion: true, child: const Text('Saving draft…'))
                else if (_status != null)
                  Semantics(liveRegion: true, child: Text(_status!)),
              ])),
            ),
            Expanded(
              child: _loading
                  ? const HaleyLoading('Opening your workflow')
                  : _restoreFailed
                  ? Center(child: OutlinedButton(
                      onPressed: _retryRestore,
                      child: const Text('Retry loading draft'),
                    ))
                  : _draft.steps.isEmpty
                  ? const Center(child: Text('Add a step to start.'))
                  // Read aloud as one thing with a name: the canvas takes taps and says nothing by itself.
                  : MergeSemantics(child: Semantics(label: 'Draft steps', child: NodeEditor(
                      controller: _controller,
                      canvasDragBehavior: CanvasDragBehavior.pan,
                      enableKeyboardShortcuts: false,
                      contextMenus: null,
                      autofocus: false,
                      theme: NodeEditorTheme.dark(),
                      nodeBuilder: (context, node, state) => Padding(
                        padding: const EdgeInsets.all(12),
                        child: Text(
                          node.data['title'] as String? ?? '',
                          style: const TextStyle(color: Colors.white),
                        ),
                      ),
                    ))),
            ),
          ],
        )),
      ),
    );
  }
}
