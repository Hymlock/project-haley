// "Writing tools" switch: shows "Haley: rewrite" in the text menu of other apps
// (HaleyWritingToolsActivity). Off by default; the owner turns it on here.
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

class HaleyWritingToolsTile extends StatefulWidget {
  const HaleyWritingToolsTile({super.key, this.channel = const MethodChannel('haley/writing_tools')});
  final MethodChannel channel;

  @override
  State<HaleyWritingToolsTile> createState() => _HaleyWritingToolsTileState();
}

class _HaleyWritingToolsTileState extends State<HaleyWritingToolsTile> {
  bool? _on;

  @override
  void initState() {
    super.initState();
    _read();
  }

  Future<void> _read() async {
    bool? on;
    try {
      on = await widget.channel.invokeMethod<bool>('get');
    } on Object {
      on = null;
    }
    if (mounted) setState(() => _on = on);
  }

  Future<void> _set(bool want) async {
    bool? on;
    try {
      on = await widget.channel.invokeMethod<bool>('set', {'on': want});
    } on Object {
      on = null;
    }
    if (mounted) setState(() => _on = on ?? _on);
  }

  @override
  Widget build(BuildContext context) {
    final on = _on;
    return SwitchListTile(
      contentPadding: EdgeInsets.zero,
      secondary: const Icon(Icons.edit_note),
      title: const Text('Writing tools in other apps'),
      subtitle: Text(on == null
          ? 'Not available in this build.'
          : 'Select text in any app, then pick "Haley: rewrite" to fix, shorten, soften, rewrite or translate it on this phone. '
              'Nothing changes until you tap Replace.'),
      value: on ?? false,
      onChanged: on == null ? null : _set,
    );
  }
}
