import 'package:flutter/material.dart';

import '../../services/haley_notification_digest.dart';

/// Permissions switch for the notification digest ("what did I miss?").
class HaleyDigestTile extends StatefulWidget {
  const HaleyDigestTile({super.key});

  @override
  State<HaleyDigestTile> createState() => _HaleyDigestTileState();
}

class _HaleyDigestTileState extends State<HaleyDigestTile> {
  bool _on = false;
  bool _changing = false;
  String? _problem;

  @override
  void initState() {
    super.initState();
    HaleyNotificationDigest.instance.isOn().then((v) {
      if (mounted && !_changing) setState(() => _on = v);
    });
  }

  @override
  Widget build(BuildContext context) => SwitchListTile(
        title: const Text('Notification digest'),
        subtitle: Text(_problem ??
          'When on, Haley keeps a private two-day log of new notifications. '
          'Turn it off to stop collecting and clear the log. Needs notification access.',
        ),
        value: _on,
        onChanged: _changing ? null : (v) async {
          setState(() { _changing = true; _problem = null; });
          final result = await HaleyNotificationDigest.instance.setOn(v);
          if (!mounted) return;
          setState(() {
            _changing = false;
            _on = result.enabled ?? _on;
            _problem = result.problem;
          });
        },
      );
}
