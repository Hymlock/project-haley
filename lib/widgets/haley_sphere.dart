import 'dart:async';
import 'dart:io';
import 'dart:ffi' show sizeOf, IntPtr;
import 'dart:math' as math;
import 'dart:ui' as ui;
import 'package:flutter/material.dart';
import 'package:flutter/scheduler.dart';
import '../services/haley_sensor_live.dart';
import 'haley_symbol.dart';

enum SphereTier { still, light, full }

/// Start conservatively on smaller CPUs and step down on sustained raster pressure.
SphereTier sphereTier(int cores, bool reduced, bool narrow) =>
    reduced || cores <= 2
    ? SphereTier.still
    : narrow || cores < 6
    ? SphereTier.light
    : SphereTier.full;

class HaleySphere extends StatefulWidget {
  const HaleySphere({
    super.key,
    required this.color,
    required this.speed,
    required this.listening,
    required this.speaking,
    required this.bands,
    this.progress,
    this.working = false,
  });
  final Color color;
  final double speed;
  final bool listening, speaking, working;
  final ValueNotifier<List<double>> bands;
  final double? progress;
  @override
  State<HaleySphere> createState() => _Sphere();
}

class _Sphere extends State<HaleySphere> with SingleTickerProviderStateMixin {
  late final Ticker ticker = createTicker(_tick);
  late Color color = widget.color;
  late double speed = widget.speed;
  late Color origin = color;
  late double initialSpeed = speed;
  double finish = 1, sparkle = 0;
  double clock = 0, morph = 1, wake = 1;
  Duration previous = Duration.zero, sampled = Duration.zero;
  final levels = [0.0, 0.0, 0.0];
  Offset tilt = Offset.zero;
  ValueNotifier<SensorReading?>? gyro;
  ui.FragmentShader? shader;
  SphereTier tier = SphereTier.still;
  SphereTier ceiling = SphereTier.full;
  int frames = 0, slow = 0, steps = 0;
  final running = Stopwatch();
  Timer? retry;
  bool loading = false;
  late List<double> last = widget.bands.value;

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    _configure();
  }

  void _configure() {
    final target = sphereTier(
      Platform.numberOfProcessors,
      MediaQuery.disableAnimationsOf(context) ||
          !TickerMode.valuesOf(context).enabled,
      sizeOf<IntPtr>() == 4,
    );
    tier = target.index > ceiling.index ? ceiling : target;
    if (tier == SphereTier.still || tier == SphereTier.light) {
      if (gyro != null) SensorLive.instance.release('turn_dps', fast: true);
      gyro = null;
      tilt = Offset.zero;
    } else if (Platform.isAndroid) {
      gyro ??= SensorLive.instance.watch('turn_dps', fast: true);
    }
    if (tier == SphereTier.still) {
      if (ticker.isActive) {
        ticker.stop();
        SchedulerBinding.instance.removeTimingsCallback(_timings);
      }
      color = widget.color;
      speed = widget.speed;
      wake = morph = 1;
      previous = Duration.zero;
      return;
    }
    if (!ticker.isActive) {
      ticker.start();
      frames = slow = 0;
      running
        ..reset()
        ..start();
      SchedulerBinding.instance.addTimingsCallback(_timings);
    }
    if (shader == null && !loading) _load();
  }

  Future<void> _load() async {
    loading = true;
    try {
      final program = await ui.FragmentProgram.fromAsset('shaders/haley.frag');
      if (mounted) setState(() => shader = program.fragmentShader());
    } catch (_) {
      if (mounted) {
        setState(() {
          ceiling = SphereTier.still;
          _configure();
        });
      }
    } finally {
      loading = false;
    }
  }

  void _timings(List<ui.FrameTiming> timings) {
    if (!mounted || tier == SphereTier.still) return;
    // Opening the app or a page is slow whatever the sphere does: not held against it.
    if (running.elapsed < const Duration(seconds: 4)) return;
    for (final frame in timings) {
      frames++;
      if (frame.rasterDuration.inMicroseconds >
          1000000 / View.of(context).display.refreshRate) {
        slow++;
      }
      if (frames >= 90) {
        final drop = slow > frames / 4;
        frames = slow = 0;
        if (drop) {
          ceiling = SphereTier.values[tier.index - 1];
          // The phone may only have been busy: looks again later, each time after a longer wait.
          if (steps < 4) {
            retry?.cancel();
            retry = Timer(Duration(minutes: 1 << steps++), () {
              if (!mounted) return;
              ceiling = SphereTier.full;
              setState(_configure);
            });
          }
          setState(_configure);
          return;
        }
      }
    }
  }

  @override
  void didUpdateWidget(HaleySphere old) {
    super.didUpdateWidget(old);
    if (tier == SphereTier.still) {
      color = widget.color;
      speed = widget.speed;
      return;
    }
    if (old.color != widget.color || old.speed != widget.speed) {
      origin = color;
      initialSpeed = speed;
      morph = 0;
    }
    if (old.speaking && !widget.speaking) finish = 0;
    if (!old.listening && widget.listening) wake = 0;
    if (old.listening != widget.listening || old.speaking != widget.speaking) {
      last = widget.bands.value;
      sampled = const Duration(seconds: -1);
    }
  }

  void _tick(Duration elapsed) {
    final delta = elapsed - previous;
    // At rest she only breathes: half the frames look the same and spare the battery.
    final rest = morph == 1 && finish == 1 && wake == 1 && widget.speed <= 1 &&
        !widget.listening && !widget.speaking && !widget.working;
    if ((rest || tier == SphereTier.light) && delta.inMilliseconds < 30) return;
    previous = elapsed;
    final dt = (delta.inMicroseconds / 1e6).clamp(0.0, .05);
    morph = math.min(1, morph + dt / .30);
    final mix = Curves.easeInOut.transform(morph);
    color = Color.lerp(origin, widget.color, mix)!;
    speed = ui.lerpDouble(initialSpeed, widget.speed, mix)!;
    clock += dt * speed;
    wake = math.min(1, wake + dt / .65);
    if (last != widget.bands.value) {
      last = widget.bands.value;
      sampled = elapsed;
    }
    final fresh =
        (widget.listening || widget.speaking) &&
        (elapsed - sampled).inMilliseconds < 180;
    for (int i = 0; i < 3; i++) {
      levels[i] += ((fresh ? last[i] : 0) - levels[i]) * math.min(1, dt * 18);
    }
    finish = math.min(1, finish + dt / .62);
    final shine = widget.speaking
        ? .12 + .32 * math.pow(math.sin(clock * 3.2), 6) + .5 * levels[2]
        : math.pow(math.sin(math.pi * finish), 4).toDouble();
    sparkle += (shine - sparkle) * math.min(1, dt * 20);
    final values = gyro?.value?.values;
    if (values != null && values.length >= 3) {
      final move = Offset(values[2], -values[1]) * .085;
      tilt = Offset.lerp(
        tilt,
        move.distance > 5 ? Offset.fromDirection(move.direction, 5) : move,
        dt * 10,
      )!;
    }
    setState(() {});
  }

  @override
  void dispose() {
    if (gyro != null) SensorLive.instance.release('turn_dps', fast: true);
    if (ticker.isActive) {
      SchedulerBinding.instance.removeTimingsCallback(_timings);
    }
    ticker.dispose();
    retry?.cancel();
    shader?.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final still = tier == SphereTier.still;
    final bloom = Curves.easeOut.transform(((wake - .4) / .6).clamp(0.0, 1.0));
    return RepaintBoundary(
      child: Transform.translate(
        offset: tilt,
        child: Stack(
          alignment: Alignment.center,
          children: [
            Positioned.fill(
              child: Transform.scale(
                scale: 1 - .17 * math.sin(math.pi * bloom),
                child: CustomPaint(
                  painter: _Glass(
                    still ? null : shader,
                    color,
                    clock,
                    levels,
                    tier,
                    speed,
                    widget.working,
                    widget.progress,
                  ),
                ),
              ),
            ),
            LayoutBuilder(
              builder: (_, box) => HaleySymbol.light(
                size: box.biggest.shortestSide * .31,
                color: color,
                sparkle: still ? 0 : sparkle,
                reveal: math.min(1, wake * 2.3),
              ),
            ),
          ],
        ),
      ),
    );
  }
}

class _Glass extends CustomPainter {
  _Glass(
    this.shader,
    this.color,
    this.clock,
    this.levels,
    this.tier,
    this.speed,
    this.working,
    this.progress,
  );
  final ui.FragmentShader? shader;
  final Color color;
  final double clock, speed;
  final List<double> levels;
  final SphereTier tier;
  final bool working;
  final double? progress;

  @override
  void paint(Canvas c, Size size) {
    final center = size.center(Offset.zero);
    final radius = size.shortestSide / 2;
    final paint = Paint();
    final program = shader;
    if (program != null) {
      int index = 0;
      for (final x in <double>[
        size.width,
        size.height,
        clock,
        color.r,
        color.g,
        color.b,
        ...levels,
        tier == SphereTier.full ? 1.0 : 0.0,
        speed / 4,
      ]) {
        program.setFloat(index++, x);
      }
      c.drawRect(Offset.zero & size, paint..shader = program);
      paint.shader = null;
    } else {
      paint.shader = RadialGradient(
        colors: [
          color.withValues(alpha: .35),
          const Color(0xff081929),
          color,
          color.withValues(alpha: 0),
        ],
        stops: const [0, .55, .58, .85],
      ).createShader(Offset.zero & size);
      c.drawCircle(center, radius, paint);
      paint.shader = null;
      c.drawOval(
        Rect.fromCenter(
          center: center,
          width: radius * 1.6,
          height: radius * .84,
        ),
        paint
          ..color = color.withValues(alpha: .55)
          ..style = PaintingStyle.stroke,
      );
    }
    if (working) {
      c.drawArc(
        Rect.fromCircle(center: center, radius: radius * .94),
        progress == null ? clock : -math.pi / 2,
        2 * math.pi * (progress ?? .22),
        false,
        paint
          ..color = color
          ..style = PaintingStyle.stroke
          ..strokeCap = StrokeCap.round
          ..strokeWidth = 2,
      );
    }
  }

  @override
  bool shouldRepaint(_Glass old) =>
      old.clock != clock ||
      old.color != color ||
      old.shader != shader ||
      old.progress != progress ||
      old.working != working ||
      old.tier != tier;
}
