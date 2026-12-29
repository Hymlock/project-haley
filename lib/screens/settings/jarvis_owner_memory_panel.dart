// Owner sealed-memory controls embedded in Haley Memory & Privacy card.
// Same OwnerMemory + ChannelMemoryBackend as voice/goal tools — not a parallel store.
import '../../theme/app_theme.dart';
import 'package:flutter/material.dart';

import '../../services/memory_backend_channel.dart';
import '../../services/owner_memory.dart';

class JarvisOwnerMemoryPanel extends StatefulWidget {
  const JarvisOwnerMemoryPanel({super.key, this.openMemory});

  final Future<OwnerMemory> Function()? openMemory;

  @override
  State<JarvisOwnerMemoryPanel> createState() => _JarvisOwnerMemoryPanelState();
}

class _JarvisOwnerMemoryPanelState extends State<JarvisOwnerMemoryPanel> {
  OwnerMemory? _memory;
  String _status = 'Unlock and open to load sealed memory.';
  final _input = TextEditingController();
  bool _busy = false;

  @override
  void dispose() {
    _input.dispose();
    super.dispose();
  }

  Future<void> _ensure() async {
    if (_memory != null || _busy || !mounted) return;
    setState(() => _busy = true);
    try {
      final loaded =
          await (widget.openMemory?.call() ??
              OwnerMemory.openBackend(ChannelMemoryBackend()));
      if (!mounted) return;
      setState(() {
        _memory = loaded;
        _status = 'Sealed memory ready. Type a remember/forget/recall line.';
      });
    } on Object {
      if (mounted) setState(() => _status = 'Could not open sealed memory.');
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _submit() async {
    if (_busy) return;
    await _ensure();
    if (!mounted) return;
    final m = _memory;
    if (m == null) return;
    final text = _input.text.trim();
    if (text.isEmpty) return;
    setState(() => _busy = true);
    try {
      if (m.pendingChallenge != null &&
          (OwnerMemory.isConfirmation(text) ||
              text.toLowerCase() == 'no' ||
              text.toLowerCase() == 'cancel')) {
        final out = await m.answer(
          text,
          source: MemorySource.ownerTyped,
          challenge: m.pendingChallenge,
          dedicatedTurn: true,
        );
        if (!mounted) return;
        setState(() {
          _status = out;
          _input.clear();
        });
        return;
      }
      final ask = await m.handle(text, MemorySource.ownerTyped);
      if (!mounted) return;
      if (ask != null) {
        setState(() => _status = ask);
        return;
      }
      // handle returned null — try subject recall from free text
      final subject = text
          .toLowerCase()
          .replaceAll(
            RegExp(r'^(what is|what.s|whats|recall|show)\s+(my\s+)?'),
            '',
          )
          .replaceAll(RegExp(r'[?.!]+$'), '')
          .trim();
      final a = await m.query(subject.isEmpty ? text : subject);
      if (!mounted) return;
      if (a is MemoryFound) {
        setState(() => _status = '${a.entry.subject}: ${a.entry.value}');
      } else {
        setState(
          () => _status = 'Nothing stored for that, or not a memory command.',
        );
      }
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Text(
          'Your locked memory',
          style: TextStyle(
            fontSize: HaleyDesign.small,
            fontWeight: FontWeight.w800,
            color: theme.colorScheme.primary,
          ),
        ),
        const SizedBox(height: 6),
        Text(
          'Encrypted facts shared with voice and goal-loop tools. Confirm before save/forget.',
          style: theme.textTheme.bodySmall,
        ),
        const SizedBox(height: 8),
        Text(_status, style: theme.textTheme.bodyMedium),
        const SizedBox(height: 8),
        TextField(
          controller: _input,
          enabled: !_busy,
          decoration: const InputDecoration(
            labelText: 'remember / forget / what is my… / yes',
            border: OutlineInputBorder(),
            isDense: true,
          ),
          onSubmitted: (_) => _submit(),
        ),
        const SizedBox(height: 8),
        Wrap(
          spacing: 8,
          runSpacing: 4,
          children: [
            FilledButton(
              onPressed: _busy ? null : _submit,
              child: Text(_busy ? 'Working…' : 'Submit'),
            ),
            TextButton(
              onPressed: _busy ? null : _ensure,
              child: const Text('Load store'),
            ),
          ],
        ),
      ],
    );
  }
}
