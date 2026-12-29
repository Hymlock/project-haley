import 'dart:async';
import 'dart:math' as math;

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

/// Projects the phone's tilted axes onto the bubble gauge. The accompanying
/// words come from the same native sample as the spoken level, not the model.
final class HaleySpiritLevelSample {
  const HaleySpiritLevelSample(this.offset, this.description);
  final Alignment offset;
  final String description;

  static HaleySpiritLevelSample? fromEvent(Object? event) {
    if (event is! List ||
        event.length != 4 ||
        event[3] is! String ||
        (event[3] as String).isEmpty)
      return null;
    final v = event.take(3).whereType<num>().map((n) => n.toDouble()).toList();
    if (v.length != 3 || !v.every((n) => n.isFinite)) return null;
    final x = v[0], y = v[1], z = v[2];
    final length = math.sqrt(x * x + y * y + z * z);
    if (!length.isFinite || length < 6 || length > 14) return null;
    final ax = x.abs(), ay = y.abs(), az = z.abs();
    // Bubble moves toward the high edge, opposite the gravity projection.
    double axis(double lean, double normal) =>
        (-math.atan2(lean, normal) / (math.pi / 18))
            .clamp(-1.0, 1.0)
            .toDouble();
    final flat = az >= ax && az >= ay;
    final offset = flat
        ? Alignment(axis(x, az), -axis(y, az))
        : ay >= ax
        ? Alignment(axis(x, ay), 0)
        : Alignment(0, -axis(y, ax));
    return HaleySpiritLevelSample(offset, event[3] as String);
  }
}

class HaleySpiritLevelScreen extends StatefulWidget {
  const HaleySpiritLevelScreen({super.key, this.samples});

  /// Injected only by tests and local previews.
  final Stream<Object?>? samples;

  @override
  State<HaleySpiritLevelScreen> createState() => _HaleySpiritLevelScreenState();
}

class _HaleySpiritLevelScreenState extends State<HaleySpiritLevelScreen>
    with WidgetsBindingObserver {
  static const _events = EventChannel('haley/spirit_level');
  StreamSubscription<Object?>? _subscription;
  Timer? _waiting;
  HaleySpiritLevelSample? _sample;
  String? _status;
  bool _visible = false;
  bool _foreground = true;
  int _generation = 0;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    final state = WidgetsBinding.instance.lifecycleState;
    _foreground = state == null || state == AppLifecycleState.resumed;
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    _visible =
        TickerMode.of(context) && (ModalRoute.of(context)?.isCurrent ?? true);
    _sync();
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    _foreground = state == AppLifecycleState.resumed;
    _sync();
    if (mounted) setState(() {});
  }

  void _stop() {
    _generation++;
    _waiting?.cancel();
    _waiting = null;
    final old = _subscription;
    _subscription = null;
    if (old != null) unawaited(old.cancel().catchError((Object _) {}));
    _sample = null;
    _status = null;
  }

  void _sync() {
    if (!_foreground || !_visible) {
      _stop();
      return;
    }
    if (_subscription != null) return;
    final generation = ++_generation;
    bool current() =>
        mounted && generation == _generation && _foreground && _visible;
    _waiting = Timer(const Duration(seconds: 2), () {
      if (current()) setState(() => _status = 'No motion sensor reading yet.');
    });
    _subscription = (widget.samples ?? _events.receiveBroadcastStream()).listen(
      (event) {
        if (!current()) return;
        _waiting?.cancel();
        setState(() {
          _sample = HaleySpiritLevelSample.fromEvent(event);
          _status = _sample == null ? 'Hold the phone steady.' : null;
        });
      },
      onError: (Object error) {
        if (!current()) return;
        _waiting?.cancel();
        setState(() {
          _sample = null;
          _status = 'The motion sensor is unavailable.';
        });
      },
      onDone: () {
        if (!current() || _status == 'The motion sensor is unavailable.')
          return;
        _waiting?.cancel();
        setState(() {
          _sample = null;
          _status = 'The motion sensor stopped reporting.';
        });
      },
    );
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    _stop();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final sample = _sample;
    return Scaffold(
      appBar: AppBar(title: const Text('Spirit level')),
      body: Center(
        child: SingleChildScrollView(
          padding: const EdgeInsets.all(24),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              ConstrainedBox(
                constraints: const BoxConstraints(maxWidth: 300),
                child: AspectRatio(
                  aspectRatio: 1,
                  child: LayoutBuilder(
                    builder: (context, size) {
                      final padding = size.maxWidth * .18;
                      return DecoratedBox(
                        decoration: BoxDecoration(
                          shape: BoxShape.circle,
                          color: scheme.surfaceContainerHighest,
                          border: Border.all(color: scheme.outline),
                        ),
                        child: Stack(
                          fit: StackFit.expand,
                          children: [
                            Center(
                              child: Container(
                                width: size.maxWidth * .24,
                                height: size.maxWidth * .24,
                                decoration: BoxDecoration(
                                  shape: BoxShape.circle,
                                  border: Border.all(
                                    color: scheme.outline,
                                    width: 2,
                                  ),
                                ),
                              ),
                            ),
                            if (sample != null)
                              Padding(
                                padding: EdgeInsets.all(padding),
                                child: Align(
                                  key: const ValueKey('level-bubble'),
                                  alignment: sample.offset,
                                  child: Container(
                                    width: 24,
                                    height: 24,
                                    decoration: BoxDecoration(
                                      color: scheme.primary,
                                      shape: BoxShape.circle,
                                    ),
                                  ),
                                ),
                              ),
                          ],
                        ),
                      );
                    },
                  ),
                ),
              ),
              const SizedBox(height: 24),
              Text(
                sample?.description ??
                    _status ??
                    'Waiting for the phone’s motion sensor…',
                key: const ValueKey('level-reading'),
                textAlign: TextAlign.center,
                style: Theme.of(context).textTheme.titleMedium,
              ),
              const SizedBox(height: 8),
              const Text(
                'Use the phone flat or rest it on an edge. Readings aren’t saved.',
                textAlign: TextAlign.center,
              ),
            ],
          ),
        ),
      ),
    );
  }
}
