import '../theme/app_theme.dart';
import '../theme/haley_look.dart';
import 'dart:math';
import 'dart:ui';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import '../services/airspace_radar_service.dart';

/// 📡 Overhead Airspace & Satellite Radar HUD Dialog
class AirspaceRadarDialog extends StatelessWidget {
  const AirspaceRadarDialog({super.key});

  @override
  Widget build(BuildContext context) => const HaleyDark(child: _AirspaceRadarDialog());
}

class _AirspaceRadarDialog extends StatefulWidget {
  const _AirspaceRadarDialog();

  @override
  State<_AirspaceRadarDialog> createState() => _AirspaceRadarDialogState();
}

class _AirspaceRadarDialogState extends State<_AirspaceRadarDialog>
    with SingleTickerProviderStateMixin {
  final AirspaceRadarService _service = AirspaceRadarService.instance;
  late AnimationController _sweepController;

  @override
  void initState() {
    super.initState();
    _sweepController = AnimationController(
      vsync: this,
      duration: const Duration(milliseconds: 3600),
    );
    _service.scanAirspace();
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    MediaQuery.disableAnimationsOf(context) ? _sweepController.stop() : _sweepController.repeat();
  }

  @override
  void dispose() {
    _sweepController.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    const green = AppTheme.success;
    final cyan = haleyAccent;
    final scheme = Theme.of(context).colorScheme;

    return BackdropFilter(
      filter: ImageFilter.blur(sigmaX: 16, sigmaY: 16),
      child: Dialog(
        backgroundColor: Colors.transparent,
        insetPadding: const EdgeInsets.symmetric(horizontal: 16, vertical: 24),
        child: Container(
          height: 560,
          padding: const EdgeInsets.all(20),
          decoration: BoxDecoration(
            color: scheme.surface.withValues(alpha: 0.94),
            borderRadius: BorderRadius.circular(HaleyDesign.radius),
            border: Border.all(color: green.withValues(alpha: 0.45), width: 1.4),
            boxShadow: [
              BoxShadow(
                color: green.withValues(alpha: 0.2),
                blurRadius: 32,
              ),
            ],
          ),
          child: ListenableBuilder(
            listenable: _service,
            builder: (context, _) {
              final flights = _service.nearbyFlights;
              final iss = _service.issPass;

              return Column(
                children: [
                  // Header
                  Row(
                    children: [
                      Container(
                        padding: const EdgeInsets.all(8),
                        decoration: BoxDecoration(
                          shape: BoxShape.circle,
                          color: green.withValues(alpha: 0.15),
                          border: Border.all(color: green.withValues(alpha: 0.5)),
                        ),
                        child: const Icon(Icons.radar, color: green, size: 20),
                      ),
                      const SizedBox(width: 12),
                      Expanded(
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            const Text(
                              'Aircraft overhead',
                              style: TextStyle(
                                color: green,
                                fontSize: HaleyDesign.label,
                                fontWeight: FontWeight.w800,
                              ),
                            ),
                            Text(
                              'Live flights and the space station',
                              style: TextStyle(
                                color: scheme.onSurfaceVariant,
                                fontSize: HaleyDesign.small,
                              ),
                            ),
                          ],
                        ),
                      ),
                      IconButton(
                        tooltip: 'Close',
                        icon: Icon(Icons.close, color: scheme.onSurfaceVariant, size: 20),
                        onPressed: () => Navigator.of(context).pop(),
                      ),
                    ],
                  ),

                  const SizedBox(height: 16),

                  // Everything between the title and the button scrolls as one list, so large
                  // text never squeezes the flights out.
                  Expanded(child: ListView(children: [
                  // Radar Scope Display
                  Container(
                    constraints: const BoxConstraints(minHeight: 160),
                    width: double.infinity,
                    decoration: BoxDecoration(
                      color: scheme.scrim.withValues(alpha: 0.54),
                      borderRadius: BorderRadius.circular(HaleyDesign.radius),
                      border: Border.all(color: green.withValues(alpha: 0.3)),
                    ),
                    child: AnimatedBuilder(
                      animation: _sweepController,
                      builder: (context, child) {
                        return CustomPaint(
                          painter: _RadarScopePainter(
                            angle: _sweepController.value * 2 * pi,
                            aircraftCount: flights.length,
                          ),
                          child: Center(
                            child: Column(
                              mainAxisSize: MainAxisSize.min,
                              mainAxisAlignment: MainAxisAlignment.center,
                              children: [
                                Text(
                                  _service.isScanning ? 'Checking…' : _service.scanProblem ?? '${flights.length} aircraft',
                                  textAlign: TextAlign.center,
                                  style: const TextStyle(
                                    color: green,
                                    fontSize: HaleyDesign.label,
                                    fontWeight: FontWeight.w900,
                                  ),
                                ),
                                if (!_service.isScanning && _service.scanProblem == null) Text(
                                  'Within about 40 miles',
                                  style: TextStyle(
                                    color: scheme.onSurfaceVariant,
                                    fontSize: HaleyDesign.small,
                                  ),
                                ),
                              ],
                            ),
                          ),
                        );
                      },
                    ),
                  ),

                  const SizedBox(height: 12),

                  // ISS Satellite Card
                  if (iss != null)
                    Container(
                      padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 8),
                      decoration: BoxDecoration(
                        color: cyan.withValues(alpha: 0.08),
                        borderRadius: BorderRadius.circular(HaleyDesign.radius),
                        border: Border.all(color: cyan.withValues(alpha: 0.3)),
                      ),
                      child: Row(
                        children: [
                          Icon(Icons.satellite_alt, color: cyan, size: 16),
                          const SizedBox(width: 8),
                          Expanded(
                            child: Text(
                              'Space station: ${iss.distanceFromUserKm.toInt()} km away, ${iss.altitudeKm.toInt()} km up',
                              style: TextStyle(
                                color: scheme.onSurface,
                                fontSize: HaleyDesign.small,
                              ),
                            ),
                          ),
                        ],
                      ),
                    ),

                  const SizedBox(height: 10),

                  // Aircraft List
                  for (final f in flights)
                        Container(
                          margin: const EdgeInsets.symmetric(vertical: 4),
                          padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
                          decoration: BoxDecoration(
                            color: scheme.onSurface.withValues(alpha: 0.04),
                            borderRadius: BorderRadius.circular(HaleyDesign.radius),
                            border: Border.all(color: green.withValues(alpha: 0.2)),
                          ),
                          child: Row(
                            children: [
                              const Icon(Icons.flight, color: green, size: 18),
                              const SizedBox(width: 10),
                              Expanded(
                                child: Column(
                                  crossAxisAlignment: CrossAxisAlignment.start,
                                  children: [
                                    Text(
                                      f.callsign,
                                      style: TextStyle(
                                        color: scheme.onSurface,
                                        fontSize: HaleyDesign.small,
                                        fontWeight: FontWeight.w700,
                                      ),
                                    ),
                                    Text(
                                      '${f.originCountry} • ${f.compassDirection} at ${f.velocityKnots.toInt()} kts',
                                      style: TextStyle(color: scheme.onSurfaceVariant, fontSize: HaleyDesign.small),
                                    ),
                                  ],
                                ),
                              ),
                              Column(
                                crossAxisAlignment: CrossAxisAlignment.end,
                                children: [
                                  Text(
                                    '${f.altitudeFeet.toInt()} ft',
                                    style: const TextStyle(
                                      color: green,
                                      fontSize: HaleyDesign.small,
                                      fontWeight: FontWeight.w800,
                                    ),
                                  ),
                                  Text(
                                    '${f.distanceMiles.toStringAsFixed(1)} mi',
                                    style: TextStyle(
                                      color: scheme.onSurfaceVariant,
                                      fontSize: HaleyDesign.small,
                                    ),
                                  ),
                                ],
                              ),
                            ],
                          ),
                        ),
                  ])),

                  const SizedBox(height: 10),

                  // Rescan Button
                  SizedBox(
                    width: double.infinity,
                    child: ElevatedButton.icon(
                      style: ElevatedButton.styleFrom(
                        minimumSize: const Size(64, HaleyDesign.touch),
                        backgroundColor: green.withValues(alpha: 0.20),
                        foregroundColor: scheme.onSurface,
                        shape: RoundedRectangleBorder(
                          borderRadius: BorderRadius.circular(HaleyDesign.radius),
                          side: const BorderSide(color: green, width: 1.2),
                        ),
                      ),
                      onPressed: () {
                        HapticFeedback.mediumImpact();
                        _service.scanAirspace();
                      },
                      icon: const Icon(Icons.refresh, size: 18),
                      label: const Text(
                        'Look again',
                        style: TextStyle(
                          fontSize: HaleyDesign.small,
                          fontWeight: FontWeight.w700,
                        ),
                      ),
                    ),
                  ),
                ],
              );
            },
          ),
        ),
      ),
    );
  }
}

class _RadarScopePainter extends CustomPainter {
  final double angle;
  final int aircraftCount;
  _RadarScopePainter({required this.angle, required this.aircraftCount});

  @override
  void paint(Canvas canvas, Size size) {
    final center = Offset(size.width / 2, size.height / 2);
    final radius = min(size.width, size.height) / 2 - 12;

    final gridPaint = Paint()
      ..color = AppTheme.success.withValues(alpha: 0.18)
      ..style = PaintingStyle.stroke
      ..strokeWidth = 1.0;

    // Rings
    canvas.drawCircle(center, radius, gridPaint);
    canvas.drawCircle(center, radius * 0.66, gridPaint);
    canvas.drawCircle(center, radius * 0.33, gridPaint);

    // Crosshairs
    canvas.drawLine(Offset(center.dx - radius, center.dy), Offset(center.dx + radius, center.dy), gridPaint);
    canvas.drawLine(Offset(center.dx, center.dy - radius), Offset(center.dx, center.dy + radius), gridPaint);

    // Sweep line
    final sweepEnd = Offset(center.dx + radius * cos(angle), center.dy + radius * sin(angle));
    final sweepPaint = Paint()
      ..color = AppTheme.success.withValues(alpha: 0.7)
      ..strokeWidth = 1.8;
    canvas.drawLine(center, sweepEnd, sweepPaint);

    // Sweep trail
    final trailPaint = Paint()
      ..shader = SweepGradient(
        startAngle: 0.0,
        endAngle: 2 * pi,
        colors: [
          Colors.transparent,
          AppTheme.success.withValues(alpha: 0.25),
        ],
        transform: GradientRotation(angle - 0.5),
      ).createShader(Rect.fromCircle(center: center, radius: radius));
    canvas.drawCircle(center, radius, trailPaint);
  }

  @override
  bool shouldRepaint(covariant _RadarScopePainter oldDelegate) => true;
}

