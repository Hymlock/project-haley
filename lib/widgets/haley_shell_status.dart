import '../theme/app_theme.dart';
import 'package:flutter/material.dart';

import '../services/haley_shell.dart';
import '../theme/haley_look.dart';

/// The shell route at a glance (owner, Dec 10: "I need to know when it's connected and when
/// it's not"): the owner's switch, whether a shell is connected right now and which one, and
/// the one-tap reconnect. Shown in Skills and in Permissions, the same widget in both.
class HaleyShellStatus extends StatefulWidget {
  const HaleyShellStatus({super.key});

  @override
  State<HaleyShellStatus> createState() => _HaleyShellStatusState();
}

class _HaleyShellStatusState extends State<HaleyShellStatus> {
  bool _on = false;
  bool _checking = true;
  Map<String, Object?> _status = const {};
  String? _backend;
  String? _note;

  @override
  void initState() {
    super.initState();
    _read();
  }

  Future<void> _read() async {
    if (!mounted) return;
    setState(() => _checking = true);
    final on = await HaleyShell.on();
    final status = await HaleyShell.status();
    final backend = on ? await HaleyShell.backend() : null;
    final now = await HaleyShell.status();
    if (!mounted) return;
    setState(() {
      _on = on;
      _status = now.isEmpty ? status : now;
      _backend = backend;
      _checking = false;
    });
  }

  Future<void> _reconnect() async {
    setState(() {
      _checking = true;
      _note = null;
    });
    final ok = await HaleyShell.restart();
    await _read();
    if (mounted) setState(() => _note = ok || _backend != null ? 'Connected.' : HaleyShell.why(_status));
  }

  Future<void> _keepOffline(bool on) async {
    setState(() {
      _checking = true;
      _note = null;
    });
    final ok = await HaleyShell.keepOffline(on);
    await _read();
    if (mounted && !ok) {
      setState(() => _note = on
          ? 'Saved, but the shell has to be connected first. Tap Reconnect.'
          : 'Saved, but the port could not be closed now. It closes when the phone restarts.');
    }
  }

  /// Off, connected (which shell), or on but not connected and why.
  static ({String line, Color color}) describe(bool on, String? backend, Map<String, Object?> status) {
    if (!on) return (line: 'Shell route: OFF. Shortcuts by name and shell switches are not used.', color: Colors.grey);
    if (backend != null) {
      return (line: "Shell route: ON, CONNECTED (${backend == 'built-in' ? "Haley's own shell" : 'Shizuku'}).", color: Colors.green);
    }
    final why = HaleyShell.why(status);
    return (line: 'Shell route: ON, NOT CONNECTED. $why', color: Colors.orange);
  }

  @override
  Widget build(BuildContext context) {
    final small = Theme.of(context).textTheme.bodySmall?.copyWith(fontSize: HaleyDesign.small, height: 1.35);
    final d = describe(_on, _backend, _status);
    final paired = _status['paired'] == true;
    return Column(
      key: const ValueKey('haley-shell-status-panel'),
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        SwitchListTile(
          key: const ValueKey('haley-skill-shell'),
          contentPadding: EdgeInsets.zero,
              title: const Text('Shell route'),
          subtitle: Text(
            "Lets Haley use the phone's own shell: her built-in shell (paired once, no PC) or Shizuku. That is how she starts home-screen shortcuts by name and flips Wi-Fi, Bluetooth and similar switches.",
          ),
          value: _on,
          onChanged: (on) async {
            await HaleyShell.turn(on);
            await _read();
          },
        ),
        Row(
          children: [
            Icon(Icons.circle, size: 12, color: d.color.ink(context), semanticLabel: ''),
            const SizedBox(width: 8),
            Expanded(
              child: Text(_checking ? 'Checking the shell…' : d.line,
                  key: const ValueKey('haley-shell-status'), style: small?.copyWith(fontWeight: FontWeight.w600)),
            ),
          ],
        ),
        if (_on && paired)
          SwitchListTile(
            key: const ValueKey('haley-shell-offline'),
            contentPadding: EdgeInsets.zero,
            title: const Text('Keep the shell without Wi-Fi'),
            subtitle: const Text(
              "Stays connected without Wi-Fi until the phone restarts. After a restart she connects again by herself once the phone is on Wi-Fi. While it is on, this phone's debugging service also answers on the networks the phone joins; only a computer you have allowed can use it.",
            ),
            value: _status['offlinePort'] == true,
            onChanged: _checking ? null : _keepOffline,
          ),
        // The switch is only a wish until the shell has connected once since the phone started.
        if (_on && paired && _status['offlinePort'] == true && _status['kept'] == false)
          Padding(
            padding: const EdgeInsets.only(bottom: 4),
            child: Text(
              _status['wifi'] == true
                  ? 'Not kept yet. Tap Reconnect now, while you have Wi-Fi, and it is kept until the phone restarts.'
                  : 'Not kept: the phone restarted since it was. On Wi-Fi again, tap Reconnect once and it is kept until the next restart.',
              key: const ValueKey('haley-shell-not-kept'),
              style: small,
            ),
          ),
        if (_note != null) Padding(padding: const EdgeInsets.only(top: 4), child: Text(_note!, style: small)),
        Wrap(
          spacing: 8,
          children: [
            if (_on && _backend == null && paired)
              FilledButton(
                key: const ValueKey('haley-shell-restart'),
                onPressed: _checking ? null : _reconnect,
                child: const Text('Reconnect (one tap)'),
              ),
            if (_on && _status.isNotEmpty && !paired)
              OutlinedButton(
                key: const ValueKey('haley-shell-pair'),
                onPressed: () async {
                  final started = await HaleyShell.pairStart();
                  await _read();
                  final why = started ? null : await HaleyShell.pairFailed();
                  if (mounted) setState(() => _note = why);
                },
                child: const Text("Pair Haley's own shell"),
              ),
            TextButton(onPressed: _checking ? null : _read, child: const Text('Check the shell')),
          ],
        ),
        if (_on && _status.isNotEmpty && !paired)
          Text(
            "Pairing, once: tap the button, then in Developer options open Wireless debugging and choose 'Pair device with pairing code'. Type the six digits into Haley's notification, or say 'pairing code' and the digits to her.",
            style: small,
          ),
      ],
    );
  }
}
