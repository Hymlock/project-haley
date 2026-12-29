import 'dart:convert';

import 'package:flutter/material.dart';

import '../../services/haley_pipeline.dart';
import '../../services/haley_pipeline_store.dart';
import '../../services/haley_voice_runtime.dart';

/// An authoring entry point for the existing v2 text graph, not another runner.
const haleyTextSteps = {
  'trim': 'Trim surrounding spaces',
  'normalize-line-endings': 'Normalize line endings',
  'uppercase': 'Uppercase',
  'lowercase': 'Lowercase',
  'number-lines': 'Number each line',
  'character-count': 'Count characters',
};

String encodeHaleyTextWorkflow(String rawName, List<String> steps) {
  final name = rawName.trim();
  if (!RegExp(r"^[A-Za-z0-9][A-Za-z0-9 _-]{0,59}$").hasMatch(name) ||
      name.contains(RegExp(r' (with|on) ', caseSensitive: false))) {
    throw PipelineError(
      'Use a short workflow name without "with" or "on" as a separate word.',
    );
  }
  if (steps.isEmpty ||
      steps.length > HaleyPipeline.maxNodes ||
      steps.any((step) => !haleyTextSteps.containsKey(step))) {
    throw PipelineError('Choose one or more supported text steps.');
  }
  final wire = jsonEncode({
    'version': 2,
    'name': name,
    'output': 'n${steps.length}',
    'nodes': [
      for (var i = 0; i < steps.length; i++)
        {
          'id': 'n${i + 1}',
          'operation': steps[i],
          'inputs': [i == 0 ? 'input' : 'n$i'],
          'contains': '',
        },
    ],
  });
  HaleyPipeline.decode(wire);
  return wire;
}

class HaleyTextWorkflowScreen extends StatefulWidget {
  const HaleyTextWorkflowScreen({super.key});

  @override
  State<HaleyTextWorkflowScreen> createState() =>
      _HaleyTextWorkflowScreenState();
}

class _HaleyTextWorkflowScreenState extends State<HaleyTextWorkflowScreen> {
  final _name = TextEditingController();
  final _input = TextEditingController();
  final _steps = <String>[];
  final _store = HaleyPipelineStore.instance;
  String? _savedName;
  String? _status;
  bool _busy = false;

  Future<void> _save() async {
    if (_busy) return;
    setState(() => _busy = true);
    try {
      final wire = encodeHaleyTextWorkflow(_name.text, _steps);
      final name = HaleyPipeline.decode(wire).name;
      if (_store.names.any(
        (entry) => entry.toLowerCase() == name.toLowerCase(),
      )) {
        throw PipelineError(
          'That name already exists. Choose a different name.',
        );
      }
      await _store.save(wire);
      if (mounted) {
        setState(() {
          _savedName = name;
          _status =
              'Saved. Say “Run workflow $name with” and give it some text.';
        });
      }
    } on PipelineError catch (error) {
      if (mounted) setState(() => _status = error.message);
    } catch (_) {
      if (mounted) setState(() => _status = 'The workflow could not be saved.');
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _run() async {
    final name = _savedName;
    if (_busy || name == null) return;
    setState(() => _busy = true);
    try {
      final answer = await HaleyVoiceRuntime.instance.runSaved(
        name,
        _input.text,
      );
      if (mounted) setState(() => _status = answer);
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  void _edited() {
    _savedName = null;
    _status = null;
  }

  @override
  void dispose() {
    _name.dispose();
    _input.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => Scaffold(
    appBar: AppBar(title: const Text('Build a text workflow')),
    body: ListView(
      padding: const EdgeInsets.all(16),
      children: [
        const Text(
          'Save an ordered sequence of offline text steps. This editor does not access apps, files, or permissions.',
        ),
        TextField(
          controller: _name,
          maxLength: 60,
          enabled: !_busy,
          onChanged: (_) => setState(_edited),
          decoration: const InputDecoration(labelText: 'Workflow name'),
        ),
        for (var i = 0; i < _steps.length; i++)
          ListTile(title: Text('${i + 1}. ${haleyTextSteps[_steps[i]]}')),
        Wrap(
          spacing: 8,
          crossAxisAlignment: WrapCrossAlignment.center,
          children: [
            PopupMenuButton<String>(
              enabled: !_busy && _steps.length < HaleyPipeline.maxNodes,
              onSelected: (step) => setState(() {
                _steps.add(step);
                _edited();
              }),
              itemBuilder: (_) => [
                for (final entry in haleyTextSteps.entries)
                  PopupMenuItem(value: entry.key, child: Text(entry.value)),
              ],
              child: const Padding(
                padding: EdgeInsets.all(12),
                child: Text('Add text step'),
              ),
            ),
            TextButton(
              onPressed: _busy || _steps.isEmpty
                  ? null
                  : () => setState(() {
                      _steps.removeLast();
                      _edited();
                    }),
              child: const Text('Remove last'),
            ),
            FilledButton(
              onPressed: _busy || _steps.isEmpty ? null : _save,
              child: const Text('Save workflow'),
            ),
          ],
        ),
        TextField(
          controller: _input,
          maxLength: 1200,
          maxLines: 3,
          enabled: !_busy,
          decoration: const InputDecoration(labelText: 'Test input'),
        ),
        OutlinedButton(
          onPressed: _savedName == null || _busy ? null : _run,
          child: const Text('Run saved workflow'),
        ),
        if (_status case final status?)
          Semantics(liveRegion: true, child: SelectableText(status)),
      ],
    ),
  );
}
