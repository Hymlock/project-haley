import 'haley_sphere.dart';
import '../services/haley_run.dart';
import '../theme/app_theme.dart';
import '../theme/haley_look.dart';
import 'dart:math' as math;

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../services/haley_ask.dart';
import '../services/air_gesture_service.dart';
import '../services/jarvis_service.dart';
import '../screens/settings/haley_wake_settings_screen.dart';
import '../screens/settings/jarvis_settings_screen.dart';
import '../services/macro_recorder_service.dart';
import '../services/proactive_agent_service.dart';
import '../services/settings_service.dart';
import 'haley_picture_viewer.dart';
import 'air_gestures_hud_widget.dart';

class JarvisHudWidget extends StatefulWidget {
  const JarvisHudWidget({super.key});

  @override
  State<JarvisHudWidget> createState() => _JarvisHudWidgetState();
}

class _JarvisHudWidgetState extends State<JarvisHudWidget>
    with TickerProviderStateMixin {
  final _jarvis = JarvisService.instance;

  late JarvisPhase previousPhase = _jarvis.phase;
  late final AnimationController _rippleController;

  Offset _dragOffset = Offset.zero;
  Offset _panStartPosition = Offset.zero;
  bool _hasPanned = false;
  Offset? _tapPosition;
  DateTime _lastTapTime = DateTime.fromMillisecondsSinceEpoch(0);

  @override
  void initState() {
    super.initState();

    previousPhase = _jarvis.phase;
    HaleyRuns.instance.addListener(_onSettingsUpdate);
    // Sonic ripple expanding from mid-screen tap location
    _rippleController = AnimationController(
      vsync: this,
      duration: const Duration(milliseconds: 650),
    );

    _jarvis.addListener(_onJarvisUpdate);
    SettingsService.instance.addListener(_onSettingsUpdate);
    ProactiveAgentService.instance.addListener(_onProactiveUpdate);
    ProactiveAgentService.instance.evaluateProactiveNeeds();
    _jarvis.onEnterJarvisMode();
  }

  void _onSettingsUpdate() {
    if (mounted) setState(() {});
  }

  @override
  void dispose() {
    _jarvis.removeListener(_onJarvisUpdate);
    SettingsService.instance.removeListener(_onSettingsUpdate);
    ProactiveAgentService.instance.removeListener(_onProactiveUpdate);
    _jarvis.onExitJarvisMode();
    HaleyRuns.instance.removeListener(_onSettingsUpdate);
    _rippleController.dispose();
    super.dispose();
  }

  void _handleMidScreenTap(Offset localPosition) {
    final now = DateTime.now();
    if (now.difference(_lastTapTime).inMilliseconds < 350) return;
    _lastTapTime = now;
    setState(() {
      _tapPosition = localPosition;
    });
    if (!MediaQuery.disableAnimationsOf(context)) _rippleController.forward(from: 0.0);
    _jarvis.toggleListening();
  }

  void _onProactiveUpdate() {
    if (mounted) setState(() {});
  }

  void _onJarvisUpdate() {
    if (!mounted) return;
    final phase = _jarvis.phase;

    if (previousPhase != phase) {
      if (phase == JarvisPhase.listening || previousPhase == JarvisPhase.listening ||
          (phase == JarvisPhase.idle && previousPhase == JarvisPhase.speaking)) {
        HapticFeedback.lightImpact();
      }
      previousPhase = phase;
    }
    setState(() {});
  }

  /// The phone side says why she heard nothing, and only for that one try.
  String? get _problem => _jarvis.microphoneProblem;

  String get _step {
    final step = HaleyRuns.instance.active?.running;
    if (step == null) return _jarvis.currentStep > 0 ? 'Step ${_jarvis.currentStep}' : 'Working';
    return step.stage.isEmpty ? step.text : step.stage;
  }

  Color get _tone {
    if (_problem != null) return const Color(0xffffb347);
    final accent = haleyAccent;
    return switch (_jarvis.phase) {
      JarvisPhase.idle => Color.lerp(accent, const Color(0xff929aff),.76)!,
      JarvisPhase.listening => accent,
      JarvisPhase.thinking => Color.lerp(accent,const Color(0xffd28aff),.9)!,
      JarvisPhase.executing => Color.lerp(accent,const Color(0xff6dffb6),.85)!,
      JarvisPhase.speaking => Color.lerp(accent,const Color(0xffffda83),.92)!,
    };
  }

  @override
  Widget build(BuildContext context) {
    return TweenAnimationBuilder<Color?>(
      tween: ColorTween(end:_tone),
      duration: MediaQuery.disableAnimationsOf(context) ? Duration.zero : const Duration(milliseconds:300),
      builder: (context, tint, _) {
        final themeColor = tint ?? _tone;
        return Container(
          color: const Color(0xFF000000),
          child: Stack(
            children: [
              // 1. Quantum Holographic Starfield / Matrix Grid
              Positioned.fill(
                child: CustomPaint(
                  painter: JarvisCyberGridPainter(color: themeColor),
                ),
              ),

              // 2. Corner HUD Brackets
              Positioned.fill(
                child: IgnorePointer(
                  child: CustomPaint(
                    painter: JarvisCornerBracketsPainter(color: themeColor),
                  ),
                ),
              ),

              // 3. Main arena column
              // The arena never gets less room than its fixed rows need: when the keyboard and
              // an open queue leave it shorter, the bottom is clipped instead of overflowing.
              SafeArea(
                child: LayoutBuilder(
                  builder: (context, room) => SingleChildScrollView(
                    physics: const NeverScrollableScrollPhysics(),
                    child: SizedBox(
                      height: room.maxHeight.isFinite && room.maxHeight > 240 ? room.maxHeight : 240,
                      child: Column(
                  children: [
                    // Top status badge (listening / computing / executing)
                    _buildDynamicStatusPill(),

                    // Proactive intelligent recommendation banner
                    _buildProactiveBanner(themeColor),

                    // Mid-air gesture detection banner
                    ValueListenableBuilder<String?>(
                      valueListenable: AirGestureService.instance.activeGestureBanner,
                      builder: (context, banner, _) {
                        if (banner == null) return const SizedBox.shrink();
                        return Container(
                          margin: const EdgeInsets.symmetric(horizontal: 24, vertical: 4),
                          padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 7),
                          decoration: BoxDecoration(
                            color: haleyAccent.withValues(alpha: 0.18),
                            borderRadius: BorderRadius.circular(HaleyDesign.radius),
                            border: Border.all(color: haleyAccent, width: 1.4),
                            boxShadow: [
                              BoxShadow(
                                color: haleyAccent.withValues(alpha: 0.35),
                                blurRadius: 14,
                              ),
                            ],
                          ),
                          child: Row(
                            mainAxisSize: MainAxisSize.min,
                            children: [
                              Icon(Icons.pan_tool, color: haleyAccent, size: 15),
                              const SizedBox(width: 8),
                              Flexible(
                                child: Text(
                                  banner,
                                  style: TextStyle(
                                    color: haleyAccent,
                                    fontFamily: 'monospace',
                                    fontSize: HaleyDesign.small,
                                    fontWeight: FontWeight.w800,
                                  ),
                                  overflow: TextOverflow.ellipsis,
                                ),
                              ),
                            ],
                          ),
                        );
                      },
                    ),

                    // Central Zero-Gravity Floating Hologram Stage
                    Expanded(
                      child: LayoutBuilder(
                        builder: (context, constraints) {
                          final arenaWidth = constraints.maxWidth;
                          final arenaHeight = constraints.maxHeight;

                          // Cinematic 3D sphere diameter
                          final sphereDiameter =
                              (arenaWidth * 0.78).clamp(280.0, 360.0);

                          return GestureDetector(
                            behavior: HitTestBehavior.opaque,
                            onTapUp: (details) {
                              _handleMidScreenTap(details.localPosition);
                            },
                            onPanStart: (details) {
                              _panStartPosition = details.localPosition;
                              _hasPanned = false;
                            },
                            onPanUpdate: (details) {
                              final dist =
                                  (details.localPosition - _panStartPosition)
                                      .distance;
                              if (dist > 8.0) {
                                _hasPanned = true;
                                setState(() {
                                  _dragOffset += details.delta;
                                  final maxX = arenaWidth * 0.45;
                                  final maxY = arenaHeight * 0.40;
                                  _dragOffset = Offset(
                                    _dragOffset.dx.clamp(-maxX, maxX),
                                    _dragOffset.dy.clamp(-maxY, maxY),
                                  );
                                });
                              }
                            },
                            onPanEnd: (details) {
                              if (!_hasPanned) {
                                _handleMidScreenTap(_panStartPosition);
                              }
                            },
                            onDoubleTap: () {
                              HapticFeedback.mediumImpact();
                              setState(() {
                                _dragOffset = Offset.zero;
                              });
                            },
                            child: AnimatedBuilder(
                              animation: _rippleController,
                              builder: (context, _) {
                                return CustomPaint(
                                  foregroundPainter: JarvisTapRipplePainter(
                                    tapPosition: _tapPosition,
                                    progress: _rippleController.value,
                                    color: themeColor,
                                  ),
                                  child: _buildLivingSphereStage(
                                          arenaWidth: arenaWidth,
                                          arenaHeight: arenaHeight,
                                          sphereDiameter: sphereDiameter,
                                        ),
                                );
                              },
                            ),
                          );
                        },
                      ),
                    ),

                    // Futuristic Action Pods: Always-On, Multitask Decoupler, Self-Evolution, Air Gestures & Macros
                    Padding(
                      padding: const EdgeInsets.only(bottom: 12),
                      child: SingleChildScrollView(
                        scrollDirection: Axis.horizontal,
                        padding: const EdgeInsets.symmetric(horizontal: 14),
                        child: Row(
                          mainAxisAlignment: MainAxisAlignment.center,
                          children: [
                            _pod(
                              icon: Icons.hearing,
                              label: 'Wake settings',
                              color: themeColor,
                              onTap: () => Navigator.of(context).push<void>(
                                MaterialPageRoute<void>(
                                  builder: (_) => const HaleyWakeSettingsScreen(),
                                ),
                              ),
                            ),
                            const SizedBox(width: 8),

                            // Self-evolve moved to Settings > Personality (owner, Dec 6).
                            // 4. Air Gestures
                            ListenableBuilder(
                              listenable: AirGestureService.instance,
                              builder: (context, _) {
                                final isAir = AirGestureService.instance.isEnabled;
                                final airColor = isAir ? haleyAccent : themeColor;
                                return _pod(
                                  icon: isAir ? Icons.pan_tool : Icons.pan_tool_outlined,
                                  label: 'Air gestures',
                                  color: airColor,
                                  active: isAir,
                                  onTap: () => showDialog(
                                    context: context,
                                    barrierColor: Colors.black.withValues(alpha: 0.65),
                                    builder: (_) => const AirGesturesHudWidget(),
                                  ),
                                  // Press and hold: on or off.
                                  onHold: () => AirGestureService.instance.toggleAirGestures(),
                                  holdHint: isAir ? 'Turn off' : 'Turn on',
                                );
                              },
                            ),
                            const SizedBox(width: 8),

                            // 6. Macro Recorder
                            ListenableBuilder(
                              listenable: MacroRecorderService.instance,
                              builder: (context, _) {
                                final isRec = MacroRecorderService.instance.isRecording;
                                final color = isRec ? const Color(0xFFFF5252) : const Color(0xFFBA68C8);
                                return _pod(
                                  icon: isRec ? Icons.fiber_manual_record : Icons.auto_awesome,
                                  label: isRec ? 'Save steps' : 'Record steps',
                                  color: color,
                                  active: isRec,
                                  onTap: () => _jarvis.processCommand(isRec ? 'save macro' : 'record macro', source: AskSource.ownerTap),
                                  // Press and hold: the saved skills list.
                                  onHold: () => Navigator.of(context).push(MaterialPageRoute<void>(
                                      builder: (_) => const JarvisSettingsScreen(open: 'workflows'))),
                                  holdHint: 'Saved skills',
                                );
                              },
                            ),
                          ],
                        ),
                      ),
                    ),

                    // Sleek Minimalist Bottom Activator Cue
                    Padding(
                      padding: const EdgeInsets.only(bottom: 18),
                      child: Text(
                        _problem ?? (_jarvis.microphoneStarting ? 'Not listening yet' : switch (_jarvis.phase) {
                          JarvisPhase.listening => 'Listening. Tap to finish',
                          JarvisPhase.thinking => 'Thinking',
                          JarvisPhase.speaking => 'Speaking',
                          JarvisPhase.executing => 'Working',
                          JarvisPhase.idle => 'Tap to talk',
                        }),
                        textAlign: TextAlign.center,
                        style: const TextStyle(color: Colors.white, fontSize: HaleyDesign.label, fontWeight: FontWeight.w600),
                      ),
                    ),
                  ],
                      ),
                    ),
                  ),
                ),
              ),
              if (_jarvis.lastJarvisImages.isNotEmpty)
                Positioned.fill(
                  child: Container(
                    color: const Color(0xCC000000),
                    padding: const EdgeInsets.fromLTRB(16, 40, 16, 24),
                    child: Column(
                      children: [
                        Align(
                          alignment: Alignment.topRight,
                          child: IconButton(
                            tooltip: 'Close',
                            color: Colors.white,
                            icon: const Icon(Icons.close_rounded),
                            onPressed: _jarvis.dismissJarvisImage,
                          ),
                        ),
                        Expanded(
                          child: PageView(
                            children: [
                              for (var i = 0; i < _jarvis.lastJarvisImages.length; i++)
                                Center(
                                  child: HaleyPicture(images: _jarvis.lastJarvisImages, index: i),
                                ),
                            ],
                          ),
                        ),
                        const SizedBox(height: 12),
                        Text(
                          _jarvis.lastJarvisImages.length > 1
                              ? 'Swipe for each picture. Tap to open, hold for save and share.'
                              : 'Tap to open, hold for save and share.',
                          style: const TextStyle(color: Colors.white70, fontSize: HaleyDesign.small),
                        ),
                      ],
                    ),
                  ),
                ),
            ],
          ),
        );
      },
    );
  }

  Widget _buildLivingSphereStage({
    required double arenaWidth,
    required double arenaHeight,
    required double sphereDiameter,
  }) {
    final phase = _jarvis.phase;
    final step = HaleyRuns.instance.active?.running;
    final side = math.min(sphereDiameter, math.min(arenaHeight, arenaWidth));
    return Center(child: Transform.translate(
      offset: _dragOffset,
      child: SizedBox.square(dimension:side,child:HaleySphere(
        color:_tone,
        speed: _problem != null ? .55 : switch (phase) {
          JarvisPhase.idle => 1,
          JarvisPhase.listening => 2.4,
          JarvisPhase.thinking => 5,
          JarvisPhase.executing => 3.5,
          JarvisPhase.speaking => 2,
        },
        listening:phase == JarvisPhase.listening,
        speaking:phase == JarvisPhase.speaking,
        bands:_jarvis.speechBands,
        working:step != null || phase == JarvisPhase.executing,
        progress:step != null && step.hasProgress && step.total > 0 ? (step.done/step.total).clamp(0.0,1.0) : null,
      )),
    ));
  }

  /// One of the buttons under the sphere, all alike.
  Widget _pod({required IconData icon, required String label, required Color color, required VoidCallback onTap,
      bool active = false, VoidCallback? onHold, String? holdHint}) {
    final shape = BorderRadius.circular(HaleyDesign.touch / 2);
    return Semantics(
      button: true,
      toggled: active ? true : null,
      onLongPressHint: holdHint,
      child: Material(
        color: color.withValues(alpha: active ? 0.22 : 0.10),
        shape: RoundedRectangleBorder(borderRadius: shape, side: BorderSide(color: color.withValues(alpha: active ? 1 : 0.45))),
        child: InkWell(
          borderRadius: shape,
          onTap: () {
            HapticFeedback.selectionClick();
            onTap();
          },
          onLongPress: onHold == null ? null : () {
            HapticFeedback.heavyImpact();
            onHold();
          },
          child: ConstrainedBox(
            constraints: const BoxConstraints(minHeight: HaleyDesign.touch),
            child: Padding(
              padding: const EdgeInsets.symmetric(horizontal: 14),
              child: Row(mainAxisSize: MainAxisSize.min, children: [
                Icon(icon, size: 18, color: color),
                const SizedBox(width: 8),
                Text(label, style: const TextStyle(color: Colors.white, fontSize: HaleyDesign.label, fontWeight: FontWeight.w600)),
              ]),
            ),
          ),
        ),
      ),
    );
  }

  Widget _buildDynamicStatusPill() {
    Color color;
    String label;
    IconData icon;

    color = _tone;
    if (_problem != null) {
      label = "Can't hear";
      icon = Icons.mic_off_outlined;
    } else if (_jarvis.microphoneStarting) {
      label = 'Starting microphone';
      icon = Icons.hourglass_top;
    } else if (HaleyRuns.instance.active?.running != null && _jarvis.phase == JarvisPhase.idle) {
      label = _step;
      icon = Icons.timelapse;
    } else {
      (label,icon) = switch (_jarvis.phase) {
        JarvisPhase.idle => ('Ready',Icons.mic_none),
        JarvisPhase.speaking => ('Speaking',Icons.volume_up_rounded),
        JarvisPhase.listening => ('Listening',Icons.graphic_eq_rounded),
        JarvisPhase.thinking => ('Thinking',Icons.psychology_outlined),
        JarvisPhase.executing => (_step,Icons.bolt_rounded),
      };
    }

    final isExecuting = _jarvis.phase == JarvisPhase.executing;

    return Padding(
      padding: EdgeInsets.only(top: 8, bottom: 4),
      child: Container(
        padding: EdgeInsets.symmetric(horizontal: 14, vertical: 5),
        decoration: BoxDecoration(
          color: Color(0xCC050505),
          borderRadius: BorderRadius.circular(HaleyDesign.radius),
          border: Border.all(color: color.withValues(alpha: 0.5), width: 0.8),
          boxShadow: [
            BoxShadow(
              color: color.withValues(alpha: 0.2),
              blurRadius: 12,
              spreadRadius: 1,
            ),
          ],
        ),
        child: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            Icon(icon, size: 13, color: color),
            SizedBox(width: 7),
            Flexible(child: Semantics(
              liveRegion: true,
              child: Text(label, maxLines: 2, overflow: TextOverflow.ellipsis, style: TextStyle(color: Colors.white, fontSize: HaleyDesign.label, fontWeight: FontWeight.w600)),
            )),
            if (isExecuting)
              IconButton(
                tooltip: 'Stop task',
                constraints: const BoxConstraints(minWidth: 48, minHeight: 48),
                onPressed: _jarvis.abortTask,
                icon: const Icon(Icons.stop_circle_outlined, color: Colors.white),
              ),
          ],
        ),
      ),
    );
  }

  Widget _buildProactiveBanner(Color themeColor) {
    final proactive = ProactiveAgentService.instance;
    final suggestion = proactive.currentSuggestion;
    if (suggestion == null) return SizedBox.shrink();

    return Container(
      margin: EdgeInsets.symmetric(horizontal: 20, vertical: 4),
      padding: EdgeInsets.symmetric(horizontal: 14, vertical: 8),
      decoration: BoxDecoration(
        color: Color(0xEE080808),
        borderRadius: BorderRadius.circular(HaleyDesign.radius),
        border: Border.all(
          color: themeColor.withValues(alpha: 0.40),
          width: 0.8,
        ),
        boxShadow: [
          BoxShadow(
            color: themeColor.withValues(alpha: 0.12),
            blurRadius: 10,
            spreadRadius: 1,
          ),
        ],
      ),
      child: Row(
        children: [
          Icon(Icons.auto_awesome, color: themeColor, size: 16),
          SizedBox(width: 10),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              mainAxisSize: MainAxisSize.min,
              children: [
                Text(
                  suggestion.title,
                  style: TextStyle(
                    color: themeColor,
                    fontSize: HaleyDesign.label,
                    fontWeight: FontWeight.w700,
                  ),
                ),
                SizedBox(height: 1),
                Text(
                  suggestion.description,
                  maxLines: 2,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(
                    color: Color(0xCCFFFFFF),
                    fontSize: HaleyDesign.label,
                  ),
                ),
              ],
            ),
          ),
          SizedBox(width: 8),
          TextButton(
            onPressed: () {
              HapticFeedback.lightImpact();
              final goal = suggestion.actionGoal;
              proactive.dismissSuggestion();
              _jarvis.processCommand(goal, surface: AskSurface.suggestion, source: AskSource.ownerTap);
            },
            child: Text('Do it', style: TextStyle(color: themeColor)),
          ),
          IconButton(
            tooltip: 'Not now',
            onPressed: proactive.dismissSuggestion,
            icon: const Icon(Icons.close, size: 18, color: Colors.white70),
          ),
        ],
      ),
    );
  }
}

/// Paints an ultra-minimal, aesthetic holographic quantum starfield/matrix
class JarvisCyberGridPainter extends CustomPainter {
  final Color color;
  JarvisCyberGridPainter({Color? color}) : color = color ?? haleyAccent;

  @override
  void paint(Canvas canvas, Size size) {
    // Ultra faint quantum dot matrix
    final dotPaint = Paint()
      ..color = color.withValues(alpha: 0.035)
      ..style = PaintingStyle.fill;

    const spacing = 52.0;
    for (double x = spacing; x < size.width; x += spacing) {
      for (double y = spacing; y < size.height; y += spacing) {
        canvas.drawCircle(Offset(x, y), 0.75, dotPaint);
      }
    }

    // Concentric faint HUD distance rings around the optical center
    final ringPaint = Paint()
      ..color = color.withValues(alpha: 0.02)
      ..style = PaintingStyle.stroke
      ..strokeWidth = 0.6;

    final center = Offset(size.width / 2, size.height * 0.50);
    canvas.drawCircle(center, size.width * 0.48, ringPaint);
    canvas.drawCircle(center, size.width * 0.76, ringPaint);
  }

  @override
  bool shouldRepaint(covariant JarvisCyberGridPainter oldDelegate) =>
      oldDelegate.color != color;
}

/// Paints the corner brackets with dynamic color
class JarvisCornerBracketsPainter extends CustomPainter {
  final Color color;

  JarvisCornerBracketsPainter({Color? color}) : color = color ?? haleyAccent;

  @override
  void paint(Canvas canvas, Size size) {
    final paint = Paint()
      ..color = color.withValues(alpha: 0.28)
      ..strokeWidth = 1.2
      ..style = PaintingStyle.stroke;

    const length = 16.0;
    const offset = 8.0;

    // Top-left
    canvas.drawLine(const Offset(offset, offset + length),
        const Offset(offset, offset), paint);
    canvas.drawLine(const Offset(offset, offset),
        const Offset(offset + length, offset), paint);

    // Top-right
    canvas.drawLine(Offset(size.width - offset - length, offset),
        Offset(size.width - offset, offset), paint);
    canvas.drawLine(Offset(size.width - offset, offset),
        Offset(size.width - offset, offset + length), paint);

    // Bottom-left
    canvas.drawLine(Offset(offset, size.height - offset - length),
        Offset(offset, size.height - offset), paint);
    canvas.drawLine(Offset(offset, size.height - offset),
        Offset(offset + length, size.height - offset), paint);

    // Bottom-right
    canvas.drawLine(
        Offset(size.width - offset - length, size.height - offset),
        Offset(size.width - offset, size.height - offset),
        paint);
    canvas.drawLine(
        Offset(size.width - offset, size.height - offset - length),
        Offset(size.width - offset, size.height - offset),
        paint);
  }

  @override
  bool shouldRepaint(covariant JarvisCornerBracketsPainter oldDelegate) =>
      oldDelegate.color != color;
}

/// Renders an expanding holographic sonic ripple from the tap location
class JarvisTapRipplePainter extends CustomPainter {
  final Offset? tapPosition;
  final double progress;
  final Color color;

  const JarvisTapRipplePainter({
    required this.tapPosition,
    required this.progress,
    required this.color,
  });

  @override
  void paint(Canvas canvas, Size size) {
    if (tapPosition == null || progress <= 0.0 || progress >= 1.0) return;

    final paint = Paint()
      ..style = PaintingStyle.stroke
      ..strokeWidth = (1.0 - progress) * 2.2;

    // Primary expanding wave
    final radius1 = progress * 150.0;
    final alpha1 = (1.0 - progress).clamp(0.0, 1.0) * 0.55;
    paint.color = color.withValues(alpha: alpha1);
    canvas.drawCircle(tapPosition!, radius1, paint);

    // Secondary trailing wave
    if (progress > 0.15) {
      final p2 = (progress - 0.15) / 0.85;
      final radius2 = p2 * 110.0;
      final alpha2 = (1.0 - p2).clamp(0.0, 1.0) * 0.35;
      paint.color = color.withValues(alpha: alpha2);
      canvas.drawCircle(tapPosition!, radius2, paint);
    }
  }

  @override
  bool shouldRepaint(covariant JarvisTapRipplePainter oldDelegate) {
    return oldDelegate.progress != progress ||
        oldDelegate.tapPosition != tapPosition ||
        oldDelegate.color != color;
  }
}
