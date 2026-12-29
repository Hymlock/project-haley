import '../theme/app_theme.dart';
import 'package:flutter/material.dart';

import '../services/haley_run.dart';
import '../services/haley_work.dart';
import '../theme/haley_look.dart';

/// The queue card: "View steps · 1 of 2 done" under the conversation, opening to one row
/// per step with its true state. It reads and changes the same record Haley works from,
/// so Cancel, Skip and the answer buttons here are known to her at once.
class HaleyRunCard extends StatefulWidget {
  const HaleyRunCard({super.key, this.run, required this.accent, this.onResult});

  /// A given run (from Things Done); otherwise the newest run that earned a card.
  final HaleyRun? run;
  final Color accent;
  final void Function(Map<String, Object?> result)? onResult;

  @override
  State<HaleyRunCard> createState() => _HaleyRunCardState();
}

class _HaleyRunCardState extends State<HaleyRunCard> {
  bool _open = false;
  int? _seen;

  @override
  Widget build(BuildContext context) {
    return ListenableBuilder(
      listenable: Listenable.merge([HaleyRuns.instance, HaleyWork.others]),
      builder: (context, _) {
        // One queue: every run still going (from this request or earlier ones), in order.
        final queue = widget.run != null ? [widget.run!] : HaleyRuns.instance.queue;
        // Whatever else has a progress bar: downloads, backups, translations.
        final others = widget.run != null ? const <Map<String, Object?>>[] : HaleyWork.forCard(HaleyWork.others.value, runShowing: queue.isNotEmpty);
        if (queue.isEmpty && others.isEmpty) return const SizedBox.shrink();
        final steps = [for (final r in queue) ...r.steps];
        final done = steps.where((s) => s.state == RunState.done).length;
        final over = others.isEmpty && queue.every((r) => r.over);
        final allDone = done == steps.length;
        final needs = queue.where((r) => r.waiting != null).firstOrNull;
        final count = done == steps.length && others.isNotEmpty ? '${others.length} working' : queue.length == 1 ? queue.first.count : '$done of ${steps.length} done';
        // A step that needs the owner opens the card by itself, once per run.
        if (needs != null && _seen != needs.id) {
          _seen = needs.id;
          _open = true;
        }
        final open = _open || widget.run != null;
        final colors = Theme.of(context).colorScheme;
        final faint = colors.onSurfaceVariant;
        final primaryInk = colors.onSurface;
        final reduceMotion = MediaQuery.disableAnimationsOf(context);
        final card = AnimatedSize(
          duration: HaleyDesign.motion(context),
          alignment: Alignment.topCenter,
          curve: Curves.easeOutCubic,
          child: Container(
          key: const ValueKey('haley-run-card'),
          width: double.infinity,
          margin: const EdgeInsets.fromLTRB(14, 4, 14, 6),
          decoration: BoxDecoration(
            color: colors.surfaceContainerLow,
            borderRadius: BorderRadius.circular(HaleyDesign.radius),
            border: Border.all(color: widget.accent.withValues(alpha: 0.35)),
          ),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Semantics(
                button: true,
                expanded: open,
                label: 'View queue. $count.${needs != null ? ' One step needs you.' : ''}',
                child: InkWell(
                  borderRadius: BorderRadius.circular(HaleyDesign.radius),
                  onTap: widget.run != null ? null : () => setState(() => _open = !_open),
                  child: Padding(
                    padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
                    child: Row(
                      children: [
                        if (!over && needs == null && !reduceMotion)
                          SizedBox(
                            width: 14, height: 14,
                            child: CircularProgressIndicator(strokeWidth: 2, color: widget.accent),
                          )
                        else
                          Icon(needs != null ? Icons.help_outline : !over ? Icons.pending_outlined : allDone ? Icons.check_circle_outline : Icons.info_outline,
                              size: 20, color: needs != null ? colors.primary : primaryInk),
                        const SizedBox(width: 10),
                        Expanded(
                          child: Text(
                            'View queue · $count${needs != null ? ' · needs you' : ''}',
                            style: Theme.of(context).textTheme.titleSmall?.copyWith(color: primaryInk, fontWeight: FontWeight.w600),
                          ),
                        ),
                        if (widget.run == null) Icon(open ? Icons.expand_less : Icons.expand_more, size: 18, color: faint),
                        if (widget.run == null && over)
                          IconButton(
                            key: const ValueKey('haley-run-dismiss'),
                            tooltip: 'Dismiss the queue',
                            visualDensity: VisualDensity.standard,
                            padding: const EdgeInsets.only(left: 6),
                            constraints: const BoxConstraints(minWidth: 48, minHeight: 48),
                            icon: Icon(Icons.close, size: 18, color: faint),
                            onPressed: () => HaleyRuns.instance.dismiss(),
                          ),
                      ],
                    ),
                  ),
                ),
              ),
              if (open) ...[
                for (final run in queue) ...[
                  if (queue.length > 1)
                    Padding(
                      padding: const EdgeInsets.fromLTRB(12, 6, 12, 0),
                      child: Text(run.said, maxLines: 2, overflow: TextOverflow.ellipsis, style: TextStyle(color: faint, fontSize: HaleyDesign.small)),
                    ),
                  for (final s in run.steps) _row(context, run, s),
                ],
                for (final w in others) _other(context, w),
                if (queue.any((r) => !r.over))
                  Align(
                    alignment: Alignment.centerRight,
                    child: TextButton(
                      key: const ValueKey('haley-run-cancel'),
                      onPressed: () {
                        for (final r in queue) {
                          if (!r.over) r.cancelRest();
                        }
                      },
                      child: const Text('Cancel everything left'),
                    ),
                  ),
              ],
            ],
          ),
        ));
        // A finished queue swipes away to the left, like any card on the phone; it stays in
        // Things Done. One still going stays put (it can be cancelled, not hidden).
        if (widget.run != null || !over) return card;
        return Dismissible(
          key: ValueKey('haley-run-swipe-${queue.first.id}'),
          direction: DismissDirection.endToStart,
          onDismissed: (_) => HaleyRuns.instance.dismiss(),
          child: card,
        );
      },
    );
  }

  Widget _other(BuildContext context, Map<String, Object?> w) {
    final theme = Theme.of(context);
    final colors = theme.colorScheme;
    final name = '${w['title']}', said = '${w['text'] ?? ''}';
    final done = (w['done'] as num?)?.toInt() ?? 0, total = (w['total'] as num?)?.toInt() ?? 0;
    final status = [said.isEmpty ? 'Working' : said, if (total > 0) '${(done * 100 ~/ total).clamp(0, 100)}%'].join(' · ');
    return Padding(
      padding: const EdgeInsets.fromLTRB(12, 8, 8, 8),
      child: Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
        Padding(padding: const EdgeInsets.only(top: 2), child: Icon(Icons.autorenew, size: 16, color: colors.primary)),
        const SizedBox(width: 10),
        Expanded(
          child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
            Text(name, style: theme.textTheme.bodyMedium?.copyWith(color: colors.onSurface)),
            Text(status, style: theme.textTheme.bodySmall?.copyWith(color: colors.onSurfaceVariant)),
            Padding(
              padding: const EdgeInsets.only(top: 4, right: 8),
              child: LinearProgressIndicator(
                value: total > 0 ? (done / total).clamp(0.0, 1.0) : null,
                minHeight: 3,
                color: widget.accent,
                backgroundColor: colors.surfaceContainerHighest,
              ),
            ),
          ]),
        ),
        if (w['stop'] == true)
          TextButton(
            style: TextButton.styleFrom(minimumSize: const Size(48, 48), padding: const EdgeInsets.symmetric(horizontal: 10)),
            onPressed: () => HaleyWork.stopOther('${w['key']}'),
            child: Text('Stop', semanticsLabel: 'Stop $name'),
          ),
      ]),
    );
  }

  Widget _row(BuildContext context, HaleyRun run, RunStep s) {
    final theme = Theme.of(context);
    final colors = theme.colorScheme;
    final faint = colors.onSurfaceVariant;
    final (IconData icon, Color color) = switch (s.state) {
      RunState.queued => (Icons.schedule, faint),
      RunState.running => (Icons.autorenew, colors.primary),
      RunState.needsYou => (Icons.help_outline, colors.primary),
      RunState.done => (Icons.check, colors.primary),
      RunState.failed => (Icons.error_outline, colors.error),
      RunState.skipped => (Icons.skip_next, faint),
      RunState.cancelled => (Icons.block, faint),
      RunState.uncertain => (Icons.question_mark, colors.onSurfaceVariant),
    };
    final result = s.result;
    return Semantics(
      label: 'Step ${s.id}, ${s.status}. ${s.text}.',
      child: Padding(
        padding: const EdgeInsets.fromLTRB(12, 8, 8, 8),
        child: Row(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Padding(padding: const EdgeInsets.only(top: 2), child: Icon(icon, size: 16, color: color.ink(context))),
            const SizedBox(width: 10),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(s.text, style: theme.textTheme.bodyMedium?.copyWith(color: colors.onSurface)),
                  Text(
                    s.status,
                    maxLines: 4,
                    overflow: TextOverflow.ellipsis,
                    style: theme.textTheme.bodySmall?.copyWith(color: faint),
                  ),
                  // The worker's own count, never a guess from the clock: a moving bar when
                  // it cannot say how far it is.
                  if (s.state == RunState.running && s.hasProgress)
                    Padding(
                      padding: const EdgeInsets.only(top: 4, right: 8),
                      child: LinearProgressIndicator(
                        key: ValueKey('haley-run-progress-${s.id}'),
                        value: s.total > 0 ? (s.done / s.total).clamp(0.0, 1.0) : null,
                        minHeight: 3,
                        color: widget.accent,
                        backgroundColor: colors.surfaceContainerHighest,
                      ),
                    ),
                  if (s.state == RunState.needsYou && s.choices.isNotEmpty)
                    Wrap(
                      spacing: 8,
                      children: [
                        for (final c in s.choices)
                          OutlinedButton(
                            key: ValueKey('haley-run-answer-$c'),
                            onPressed: () => HaleyRuns.instance.tap(run, c),
                            child: Text(s.labelFor(c)),
                          ),
                      ],
                    ),
                  if (s.state == RunState.needsYou && s.choices.isEmpty)
                    Text('Type or say your answer.', style: TextStyle(color: faint, fontSize: HaleyDesign.small)),
                  if (result != null && widget.onResult != null)
                    TextButton(
                      style: TextButton.styleFrom(padding: EdgeInsets.zero, minimumSize: const Size(48, 48)),
                      onPressed: () => widget.onResult!(result),
                      child: Text(result['kind'] == 'audio' ? 'Open the sound' : 'View result'),
                    ),
                ],
              ),
            ),
            // Every row still going has its own button: Cancel before it starts, Stop once
            // it is running. The other rows carry on.
            if (!s.state.over)
              Semantics(
                label: '${s.state == RunState.running ? 'Stop' : 'Cancel'} step ${s.id}, ${s.text}',
                child: TextButton(
                  key: ValueKey('haley-run-skip-${s.id}'),
                  style: TextButton.styleFrom(minimumSize: const Size(48, 48), padding: const EdgeInsets.symmetric(horizontal: 10)),
                  onPressed: s.stopAsked ? null : () => run.stopStep(s.id),
                  child: Text(s.state == RunState.running ? 'Stop' : 'Cancel'),
                ),
              ),
          ],
        ),
      ),
    );
  }
}
