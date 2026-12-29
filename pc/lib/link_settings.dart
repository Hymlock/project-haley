import 'dart:async';
import 'package:flutter/material.dart';
import 'package:haley_core/link_net.dart';
import 'package:haley_link/pc_store.dart';

class LinkSettings extends StatefulWidget {
  const LinkSettings({super.key});
  @override
  State<LinkSettings> createState() => _LinkSettingsState();
}

class _LinkSettingsState extends State<LinkSettings> {
  late final PcLink link;
  String? error;
  bool ready = false;
  final input = TextEditingController();
  @override
  void initState() {
    super.initState();
    link = PcLink(confirm, () {
      if (mounted) setState(() {});
    });
    link.start().then(
      (_) {
        if (mounted)
          setState(() => ready = true);
        else
          link.stop();
      },
      onError: (_) {
        if (mounted)
          setState(
            () => error = 'Windows could not open protected sync storage.',
          );
      },
    );
  }

  @override
  void dispose() {
    link.stop();
    input.dispose();
    super.dispose();
  }

  Future<bool> confirm(String code) async {
    if (!mounted) return false;
    return await showDialog<bool>(
          context: context,
          builder: (ctx) => AlertDialog(
            title: Text('Match code $code'),
            content: const Text(
              'Confirm only if your phone shows the same code. Both devices will share memory, portable settings and conversation history.',
            ),
            actions: [
              TextButton(
                onPressed: () => Navigator.pop(ctx, false),
                child: const Text('Cancel'),
              ),
              FilledButton(
                onPressed: () => Navigator.pop(ctx, true),
                child: const Text('Codes match'),
              ),
            ],
          ),
        ) ??
        false;
  }

  Future<void> run(String text) async {
    try {
      final message = await link.command(text);
      if (mounted) setState(() => error = message);
    } catch (_) {
      if (mounted) setState(() => error = 'Could not apply this change.');
    }
  }

  Future<void> listen() async {
    try {
      final words = await windowsSpeech();
      if (mounted && words.toLowerCase().contains('sync'))
        await run(words.replaceFirst(RegExp(r'[.!?]+$'), ''));
    } catch (_) {
      if (mounted)
        setState(
          () => error =
              'Allow microphone access and install Windows offline speech recognition.',
        );
    }
  }

  @override
  Widget build(BuildContext context) {
    if (!ready) return Text(error ?? 'Checking sync settings…');
    final p = link.policy;
    return ExpansionTile(
      title: const Text('Sync with my phone'),
      subtitle: Text(link.status),
      children: [
        if (error != null) SelectableText(error!),
        FilledButton(
          onPressed: () => run('pair'),
          child: const Text('Pair a phone'),
        ),
        if (link.peer.until != null) SelectableText(link.peer.id),
        for (final id in link.peer.links.keys)
          ListTile(
            title: Text('Phone ${id.substring(0, 8)}'),
            trailing: TextButton(
              onPressed: () async {
                if (await confirmRemoval(context)) await run('revoke $id');
              },
              child: const Text('Revoke'),
            ),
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
            onChanged: (v) => run('turn ${v ? 'on' : 'off'} ${e.key} for sync'),
          ),
        if (link.network['name'] != null)
          Text('Current network: ${link.network['name']}'),
        for (final verb in ['Allow', 'Block', 'Unblock'])
          TextButton(
            onPressed: () => run('$verb this network for sync'),
            child: Text('$verb this network'),
          ),
        Text(
          'Allowed: ${p.chosen.join(', ')}\nBlocked: ${p.blocked.join(', ')}',
        ),
        TextButton(
          onPressed: listen,
          child: const Text('Speak a sync setting'),
        ),
        TextField(
          controller: input,
          decoration: const InputDecoration(
            labelText: 'Remember subject = value, or forget subject',
          ),
          onSubmitted: (s) {
            if (RegExp(r'^(remember |forget )').hasMatch(s)) run(s);
            input.clear();
          },
        ),
        for (final row in link.peer.replica.records.values)
          ListTile(
            title: Text(switch (row['type']) {
              'episodes' => row['value']['u'] as String,
              'summaries' => row['value']['day'] as String,
              _ => row['subject'] as String,
            }),
            subtitle: Text(switch (row['type']) {
              'episodes' => row['value']['h'] as String,
              'summaries' => row['value']['topics'] as String,
              _ => '${row['value']}',
            }),
          ),
        if (link.state.containsKey('undo'))
          TextButton(
            onPressed: () async {
              if (await confirmRemoval(context)) await run('undo');
            },
            child: const Text('Undo first merge and unpair'),
          ),
      ],
    );
  }

  Future<bool> confirmRemoval(BuildContext context) async =>
      await showDialog<bool>(
        context: context,
        builder: (ctx) => AlertDialog(
          title: const Text('Remove this connection?'),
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
