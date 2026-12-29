import '../theme/app_theme.dart';
import 'dart:async';

import 'package:flutter/material.dart';

import 'haley_symbol.dart';
import '../services/jarvis_service.dart';

/// Haley's dock inside the app: while she listens, thinks or speaks it comes up over whatever is
/// open (a full-screen picture, an editor, a document, Studio), and goes away by itself a few
/// seconds after she is done (owner, Dec 11). Her own home screen already shows all of this, so it
/// stays away there. It takes no touches.
class HaleyListeningDock extends StatefulWidget {
  const HaleyListeningDock({super.key, required this.changes, required this.read, required this.covered, this.linger = const Duration(seconds: 4)});

  final Listenable changes;
  final ({JarvisPhase phase, String heard, String said}) Function() read;

  /// Whether something hides her home screen now.
  final bool Function() covered;
  final Duration linger;

  @override
  State<HaleyListeningDock> createState() => _HaleyListeningDockState();
}

class _HaleyListeningDockState extends State<HaleyListeningDock> {
  Timer? _away;
  bool _up = false, _answered = false;
  JarvisPhase _last = JarvisPhase.idle;

  @override
  void initState() {
    super.initState();
    widget.changes.addListener(_changed);
  }

  @override
  void dispose() {
    widget.changes.removeListener(_changed);
    _away?.cancel();
    super.dispose();
  }

  void _changed() {
    if (!mounted) return;
    final now = widget.read().phase;
    if (now == _last && now == JarvisPhase.idle) return;
    if (now != JarvisPhase.idle) {
      _away?.cancel();
      _away = null;
      if (_last == JarvisPhase.idle) _answered = false; // a new talk: not the last one's words
      if (now == JarvisPhase.thinking || now == JarvisPhase.speaking || now == JarvisPhase.executing) _answered = true;
      _up = true;
    } else if (_up && _away == null) {
      _away = Timer(widget.linger, () {
        _away = null;
        if (mounted) setState(() => _up = false);
      });
    }
    _last = now;
    // Her state can change while a screen is being built; the dock follows right after.
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted) setState(() {});
    });
    WidgetsBinding.instance.scheduleFrame();
  }

  @override
  Widget build(BuildContext context) {
    if (!_up || !widget.covered()) return const SizedBox.shrink();
    final theme = Theme.of(context);
    final now = widget.read();
    final state = switch (now.phase) {
      JarvisPhase.listening => 'Listening…',
      JarvisPhase.thinking => 'Thinking…',
      JarvisPhase.executing => 'Working…',
      JarvisPhase.speaking => 'Speaking…',
      JarvisPhase.idle => 'Say "Haley" to ask for more.',
    };
    final accent = theme.colorScheme.primary;
    Widget line(String text, TextStyle? style, int lines) => Padding(
          padding: const EdgeInsets.only(top: 4),
          child: Text(text, maxLines: lines, overflow: TextOverflow.ellipsis, style: style),
        );
    return Align(
      alignment: Alignment.bottomCenter,
      child: SafeArea(
        child: IgnorePointer(
          child: Padding(
            padding: const EdgeInsets.all(12),
            child: Semantics(
              liveRegion: true,
              child: Material(
                color: theme.colorScheme.surfaceContainerHighest.withValues(alpha: 0.95),
                shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(HaleyDesign.radius), side: BorderSide(color: accent.withValues(alpha: 0.5))),
                child: Padding(
                  padding: const EdgeInsets.symmetric(horizontal: 18, vertical: 12),
                  child: Column(
                    mainAxisSize: MainAxisSize.min,
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    children: [
                      Row(children: [
                        const HaleySymbol(size: 26),
                        const SizedBox(width: 10),
                        Text('Haley', style: theme.textTheme.titleMedium?.copyWith(color: accent)),
                        const SizedBox(width: 10),
                        Expanded(child: Text(state, style: theme.textTheme.labelMedium)),
                        if (now.phase == JarvisPhase.listening) Icon(Icons.graphic_eq_rounded, color: accent, size: 20),
                      ]),
                      if (_answered && now.heard.isNotEmpty) line(now.heard, theme.textTheme.bodySmall, 2),
                      if (_answered && now.phase != JarvisPhase.thinking && now.said.isNotEmpty) line(now.said, theme.textTheme.bodyMedium, 4),
                    ],
                  ),
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }
}
