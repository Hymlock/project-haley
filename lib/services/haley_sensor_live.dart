// Live sensor readings for the pages that show them (HaleySensorLive.java). The phone side serves
// one listener, so everything on screen shares this one: each page says what it wants while it is
// up, and the sensors asked for are the ones somebody is looking at. Nothing is kept.
import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:flutter/widgets.dart';

class SensorReading {
  const SensorReading(this.values, {this.accuracy = 3, this.none});
  final List<double> values;

  /// Android's own word for how sure the sensor is: 0 unreliable to 3 high.
  final int accuracy;

  /// Why there is no reading; [values] is empty then.
  final String? none;
}

typedef SensorResetEvent = ({String key, bool erased});

class SensorLive {
  static final Stream<SensorResetEvent> resets = kIsWeb || defaultTargetPlatform != TargetPlatform.android
      ? const Stream<SensorResetEvent>.empty()
      : const EventChannel('haley/sensor_resets').receiveBroadcastStream()
          .where((event) => event is Map && event['key'] is String)
          .map((event) => (key: (event as Map)['key'] as String, erased: event['erased'] == true));

  SensorLive({Stream<Object?> Function(Object args)? open, Stream<SensorResetEvent>? resetEvents})
      : _open = open ?? const EventChannel('haley/sensor_live').receiveBroadcastStream,
        nativeResetEvents = resetEvents ?? resets;
  static SensorLive instance = SensorLive();

  final Stream<Object?> Function(Object args) _open;
  final Stream<SensorResetEvent> nativeResetEvents;
  final _localRestarts = StreamController<String>.broadcast(sync: true);
  Stream<String> get localRestarts => _localRestarts.stream;
  final _wanted = <String, int>{};
  final _fast = <String, int>{};
  final _now = <String, ValueNotifier<SensorReading?>>{};
  StreamSubscription<Object?>? _sub;
  String _asked = '';
  bool _waiting = false, _away = false;
  AppLifecycleListener? _life;
  Timer? _headingExpiry;
  int _generation = 0;

  /// The latest reading of [key]; call [release] with the same words when done looking.
  ValueNotifier<SensorReading?> watch(String key, {bool fast = false}) {
    _wanted.update(key, (n) => n + 1, ifAbsent: () => 1);
    if (fast) _fast.update(key, (n) => n + 1, ifAbsent: () => 1);
    _life ??= AppLifecycleListener(onHide: () => _leave(true), onShow: () => _leave(false));
    _soon();
    return _now.putIfAbsent(key, () => ValueNotifier(null));
  }

  void stepCounterReset() {
    _now['steps_total']?.value = const SensorReading([0]);
    _localRestarts.add('steps_total');
  }

  void readingRestarted(String key) {
    _now[key]?.value = null;
    _localRestarts.add(key);
  }

  void release(String key, {bool fast = false}) {
    void less(Map<String, int> m) => (m[key] ?? 0) > 1 ? m[key] = m[key]! - 1 : m.remove(key);
    less(_wanted);
    if (fast) less(_fast);
    _soon();
  }

  void _leave(bool away) {
    _away = away;
    if (away) _now['heading_deg']?.value = null;
    _soon();
  }

  void _soon() {
    if (_waiting) return;
    _waiting = true;
    scheduleMicrotask(() {
      _waiting = false;
      _apply();
    });
  }

  void _apply() {
    final keys = _away ? <String>[] : (_wanted.keys.toList()..sort());
    final ask = keys.isEmpty ? '' : '$keys ${_fast.isNotEmpty}';
    if (ask == _asked) return;
    _asked = ask;
    final generation = ++_generation;
    _headingExpiry?.cancel();
    _now['heading_deg']?.value = null;
    unawaited(_sub?.cancel());
    _sub = null;
    _now.removeWhere((k, _) => !_wanted.containsKey(k));
    if (keys.isEmpty) return;
    _sub = _open({'keys': keys, 'fast': _fast.isNotEmpty}).listen((e) {
      if (e is! Map || generation != _generation || _away) return;
      final at = _now['${e['k']}'];
      if (at == null) return;
      if (e['reset'] == true) {
        if (e['k'] == 'heading_deg') _headingExpiry?.cancel();
        at.value = e['zero'] == true ? const SensorReading([0]) : null;
        return;
      }
      if (e['k'] == 'heading_deg') {
        _headingExpiry?.cancel();
        if (e['none'] is! String) {
          _headingExpiry = Timer(const Duration(seconds: 2), () {
            if (generation == _generation && identical(_now['heading_deg'], at)) {
              at.value = const SensorReading([], none: 'Waiting for a fresh compass reading.');
            }
          });
        }
      }
      at.value = e['none'] is String
          ? SensorReading(const [], none: e['none'] as String)
          : SensorReading([for (final v in (e['v'] as List?) ?? const []) (v as num).toDouble()], accuracy: (e['a'] as num?)?.toInt() ?? 3);
    }, onError: (Object _) {
      if (generation == _generation) {
        _headingExpiry?.cancel();
        _now['heading_deg']?.value = const SensorReading([], none: 'The compass is unavailable.');
      }
    });
  }
}

/// Rebuilds with the latest reading while it is on screen.
class LiveReading extends StatefulWidget {
  const LiveReading(this.sensor, {super.key, this.fast = false, this.foregroundOnly = false, required this.builder});
  final String sensor;
  final bool fast;
  final bool foregroundOnly;
  final Widget Function(BuildContext context, SensorReading? now) builder;

  @override
  State<LiveReading> createState() => _LiveReadingState();
}

class _LiveReadingState extends State<LiveReading> {
  ValueNotifier<SensorReading?>? _now;

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    final show = !widget.foregroundOnly || (ModalRoute.isCurrentOf(context) ?? true);
    if (show) {
      _now ??= SensorLive.instance.watch(widget.sensor, fast: widget.fast);
    } else {
      _release();
    }
  }

  void _release() {
    if (_now == null) return;
    _now = null;
    SensorLive.instance.release(widget.sensor, fast: widget.fast);
  }

  @override
  void dispose() {
    _release();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final reading = _now;
    return reading == null ? widget.builder(context, null) :
        ValueListenableBuilder(valueListenable: reading, builder: (context, r, _) => widget.builder(context, r));
  }
}
