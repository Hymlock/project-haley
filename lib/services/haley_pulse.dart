import 'dart:math' as math;

/// Timestamped luminance samples only. Require a red field and regular, distinct peaks.
class PulseWindow {
  final times = <double>[];
  final trace = <double>[];
  void clear() {
    times.clear();
    trace.clear();
  }

  int? add(double ms, double y, double red) {
    if (!ms.isFinite ||
        !y.isFinite ||
        !red.isFinite ||
        y < 12 ||
        y > 243 ||
        red < 145) {
      clear();
      return null;
    }
    if (times.isNotEmpty && (ms <= times.last || ms - times.last > 150))
      clear();
    times.add(ms);
    trace.add(y);
    while (times.length > 400 || ms - times.first > 10000) {
      times.removeAt(0);
      trace.removeAt(0);
    }
    if (ms - times.first < 8000 || trace.length < 80) return null;
    final avg = trace.reduce((a, b) => a + b) / trace.length;
    final sd = math.sqrt(
      trace.fold<double>(0, (a, v) => a + (v - avg) * (v - avg)) / trace.length,
    );
    if (sd < .22 || sd > 12) return null;
    final beats = <double>[];
    bool armed = false;
    for (int i = 0; i < trace.length; i++) {
      if ((trace[i] - avg).abs() > 3.5 * sd) return null;
      if (trace[i] < avg - .55 * sd) armed = true;
      if (armed && trace[i] > avg + .55 * sd) {
        beats.add(times[i]);
        armed = false;
      }
    }
    if (beats.length < 5) return null;
    final gap = (beats.last - beats.first) / (beats.length - 1);
    if (gap < 300 ||
        gap > 1500 ||
        ms - beats.last > 1.35 * gap ||
        beats.first - times.first > 1.5 * gap)
      return null;
    for (int i = 1; i < beats.length; i++) {
      if ((beats[i] - beats[i - 1] - gap).abs() > .16 * gap) return null;
    }
    return (60000 / gap).round();
  }
}
