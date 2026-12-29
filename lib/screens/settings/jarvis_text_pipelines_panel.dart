// Saved Haley text pipelines as rows inside Haley Hermes Workflows card.
// Uses HaleyPipelineStore + HaleyVoiceRuntime.runSaved (same as voice shortcuts).
import '../../theme/app_theme.dart';
import 'package:flutter/material.dart';

import '../../services/haley_pipeline_store.dart';
import '../../services/haley_voice_runtime.dart';
import '../../services/learned_workflows.dart';
import '../../services/jarvis_memory_gate.dart' show JarvisTurnOrigin;

class JarvisTextPipelinesPanel extends StatefulWidget {
  const JarvisTextPipelinesPanel({super.key});

  @override
  State<JarvisTextPipelinesPanel> createState() =>
      _JarvisTextPipelinesPanelState();
}

class _JarvisTextPipelinesPanelState extends State<JarvisTextPipelinesPanel> {
  String? _pendingName;
  String _note = '';
  bool _busy = false;
  final _wf = LearnedWorkflows(
    approvedNames: () => HaleyPipelineStore.instance.names,
  );

  @override
  void initState() {
    super.initState();
    HaleyPipelineStore.instance.load().then((_) {
      if (mounted) setState(() {});
    });
  }

  Future<void> _offerRun(String name) async {
    final offer = _wf.intercept('run $name', JarvisTurnOrigin.ownerTyped);
    setState(() {
      _pendingName = name;
      _note = offer?.text ?? 'Say yes to run $name, or cancel.';
    });
  }

  Future<void> _confirm(bool yes) async {
    if (_pendingName == null) return;
    setState(() => _busy = true);
    try {
      if (!yes) {
        _wf.cancelOffer();
        setState(() {
          _pendingName = null;
          _note = 'Cancelled.';
        });
        return;
      }
      final hit = _wf.intercept('yes', JarvisTurnOrigin.ownerTyped);
      if (hit?.run != _pendingName) {
        setState(() {
          _note = hit?.text ?? 'That yes did not match.';
          _pendingName = null;
        });
        return;
      }
      final out =
          await HaleyVoiceRuntime.instance.runSaved(hit!.run!, '');
      _wf.ranByOwner(hit.run!);
      setState(() {
        _note = out;
        _pendingName = null;
      });
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final names = HaleyPipelineStore.instance.names;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Text(
          'Saved text workflows',
          style: TextStyle(
            fontSize: HaleyDesign.small,
            fontWeight: FontWeight.w800,
            color: theme.colorScheme.primary,
          ),
        ),
        const SizedBox(height: 6),
        Text(
          'Exact-name runs with owner yes (same contract as voice).',
          style: theme.textTheme.bodySmall,
        ),
        if (names.isEmpty)
          Padding(
            padding: const EdgeInsets.symmetric(vertical: 8),
            child: Text('No saved text pipelines yet.',
                style: theme.textTheme.bodyMedium),
          ),
        for (final name in names)
          ListTile(
            contentPadding: EdgeInsets.zero,
            dense: true,
            title: Text(name, style: const TextStyle(fontWeight: FontWeight.w600)),
            trailing: TextButton(
              onPressed: _busy ? null : () => _offerRun(name),
              child: const Text('Run'),
            ),
          ),
        if (_pendingName != null) ...[
          Text(_note, style: theme.textTheme.bodyMedium),
          Row(
            children: [
              FilledButton(
                onPressed: _busy ? null : () => _confirm(true),
                child: const Text('Yes, run'),
              ),
              const SizedBox(width: 8),
              TextButton(
                onPressed: _busy ? null : () => _confirm(false),
                child: const Text('Cancel'),
              ),
            ],
          ),
        ] else if (_note.isNotEmpty)
          Text(_note, style: theme.textTheme.bodySmall),
      ],
    );
  }
}
