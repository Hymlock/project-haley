import '../theme/app_theme.dart';
import '../theme/haley_look.dart';
import 'dart:ui';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import '../services/air_gesture_service.dart';

/// 🖐️ Air Gestures Holographic Control HUD
///
/// Displays real-time optical proximity wave telemetry, gesture triggers,
/// and interactive touchless simulation buttons.
class AirGesturesHudWidget extends StatelessWidget {
  const AirGesturesHudWidget({super.key});

  @override
  Widget build(BuildContext context) => const HaleyDark(child: _AirGesturesHudWidget());
}

class _AirGesturesHudWidget extends StatefulWidget {
  const _AirGesturesHudWidget();

  @override
  State<_AirGesturesHudWidget> createState() => _AirGesturesHudWidgetState();
}

class _AirGesturesHudWidgetState extends State<_AirGesturesHudWidget>
    with SingleTickerProviderStateMixin {
  final AirGestureService _service = AirGestureService.instance;
  late AnimationController _pulseController;

  @override
  void initState() {
    super.initState();
    _pulseController = AnimationController(
      vsync: this,
      duration: const Duration(milliseconds: 1600),
    );
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    MediaQuery.disableAnimationsOf(context) ? _pulseController.stop() : _pulseController.repeat();
  }

  @override
  void dispose() {
    _pulseController.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final cyan = haleyAccent;
    final scheme = Theme.of(context).colorScheme;

    return BackdropFilter(
      filter: ImageFilter.blur(sigmaX: 16, sigmaY: 16),
      child: Dialog(
        backgroundColor: Colors.transparent,
        insetPadding: const EdgeInsets.symmetric(horizontal: 20, vertical: 24),
        child: Container(
          padding: const EdgeInsets.all(22),
          decoration: BoxDecoration(
            color: scheme.surface.withValues(alpha: 0.92),
            borderRadius: BorderRadius.circular(HaleyDesign.radius),
            border: Border.all(color: cyan.withValues(alpha: 0.35), width: 1.4),
            boxShadow: [
              BoxShadow(
                color: cyan.withValues(alpha: 0.18),
                blurRadius: 30,
                spreadRadius: 2,
              ),
            ],
          ),
          // The whole card scrolls, so large text never runs off a small screen.
          child: SingleChildScrollView(child: ListenableBuilder(
            listenable: _service,
            builder: (context, _) {
              final isArmed = _service.isEnabled;

              return Column(
                mainAxisSize: MainAxisSize.min,
                children: [
                  // Header
                  Row(
                    children: [
                      Container(
                        padding: const EdgeInsets.all(8),
                        decoration: BoxDecoration(
                          shape: BoxShape.circle,
                          color: cyan.withValues(alpha: 0.15),
                          border: Border.all(color: cyan.withValues(alpha: 0.5)),
                        ),
                        child: Icon(Icons.pan_tool_outlined, color: cyan, size: 20),
                      ),
                      const SizedBox(width: 12),
                      Expanded(
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Text(
                              'Air gestures',
                              style: TextStyle(
                                color: cyan,
                                fontSize: HaleyDesign.label,
                                fontWeight: FontWeight.w800,
                              ),
                            ),
                            Text(
                              isArmed ? 'On' : 'Off',
                              style: TextStyle(
                                color: isArmed ? AppTheme.success : scheme.onSurfaceVariant,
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

                  const SizedBox(height: 20),

                  // Animated Proximity Wave Radar
                  AnimatedBuilder(
                    animation: _pulseController,
                    builder: (context, child) {
                      final wave = _pulseController.value;
                      return Container(
                        constraints: const BoxConstraints(minHeight: 120),
                        width: double.infinity,
                        decoration: BoxDecoration(
                          color: scheme.scrim.withValues(alpha: 0.38),
                          borderRadius: BorderRadius.circular(HaleyDesign.radius),
                          border: Border.all(color: cyan.withValues(alpha: 0.2)),
                        ),
                        child: Column(mainAxisSize: MainAxisSize.min, children: [
                          SizedBox(height: 96, width: double.infinity, child: Stack(
                          alignment: Alignment.center,
                          children: [
                            // Radiating ripples
                            if (isArmed) ...[
                              Container(
                                width: 50 + (wave * 90),
                                height: 50 + (wave * 90),
                                decoration: BoxDecoration(
                                  shape: BoxShape.circle,
                                  border: Border.all(
                                    color: cyan.withValues(alpha: (1.0 - wave) * 0.45),
                                    width: 1.5,
                                  ),
                                ),
                              ),
                              Container(
                                width: 30 + (wave * 60),
                                height: 30 + (wave * 60),
                                decoration: BoxDecoration(
                                  shape: BoxShape.circle,
                                  border: Border.all(
                                    color: cyan.withValues(alpha: (1.0 - wave) * 0.65),
                                    width: 1.5,
                                  ),
                                ),
                              ),
                            ],
                            Icon(
                              Icons.front_hand,
                              color: isArmed ? cyan : scheme.onSurface.withValues(alpha: 0.24),
                              size: 42,
                            ),
                          ],
                        )),
                          Padding(
                            padding: const EdgeInsets.fromLTRB(8, 0, 8, 8),
                            child: Text(
                              _service.statusMessage,
                              textAlign: TextAlign.center,
                              style: TextStyle(
                                color: scheme.onSurfaceVariant,
                                fontSize: HaleyDesign.small,
                              ),
                            ),
                          ),
                        ]),
                      );
                    },
                  ),

                  const SizedBox(height: 18),

                  // Gestures Reference Grid
                  _gestureRow('Quick Wave / Swipe', 'Next Track / Skip Song'),
                  const SizedBox(height: 8),
                  _gestureRow('Palm Hover (1-2s)', 'Play / Pause Music'),
                  const SizedBox(height: 8),
                  _gestureRow('Double Wave', 'Capture Instant Screenshot'),

                  const SizedBox(height: 20),

                  // Simulation Pods
                  Wrap(
                    spacing: 8,
                    runSpacing: 8,
                    alignment: WrapAlignment.center,
                    children: [
                      _simButton('Test Wave', () => _service.simulateGesture('wave')),
                      _simButton('Test Hover', () => _service.simulateGesture('palm_hover')),
                      _simButton('Test Double', () => _service.simulateGesture('double_wave')),
                    ],
                  ),

                  const SizedBox(height: 20),

                  // Arm / Disarm Toggle Button
                  SizedBox(
                    width: double.infinity,
                    child: ElevatedButton.icon(
                      style: ElevatedButton.styleFrom(
                        minimumSize: const Size(64, HaleyDesign.touch),
                        backgroundColor: (isArmed ? AppTheme.danger : cyan).withValues(alpha: 0.25),
                        foregroundColor: scheme.onSurface,
                        shape: RoundedRectangleBorder(
                          borderRadius: BorderRadius.circular(HaleyDesign.radius),
                          side: BorderSide(
                            color: isArmed ? AppTheme.danger : cyan,
                            width: 1.2,
                          ),
                        ),
                      ),
                      onPressed: () {
                        HapticFeedback.mediumImpact();
                        _service.toggleAirGestures();
                      },
                      icon: Icon(isArmed ? Icons.power_settings_new : Icons.sensors),
                      label: Text(
                        isArmed ? 'Turn off' : 'Turn on',
                        style: const TextStyle(
                          fontSize: HaleyDesign.small,
                          fontWeight: FontWeight.w700,
                        ),
                      ),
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

  Widget _gestureRow(String gesture, String action) {
    final scheme = Theme.of(context).colorScheme;
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
      decoration: BoxDecoration(
        color: scheme.onSurface.withValues(alpha: 0.04),
        borderRadius: BorderRadius.circular(HaleyDesign.radius),
      ),
      child: Row(
        mainAxisAlignment: MainAxisAlignment.spaceBetween,
        children: [
          Expanded(child: Text(
            gesture,
            style: TextStyle(
              color: scheme.onSurface,
              fontSize: HaleyDesign.small,
              fontWeight: FontWeight.w600,
            ),
          )),
          const SizedBox(width: 8),
          // The action takes what room is left and wraps, so a long one can never run off
          // the card ("right overflowed by 18 pixels" on the phone).
          Flexible(
            child: Text(
              action,
              textAlign: TextAlign.right,
              style: TextStyle(
                color: haleyAccent,
                fontSize: HaleyDesign.small,
              ),
            ),
          ),
        ],
      ),
    );
  }

  Widget _simButton(String label, VoidCallback onPressed) {
    return OutlinedButton(
      style: OutlinedButton.styleFrom(
        foregroundColor: haleyAccent,
        side: BorderSide(color: haleyAccent.withValues(alpha: 0.4)),
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(HaleyDesign.radius)),
        padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 6),
      ),
      onPressed: () {
        HapticFeedback.lightImpact();
        onPressed();
      },
      child: Text(
        label,
        style: const TextStyle(fontSize: HaleyDesign.small),
      ),
    );
  }
}

