import '../theme/app_theme.dart';
import 'haley_loading.dart';
// Output history on the Haley screen: a row of the newest things Haley made, and the full
// list grouped by day. Removing a link here never deletes the output itself.
import '../theme/haley_look.dart';

import 'package:flutter/material.dart';

import '../screens/pipeline_studio/pipeline_studio_screen.dart';
import '../services/haley_app_control.dart';
import 'dart:async';

import '../services/haley_output_history.dart';
import '../services/haley_run.dart';
import '../services/jarvis_service.dart';
import 'haley_run_card.dart';
import '../services/haley_pictures.dart';

Color get _cyan => haleyAccent;

IconData outputIcon(OutputKind kind) => switch (kind) {
      OutputKind.picture => Icons.image_outlined,
      OutputKind.sound => Icons.graphic_eq_outlined,
      OutputKind.song => Icons.music_note_outlined,
      OutputKind.recording => Icons.mic_none_outlined,
      OutputKind.video => Icons.movie_outlined,
      OutputKind.document => Icons.description_outlined,
      OutputKind.code => Icons.code_outlined,
      OutputKind.workflow => Icons.account_tree_outlined,
      OutputKind.steps => Icons.checklist_outlined,
    };

/// Opens an output in the viewer that fits it. [openPage] and [say] are the Haley screen's
/// own page opener and typed route, so nothing here has a private path of its own.
class HaleyOutputOpener {
  const HaleyOutputOpener({required this.openPage, required this.say});

  final Future<bool> Function(AppPage page) openPage;
  final void Function(String request) say;

  /// True when something was shown.
  Future<bool> open(BuildContext context, OutputLink link) async {
    switch (link.kind) {
      case OutputKind.picture:
        final bytes = await link.pictureBytes();
        if (bytes == null || !context.mounted) return false;
        // As a card over the screen (owner, Dec 6), so several pictures can be open at
        // once; the card's own button takes it full screen and back.
        haleyPictureBoard.show(bytes, link.title);
        return true;
      case OutputKind.sound || OutputKind.song when link.path == null:
        return openPage(AppPage.audio);
      case OutputKind.sound || OutputKind.song || OutputKind.recording || OutputKind.video:
        say('open the audio studio');
        return true;
      case OutputKind.document:
        return openPage(AppPage.documents);
      case OutputKind.code:
        say('open my coding projects');
        return true;
      case OutputKind.workflow:
        await Navigator.of(context).push(MaterialPageRoute<void>(builder: (_) => const PipelineStudioScreen()));
        return true;
      case OutputKind.steps:
        // The same card as in the conversation, read from the same record: nothing reruns.
        final run = HaleyRuns.instance.runs.where((r) => r.id == link.catalogId).firstOrNull;
        if (run == null) return false;
        unawaited(showModalBottomSheet<void>(
          context: context,
          backgroundColor: Colors.black,
          isScrollControlled: true,
          builder: (_) => SafeArea(
            child: SingleChildScrollView(
              padding: const EdgeInsets.symmetric(vertical: 12),
              child: HaleyDark(page: false, child: HaleyRunCard(run: run, accent: haleyAccent, onResult: JarvisService.instance.openResult)),
            ),
          ),
        ));
        return true;
    }
  }
}

/// The newest outputs as chips, with "See all" at the end. Empty until Haley has made something.
class HaleyOutputRow extends StatelessWidget {
  const HaleyOutputRow({super.key, required this.opener, this.history, this.shown = 8});

  final HaleyOutputOpener opener;
  final HaleyOutputHistory? history;
  final int shown;

  @override
  Widget build(BuildContext context) {
    final h = history ?? HaleyOutputHistory.instance;
    return ListenableBuilder(
      listenable: h,
      builder: (context, _) => FutureBuilder<List<OutputLink>>(
        future: h.links(),
        builder: (context, snap) {
          final links = snap.data ?? const <OutputLink>[];
          if (links.isEmpty) return const SizedBox.shrink();
          return Container(
            color: Colors.black,
            height: 48 + (MediaQuery.textScalerOf(context).scale(14) - 14).clamp(0.0, 28.0),
            child: ListView(
              key: const ValueKey('haley-output-row'),
              scrollDirection: Axis.horizontal,
              padding: const EdgeInsets.symmetric(horizontal: 12),
              children: [
                for (final link in links.take(shown))
                  Padding(
                    padding: const EdgeInsets.only(right: 8),
                    child: ActionChip(
                      avatar: Icon(outputIcon(link.kind), size: 16, color: _cyan),
                      label: ConstrainedBox(
                        constraints: const BoxConstraints(maxWidth: 150),
                        child: Text(link.title, maxLines: 1, overflow: TextOverflow.ellipsis),
                      ),
                      labelStyle: const TextStyle(color: Colors.white, fontSize: HaleyDesign.small),
                      backgroundColor: _cyan.withValues(alpha: 0.08),
                      side: BorderSide(color: _cyan.withValues(alpha: 0.35)),
                      tooltip: 'Open ${link.kind.word}: ${link.title}',
                      onPressed: () => opener.open(context, link),
                    ),
                  ),
                ActionChip(
                  avatar: Icon(Icons.history, size: 16, color: _cyan),
                  label: const Text('See all'),
                  labelStyle: TextStyle(color: _cyan, fontSize: HaleyDesign.small),
                  backgroundColor: Colors.transparent,
                  side: BorderSide(color: _cyan.withValues(alpha: 0.35)),
                  onPressed: () => Navigator.of(context).push(MaterialPageRoute<void>(
                    builder: (_) => HaleyOutputHistoryScreen(opener: opener, history: h),
                  )),
                ),
              ],
            ),
          );
        },
      ),
    );
  }
}

/// The whole history, grouped by day, newest first.
class HaleyOutputHistoryScreen extends StatefulWidget {
  const HaleyOutputHistoryScreen({super.key, required this.opener, this.history, this.now});

  final HaleyOutputOpener opener;
  final HaleyOutputHistory? history;
  final DateTime Function()? now;

  static String retentionLabel(int days) => days == 0 ? 'Keep until I clear it' : 'Keep $days days';

  @override
  State<HaleyOutputHistoryScreen> createState() => _HistoryState();
}

class _HistoryState extends State<HaleyOutputHistoryScreen> {
  static const tabs = ['All', 'Pictures', 'Audio', 'Videos', 'Files', 'Studio'];
  int selected = 0;

  int tab(OutputKind kind) => switch (kind) {
    OutputKind.picture => 1,
    OutputKind.song || OutputKind.sound || OutputKind.recording => 2,
    OutputKind.video => 3,
    OutputKind.document || OutputKind.code => 4,
    OutputKind.workflow || OutputKind.steps => 5,
  };

  @override
  Widget build(BuildContext context) {
    final h = widget.history ?? HaleyOutputHistory.instance;
    return DefaultTabController(length: tabs.length, child: HaleyDark(child: Builder(builder: (context) => Scaffold(
      backgroundColor: const Color(0xFF05080E),
      appBar: AppBar(
        backgroundColor: Colors.transparent,
        foregroundColor: _cyan,
        title: const Text('Output history'),
        bottom: TabBar(
          isScrollable: true,
          tabAlignment: TabAlignment.start,
          labelColor: _cyan,
          unselectedLabelColor: Colors.white70,
          tabs: [for (final name in tabs) Tab(text: name)],
          onTap: (i) => setState(() => selected = i),
        ),
        actions: [
          FutureBuilder<int>(
            future: h.retentionDays(),
            builder: (context, snap) => PopupMenuButton<int>(
              tooltip: 'How long links are kept',
              icon: const Icon(Icons.schedule),
              initialValue: snap.data ?? 0,
              onSelected: h.setRetentionDays,
              itemBuilder: (_) => [
                for (final d in HaleyOutputHistory.retentionChoices) PopupMenuItem(value: d, child: Text(HaleyOutputHistoryScreen.retentionLabel(d))),
              ],
            ),
          ),
          IconButton(
            tooltip: 'Clear history',
            icon: const Icon(Icons.delete_sweep_outlined),
            onPressed: () async {
              final yes = await showDialog<bool>(
                context: context,
                builder: (d) => AlertDialog(
                  title: const Text('Clear the history?'),
                  content: const Text(
                    'This removes the links only. Everything Haley made stays in your Haley library until you delete it there.',
                  ),
                  actions: [
                    TextButton(onPressed: () => Navigator.pop(d, false), child: const Text('Cancel')),
                    FilledButton(onPressed: () => Navigator.pop(d, true), child: const Text('Clear links')),
                  ],
                ),
              );
              if (yes == true) await h.clear();
            },
          ),
        ],
      ),
      body: ListenableBuilder(
        listenable: h,
        builder: (context, _) => FutureBuilder<List<OutputLink>>(
          future: h.links(),
          builder: (context, snap) {
            if (snap.hasError) {
              return Center(child: TextButton.icon(
                onPressed: () => setState(() {}),
                icon: const Icon(Icons.refresh),
                label: const Text('Couldn’t load history. Try again'),
              ));
            }
            if (!snap.hasData) {
              return const HaleyLoading('Loading history');
            }
            final visible = snap.data!.where((link) => selected == 0 || tab(link.kind) == selected);
            final groups = HaleyOutputHistory.byDay(visible.toList(), (widget.now ?? DateTime.now)());
            if (groups.isEmpty && selected != 0) {
              return Center(child: TextButton(
                onPressed: () {
                  DefaultTabController.of(context).animateTo(0);
                  setState(() => selected = 0);
                },
                child: const Text('Nothing here yet. Show all outputs'),
              ));
            }
            if (groups.isEmpty) {
              return const Center(
                child: Text('Nothing here yet. What Haley makes will be listed here.', style: TextStyle(color: Colors.white70)),
              );
            }
            return ListView(
              children: [
                for (final (label, links) in groups) ...[
                  Padding(
                    padding: const EdgeInsets.fromLTRB(16, 18, 16, 6),
                    child: Text(
                      label.toUpperCase(),
                      style: TextStyle(color: _cyan, fontFamily: 'monospace', fontSize: HaleyDesign.small),
                    ),
                  ),
                  for (final link in links)
                    ListTile(
                      leading: Icon(outputIcon(link.kind), color: _cyan),
                      title: Text(link.title, maxLines: 2, overflow: TextOverflow.ellipsis, style: const TextStyle(color: Colors.white)),
                      subtitle: Text(
                        '${link.kind.word}, ${TimeOfDay.fromDateTime(link.at).format(context)}',
                        style: const TextStyle(color: Colors.white54),
                      ),
                      trailing: IconButton(
                        tooltip: 'Remove this link (keeps the ${link.kind.word})',
                        icon: const Icon(Icons.link_off, color: Colors.white54),
                        onPressed: () async {
                          await h.remove(link.id);
                          if (!context.mounted) return;
                          ScaffoldMessenger.of(context).showSnackBar(SnackBar(
                            content: const Text('Link removed. Your work is still saved.'),
                            action: SnackBarAction(label: 'Undo', onPressed: () => h.restoreLink(link.id)),
                          ));
                        },
                      ),
                      onTap: () => widget.opener.open(context, link),
                    ),
                ],
                const Padding(
                  padding: EdgeInsets.all(16),
                  child: Text(
                    'Removing a link or clearing the history never deletes what Haley made. To delete the thing itself, ask Haley or use the Haley library.',
                    style: TextStyle(color: Colors.white70, fontSize: HaleyDesign.label),
                  ),
                ),
              ],
            );
          },
        ),
      ),
    ))));
  }
}
