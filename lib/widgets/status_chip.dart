import 'package:flutter/material.dart';

import '../models/task_history_entry.dart';
import '../theme/app_theme.dart';
import '../theme/haley_look.dart';

/// [ink] as it is on a dark page; on a light one, deepened with its hue kept until letters in it
/// can be read on [back] (a tinted chip is darker than the page [HaleyInk.ink] reckons with).
Color haleyInkOn(BuildContext context, Color ink, Color back) {
  if (Theme.of(context).brightness == Brightness.dark) return ink;
  var c = HSLColor.fromColor(ink.ink(context));
  final under = back.computeLuminance() + 0.05;
  while (under / (c.toColor().computeLuminance() + 0.05) < 4.6 && c.lightness > 0.02) {
    c = c.withLightness(c.lightness - 0.02);
  }
  return c.toColor();
}

/// Small colored pill used for task status and connection states.
class StatusChip extends StatelessWidget {
  final String label;
  final Color color;
  final IconData? icon;

  const StatusChip({
    super.key,
    required this.label,
    required this.color,
    this.icon,
  });

  factory StatusChip.forTaskStatus(TaskStatus status, {Key? key}) {
    return switch (status) {
      TaskStatus.success => StatusChip(
          key: key,
          label: 'Success',
          color: AppTheme.success,
          icon: Icons.check_circle_outline,
        ),
      TaskStatus.failed => StatusChip(
          key: key,
          label: 'Failed',
          color: AppTheme.danger,
          icon: Icons.error_outline,
        ),
      TaskStatus.waitingForOwner => StatusChip(
          key: key,
          label: 'Waiting for you',
          color: AppTheme.warning,
          icon: Icons.pause_circle_outline,
        ),
      TaskStatus.cancelled => StatusChip(
          key: key,
          label: 'Cancelled',
          color: AppTheme.warning,
          icon: Icons.stop_circle_outlined,
        ),
    };
  }

  @override
  Widget build(BuildContext context) {
    final ink = haleyInkOn(context, color, Color.alphaBlend(color.withValues(alpha: 0.14), Theme.of(context).colorScheme.surface));
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 4),
      decoration: BoxDecoration(
        color: color.withValues(alpha: 0.14),
        borderRadius: BorderRadius.circular(HaleyDesign.radius),
        border: Border.all(color: color.withValues(alpha: 0.4)),
      ),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          if (icon != null) ...[
            Icon(icon, size: 13, color: ink),
            const SizedBox(width: 4),
          ],
          Flexible(child: Text(
            label,
            style: TextStyle(
              fontSize: HaleyDesign.small,
              fontWeight: FontWeight.w600,
              color: ink,
            ),
          )),
        ],
      ),
    );
  }
}

/// Pulsing dot indicating the accessibility service connection state.
class ServiceStatusDot extends StatelessWidget {
  final bool enabled;
  const ServiceStatusDot({super.key, required this.enabled});

  @override
  Widget build(BuildContext context) {
    final color = enabled ? AppTheme.success : AppTheme.danger;
    return Container(
      width: 10,
      height: 10,
      decoration: BoxDecoration(
        color: color,
        shape: BoxShape.circle,
        boxShadow: [
          BoxShadow(color: color.withValues(alpha: 0.6), blurRadius: 6),
        ],
      ),
    );
  }
}
