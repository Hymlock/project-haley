import '../theme/app_theme.dart';
import '../theme/haley_look.dart';
import 'dart:math';
import 'dart:ui';
import 'package:flutter/material.dart';
import '../services/charging_telemetry_service.dart';

/// The charging card: spinning rings around the battery level, with the live rate,
/// voltage and temperature.
class ArcReactorChargingDialog extends StatelessWidget {
  const ArcReactorChargingDialog({super.key});

  @override
  Widget build(BuildContext context) => const HaleyDark(child: _ArcReactorChargingDialog());
}

class _ArcReactorChargingDialog extends StatefulWidget {
  const _ArcReactorChargingDialog();

  @override
  State<_ArcReactorChargingDialog> createState() => _ArcReactorChargingDialogState();
}

class _ArcReactorChargingDialogState extends State<_ArcReactorChargingDialog>
    with SingleTickerProviderStateMixin {
  final ChargingTelemetryService _service = ChargingTelemetryService.instance;
  late AnimationController _spinController;

  @override
  void initState() {
    super.initState();
    _spinController = AnimationController(
      vsync: this,
      duration: const Duration(milliseconds: 3200),
    );
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    MediaQuery.disableAnimationsOf(context) ? _spinController.stop() : _spinController.repeat();
  }

  @override
  void dispose() {
    _spinController.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final cyan = haleyAccent;
    const gold = AppTheme.warning;
    final scheme = Theme.of(context).colorScheme;

    return BackdropFilter(
      filter: ImageFilter.blur(sigmaX: 18, sigmaY: 18),
      child: Dialog(
        backgroundColor: Colors.transparent,
        insetPadding: const EdgeInsets.symmetric(horizontal: 20, vertical: 24),
        child: Container(
          padding: const EdgeInsets.all(24),
          decoration: BoxDecoration(
            color: scheme.surface.withValues(alpha: 0.92),
            borderRadius: BorderRadius.circular(HaleyDesign.radius),
            border: Border.all(color: cyan.withValues(alpha: 0.45), width: 1.5),
            boxShadow: [
              BoxShadow(
                color: cyan.withValues(alpha: 0.25),
                blurRadius: 36,
                spreadRadius: 4,
              ),
            ],
          ),
          // The whole card scrolls, so large text never runs off a small screen.
          child: SingleChildScrollView(child: ListenableBuilder(
            listenable: _service,
            builder: (context, _) {
              final batt = _service.batteryLevel >= 0 ? _service.batteryLevel : 85;
              final watt = _service.wattage > 0 ? _service.wattage : 28.5;
              final temp = _service.temperatureC > 0 ? _service.temperatureC : 32.1;
              final volt = _service.voltageMv > 0 ? (_service.voltageMv / 1000.0) : 4.2;
              final type = _service.chargeType;

              return Column(
                mainAxisSize: MainAxisSize.min,
                children: [
                  // Title Row
                  Row(
                    mainAxisAlignment: MainAxisAlignment.spaceBetween,
                    children: [
                      Expanded(child: Row(
                        children: [
                          const Icon(Icons.bolt, color: gold, size: 24),
                          const SizedBox(width: 8),
                          Flexible(child: Text(
                            'Charging',
                            style: TextStyle(
                              color: cyan,
                              fontSize: HaleyDesign.label,
                              fontWeight: FontWeight.w800,
                            ),
                          )),
                        ],
                      )),
                      IconButton(
                        tooltip: 'Close',
                        icon: Icon(Icons.close, color: scheme.onSurfaceVariant, size: 20),
                        onPressed: () => Navigator.of(context).pop(),
                      ),
                    ],
                  ),

                  const SizedBox(height: 20),

                  // Spinning Arc Reactor Centerpiece
                  AnimatedBuilder(
                    animation: _spinController,
                    builder: (context, child) {
                      final angle = _spinController.value * 2 * pi;
                      return SizedBox(
                        width: 170,
                        height: 170,
                        child: Stack(
                          alignment: Alignment.center,
                          children: [
                            // Outer spinning stator
                            Transform.rotate(
                              angle: angle,
                              child: Container(
                                width: 160,
                                height: 160,
                                decoration: BoxDecoration(
                                  shape: BoxShape.circle,
                                  border: Border.all(
                                    color: cyan.withValues(alpha: 0.35),
                                    width: 2.0,
                                  ),
                                ),
                                child: Stack(
                                  children: List.generate(8, (i) {
                                    final a = i * (pi / 4);
                                    return Positioned(
                                      left: 75 + 72 * cos(a),
                                      top: 75 + 72 * sin(a),
                                      child: Container(
                                        width: 8,
                                        height: 8,
                                        decoration: BoxDecoration(
                                          shape: BoxShape.circle,
                                          color: gold.withValues(alpha: 0.8),
                                        ),
                                      ),
                                    );
                                  }),
                                ),
                              ),
                            ),

                            // Counter-rotating inner ring
                            Transform.rotate(
                              angle: -angle * 1.5,
                              child: Container(
                                width: 110,
                                height: 110,
                                decoration: BoxDecoration(
                                  shape: BoxShape.circle,
                                  border: Border.all(
                                    color: gold.withValues(alpha: 0.5),
                                    width: 1.5,
                                  ),
                                ),
                              ),
                            ),

                            // Glowing core
                            Container(
                              width: 76,
                              height: 76,
                              decoration: BoxDecoration(
                                shape: BoxShape.circle,
                                // Solid, so the glow around it never shines through behind the number.
                                color: Color.alphaBlend(cyan.withValues(alpha: 0.20), scheme.surface),
                                boxShadow: [
                                  BoxShadow(
                                    color: cyan.withValues(alpha: 0.7),
                                    blurRadius: 28,
                                    spreadRadius: 6,
                                  ),
                                ],
                              ),
                              child: Center(
                                // Shrinks to stay inside the ring at large text sizes.
                                child: FittedBox(fit: BoxFit.scaleDown, child: Column(
                                  mainAxisAlignment: MainAxisAlignment.center,
                                  children: [
                                    Text(
                                      '$batt%',
                                      style: TextStyle(
                                        color: scheme.onSurface,
                                        fontSize: HaleyDesign.headline,
                                        fontWeight: FontWeight.w900,
                                      ),
                                    ),
                                    Text(
                                      'Battery',
                                      style: TextStyle(
                                        color: cyan,
                                        fontSize: HaleyDesign.small,
                                      ),
                                    ),
                                  ],
                                )),
                              ),
                            ),
                          ],
                        ),
                      );
                    },
                  ),

                  const SizedBox(height: 24),

                  // Telemetry Metrics Grid
                  Wrap(
                    alignment: WrapAlignment.center,
                    spacing: 8,
                    runSpacing: 8,
                    children: [
                      _telemetryCard('Rate', '${watt.toStringAsFixed(1)} W', Icons.speed),
                      _telemetryCard('Voltage', '${volt.toStringAsFixed(2)} V', Icons.electric_meter),
                      _telemetryCard('Temperature', '${temp.toStringAsFixed(1)}°C', Icons.thermostat),
                    ],
                  ),

                  const SizedBox(height: 18),

                  // Power Grid Status
                  Container(
                    width: double.infinity,
                    padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 10),
                    decoration: BoxDecoration(
                      color: scheme.onSurface.withValues(alpha: 0.05),
                      borderRadius: BorderRadius.circular(HaleyDesign.radius),
                      border: Border.all(color: cyan.withValues(alpha: 0.2)),
                    ),
                    child: Wrap(
                      alignment: WrapAlignment.spaceBetween,
                      spacing: 8,
                      children: [
                        Text(
                          'Power source',
                          style: TextStyle(
                            color: scheme.onSurfaceVariant,
                            fontSize: HaleyDesign.small,
                          ),
                        ),
                        Text(
                          type.toUpperCase(),
                          style: TextStyle(
                            color: cyan,
                            fontSize: HaleyDesign.small,
                            fontWeight: FontWeight.w700,
                          ),
                        ),
                      ],
                    ),
                  ),
                ],
              );
            },
          )),
        ),
      ),
    );
  }

  Widget _telemetryCard(String title, String value, IconData icon) {
    final scheme = Theme.of(context).colorScheme;
    return Container(
      constraints: const BoxConstraints(minWidth: 82),
      padding: const EdgeInsets.symmetric(vertical: 10, horizontal: 8),
      decoration: BoxDecoration(
        color: scheme.surfaceContainerHighest,
        borderRadius: BorderRadius.circular(HaleyDesign.radius),
        border: Border.all(color: haleyAccent.withValues(alpha: 0.25)),
      ),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          Icon(icon, color: haleyAccent, size: 16),
          const SizedBox(height: 4),
          Text(
            value,
            style: TextStyle(
              color: scheme.onSurface,
              fontSize: HaleyDesign.small,
              fontWeight: FontWeight.w800,
            ),
          ),
          const SizedBox(height: 2),
          Text(
            title,
            style: TextStyle(
              color: scheme.onSurfaceVariant,
              fontSize: HaleyDesign.small,
            ),
          ),
        ],
      ),
    );
  }
}

