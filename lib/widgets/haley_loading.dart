import 'package:flutter/material.dart';
import '../theme/app_theme.dart';

/// Reserve the shape of a content list while its first read is pending.
class HaleyLoading extends StatelessWidget {
  const HaleyLoading(this.label, {super.key});
  final String label;

  @override
  Widget build(BuildContext context) {
    final colors = Theme.of(context).colorScheme;
    return Semantics(liveRegion: true, label: label, child: ExcludeSemantics(
      child: SingleChildScrollView(
        physics: const NeverScrollableScrollPhysics(),
        padding: const EdgeInsets.all(HaleyDesign.gutter),
        child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
          Text(label, style: Theme.of(context).textTheme.titleSmall),
          for (final width in [.75,.48,.62,.54])
            Container(
              margin: const EdgeInsets.only(top: 12),
              padding: const EdgeInsets.all(16),
              decoration: BoxDecoration(
                color: colors.surfaceContainerHigh,
                borderRadius: BorderRadius.circular(HaleyDesign.radius),
              ),
              child: Row(children: [
                CircleAvatar(radius: 16, backgroundColor: colors.primary.withValues(alpha: .15)),
                const SizedBox(width: 16),
                Expanded(child: FractionallySizedBox(
                  alignment: Alignment.centerLeft,
                  widthFactor: width,
                  child: Container(height: 10, decoration: BoxDecoration(
                    color: colors.onSurface.withValues(alpha: .14),
                    borderRadius: BorderRadius.circular(6),
                  )),
                )),
              ]),
            ),
        ]),
      ),
    ));
  }
}
