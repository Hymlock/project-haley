import 'package:flutter/material.dart';
import 'package:haley_core/link_net.dart';
import 'package:haley_core/link_wire.dart';
import '../../services/haley_pc_link.dart';

class HaleyLinkTile extends StatefulWidget {
  const HaleyLinkTile({super.key});
  @override
  State<HaleyLinkTile> createState() => _HaleyLinkTileState();
}

class _HaleyLinkTileState extends State<HaleyLinkTile> {
  final link = HaleyPcLink.instance;
  final address = TextEditingController();
  String status = 'Tap to check connection';
  ConnectionPolicy? policy;
  Json net = {};
  List<String> devices = [];
  bool busy = false, undo = false;
  @override
  void dispose() {
    address.dispose();
    super.dispose();
  }

  Future<bool> confirm(String title, String message) async {
    if (!mounted) return false;
    return await showDialog<bool>(
          context: context,
          builder: (ctx) => AlertDialog(
            title: Text(title),
            content: Text(message),
            actions: [
              TextButton(
                onPressed: () => Navigator.pop(ctx, false),
                child: const Text('Cancel'),
              ),
              FilledButton(
                onPressed: () => Navigator.pop(ctx, true),
                child: const Text('Confirm'),
              ),
            ],
          ),
        ) ??
        false;
  }

  Future<void> run([String? action, String? device]) async {
    if (busy) return;
    setState(() => busy = true);
    final answer = action == null
        ? null
        : await link.run(
            action,
            remote: device,
            approve: (code) => confirm(
              'Match code $code',
              'Confirm only if your PC shows this code. Share memory, portable settings and conversation history with this PC?',
            ),
          );
    final result = await link.run(
      'status',
      show: (state, p, n) {
        policy = p;
        net = n;
        devices = (state['links'] as Map).keys.cast<String>().toList();
        undo = state.containsKey('undo');
      },
    );
    if (mounted)
      setState(() {
        busy = false;
        status = answer ?? result;
      });
  }

  @override
  Widget build(BuildContext context) {
    final p = policy;
    return ExpansionTile(
      key: const PageStorageKey('haley-pc-link'),
      leading: const Icon(Icons.sync),
      title: const Text('Sync with my PC'),
      subtitle: Text(status),
      onExpansionChanged: (open) {
        if (open) run();
      },
      children: [
        if (busy) const LinearProgressIndicator(),
        if (p != null) ...[
          for (final id in devices)
            ListTile(
              title: Text('PC ${id.substring(0, 8)}'),
              trailing: TextButton(
                onPressed: () async {
                  if (await confirm(
                    'Revoke this PC?',
                    'It will no longer receive changes.',
                  ))
                    await run('revoke my pc', id);
                },
                child: const Text('Revoke'),
              ),
            ),
          TextField(
            controller: address,
            decoration: const InputDecoration(labelText: 'PC pairing address'),
          ),
          FilledButton(
            onPressed: busy
                ? null
                : () => run('pair with my pc', address.text.trim()),
            child: const Text('Compare codes'),
          ),
          for (final entry in {
            'Chosen networks only': NetworkMode.chosen,
            'Any Wi-Fi': NetworkMode.wifi,
            'Any connection': NetworkMode.any,
          }.entries)
            ListTile(
              title: Text(entry.key),
              leading: Icon(
                p.mode == entry.value
                    ? Icons.radio_button_checked
                    : Icons.radio_button_off,
              ),
              onTap: () => run('sync on ${entry.key}'),
            ),
          for (final e in {
            'mobile data': p.mobile,
            'roaming': p.roaming,
            'charging only': p.charging,
          }.entries)
            SwitchListTile(
              title: Text(e.key),
              value: e.value,
              onChanged: (v) =>
                  run('turn ${v ? 'on' : 'off'} ${e.key} for sync'),
            ),
          Text(
            net['name'] == null
                ? 'Network name unavailable. Check Wi-Fi and location access.'
                : 'Current network: ${net['name']}',
          ),
          Wrap(
            children: [
              for (final verb in ['Allow', 'Block', 'Unblock'])
                TextButton(
                  onPressed: () => run('$verb this network for sync'),
                  child: Text('$verb this network'),
                ),
            ],
          ),
          Text(
            'Allowed: ${p.chosen.join(', ')}\nBlocked: ${p.blocked.join(', ')}',
          ),
          if (devices.isNotEmpty)
            TextButton(
              onPressed: () => run('sync with my pc'),
              child: const Text('Sync now'),
            ),
          if (undo)
            TextButton(
              onPressed: () async {
                if (await confirm(
                  'Undo the first merge?',
                  'Unpair devices and restore the snapshot. Forgotten memories stay forgotten.',
                ))
                  await run('undo the pc merge');
              },
              child: const Text('Undo first merge'),
            ),
        ],
      ],
    );
  }
}
