// Sits under SOUL.md, USER.md and AGENT.md in Haley settings: a one-time
// introduction on first run, and Export as files (the share sheet).
import 'package:flutter/material.dart';

import '../../services/haley_starter_files.dart';

class HaleyStarterFilesTile extends StatefulWidget {
  const HaleyStarterFilesTile({super.key, this.starter});
  final HaleyStarterFiles? starter;

  @override
  State<HaleyStarterFilesTile> createState() => _HaleyStarterFilesTileState();
}

class _HaleyStarterFilesTileState extends State<HaleyStarterFilesTile> {
  late final HaleyStarterFiles _s = widget.starter ?? HaleyStarterFiles.instance;
  bool _intro = false;
  bool _busy = false;
  String _note = '';

  @override
  void initState() {
    super.initState();
    _s.introPending().then((v) {
      if (mounted) setState(() => _intro = v);
    });
  }

  Future<void> _export() async {
    setState(() => _busy = true);
    final note = await _s.export();
    if (mounted) {
      setState(() {
        _busy = false;
        _note = note;
      });
    }
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
      if (_intro)
        Card(
          color: theme.colorScheme.secondaryContainer,
          child: Padding(
            padding: const EdgeInsets.all(12),
            child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
              Text('Your starter files', style: theme.textTheme.titleSmall),
              const SizedBox(height: 4),
              for (final f in _s.files) Text('${f.name}: ${f.what}.'),
              const SizedBox(height: 4),
              const Text('Tap one above to read or change it. They stay private in Haley; '
                  'Export as files gives you copies to keep wherever you choose.'),
              Align(
                alignment: Alignment.centerRight,
                child: TextButton(
                  onPressed: () {
                    _s.introSeen();
                    setState(() => _intro = false);
                  },
                  child: const Text('Got it'),
                ),
              ),
            ]),
          ),
        ),
      OutlinedButton.icon(
        icon: _busy
            ? const SizedBox(width: 16, height: 16, child: CircularProgressIndicator(strokeWidth: 2))
            : const Icon(Icons.ios_share, size: 18),
        label: const Text('Export as files (SOUL.md, USER.md, AGENT.md)'),
        onPressed: _busy ? null : _export,
      ),
      if (_note.isNotEmpty) Text(_note, style: theme.textTheme.bodySmall),
    ]);
  }
}
