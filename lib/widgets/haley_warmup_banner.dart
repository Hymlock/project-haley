import '../theme/app_theme.dart';
import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

/// "Warming up models, please wait" while Haley's chat model loads from cold (owner, Dec 8:
/// a question asked during the first load sat in line and looked broken). Instant commands
/// (the clock, alarms, timers, opening apps, phone switches) keep working underneath; a
/// request that needs the model waits in line and is answered when the load ends.
class HaleyWarmupBanner extends StatefulWidget {
  const HaleyWarmupBanner({super.key});

  @override
  State<HaleyWarmupBanner> createState() => _HaleyWarmupBannerState();
}

class _HaleyWarmupBannerState extends State<HaleyWarmupBanner> {
  static const _channel = MethodChannel('com.local.haley/embedded_chat');
  Timer? _poll;
  bool _warming = false;

  @override
  void initState() {
    super.initState();
    _poll = Timer.periodic(const Duration(milliseconds: 700), (_) => _check());
    _check();
  }

  Future<void> _check() async {
    bool now;
    try {
      now = await _channel.invokeMethod<bool>('warming') ?? false;
    } on Object {
      now = false; // no bundled chat in this build
    }
    if (mounted && now != _warming) setState(() => _warming = now);
  }

  @override
  void dispose() {
    _poll?.cancel();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    if (!_warming) return const SizedBox.shrink();
    final scheme = Theme.of(context).colorScheme;
    return SafeArea(
      child: Align(
        alignment: Alignment.topCenter,
        child: Padding(
          padding: const EdgeInsets.all(8),
          child: Semantics(liveRegion: true, child: Material(
            color: scheme.secondaryContainer,
            borderRadius: BorderRadius.circular(HaleyDesign.radius),
            elevation: HaleyDesign.lift,
            child: Padding(
              padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 8),
              child: Row(mainAxisSize: MainAxisSize.min, children: [
                const SizedBox(width: 14, height: 14, child: CircularProgressIndicator(strokeWidth: 2)),
                const SizedBox(width: 10),
                Flexible(child: Text('Warming up models, please wait',
                    style: TextStyle(color: scheme.onSecondaryContainer))),
              ]),
            ),
          )),
        ),
      ),
    );
  }
}
