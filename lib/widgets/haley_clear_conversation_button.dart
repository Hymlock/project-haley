import 'package:flutter/material.dart';

/// Clears just the local conversation list, and only after explicit approval.
class HaleyClearConversationButton extends StatelessWidget {
  const HaleyClearConversationButton({super.key, required this.clear});

  final Future<void> Function() clear;

  @override
  Widget build(BuildContext context) => TextButton.icon(
    onPressed: () async {
      final approved = await showDialog<bool>(
        context: context,
        builder: (dialog) => AlertDialog(
          scrollable: true,
          title: const Text('Clear conversation history?'),
          content: const Text(
            'Removes requests and replies from this list. Saved memories, '
            'files, and task runs stay.',
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(dialog, false),
              child: const Text('Cancel'),
            ),
            FilledButton(
              onPressed: () => Navigator.pop(dialog, true),
              child: const Text('Clear history'),
            ),
          ],
        ),
      );
      if (approved == true && context.mounted) await clear();
    },
    icon: const Icon(Icons.delete_sweep_outlined),
    label: const Text('Clear this list'),
  );
}
