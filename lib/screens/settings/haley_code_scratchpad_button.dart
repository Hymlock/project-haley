import 'package:flutter/material.dart';

import '../../services/haley_code_scratchpad.dart';

class HaleyCodeScratchpadButton extends StatefulWidget {
  const HaleyCodeScratchpadButton({super.key});

  @override
  State<HaleyCodeScratchpadButton> createState() =>
      _HaleyCodeScratchpadButtonState();
}

class _HaleyCodeScratchpadButtonState extends State<HaleyCodeScratchpadButton> {
  final _pad = HaleyCodeScratchpad();
  late final Future<bool> _available = _pad.available();
  bool _opening = false;

  Future<void> _open() async {
    if (_opening) return;
    setState(() => _opening = true);
    try {
      final result = await _pad.requestOpen();
      if (mounted && result != ScratchpadOpenResult.opened) {
        ScaffoldMessenger.of(
          context,
        ).showSnackBar(SnackBar(content: Text(result.message)));
      }
    } finally {
      if (mounted) setState(() => _opening = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    return FutureBuilder<bool>(
      future: _available,
      builder: (context, snapshot) {
        if (snapshot.data != true) return const SizedBox.shrink();
        return OutlinedButton.icon(
          icon: const Icon(Icons.code),
          label: const Text('JavaScript scratchpad'),
          onPressed: _opening ? null : _open,
        );
      },
    );
  }
}
