import 'package:flutter/material.dart';

import '../services/haley_model_choices.dart';
import '../services/haley_model_finder.dart';
import '../services/haley_model_vault.dart';
import 'haley_rows.dart';

Future<T?> _sheet<T>(BuildContext context, Widget child) => showModalBottomSheet<T>(
      context: context,
      showDragHandle: true,
      isScrollControlled: true,
      useSafeArea: true,
      builder: (_) => child,
    );

/// Shown where models are chosen when a download address stopped working (owner, Dec 12: "it
/// notifies the user, in this location, if a link is broken. And it offers to allow them to fix it").
class HaleyBrokenLinks extends StatelessWidget {
  const HaleyBrokenLinks({super.key, required this.broken, required this.status, required this.onFixed, this.finder, this.vault});
  final Set<String> broken;
  final ModelVaultStatus status;
  final VoidCallback onFixed;
  final HaleyModelFinder? finder;
  final ModelVaultService? vault;

  @override
  Widget build(BuildContext context) {
    final items = [for (final id in broken) ?status.item(id)];
    if (items.isEmpty) return const SizedBox.shrink();
    Future<void> fix(ModelVaultItem i) async {
      await _sheet<void>(context, _Fix(item: i, finder: finder ?? HaleyModelFinder.instance, vault: vault ?? ModelVaultService.instance));
      onFixed();
    }

    return HaleyGroup(title: 'Needs fixing', rows: [
      for (final i in items)
        HaleyRow(
          key: ValueKey('broken-${i.id}'),
          wide: true,
          mark: Icons.link_off_rounded,
          tint: Colors.amber,
          title: i.title,
          state: (Icons.priority_high_rounded, 'Its download no longer works'),
          onTap: () => fix(i),
          control: HaleyButton('Fix', () => fix(i)),
        ),
    ]);
  }
}

class _Fix extends StatefulWidget {
  const _Fix({required this.item, required this.finder, required this.vault});
  final ModelVaultItem item;
  final HaleyModelFinder finder;
  final ModelVaultService vault;
  @override
  State<_Fix> createState() => _FixState();
}

class _FixState extends State<_Fix> {
  String _note = '';
  bool _busy = false, _typing = false;
  ({String url, String publisher})? _found;
  final _where = TextEditingController();

  @override
  void dispose() {
    _where.dispose();
    super.dispose();
  }

  Future<void> _run(Future<String?> Function() work) async {
    setState(() { _busy = true; _note = ''; });
    String? said;
    try {
      said = await work();
    } on Object {
      said = 'That did not work. Try again.';
    }
    if (mounted) setState(() { _busy = false; _note = said ?? ''; });
  }

  Future<String?> _search() async {
    if (widget.finder.closed case final why?) return why;
    _found = await widget.finder.elsewhere(widget.item);
    return _found == null
        ? 'Haley looked and did not find the same file anywhere else. Choose it on this phone, or give her its new location.'
        : 'Found the same file from ${_found!.publisher}. Its contents match exactly.';
  }

  Future<String?> _use(String where) async {
    final why = await widget.finder.use(widget.item, where);
    if (why == null && mounted) Navigator.pop(context);
    return why;
  }

  /// Looks on the phone first; the file picker only when it is not in the usual places.
  Future<String?> _onPhone() async {
    final here = (await widget.vault.scan())?.where((f) => f.id == widget.item.id).firstOrNull;
    final file = here ?? (await widget.vault.pick()).find;
    if (file == null) return null;
    if (file.id != widget.item.id) return '${file.name} is a different file.';
    final why = await widget.vault.import(file);
    if (why == null && mounted) Navigator.pop(context);
    return why;
  }

  @override
  Widget build(BuildContext context) => Padding(
        padding: EdgeInsets.fromLTRB(16, 0, 16, 16 + MediaQuery.viewInsetsOf(context).bottom),
        child: SingleChildScrollView(
          child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
            Text('Fix ${widget.item.title}', style: Theme.of(context).textTheme.titleLarge),
            const SizedBox(height: 8),
            const HaleySmall('Haley only accepts exactly the same file, so a replacement is safe.'),
            const SizedBox(height: 12),
            if (_busy) const LinearProgressIndicator(),
            if (_note.isNotEmpty) Padding(padding: const EdgeInsets.symmetric(vertical: 8), child: Text(_note)),
            if (_found case final f?)
              FilledButton(key: const ValueKey('fix-use'), onPressed: _busy ? null : () => _run(() => _use(f.url)), child: const Text('Use it'))
            else
              FilledButton(key: const ValueKey('fix-find'), onPressed: _busy ? null : () => _run(_search), child: const Text('Find it for me')),
            OutlinedButton(onPressed: _busy ? null : () => _run(_onPhone), child: const Text('Use a file on this phone')),
            if (!_typing)
              TextButton(onPressed: () => setState(() => _typing = true), child: const Text('Give a new location'))
            else
              TextField(
                controller: _where,
                autofocus: true,
                keyboardType: TextInputType.url,
                decoration: InputDecoration(
                  labelText: 'New location',
                  suffixIcon: IconButton(tooltip: 'Use this location', icon: const Icon(Icons.check), onPressed: _busy ? null : () => _run(() => _use(_where.text))),
                ),
                onSubmitted: (t) => _run(() => _use(t)),
              ),
          ]),
        ),
      );
}

/// Add new model: by name, from a link, from a file on the phone, from Haley's own list, or online.
/// It changes no pick. Returns what to tell the owner, or null.
Future<String?> showHaleyAddModel(
  BuildContext context, {
  required List<ModelChoice> all,
  required Future<void> Function(ModelChoice m) onListed,
  required VoidCallback onOnline,
  HaleyModelFinder? finder,
  ModelVaultService? vault,
}) =>
    _sheet<String>(
      context,
      _Add(all: all, onListed: onListed, onOnline: onOnline, finder: finder ?? HaleyModelFinder.instance, vault: vault ?? ModelVaultService.instance),
    );

class _Add extends StatefulWidget {
  const _Add({required this.all, required this.onListed, required this.onOnline, required this.finder, required this.vault});
  final List<ModelChoice> all;
  final Future<void> Function(ModelChoice m) onListed;
  final VoidCallback onOnline;
  final HaleyModelFinder finder;
  final ModelVaultService vault;
  @override
  State<_Add> createState() => _AddState();
}

class _AddState extends State<_Add> {
  final _asked = TextEditingController();
  bool _busy = false;
  String _note = '';
  List<FoundModel> _found = const [];
  List<({String name, String path, int size, String why})> _files = const [];
  static const _does = 'Conversation, Tools and steps, and Understanding requests';

  @override
  void dispose() {
    _asked.dispose();
    super.dispose();
  }

  Future<void> _run(Future<String> Function() work) async {
    if (_busy) return;
    FocusScope.of(context).unfocus();
    setState(() {
      _busy = true;
      _note = '';
      _found = const [];
      _files = const [];
    });
    String note;
    try {
      note = await work();
    } on Object {
      note = 'That did not work. Try again.';
    }
    if (mounted) setState(() { _busy = false; _note = note; });
  }

  Future<String> _search() async {
    if (_asked.text.trim().isEmpty) return 'Type a name or paste a link first.';
    final now = await widget.vault.status();
    if (widget.finder.closed case final why?) return why;
    _found = await widget.finder.find(_asked.text, now);
    return _found.isEmpty ? 'Nothing found. Try a shorter name.' : '';
  }

  Future<String> _look() async {
    final known = await widget.vault.scan();
    if (known == null) return 'Haley may not look through your files yet. Open Model Vault and tap the search there to allow it.';
    _files = widget.vault.lastOthers;
    return [
      if (known.isNotEmpty) 'Also here, and already on her list: ${known.map((f) => f.name).join(', ')}. Bring those in from Model Vault.',
      if (_files.isEmpty && known.isEmpty) 'No model files in Download, Documents or the main folder.',
    ].join(' ');
  }

  Future<bool> _sure(String title, String text, String yes) async =>
      await showDialog<bool>(
        context: context,
        builder: (c) => AlertDialog(title: Text(title), content: Text(text), actions: [
          TextButton(onPressed: () => Navigator.pop(c, false), child: const Text('Not now')),
          FilledButton(onPressed: () => Navigator.pop(c, true), child: Text(yes)),
        ]),
      ) ==
      true;

  Future<void> _addFound(FoundModel f) async {
    if (!await _sure('Add ${f.name}?',
        'From ${f.publisher}, ${vaultSize(f.size)}, on Wi-Fi. It can do $_does. Haley has not been tested with it. Your picks stay as they are.', 'Download')) {
      return;
    }
    final why = await widget.finder.add(f);
    if (!mounted) return;
    why == null ? Navigator.pop(context, 'Downloading ${f.name}. When it is here, tap Use on a job.') : setState(() => _note = why);
  }

  Future<void> _addFile(({String name, String path, int size, String why}) f) async {
    final name = HaleyModelFinder.fileTitle(f.name);
    if (!await _sure('Add $name?',
        '${vaultSize(f.size)}. It can do $_does. Haley moves the file into her own folder, so it is not kept twice. Your picks stay as they are.', 'Add')) {
      return;
    }
    final why = await widget.finder.addFile(f);
    if (!mounted) return;
    why == null ? Navigator.pop(context, 'Checking $name. When it is ready, tap Use on a job.') : setState(() => _note = why);
  }

  Widget _row(String name, String from, int size, String why, VoidCallback add) => ListTile(
        contentPadding: EdgeInsets.zero,
        enabled: why.isEmpty,
        title: Text(name),
        subtitle: Text([
          if (from.isNotEmpty) 'From $from.',
          if (size > 0) '${vaultSize(size)}.',
          why.isEmpty ? 'Runs on this phone.' : 'Not for this phone: $why',
        ].join(' ')),
        trailing: why.isEmpty ? const Icon(Icons.add_circle_outline, semanticLabel: 'Add') : null,
        onTap: add,
      );

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final listed = <String, ModelChoice>{
      for (final m in widget.all)
        if (!m.present && !m.online && m.blocked.isEmpty && m.downloads.isNotEmpty) m.name: m,
    };
    return Padding(
      padding: EdgeInsets.fromLTRB(16, 0, 16, 16 + MediaQuery.viewInsetsOf(context).bottom),
      child: ListView(shrinkWrap: true, children: [
        Text('Add new model', style: theme.textTheme.titleLarge),
        const SizedBox(height: 8),
        TextField(
          key: const ValueKey('add-model-text'),
          controller: _asked,
          textInputAction: TextInputAction.search,
          decoration: InputDecoration(
            labelText: 'Name or link',
            hintText: 'Qwen3 4B',
            suffixIcon: IconButton(tooltip: 'Search', icon: const Icon(Icons.search), onPressed: _busy ? null : () => _run(_search)),
          ),
          onSubmitted: (_) => _run(_search),
        ),
        if (_busy) const LinearProgressIndicator(),
        if (_note.isNotEmpty) Padding(padding: const EdgeInsets.symmetric(vertical: 8), child: Text(_note)),
        for (final f in _found) _row(f.name, f.publisher, f.size, f.why, () => _addFound(f)),
        for (final f in _files) _row(f.name, '', f.size, f.why, () => _addFile(f)),
        ListTile(
          contentPadding: EdgeInsets.zero,
          leading: const Icon(Icons.folder_open_outlined),
          title: const Text('Look for a file on this phone'),
          onTap: _busy ? null : () => _run(_look),
        ),
        ListTile(
          contentPadding: EdgeInsets.zero,
          leading: const Icon(Icons.cloud_outlined),
          title: const Text('An online model'),
          subtitle: const Text('From a provider you connect. It needs no room on this phone.'),
          onTap: () {
            Navigator.pop(context);
            widget.onOnline();
          },
        ),
        if (listed.isNotEmpty) ...[
          const SizedBox(height: 8),
          Text("From Haley's own list", style: theme.textTheme.titleMedium),
          for (final m in listed.values)
            _row(m.name, '', m.bytes, '', () {
              Navigator.pop(context);
              widget.onListed(m);
            }),
        ],
      ]),
    );
  }
}
