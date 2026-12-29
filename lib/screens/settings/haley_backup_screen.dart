// Backup and restore: one tap seals workflows, memory and settings with a
// passphrase; restoring shows what is inside and replaces only what the owner
// ticks. Sharing a backup file is its own tap (Android's share sheet).
import 'package:flutter/material.dart';
import 'package:share_plus/share_plus.dart';

import '../../services/haley_work.dart';
import '../../services/haley_backup.dart';
import '../../theme/haley_look.dart';

class HaleyBackupScreen extends StatefulWidget {
  const HaleyBackupScreen({super.key, this.backup});
  final HaleyBackup? backup;

  @override
  State<HaleyBackupScreen> createState() => _HaleyBackupScreenState();
}

class _HaleyBackupScreenState extends State<HaleyBackupScreen> {
  late final HaleyBackup _b = widget.backup ?? HaleyBackup.instance;
  List<BackupFile> _files = const [];
  bool _busy = false;
  String _note = '';

  @override
  void initState() {
    super.initState();
    _reload();
  }

  Future<void> _reload() async {
    final f = await _b.list();
    if (mounted) setState(() => _files = f);
  }

  Future<String?> _askPassphrase({required bool create}) async {
    final a = TextEditingController(), b = TextEditingController();
    String? error;
    final out = await showDialog<String>(
      context: context,
      builder: (c) => StatefulBuilder(
        builder: (c, set) => AlertDialog(
          title: Text(create ? 'Choose a passphrase' : 'Passphrase for this backup'),
          content: Column(mainAxisSize: MainAxisSize.min, children: [
            if (create)
              const Text('The backup is locked with it. Haley does not keep it, so if it is lost the backup cannot be opened.'),
            TextField(controller: a, obscureText: true, autofocus: true, decoration: const InputDecoration(labelText: 'Passphrase')),
            if (create) TextField(controller: b, obscureText: true, decoration: const InputDecoration(labelText: 'Type it again')),
            if (error != null) Padding(padding: const EdgeInsets.only(top: 8), child: Text(error!, style: TextStyle(color: Colors.redAccent.ink(context)))),
          ]),
          actions: [
            TextButton(onPressed: () => Navigator.pop(c), child: const Text('Cancel')),
            FilledButton(
              onPressed: () {
                if (create && a.text.length < HaleyBackup.minPassphrase) {
                  set(() => error = 'At least ${HaleyBackup.minPassphrase} characters.');
                } else if (create && a.text != b.text) {
                  set(() => error = 'The two do not match.');
                } else {
                  Navigator.pop(c, a.text);
                }
              },
              child: Text(create ? 'Back up' : 'Open'),
            ),
          ],
        ),
      ),
    );
    // The box is still fading out and its fields still read these; let go of them after that
    // (disposing at once broke the whole screen on the emulator, Dec 9).
    Future<void>.delayed(const Duration(seconds: 1), () {
      a.dispose();
      b.dispose();
    });
    return out;
  }

  Future<void> _create() async {
    final pass = await _askPassphrase(create: true);
    if (pass == null) return;
    setState(() => _busy = true);
    final r = await HaleyWork.show('Making your backup', () => _b.create(pass));
    if (!mounted) return;
    setState(() {
      _busy = false;
      _note = r.message;
    });
    await _reload();
  }

  Future<void> _restore(BackupFile f) async {
    final pass = await _askPassphrase(create: false);
    if (pass == null) return;
    setState(() => _busy = true);
    final r = await HaleyWork.show('Opening your backup', () => _b.open(f, pass));
    if (!mounted) return;
    setState(() => _busy = false);
    if (r.contents == null) {
      setState(() => _note = r.why!);
      return;
    }
    final c = r.contents!;
    final pick = {...c.parts.keys};
    final go = await showDialog<bool>(
      context: context,
      builder: (ctx) => StatefulBuilder(
        builder: (ctx, set) => AlertDialog(
          title: const Text('Restore from this backup?'),
          content: Column(mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.start, children: [
            if (c.created != null) Text('Made ${_when(c.created!)}.'),
            const Text('Ticked parts replace what Haley has now.'),
            for (final p in BackupPart.values)
              CheckboxListTile(
                contentPadding: EdgeInsets.zero,
                value: pick.contains(p),
                onChanged: c.parts.containsKey(p) ? (v) => set(() => v == true ? pick.add(p) : pick.remove(p)) : null,
                title: Text(p.title),
                subtitle: Text(c.parts.containsKey(p) ? '${c.count(p)} items' : 'Not in this backup'),
              ),
          ]),
          actions: [
            TextButton(onPressed: () => Navigator.pop(ctx, false), child: const Text('Cancel')),
            FilledButton(onPressed: pick.isEmpty ? null : () => Navigator.pop(ctx, true), child: const Text('Restore')),
          ],
        ),
      ),
    );
    if (go != true || !mounted) return;
    setState(() => _busy = true);
    final msg = await HaleyWork.show('Restoring your backup', () => _b.restore(c, pick));
    if (mounted) {
      setState(() {
        _busy = false;
        _note = msg;
      });
    }
  }

  Future<void> _delete(BackupFile f) async {
    final ok = await showDialog<bool>(
      context: context,
      builder: (c) => AlertDialog(
        title: const Text('Delete this backup?'),
        content: Text('${f.name} will be deleted. This cannot be undone.'),
        actions: [
          TextButton(onPressed: () => Navigator.pop(c, false), child: const Text('Cancel')),
          FilledButton(onPressed: () => Navigator.pop(c, true), child: const Text('Delete')),
        ],
      ),
    );
    if (ok == true) {
      await _b.delete(f);
      await _reload();
    }
  }

  static String _when(DateTime d) =>
      '${d.year}-${d.month.toString().padLeft(2, '0')}-${d.day.toString().padLeft(2, '0')} ${d.hour.toString().padLeft(2, '0')}:${d.minute.toString().padLeft(2, '0')}';

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return Scaffold(
      appBar: AppBar(title: const Text('Backup and restore')),
      body: AbsorbPointer(
        absorbing: _busy,
        child: ListView(padding: const EdgeInsets.all(16), children: [
          const Text('One file with your workflows, Haley\'s memory and your settings, locked with a passphrase. '
              'Passwords, tokens and keys are never put in it.'),
          const SizedBox(height: 12),
          FilledButton.icon(
            icon: _busy
                ? const SizedBox(width: 16, height: 16, child: CircularProgressIndicator(strokeWidth: 2))
                : const Icon(Icons.backup_outlined),
            label: const Text('Back up now'),
            onPressed: _create,
          ),
          if (_note.isNotEmpty) Card(child: Padding(padding: const EdgeInsets.all(12), child: Text(_note))),
          const SizedBox(height: 16),
          Text('Backups', style: theme.textTheme.titleSmall),
          if (_files.isEmpty) const Text('No backups yet. A .haleybackup file in Download shows up here too.'),
          for (final f in _files)
            Card(
              child: ListTile(
                title: Text(f.name),
                subtitle: Text('${_when(f.modified)} · ${(f.size / 1024).ceil()} KB${f.own ? '' : ' · in Download'}'),
                trailing: Wrap(children: [
                  IconButton(
                    tooltip: 'Share',
                    icon: const Icon(Icons.share_outlined),
                    onPressed: () => SharePlus.instance.share(ShareParams(files: [XFile(f.path)], text: 'Haley backup')),
                  ),
                  IconButton(tooltip: 'Restore', icon: const Icon(Icons.settings_backup_restore), onPressed: () => _restore(f)),
                  if (f.own) IconButton(tooltip: 'Delete', icon: const Icon(Icons.delete_outline), onPressed: () => _delete(f)),
                ]),
              ),
            ),
        ]),
      ),
    );
  }
}
