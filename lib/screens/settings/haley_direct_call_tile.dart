import 'package:flutter/material.dart';
import 'package:permission_handler/permission_handler.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../../services/system_control_service.dart';

/// Permissions switch: "Place calls directly". Off, "call Sam" opens the dialer
/// with the number for the owner to tap. On, Haley places the call once Android's
/// phone permission is granted (Android asks the owner; Haley never taps Allow).
class HaleyDirectCallTile extends StatefulWidget {
  const HaleyDirectCallTile({super.key});

  @override
  State<HaleyDirectCallTile> createState() => _HaleyDirectCallTileState();
}

class _HaleyDirectCallTileState extends State<HaleyDirectCallTile> {
  bool _on = false;
  bool _granted = false;

  @override
  void initState() {
    super.initState();
    _load();
  }

  Future<void> _load() async {
    final on = await SystemControlService.instance.directCallsOn();
    final granted = await Permission.phone.isGranted;
    if (!mounted) return;
    setState(() {
      _on = on;
      _granted = granted;
    });
  }

  Future<void> _set(bool on) async {
    if (on && !await Permission.phone.isGranted) await Permission.phone.request();
    await (await SharedPreferences.getInstance()).setBool(SystemControlService.directCallsKey, on);
    await _load();
  }

  @override
  Widget build(BuildContext context) => SwitchListTile(
        title: const Text('Place calls directly'),
        subtitle: Text(_on && !_granted
            ? 'On, but Android has not allowed phone calls yet, so the dialer still opens. Turn it off and on to ask again.'
            : 'Off: "call Sam" opens the dialer with the number for you to tap. On: Haley places the call.'),
        value: _on,
        onChanged: _set,
      );
}
