import '../../widgets/haley_motion.dart';
import '../../theme/app_theme.dart';
import 'package:flutter/material.dart';
import 'package:intl/intl.dart';
import 'package:share_plus/share_plus.dart';

import '../../models/task_history_entry.dart';
import '../../services/task_executor.dart';
import '../../widgets/status_chip.dart';
import '../../theme/haley_look.dart';

/// Confirms local deletion of a single task run from either history surface.
Future<bool> confirmTaskHistoryDeletion(
  BuildContext context,
  String goal,
) async {
  return await showDialog<bool>(
        context: context,
        builder: (ctx) => AlertDialog(
          scrollable: true,
          title: const Text('Delete this task run?'),
          content: Text('“$goal” will be removed from task history.'),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(ctx, false),
              child: const Text('Cancel'),
            ),
            FilledButton(
              onPressed: () => Navigator.pop(ctx, true),
              child: const Text('Delete'),
            ),
          ],
        ),
      ) ??
      false;
}

/// Detailed list of past tasks with status, step counts and full logs.
class TaskHistoryScreen extends StatefulWidget {
  const TaskHistoryScreen({super.key});

  @override
  State<TaskHistoryScreen> createState() => _TaskHistoryScreenState();
}

class _TaskHistoryScreenState extends State<TaskHistoryScreen> {
  final _executor = TaskExecutor.instance;

  @override
  void initState() {
    super.initState();
    _executor.addListener(_onUpdate);
  }

  @override
  void dispose() {
    _executor.removeListener(_onUpdate);
    super.dispose();
  }

  void _onUpdate() {
    if (mounted) setState(() {});
  }

  Future<void> _clearAll() async {
    final confirm = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        scrollable: true,
        title: const Text('Clear history?'),
        content: const Text('All recorded task runs will be deleted.'),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(ctx, false),
            child: const Text('Cancel'),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(ctx, true),
            child: const Text('Clear'),
          ),
        ],
      ),
    );
    if (confirm == true) await _executor.clearHistory();
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final entries = _executor.historyEntries;
    return Scaffold(
      appBar: AppBar(
        title: const Text('Task History'),
        actions: [
          if (entries.isNotEmpty)
            IconButton(
              tooltip: 'Clear all',
              icon: const Icon(Icons.delete_sweep_outlined),
              onPressed: _clearAll,
            ),
        ],
      ),
      body: entries.isEmpty
          ? Center(
              child: SingleChildScrollView(
                padding: const EdgeInsets.all(HaleyDesign.gutter),
                child: Column(
                mainAxisSize: MainAxisSize.min,
                children: [
                  Icon(
                    Icons.history_toggle_off,
                    size: 48,
                    color: theme.colorScheme.outline,
                  ),
                  const SizedBox(height: 12),
                  Text(
                    'No tasks yet',
                    textAlign: TextAlign.center,
                    style: theme.textTheme.titleMedium?.copyWith(
                      fontWeight: FontWeight.w600,
                    ),
                  ),
                  const SizedBox(height: 4),
                  Text(
                    'Run your first task from the home screen.',
                    textAlign: TextAlign.center,
                    style: theme.textTheme.bodySmall?.copyWith(
                      color: theme.colorScheme.onSurfaceVariant,
                    ),
                  ),
                ],
              )),
            )
          : ListView.separated(
              padding: const EdgeInsets.all(HaleyDesign.gutter),
              itemCount: entries.length,
              separatorBuilder: (_, _) => const SizedBox(height: 10),
              itemBuilder: (_, i) => HaleyArrives(key: ObjectKey(entries[i]), order: i, child: _entryTile(entries[i])),
            ),
    );
  }

  Widget _entryTile(TaskHistoryEntry entry) {
    final theme = Theme.of(context);
    final date = DateFormat.yMMMd().add_Hm().format(entry.startedAt);
    final duration = entry.duration;
    return Dismissible(
      key: ValueKey(entry.id),
      direction: DismissDirection.endToStart,
      background: Container(
        alignment: Alignment.centerRight,
        padding: const EdgeInsets.only(right: 20),
        decoration: BoxDecoration(
          color: AppTheme.danger.withValues(alpha: 0.2),
          borderRadius: BorderRadius.circular(HaleyDesign.radius),
        ),
        child: Icon(Icons.delete_outline, color: AppTheme.danger.ink(context)),
      ),
      confirmDismiss: (_) => confirmTaskHistoryDeletion(context, entry.goal),
      onDismissed: (_) => _executor.deleteHistoryEntry(entry.id),
      child: Card(
        child: ExpansionTile(
          shape: RoundedRectangleBorder(
            borderRadius: BorderRadius.circular(HaleyDesign.radius),
          ),
          collapsedShape: RoundedRectangleBorder(
            borderRadius: BorderRadius.circular(HaleyDesign.radius),
          ),
          title: Text(
            entry.goal,
            maxLines: 2,
            overflow: TextOverflow.ellipsis,
            style: const TextStyle(fontWeight: FontWeight.w600, fontSize: HaleyDesign.label),
          ),
          // The status stands under the words, so a long goal keeps the whole width at any text size.
          subtitle: Padding(
            padding: const EdgeInsets.only(top: 6),
            child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
              Text(
                '$date • ${entry.steps} step(s)'
                '${duration != null ? ' • ${duration.inSeconds}s' : ''}',
                style: theme.textTheme.bodySmall?.copyWith(
                  color: theme.colorScheme.onSurfaceVariant,
                ),
              ),
              const SizedBox(height: 6),
              StatusChip.forTaskStatus(entry.status),
            ]),
          ),
          childrenPadding: const EdgeInsets.fromLTRB(HaleyDesign.gutter, 0, HaleyDesign.gutter, 12),
          children: [
            Align(
              alignment: Alignment.centerRight,
              child: TextButton.icon(
                onPressed: () => SharePlus.instance.share(
                  ShareParams(
                    text:
                        'Task: ${entry.goal}\n'
                        'Status: ${entry.status.label} • ${entry.steps} steps\n\n'
                        '${entry.logs.join('\n')}',
                    subject: 'Haley task log',
                  ),
                ),
                icon: const Icon(Icons.share_outlined, size: 16),
                label: const Text('Share full log'),
              ),
            ),
            Align(
              alignment: Alignment.centerRight,
              child: TextButton.icon(
                onPressed: () async {
                  if (await confirmTaskHistoryDeletion(context, entry.goal) &&
                      mounted) {
                    await _executor.deleteHistoryEntry(entry.id);
                  }
                },
                icon: const Icon(Icons.delete_outline, size: 16),
                label: const Text('Delete run'),
              ),
            ),
            Container(
              width: double.infinity,
              padding: const EdgeInsets.all(12),
              decoration: BoxDecoration(
                color: theme.colorScheme.surfaceContainerHighest,
                borderRadius: BorderRadius.circular(HaleyDesign.radius),
              ),
              child: SelectableText(
                entry.logs.isEmpty ? '(no logs)' : entry.logs.join('\n'),
                style: const TextStyle(
                  fontFamily: 'monospace',
                  fontSize: HaleyDesign.small,
                  height: 1.5,
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }
}
