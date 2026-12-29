import 'package:flutter/material.dart';

import '../services/haley_model_choices.dart';

/// Owner, Dec 8: making a model first for one job offers it for every other job it can do, in plain
/// words. "Just this one" changes nothing else. The same offer on the page and in Model Vault;
/// the voice asks it in words (HaleyModelPickVoice). [settled] are jobs the owner just chose for.
Future<void> offerForOtherJobs(BuildContext context, HaleyModelChoices choices, ModelChoice chosen, List<ModelChoice> all, {Set<String> settled = const {}, List<ModelChoice>? where, VoidCallback? onUndone}) async {
  final others = [for (final m in where ?? HaleyModelChoices.alsoDoes(chosen, all)) if (!settled.contains(m.job)) m];
  if (others.isEmpty) return;
  final mine = HaleyModelChoices.replaced(others, all);
  final yes = await showDialog<bool>(
    context: context,
    builder: (c) => AlertDialog(
      title: Text('Use ${chosen.name} for everything it can do?'),
      content: Text('${chosen.name} can also do: ${[for (final m in others) HaleyModelChoices.jobs[m.job] ?? m.job].join(', ')}. '
          'Haley will try it first for those too.${mine.isEmpty ? '' : ' That replaces your own choice for: ${mine.join(', ')}.'} You can change any of them later.'),
      actions: [
        TextButton(onPressed: () => Navigator.pop(c, false), child: const Text('Just this one')),
        FilledButton(onPressed: () => Navigator.pop(c, true), child: const Text('Yes, use it for all')),
      ],
    ),
  );
  if (yes != true) return;
  final was = await choices.picksNow();
  final ok = await choices.lead(others, all);
  if (!context.mounted) return;
  ScaffoldMessenger.of(context).showSnackBar(SnackBar(
    content: Text(ok ? '${chosen.name} is now first for ${[for (final m in others) HaleyModelChoices.jobs[m.job] ?? m.job].join(', ')}.' : 'The phone did not keep every change. Try again.'),
    action: was == null
        ? null
        : SnackBarAction(
            label: 'Undo',
            onPressed: () async {
              if (await choices.putBack(was)) onUndone?.call();
            }),
  ));
}
