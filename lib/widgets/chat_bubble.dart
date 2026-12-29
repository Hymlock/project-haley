import 'dart:ui';
import 'package:flutter/material.dart';
import 'package:flutter_markdown_plus/flutter_markdown_plus.dart';
import 'package:intl/intl.dart';

import '../models/chat_message.dart';
import '../theme/app_theme.dart';
import 'haley_picture_viewer.dart';
import 'status_chip.dart' show haleyInkOn;

/// Next-Generation Liquid Glass Transcript Bubble for user / agent / system / error messages.
class ChatBubble extends StatelessWidget {
  final ChatMessage message;
  const ChatBubble({super.key, required this.message});

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    final time = DateFormat.Hm().format(message.time);

    switch (message.role) {
      case ChatRole.user:
        return _bubble(
          context,
          alignment: Alignment.centerRight,
          gradient: LinearGradient(
            begin: Alignment.topLeft,
            end: Alignment.bottomRight,
            colors: [
              scheme.primaryContainer,
              scheme.primaryContainer.withValues(alpha: 0.80),
            ],
          ),
          borderColor: scheme.primary.withValues(alpha: 0.50),
          textColor: scheme.onPrimaryContainer,
          child: Text(
            message.text,
            style: TextStyle(color: scheme.onPrimaryContainer, height: 1.35, fontSize: HaleyDesign.label),
          ),
          time: time,
        );

      case ChatRole.agent:
        return _bubble(
          context,
          alignment: Alignment.centerLeft,
          gradient: LinearGradient(
            begin: Alignment.topLeft,
            end: Alignment.bottomRight,
            colors: [
              scheme.surfaceContainerHighest.withValues(alpha: 0.90),
              scheme.surfaceContainerHighest.withValues(alpha: 0.65),
            ],
          ),
          borderColor: scheme.outline.withValues(alpha: 0.4),
          textColor: theme.colorScheme.onSurface,
          header: message.step != null
              ? _stepChip(context, 'Step ${message.step}')
              : null,
          child: message.text.isEmpty
              ? Row(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    SizedBox(
                      width: 12,
                      height: 12,
                      child: CircularProgressIndicator(
                        strokeWidth: 1.8,
                        color: theme.colorScheme.primary.withValues(alpha: 0.7),
                      ),
                    ),
                    const SizedBox(width: 8),
                    Text(
                      'Thinking…',
                      style: TextStyle(
                        fontSize: HaleyDesign.label,
                        fontStyle: FontStyle.italic,
                        color: scheme.onSurfaceVariant,
                      ),
                    ),
                  ],
                )
              : MarkdownBody(
                  data: message.text,
                  selectable: true,
                  styleSheet: MarkdownStyleSheet.fromTheme(theme).copyWith(
                    p: theme.textTheme.bodyMedium?.copyWith(height: 1.4, fontSize: HaleyDesign.label),
                    code: theme.textTheme.bodySmall?.copyWith(
                      fontFamily: 'monospace',
                      backgroundColor: scheme.onSurface.withValues(alpha: 0.08),
                    ),
                  ),
                ),
          time: time,
        );

      case ChatRole.system:
        return Padding(
          padding: const EdgeInsets.symmetric(vertical: 6),
          child: Center(
            child: ClipRRect(
              borderRadius: BorderRadius.circular(HaleyDesign.radius),
              child: BackdropFilter(
                filter: ImageFilter.blur(sigmaX: 10, sigmaY: 10),
                child: Container(
                  padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 6),
                  decoration: BoxDecoration(
                    color: scheme.onSurface.withValues(alpha: 0.05),
                    borderRadius: BorderRadius.circular(HaleyDesign.radius),
                    border: Border.all(color: scheme.outline.withValues(alpha: 0.4)),
                  ),
                  child: Column(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      if (message.image case final bytes?)
                        Padding(
                          padding: const EdgeInsets.only(top: 6, bottom: 8),
                          child: HaleyPicture(images: [bytes], width: 280),
                        ),
                      Text(
                        message.text,
                        textAlign: TextAlign.center,
                        style: theme.textTheme.bodySmall?.copyWith(
                          color: theme.colorScheme.onSurfaceVariant,
                          fontSize: HaleyDesign.small,
                        ),
                      ),
                    ],
                  ),
                ),
              ),
            ),
          ),
        );

      case ChatRole.error:
        return _bubble(
          context,
          alignment: Alignment.centerLeft,
          gradient: LinearGradient(
            colors: [
              AppTheme.danger.withValues(alpha: 0.22),
              AppTheme.danger.withValues(alpha: 0.08),
            ],
          ),
          borderColor: AppTheme.danger.withValues(alpha: 0.40),
          textColor: theme.colorScheme.onSurface,
          header: _stepChip(context, 'Error', color: AppTheme.danger),
          child: Text(
            message.text,
            style: theme.textTheme.bodyMedium?.copyWith(
              color: haleyInkOn(context, AppTheme.danger, Color.alphaBlend(AppTheme.danger.withValues(alpha: 0.22), scheme.surface)),
              height: 1.35,
            ),
          ),
          time: time,
        );
    }
  }

  Widget _stepChip(BuildContext context, String label, {Color? color}) {
    final c = color ?? Theme.of(context).colorScheme.primary;
    return Container(
      margin: const EdgeInsets.only(bottom: 6),
      padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 2.5),
      decoration: BoxDecoration(
        color: c.withValues(alpha: 0.18),
        borderRadius: BorderRadius.circular(8),
        border: Border.all(color: c.withValues(alpha: 0.4), width: 0.8),
      ),
      child: Text(
        label,
        style: TextStyle(
          fontSize: HaleyDesign.small,
          fontWeight: FontWeight.w700,
          color: haleyInkOn(context, c, Color.alphaBlend(c.withValues(alpha: 0.4), Theme.of(context).colorScheme.surface)),
          letterSpacing: 0.3,
        ),
      ),
    );
  }

  Widget _bubble(
    BuildContext context, {
    required Alignment alignment,
    required Gradient gradient,
    required Color borderColor,
    required Color textColor,
    required Widget child,
    required String time,
    Widget? header,
  }) {
    return Align(
      alignment: alignment,
      child: Container(
        margin: const EdgeInsets.symmetric(vertical: 5),
        constraints: const BoxConstraints(maxWidth: 340),
        decoration: BoxDecoration(
          borderRadius: BorderRadius.circular(HaleyDesign.radius),
          boxShadow: [
            BoxShadow(
              color: Theme.of(context).colorScheme.shadow.withValues(alpha: 0.15),
              blurRadius: 12,
              offset: const Offset(0, 4),
            ),
          ],
        ),
        child: ClipRRect(
          borderRadius: BorderRadius.circular(HaleyDesign.radius),
          child: BackdropFilter(
            filter: ImageFilter.blur(sigmaX: 14, sigmaY: 14),
            child: Container(
              padding: const EdgeInsets.fromLTRB(14, 11, 14, 9),
              decoration: BoxDecoration(
                gradient: gradient,
                borderRadius: BorderRadius.circular(HaleyDesign.radius),
                border: Border.all(color: borderColor, width: 1.0),
              ),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                mainAxisSize: MainAxisSize.min,
                children: [
                  ?header,
                  child,
                  const SizedBox(height: 4),
                  Align(
                    alignment: Alignment.bottomRight,
                    child: Text(
                      time,
                      style: TextStyle(
                        fontSize: HaleyDesign.small,
                        color: textColor.withValues(alpha: 0.75),
                      ),
                    ),
                  ),
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }
}
