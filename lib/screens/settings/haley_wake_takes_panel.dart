import 'package:flutter/material.dart';

import '../../services/haley_wake_takes.dart';

/// "Say your wake word": the owner records 3 to 5 takes of a new custom wake word, with a clear
/// prompt, and can record any take again. Shown in the Training subsection for a custom word.
/// The takes are dropped when this panel goes away unless they were saved.
class HaleyWakeTakesPanel extends StatefulWidget {
  const HaleyWakeTakesPanel({super.key});

  @override
  State<HaleyWakeTakesPanel> createState() => _HaleyWakeTakesPanelState();
}

class _HaleyWakeTakesPanelState extends State<HaleyWakeTakesPanel> {
  List<bool> _slots = List.filled(HaleyWakeTakes.maxTakes, false);
  int? _recording;
  bool _saving = false;
  String? _message;
  bool _messageIsProblem = false;

  int get _count => _slots.where((s) => s).length;

  @override
  void initState() {
    super.initState();
    _load();
  }

  @override
  void dispose() {
    // Audio never outlives the screen: saved takes are already features.
    HaleyWakeTakes.clear();
    super.dispose();
  }

  Future<void> _load() async {
    final got = await HaleyWakeTakes.slots();
    if (mounted) setState(() => _slots = got);
  }

  Future<void> _record(int slot) async {
    setState(() {
      _recording = slot;
      _message = null;
    });
    final code = await HaleyWakeTakes.record(slot);
    final got = await HaleyWakeTakes.slots();
    if (!mounted) return;
    setState(() {
      _recording = null;
      _slots = got;
      _message = code == 'ok' ? 'Take ${slot + 1}: ${HaleyWakeTakes.explain(code)}' : HaleyWakeTakes.explain(code);
      _messageIsProblem = code != 'ok';
    });
  }

  Future<void> _save() async {
    setState(() => _saving = true);
    final code = await HaleyWakeTakes.save();
    final got = await HaleyWakeTakes.slots();
    if (!mounted) return;
    setState(() {
      _saving = false;
      _slots = got;
      _message = HaleyWakeTakes.explain(code);
      _messageIsProblem = code != 'saved';
    });
  }

  @override
  Widget build(BuildContext context) {
    final busy = _recording != null || _saving;
    final theme = Theme.of(context);
    return Card(
      key: const Key('wakeTakes'),
      margin: const EdgeInsets.symmetric(vertical: 8),
      child: Padding(
        padding: const EdgeInsets.all(12),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text('Say your wake word', style: theme.textTheme.titleSmall),
            const SizedBox(height: 4),
            const Text(
              'Tap Record, then say your wake word once, the way you normally would, within three seconds. '
              'Record 3 to 5 takes in a quiet room; more takes help her hear you. '
              'Only numbers about the sound are kept, never the recording.',
            ),
            const SizedBox(height: 8),
            for (var i = 0; i < HaleyWakeTakes.maxTakes; i++)
              Row(
                key: Key('wakeTake$i'),
                children: [
                  Icon(
                    _slots[i] ? Icons.check_circle : Icons.radio_button_unchecked,
                    color: _slots[i] ? theme.colorScheme.primary : theme.disabledColor,
                    semanticLabel: _slots[i] ? 'Recorded' : 'Not recorded',
                  ),
                  const SizedBox(width: 8),
                  Expanded(
                    child: Text(
                      _recording == i
                          ? 'Take ${i + 1}: listening... say it now'
                          : 'Take ${i + 1}${i >= HaleyWakeTakes.minTakes ? ' (optional)' : ''}',
                    ),
                  ),
                  TextButton(
                    key: Key('wakeTakeRecord$i'),
                    onPressed: busy ? null : () => _record(i),
                    child: Text(_slots[i] ? 'Re-record' : 'Record'),
                  ),
                ],
              ),
            if (_message != null)
              Padding(
                padding: const EdgeInsets.only(top: 4),
                child: Text(
                  _message!,
                  key: const Key('wakeTakesMessage'),
                  style: _messageIsProblem ? TextStyle(color: theme.colorScheme.error) : null,
                ),
              ),
            const SizedBox(height: 8),
            FilledButton(
              key: const Key('wakeTakesSave'),
              onPressed: busy || _count < HaleyWakeTakes.minTakes ? null : _save,
              child: Text('Save $_count ${_count == 1 ? 'take' : 'takes'}'),
            ),
          ],
        ),
      ),
    );
  }
}
