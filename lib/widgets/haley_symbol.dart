import 'package:flutter/material.dart';

/// Haley's symbol: the crescent ring and its four-point star, as on her launcher icon (owner,
/// Dec 12: "our Haley symbol and icon is not anywhere"). Drawn, so it is sharp at any size; the
/// same shapes as android/app/src/main/res/drawable/haley_symbol.xml.
class HaleySymbol extends StatelessWidget {
  /// On her own dark round tile, which reads on a light and on a dark page.
  const HaleySymbol({super.key, this.size = 24}) : color = null, reveal = null, sparkle = 0;

  /// One plain colour and no tile, where an ordinary icon would stand.
  const HaleySymbol.plain({super.key, this.size = 24, required Color this.color}) : reveal = null, sparkle = 0;

  const HaleySymbol.light({super.key, required this.size, required this.color, required this.reveal, this.sparkle = 0});

  final double sparkle;
  final double? reveal;
  final double size;
  final Color? color;

  @override
  Widget build(BuildContext context) => ExcludeSemantics(
        child: SizedBox.square(dimension: size, child: CustomPaint(painter: _SymbolPainter(color, reveal, sparkle))),
      );
}

class _SymbolPainter extends CustomPainter {
  const _SymbolPainter(this.color, this.reveal, this.sparkle);
  final double sparkle;
  final double? reveal;
  final Color? color;

  /// Around the ring, clockwise from the right; the last is the first again.
  static const _around = [
    Color(0xFFA866FC), Color(0xFF9357FC), Color(0xFF874EFC), Color(0xFF7845FC), Color(0xFF663FFC), Color(0xFF573FF9),
    Color(0xFF424BED), Color(0xFF3651E7), Color(0xFF2A60DB), Color(0xFF1E75D2), Color(0xFF1887C9), Color(0xFF0F9FC0),
    Color(0xFF0FB4C0), Color(0xFF0CC6BD), Color(0xFF12CCC0), Color(0xFF15D5C3), Color(0xFF1BDEC6), Color(0xFF30EDCF),
    Color(0xFF48F6D8), Color(0xFF5AF9DB), Color(0xFF57F6D8), Color(0xFFB87AFC), Color(0xFFB872FC), Color(0xFFB472FC),
    Color(0xFFA866FC),
  ];
  static const _star = Color(0xFFE1FCF6);

  static final _ringPath = _path(
      'M162.40,83.44C152.48,75.01 137.62,68.22 119.33,68.21C85.09,68.14 59.93,95.50 58.53,125.68C57.43,161.24 90.72,1'
      '92.19 123.97,192.02C158.56,191.07 184.44,163.19 183.98,130.51C183.53,118.47 180.32,108.81 176.22,101.34C175.42'
      ',100.79 178.18,110.97 178.08,114.14C177.66,142.85 154.33,167.98 125.27,169.37C95.93,169.38 71.95,146.53 72.05,'
      '125.46C72.70,103.10 98.63,76.94 134.34,75.50C144.88,75.93 157.15,79.02 162.40,83.44Z');
  static final _starPath = _path(
      'M170.84,65.56C173.71,76.31 176.67,85.22 194.27,87.51C180.25,89.48 173.84,95.94 171.55,108.09C168.88,96.53 162.'
      '37,90.36 146.90,88.11C160.50,86.66 168.51,79.54 170.84,65.56Z');

  /// The launcher art's outline: one move, then curves.
  static Path _path(String d) {
    final n = [for (final m in RegExp(r'[0-9.]+').allMatches(d)) double.parse(m[0]!)];
    final p = Path()..moveTo(n[0], n[1]);
    for (var i = 2; i + 5 < n.length; i += 6) {
      p.cubicTo(n[i], n[i + 1], n[i + 2], n[i + 3], n[i + 4], n[i + 5]);
    }
    return p..close();
  }

  @override
  void paint(Canvas canvas, Size size) {
    final one = color;
    final view = one == null ? const Rect.fromLTWH(44, 46, 164, 164) : const Rect.fromLTWH(54.4, 56.8, 144, 144);
    canvas
      ..save()
      ..scale(size.width / view.width, size.height / view.height)
      ..translate(-view.left, -view.top);
    final fill = Paint()..isAntiAlias = true;
    if (reveal != null && reveal! < 1) {
      final metric = _ringPath.computeMetrics().first;
      canvas.drawPath(metric.extractPath(0, metric.length * reveal!), fill
        ..style = PaintingStyle.stroke
        ..strokeWidth = 3
        ..color = one!);
    } else if (one != null && reveal != null) {
      // Tint the lower bevel and light the top rim, in the same space as the glass.
      final halo = Paint()
        ..color = one.withValues(alpha: .66)
        ..maskFilter = const MaskFilter.blur(BlurStyle.normal, 7);
      canvas.drawPath(_ringPath, halo);
      fill.shader = LinearGradient(
        begin: Alignment.topLeft, end: Alignment.bottomRight,
        colors: [Colors.white, Color.lerp(one, Colors.white, .7)!, one, Color.lerp(one, Colors.white, .65)!],
        stops: const [0, .35, .75, 1],
      ).createShader(view);
      canvas.drawPath(_ringPath, fill);
      canvas.drawPath(_ringPath, Paint()
        ..color = Colors.white.withValues(alpha:.7)
        ..style = PaintingStyle.stroke
        ..strokeWidth = 1.2);
      final scale = 1 + .28 * sparkle;
      canvas..save()..translate(171,88)..scale(scale)..translate(-171,-88);
      canvas.drawPath(_starPath, halo..color = Color.lerp(one,Colors.white,sparkle)!.withValues(alpha:.92));
      canvas.drawPath(_starPath, Paint()..color = Color.lerp(one,Colors.white,.73+.27*sparkle)!);
      canvas.restore();
    } else if (one != null) {
      fill.color = one;
      canvas
        ..drawPath(_ringPath, fill)
        ..drawPath(_starPath, fill);
    } else {
      fill.shader = const RadialGradient(colors: [Color(0xFF150348), Color(0xFF060022)]).createShader(view);
      canvas.drawCircle(view.center, view.width / 2, fill);
      fill.shader = const SweepGradient(colors: _around).createShader(Rect.fromCircle(center: const Offset(121.5, 130), radius: 70));
      canvas.drawPath(_ringPath, fill);
      canvas.drawPath(_starPath, Paint()..color = _star);
    }
    canvas.restore();
  }

  @override
  bool shouldRepaint(_SymbolPainter old) => old.color != color || old.reveal != reveal || old.sparkle != sparkle;
}
