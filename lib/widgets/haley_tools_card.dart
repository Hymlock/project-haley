import '../theme/app_theme.dart';
import 'package:flutter/material.dart';

import '../services/haley_work.dart';
import '../services/haley_pipeline_store.dart';
import '../services/haley_translation.dart';
import '../services/haley_voice_runtime.dart';
import 'glass_widgets.dart';

/// Manual fallback for Haley's first-slice features, in the existing Haley
/// settings style. Each control calls the same service as the voice request
/// (HaleyVoiceRuntime), so it works when wake, speech or the model is not
/// available, and keeps the same gates.
class HaleyToolsCard extends StatefulWidget {
  const HaleyToolsCard({super.key, this.translate, this.runWorkflow, this.store, this.initialText, this.translationOnly = false});

  final String? initialText;
  final bool translationOnly;

  /// Overrides for tests; default to the shared runtime.
  final Future<String> Function(String text, String from, String to)? translate;
  final Future<String> Function(String name, String input)? runWorkflow;
  final HaleyPipelineStore? store;

  @override
  State<HaleyToolsCard> createState() => _HaleyToolsCardState();
}

class _HaleyToolsCardState extends State<HaleyToolsCard> {
  late final _text = TextEditingController(text: widget.initialText);
  final _input = TextEditingController();
  String _from = 'en';
  String _to = 'es';
  String? _workflow;
  String? _result;
  bool _busy = false;

  static final _langs = (HaleyTranslation.languages.entries
          .where((e) => e.key != 'mandarin' && e.key != 'tagalog')
          .map((e) => MapEntry(e.value, e.key[0].toUpperCase() + e.key.substring(1)))
          .toList()
        ..sort((a, b) => a.value.compareTo(b.value)))
      .fold<Map<String, String>>({}, (m, e) => m..[e.key] = e.value);

  @override
  void dispose() {
    _text.dispose();
    _input.dispose();
    super.dispose();
  }

  Future<void> _go(Future<String> Function() job) async {
    if (_busy) return;
    FocusScope.of(context).unfocus();
    setState(() {
      _busy = true;
      _result = null;
    });
    final out = await HaleyWork.show('Working on that', job);
    if (!mounted) return;
    setState(() {
      _busy = false;
      _result = out;
    });
  }

  Future<String> _translate() =>
      (widget.translate ?? HaleyVoiceRuntime.instance.translateManually)(_text.text, _from, _to);

  Future<String> _run(String name) => (widget.runWorkflow ?? HaleyVoiceRuntime.instance.runSaved)(name, _input.text);

  Widget _langMenu(String value, ValueChanged<String> set, String label) => Expanded(
        child: DropdownButtonFormField<String>(
          key: ValueKey('$label-$value'),
          initialValue: value,
          isExpanded: true,
          decoration: InputDecoration(labelText: label, border: const OutlineInputBorder(), isDense: true),
          items: [for (final e in _langs.entries) DropdownMenuItem(value: e.key, child: Text(e.value))],
          onChanged: _busy ? null : (v) => v == null ? null : setState(() => set(v)),
        ),
      );

  @override
  Widget build(BuildContext context) {
    final store = widget.store ?? HaleyPipelineStore.instance;
    final muted = TextStyle(color: Theme.of(context).colorScheme.onSurfaceVariant, fontSize: HaleyDesign.small);
    return Padding(
      padding: const EdgeInsets.all(14),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text('Translate', style: Theme.of(context).textTheme.titleSmall),
          const SizedBox(height: 10),
          GlassTextField(
            controller: _text,
            labelText: 'Text',
            hintText: 'Good morning',
            prefixIcon: const Icon(Icons.translate_rounded, size: 20),
            maxLines: 3,
          ),
          const SizedBox(height: 10),
          Row(
            children: [
              _langMenu(_from, (v) => _from = v, 'From'),
              IconButton(
                tooltip: 'Swap languages',
                icon: const Icon(Icons.swap_horiz_rounded),
                onPressed: _busy
                    ? null
                    : () => setState(() {
                          final f = _from;
                          _from = _to;
                          _to = f;
                        }),
              ),
              _langMenu(_to, (v) => _to = v, 'To'),
            ],
          ),
          const SizedBox(height: 10),
          Align(
            alignment: Alignment.centerRight,
            child: GlassPill(
              icon: const Icon(Icons.arrow_forward_rounded, size: 16),
              label: 'Translate',
              onTap: _busy ? null : () => _go(_translate),
            ),
          ),
          if (!widget.translationOnly) ...[
          const Divider(height: 28),
          Text('Saved workflows', style: Theme.of(context).textTheme.titleSmall),
          const SizedBox(height: 10),
          ListenableBuilder(
            listenable: store,
            builder: (context, _) {
              final names = store.names;
              if (names.isEmpty) {
                return Text('No saved workflows yet. Say "run workflow" and a name once you have one.', style: muted);
              }
              return Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  GlassTextField(
                    controller: _input,
                    labelText: 'Input (optional)',
                    prefixIcon: const Icon(Icons.input_rounded, size: 20),
                  ),
                  const SizedBox(height: 10),
                  Wrap(
                    spacing: 8,
                    runSpacing: 8,
                    children: [
                      for (final n in names)
                        GlassPill(
                          icon: const Icon(Icons.play_arrow_rounded, size: 16),
                          label: n,
                          isSelected: _workflow == n,
                          onTap: _busy
                              ? null
                              : () {
                                  _workflow = n;
                                  _go(() => _run(n));
                                },
                        ),
                    ],
                  ),
                ],
              );
            },
          ),
          ],
          if (_busy) ...[
            const SizedBox(height: 14),
            const LinearProgressIndicator(),
          ],
          if (_result != null) ...[
            const SizedBox(height: 14),
            SelectableText(_result!, key: const Key('haleyToolsResult')),
          ],
          const SizedBox(height: 10),
          Text('Same as asking Haley by voice; works when voice is off.', style: muted),
        ],
      ),
    );
  }
}
