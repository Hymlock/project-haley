import 'dart:async';

import 'package:flutter/material.dart';

import '../../services/haley_wake_training.dart';
import 'haley_wake_takes_panel.dart';

/// The Training subsection of the wake settings: the active word's stage and controls (Pause,
/// Off, Undo, Reset) and a Statistics drop-down with the numbers of both "Haley"'s own learning,
/// which is kept for good, and the custom word's, each with the space its recorded wake clips
/// use and a button that deletes them. Collapsed by default; nothing shows outside it.
class HaleyWakeTrainingSection extends StatefulWidget {
  const HaleyWakeTrainingSection({super.key, required this.label});

  /// The saved wake phrase.
  final String label;

  @override
  State<HaleyWakeTrainingSection> createState() =>
      _HaleyWakeTrainingSectionState();
}

class _HaleyWakeTrainingSectionState extends State<HaleyWakeTrainingSection> {
  HaleyWakeTrainingStatus? _status;
  /// False until the first answer: "not available" is said only after the phone was asked.
  bool _asked = false;
  bool _working = false;
  String? _failed;

  @override
  void initState() {
    super.initState();
    unawaited(_load());
  }

  @override
  void didUpdateWidget(HaleyWakeTrainingSection old) {
    super.didUpdateWidget(old);
    if (old.label != widget.label) unawaited(_load());
  }

  Future<void> _load() async {
    HaleyWakeTrainingStatus? got;
    try {
      got = await HaleyWakeTraining.status();
    } on Object {
      got = null; // a malformed answer counts as no answer, never "Checking" for ever
    }
    if (mounted) setState(() { _status = got; _asked = true; });
  }

  Future<void> _act(String action, String failure) async {
    setState(() {
      _working = true;
      _failed = null;
    });
    final ok = await HaleyWakeTraining.act(action);
    if (!mounted) return;
    setState(() {
      _working = false;
      if (!ok) _failed = failure;
    });
    await _load();
  }

  Future<bool> _confirm(String title, String body, String yes) async {
    final sure = await showDialog<bool>(
      context: context,
      builder: (context) => AlertDialog(
        title: Text(title),
        content: Text(body),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(context, false),
            child: const Text('Cancel'),
          ),
          FilledButton(
            style: FilledButton.styleFrom(
              backgroundColor: Theme.of(context).colorScheme.error,
              foregroundColor: Theme.of(context).colorScheme.onError,
            ),
            onPressed: () => Navigator.pop(context, true),
            child: Text(yes),
          ),
        ],
      ),
    );
    return sure == true;
  }

  Future<void> _setOn(bool on, HaleyWakeTrainingStatus s) async {
    if (on) return _act('on', 'Could not turn learning on.');
    final sure = await _confirm(
      'Turn off learning?',
      'Turning this off stops learning and erases everything Haley learned about how you '
          'say ${s.word}. This cannot be undone.',
      'Turn off and erase',
    );
    if (sure) await _act('off', 'Could not finish erasing. Haley keeps trying.');
  }

  /// The clear button: a separate, deliberate step with its own warning ("Haley"'s names what
  /// the clips are for). Only the recordings go; what she learned stays.
  Future<void> _clearClips(HaleyWakeTrainingStatus one) async {
    final sure = await _confirm(
      one.haley ? 'Delete the recorded clips for "Haley"?' : 'Delete the recorded clips for your wake word?',
      one.clearClipsWarning,
      'Delete the clips',
    );
    if (sure) {
      await _act(
        one.haley ? 'clearHaleyClips' : 'clearCustomClips',
        'Could not delete the recorded clips.',
      );
    }
  }

  Future<void> _reset(HaleyWakeTrainingStatus s) async {
    final sure = await _confirm(
      'Reset what she learned?',
      s.haley
          ? 'This erases everything Haley learned about how you say "Haley". She goes back '
                'to the model she shipped with. This cannot be undone.'
          : 'This erases everything Haley learned about how you say your wake word. '
                'This cannot be undone.',
      'Reset',
    );
    if (sure) await _act('reset', 'Could not finish erasing. Haley keeps trying.');
  }

  @override
  Widget build(BuildContext context) {
    final s = _status;
    return ExpansionTile(
      key: const Key('wakeTraining'),
      tilePadding: EdgeInsets.zero,
      title: const Text('Training'),
      subtitle: Text(
        s == null
            ? (_asked ? 'Learning from use is not available in this build.' : 'Checking…')
            : 'Learn my wake word from use: ${s.on ? (s.paused ? 'paused' : 'on') : 'off'}',
      ),
      children: s == null ? const [] : _details(s),
    );
  }

  List<Widget> _details(HaleyWakeTrainingStatus s) => [
    SwitchListTile(
      contentPadding: EdgeInsets.zero,
      title: const Text('Learn my wake word from use'),
      subtitle: Text(
        'She learns how you say ${s.word} from how each wake went, while the phone is idle.',
      ),
      value: s.on,
      onChanged: _working || s.erasing ? null : (on) => _setOn(on, s),
    ),
    // What is kept, in full, right under the switch that turns it on.
    Align(
      alignment: Alignment.centerLeft,
      child: Padding(
        padding: const EdgeInsets.only(bottom: 8),
        child: Text(
          HaleyWakeTraining.keptText,
          key: const Key('wakeClipsKept'),
          style: Theme.of(context).textTheme.bodySmall,
        ),
      ),
    ),
    Align(alignment: Alignment.centerLeft, child: Text(s.stateText)),
    if (s.on) ...[
      const SizedBox(height: 8),
      Align(alignment: Alignment.centerLeft, child: Text(s.successText)),
      Align(alignment: Alignment.centerLeft, child: Text(s.falseWakeText)),
      Align(alignment: Alignment.centerLeft, child: Text(s.countsText)),
      Align(alignment: Alignment.centerLeft, child: Text(s.versionText)),
    ],
    ExpansionTile(
      key: const Key('wakeStatistics'),
      tilePadding: EdgeInsets.zero,
      childrenPadding: const EdgeInsets.only(bottom: 8),
      expandedCrossAxisAlignment: CrossAxisAlignment.start,
      expandedAlignment: Alignment.centerLeft,
      title: const Text('Statistics'),
      subtitle: const Text('Wakes and false wakes, for "Haley" and for your own wake word'),
      children: [
        for (final one in s.stores) ...[
          Padding(
            padding: const EdgeInsets.only(top: 8),
            child: Text(one.title, style: Theme.of(context).textTheme.titleSmall),
          ),
          Text(one.standingText),
          if (one.present && one.mode != 'off') ...[
            Text(one.wakesText),
            Text(one.successText),
            Text(one.falseWakeText),
            Text(one.samplesText),
            Text(one.clipsText),
            Text(one.trainingText),
            if (one.decisionText.isNotEmpty) Text(one.decisionText),
          ],
          if (one.present)
            Align(
              alignment: Alignment.centerLeft,
              child: TextButton(
                key: Key(one.haley ? 'clearHaleyClips' : 'clearCustomClips'),
                onPressed: _working || one.erasing || !one.hasClips ? null : () => _clearClips(one),
                child: const Text('Delete recorded clips'),
              ),
            ),
        ],
      ],
    ),
    // A custom word: the owner's 3 to 5 takes (#1007 item 6). Learning must be on, not paused.
    if (s.on && !s.paused && !s.haley) const HaleyWakeTakesPanel(),
    if (_failed != null)
      Align(
        alignment: Alignment.centerLeft,
        child: Text(
          _failed!,
          style: TextStyle(color: Theme.of(context).colorScheme.error),
        ),
      ),
    Wrap(
      spacing: 8,
      children: [
        TextButton(
          onPressed: _working || !s.on
              ? null
              : () => s.paused
                    ? _act('resume', 'Could not resume learning.')
                    : _act('pause', 'Could not pause learning.'),
          child: Text(s.paused ? 'Resume learning' : 'Pause learning'),
        ),
        TextButton(
          onPressed: _working || !s.canUndo
              ? null
              : () => _act('undo', 'Could not undo the last change.'),
          child: const Text('Undo last change'),
        ),
        TextButton(
          onPressed: _working || !s.on || s.erasing ? null : () => _reset(s),
          child: const Text('Reset what she learned'),
        ),
      ],
    ),
  ];
}
