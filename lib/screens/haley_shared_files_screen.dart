import '../widgets/haley_loading.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../services/haley_shared_files.dart';
import '../services/notes_knowledge_service.dart';
import '../services/haley_media_studio_engine.dart';
import '../widgets/haley_picture_viewer.dart';
import 'settings/haley_document_screen.dart';

/// Files shared to Haley from other apps. Each waits for the owner's tap:
/// open in the private document reader, view a picture, or remove it.
class HaleySharedFilesScreen extends StatefulWidget {
  const HaleySharedFilesScreen({super.key, this.files});

  final HaleySharedFiles? files;

  @override
  State<HaleySharedFilesScreen> createState() => _HaleySharedFilesScreenState();
}

class _HaleySharedFilesScreenState extends State<HaleySharedFilesScreen> {
  late final HaleySharedFiles _files =
      widget.files ?? HaleySharedFiles.instance;
  List<SharedFile> _list = const [];
  bool _loading = true;
  bool _opening = false;
  bool _removing = false;
  String? _note;

  @override
  void initState() {
    super.initState();
    _load();
  }

  Future<void> _load() async {
    final l = await _files.list();
    if (!mounted) return;
    setState(() {
      _list = l;
      _loading = false;
    });
  }

  IconData _icon(SharedKind k) => switch (k) {
    SharedKind.picture => Icons.image_outlined,
    SharedKind.pdf => Icons.picture_as_pdf_outlined,
    SharedKind.table => Icons.table_chart_outlined,
    SharedKind.text => Icons.notes_outlined,
    SharedKind.office => Icons.description_outlined,
    SharedKind.audio => Icons.audiotrack_outlined,
    SharedKind.video => Icons.movie_outlined,
    SharedKind.other => Icons.insert_drive_file_outlined,
  };

  Future<void> _read(SharedFile f) async {
    if (_opening) return;
    final nav = Navigator.of(context);
    setState(() {
      _opening = true;
      _note = 'Opening ${f.name}…';
    });
    try {
      final spoken = await _files.openInReader(
        f,
        present: (workspace) async {
          if (!mounted || !nav.mounted) return false;
          return HaleyDocumentScreen.present(nav, workspace);
        },
      );
      if (mounted) setState(() => _note = spoken);
    } finally {
      if (mounted) setState(() => _opening = false);
    }
  }

  /// Copy text (OCR for pictures and PDF pages) or save it as a note, which puts it in
  /// Haley's knowledge search. The tap is the owner's yes; nothing is saved otherwise.
  Future<void> _useText(SharedFile f, {required bool save}) async {
    if (_opening || _removing) return;
    setState(() {
      _opening = true;
      _note = 'Reading ${f.name} on this phone…';
    });
    try {
      final r = await _files.extractText(f);
      final text = r.text;
      if (text == null) {
        if (mounted) setState(() => _note = r.spoken);
        return;
      }
      if (save) {
        await NotesKnowledgeService.instance.addNote(title: f.name, content: text, tags: const ['shared']);
      } else {
        await Clipboard.setData(ClipboardData(text: text));
      }
      if (mounted) {
        setState(() => _note = save
            ? '${r.spoken} is saved in Notes, so Haley can find it when you ask.'
            : '${r.spoken}: text copied.');
      }
    } finally {
      if (mounted) setState(() => _opening = false);
    }
  }

  Future<void> _openMedia(SharedFile file) async {
    if (_opening || _removing) return;
    final route = ModalRoute.of(context);
    bool active() => mounted && (route == null || route.isCurrent);
    setState(() {
      _opening = true;
      _note = 'Opening ${file.name}…';
    });
    try {
      final path = await _files.mediaPath(file);
      if (!active()) return;
      final opened = path != null && await haleyStudio.openSharedCopy(
        id: file.id, path: path, title: file.name,
        video: file.kind == SharedKind.video, active: active,
      );
      if (active()) setState(() => _note = opened
          ? 'Opened a copy in Studio. Use Play to start.'
          : 'Haley could not open this audio or video in Studio.');
    } finally {
      if (mounted) setState(() => _opening = false);
    }
  }

  Future<void> _view(SharedFile f) async {
    final b = await _files.bytes(f.id);
    if (!mounted) return;
    if (b == null) {
      setState(() => _note = 'That picture is too large to show here.');
      return;
    }
    await HaleyPictureViewer.open(context, [b], 0);
  }

  Future<void> _reviewRemoval({SharedFile? file}) async {
    if (_removing || _opening) return;
    // Bind approval to the copies visible at the time of the prompt.
    final ids = file == null ? _list.map((f) => f.id).toList() : [file.id];
    if (ids.isEmpty) return;
    setState(() => _removing = true);
    try {
      final ok = await showDialog<bool>(
        context: context,
        builder: (c) => AlertDialog(
          title: Text(
            file == null
                ? 'Remove ${ids.length} shared files?'
                : 'Remove ${file.name}?',
          ),
          content: const Text(
            'This removes the inbox copies only. The originals and any Studio copies stay where they are.',
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(c, false),
              child: const Text('Cancel'),
            ),
            FilledButton(
              onPressed: () => Navigator.pop(c, true),
              child: const Text('Remove'),
            ),
          ],
        ),
      );
      if (ok != true || !mounted) return;
      var removed = 0;
      for (final id in ids) {
        if (await _files.remove(id)) removed++;
      }
      if (!mounted) return;
      setState(
        () => _note = removed == ids.length
            ? (removed == 1
                  ? 'Removed one shared copy.'
                  : 'Removed $removed shared copies.')
            : 'Haley removed $removed of ${ids.length} shared copies.',
      );
      await _load();
    } finally {
      if (mounted) setState(() => _removing = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(
        title: const Text('Shared with Haley'),
        actions: [
          if (_list.isNotEmpty)
            IconButton(
              tooltip: 'Remove all',
              icon: const Icon(Icons.delete_sweep_outlined),
              onPressed: _removing ? null : () => _reviewRemoval(),
            ),
        ],
      ),
      body: _loading
          ? const HaleyLoading('Loading shared files')
          : ListView(
              children: [
                if (_note != null)
                  Padding(
                    padding: const EdgeInsets.all(16),
                    child: Text(_note!),
                  ),
                if (_list.isEmpty)
                  const Padding(
                    padding: EdgeInsets.all(24),
                    child: Text(
                      'Nothing here yet. In any app, tap Share and pick Haley to send pictures, PDFs or several files at once.',
                    ),
                  ),
                for (final f in _list)
                  ListTile(
                    leading: Icon(_icon(f.kind)),
                    title: Text(
                      f.name,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                    ),
                    subtitle: Text(
                      '${f.kindWord}, ${f.sizeWords}${f.from.isEmpty ? '' : ', from ${f.from}'}',
                    ),
                    onTap: f.readable
                        ? () => _read(f)
                        : f.playable
                        ? () => _openMedia(f)
                        : null,
                    trailing: Row(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        if (f.kind == SharedKind.picture)
                          IconButton(
                            tooltip: 'View',
                            icon: const Icon(Icons.visibility_outlined),
                            onPressed: () => _view(f),
                          ),
                        if (f.playable)
                          IconButton(
                            tooltip: 'Open ${f.name} in Studio',
                            icon: const Icon(Icons.play_circle_outline),
                            onPressed: _opening || _removing ? null : () => _openMedia(f),
                          ),
                        if (f.readable)
                          PopupMenuButton<bool>(
                            tooltip: 'Use the text of ${f.name}',
                            enabled: !_opening && !_removing,
                            onSelected: (save) => _useText(f, save: save),
                            itemBuilder: (_) => const [
                              PopupMenuItem(value: false, child: Text('Copy text')),
                              PopupMenuItem(value: true, child: Text('Save to notes')),
                            ],
                          ),
                        if (f.readable)
                          IconButton(
                            tooltip: 'Read',
                            icon: const Icon(Icons.chrome_reader_mode_outlined),
                            onPressed: () => _read(f),
                          ),
                        IconButton(
                          tooltip: 'Remove ${f.name}',
                          icon: const Icon(Icons.close),
                          onPressed: _removing
                              ? null
                              : () => _reviewRemoval(file: f),
                        ),
                      ],
                    ),
                  ),
              ],
            ),
    );
  }
}
