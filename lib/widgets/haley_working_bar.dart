import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../services/haley_work.dart';

/// What Haley is working on, on every screen: a thin bar under the status bar while a long job
/// runs (a picture, a sound, a song). It shows the same state as the notification
/// (HaleyProgress on the phone): a measured bar when the engine reports steps, a moving bar when
/// it cannot, and the seconds so far. Nothing is shown when nothing long is running.
class HaleyWorkingBar extends StatefulWidget {
  const HaleyWorkingBar({super.key, this.read});

  /// How much the strip takes at the top; the page under it moves down by as much.
  static final room = ValueNotifier<double>(0);

  /// For tests: the state instead of the phone's.
  final Future<Map<String, Object?>> Function()? read;

  @override
  State<HaleyWorkingBar> createState() => _HaleyWorkingBarState();
}

class _HaleyWorkingBarState extends State<HaleyWorkingBar> {
  static const _channel = MethodChannel('haley/models');
  Timer? _timer;
  Map<String, Object?> _now = const {};
  bool _asking = false;

  @override
  void initState() {
    super.initState();
    _timer = Timer.periodic(const Duration(seconds: 1), (_) => _ask());
  }

  @override
  void dispose() {
    _timer?.cancel();
    WidgetsBinding.instance.addPostFrameCallback((_) => HaleyWorkingBar.room.value = 0);
    super.dispose();
  }

  Future<void> _ask() async {
    if (_asking) return;
    _asking = true;
    Map<String, Object?> next = const {};
    try {
      next = widget.read != null
          ? await widget.read!()
          : ((await _channel.invokeMethod<Map<Object?, Object?>>('progress')) ?? const {}).cast<String, Object?>();
    } on PlatformException {
      next = const {};
    } on MissingPluginException {
      // Not this phone (a test, another platform): never ask again.
      _timer?.cancel();
    } finally {
      _asking = false;
    }
    if (widget.read == null) unawaited(HaleyWork.readOthers());
    if (!mounted) return;
    if (next.isEmpty && _now.isEmpty) return;
    setState(() => _now = next);
    HaleyWorkingBar.room.value = next.isEmpty ? 0 : _height;
  }

  double get _height => 11 + MediaQuery.textScalerOf(context).scale(17);

  @override
  Widget build(BuildContext context) {
    if (_now.isEmpty) return const SizedBox.shrink();
    final theme = Theme.of(context);
    final done = (_now['done'] as num?)?.toInt() ?? 0;
    final total = (_now['total'] as num?)?.toInt() ?? 0;
    final seconds = (_now['seconds'] as num?)?.toInt() ?? 0;
    final title = _now['title'] as String? ?? 'Working';
    final text = _now['text'] as String? ?? '';
    final time = seconds >= 60 ? '${seconds ~/ 60} min ${seconds % 60} s' : '$seconds s';
    final line = [title, if (text.isNotEmpty) text, time].join(' · ');
    return Align(
      alignment: Alignment.topCenter,
      child: SafeArea(
        child: IgnorePointer(
          child: Semantics(
            liveRegion: false,
            label: line,
            child: Material(
              color: theme.colorScheme.surfaceContainerHighest.withValues(alpha: 0.92),
              child: SizedBox(height: _height, child: Column(
                mainAxisSize: MainAxisSize.min,
                children: [
                  LinearProgressIndicator(value: total > 0 ? (done / total).clamp(0.0, 1.0) : null, minHeight: 3),
                  Padding(
                    padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 4),
                    child: Text(line, maxLines: 1, overflow: TextOverflow.ellipsis, style: theme.textTheme.labelMedium),
                  ),
                ],
              )),
            ),
          ),
        ),
      ),
    );
  }
}
