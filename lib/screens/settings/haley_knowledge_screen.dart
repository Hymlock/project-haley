// Knowledge and memory: search everything Haley has indexed on this phone
// (notes, saved scans and the approved folder) and see
// which folder each hit came from. Refresh re-reads changed files only.
import 'package:flutter/material.dart';

import '../../services/haley_work.dart';
import '../../services/haley_knowledge.dart';
import 'haley_memory_hub_sheet.dart';

class HaleyKnowledgeScreen extends StatefulWidget {
  const HaleyKnowledgeScreen({super.key, this.knowledge});
  final HaleyKnowledge? knowledge;

  @override
  State<HaleyKnowledgeScreen> createState() => _HaleyKnowledgeScreenState();
}

class _HaleyKnowledgeScreenState extends State<HaleyKnowledgeScreen> {
  late final HaleyKnowledge _k = widget.knowledge ?? HaleyKnowledge.instance;
  final _query = TextEditingController();
  List<KnowledgeHit>? _hits;
  KnowledgeStatus? _status;
  String _note = '';
  bool _busy = false;

  @override
  void initState() {
    super.initState();
    _loadStatus();
  }

  @override
  void dispose() {
    _query.dispose();
    super.dispose();
  }

  Future<void> _loadStatus() async {
    final s = await _k.status();
    if (mounted) setState(() => _status = s);
  }

  Future<void> _refresh() async {
    if (_busy) return;
    setState(() => _busy = true);
    final note = await HaleyWork.show('Updating the search index', _k.refresh);
    if (!mounted) return;
    setState(() {
      _busy = false;
      _note = note;
    });
    await _loadStatus();
  }

  Future<void> _search() async {
    if (_busy) return;
    final q = _query.text.trim();
    if (q.isEmpty) return;
    setState(() => _busy = true);
    await _k.refreshIfStale();
    final hits = await _k.search(q, limit: 20);
    if (!mounted) return;
    setState(() {
      _busy = false;
      _hits = hits;
    });
    await _loadStatus();
  }

  Future<void> _clear() async {
    if (_busy) return;
    final ok = await showDialog<bool>(
      context: context,
      builder: (c) => AlertDialog(
        title: const Text('Empty the search index?'),
        content: const Text('Only the index is emptied. Your notes, files and conversations stay as they are, and Refresh builds it again.'),
        actions: [
          TextButton(onPressed: () => Navigator.pop(c, false), child: const Text('Cancel')),
          FilledButton(onPressed: () => Navigator.pop(c, true), child: const Text('Empty')),
        ],
      ),
    );
    if (ok != true || !mounted || _busy) return;
    setState(() => _busy = true);
    final cleared = await _k.clear();
    if (!mounted) return;
    setState(() {
      _busy = false;
      if (cleared) _hits = null;
      _note = cleared ? 'The index is empty.' : 'Haley could not empty the index.';
    });
    await _loadStatus();
  }

  static IconData _icon(String kind) => switch (kind) {
        'note' => Icons.sticky_note_2_outlined,
        'conversation' => Icons.forum_outlined,
        'scan' => Icons.document_scanner_outlined,
        'pdf' => Icons.picture_as_pdf_outlined,
        'spreadsheet' => Icons.table_chart_outlined,
        'picture' => Icons.image_outlined,
        _ => Icons.description_outlined,
      };

  static String _date(DateTime d) =>
      '${d.year}-${d.month.toString().padLeft(2, '0')}-${d.day.toString().padLeft(2, '0')}';

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final s = _status;
    return Scaffold(
      appBar: AppBar(
        title: const Text('Knowledge search'),
        actions: [
          IconButton(tooltip: 'Refresh the index', icon: const Icon(Icons.refresh), onPressed: _busy ? null : _refresh),
          IconButton(tooltip: 'Empty the index', icon: const Icon(Icons.delete_sweep_outlined), onPressed: _busy ? null : _clear),
        ],
      ),
      body: ListView(padding: const EdgeInsets.all(16), children: [
        TextField(
          controller: _query,
          textInputAction: TextInputAction.search,
          onSubmitted: (_) => _search(),
          decoration: InputDecoration(
            labelText: 'Search notes, scans and the Haley folder',
            suffixIcon: IconButton(tooltip: 'Search', icon: const Icon(Icons.search), onPressed: _busy ? null : _search),
          ),
        ),
        const SizedBox(height: 8),
        Align(
          alignment: Alignment.centerLeft,
          child: TextButton.icon(
            icon: const Icon(Icons.forum_outlined),
            label: const Text('Search conversations in Memory'),
            onPressed: _busy ? null : () {
              final query = _query.text.trim();
              HaleyMemoryHubSheet.open(context, query: query.length <= 120 ? query : '');
            },
          ),
        ),
        if (_busy) const LinearProgressIndicator(),
        Text(
          s == null
              ? 'The index is not available on this build.'
              : '${s.total} items indexed (${s.engine}) · '
                  '${s.folderIndexed == null ? 'folder not read yet' : 'folder read ${_date(s.folderIndexed!)}'}. '
                  'Everything stays on this phone.',
          style: theme.textTheme.bodySmall,
        ),
        if (_note.isNotEmpty) Card(child: Padding(padding: const EdgeInsets.all(12), child: Text(_note))),
        const SizedBox(height: 8),
        if (_hits != null && _hits!.isEmpty) const Text('Nothing found. Try fewer or different words.'),
        for (final h in _hits ?? const <KnowledgeHit>[])
          Card(
            child: ListTile(
              leading: Icon(_icon(h.kind)),
              title: Text(h.name, maxLines: 2, overflow: TextOverflow.ellipsis),
              subtitle: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                Text('${h.folder}${h.modified == null ? '' : ' · ${_date(h.modified!)}'}', style: theme.textTheme.labelSmall),
                if (h.snippet.trim().isNotEmpty) Text(h.snippet.replaceAll(RegExp(r'\s+'), ' '), maxLines: 3, overflow: TextOverflow.ellipsis),
              ]),
            ),
          ),
      ]),
    );
  }
}
