import 'dart:async';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import '../../services/code_black_service.dart';
import '../../services/voice_service.dart';
import '../../theme/app_theme.dart';
import '../../theme/haley_look.dart';

/// 🎭 "Code Black" Deceptive Lockout Screen
///
/// A styled Haley screen, not a report of Android security state.
/// Hidden unlock: 4 rapid taps on the top-right corner, or speaking the secret override passphrase.
class CodeBlackScreen extends StatelessWidget {
  const CodeBlackScreen({super.key});

  @override
  Widget build(BuildContext context) => const HaleyDark(child: _CodeBlackScreen());
}

class _CodeBlackScreen extends StatefulWidget {
  const _CodeBlackScreen();

  @override
  State<_CodeBlackScreen> createState() => _CodeBlackScreenState();
}

class _CodeBlackScreenState extends State<_CodeBlackScreen>
    with SingleTickerProviderStateMixin {
  final CodeBlackService _service = CodeBlackService.instance;
  late AnimationController _glitchController;
  int _secretCornerTaps = 0;
  DateTime? _lastCornerTap;
  Timer? _flickerTimer;
  bool _flickerState = false;
  @override
  void initState() {
    super.initState();
    _glitchController = AnimationController(
      vsync: this,
      duration: const Duration(milliseconds: 900),
    );

    _flickerTimer = Timer.periodic(const Duration(milliseconds: 1400), (_) {
      if (mounted && !MediaQuery.disableAnimationsOf(context)) {
        setState(() {
          _flickerState = !_flickerState;
        });
      }
    });

    _listenForVoiceOverride();
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    // It stands still when the phone asks for less motion.
    MediaQuery.disableAnimationsOf(context) ? _glitchController.stop() : _glitchController.repeat(reverse: true);
  }

  void _listenForVoiceOverride() {
    VoiceService.instance.onListeningChanged = (listening) {
      if (!listening && mounted && _service.isArmed) {
        Future.delayed(const Duration(milliseconds: 400), () {
          if (mounted && _service.isArmed) {
            unawaited(VoiceService.instance.startListening(
              continuous: true,
              onResult: (words, isFinal, candidates) {
                if (_service.checkVoiceDisarm(words)) {
                  if (mounted) Navigator.of(context).pop();
                }
              },
            ));
          }
        });
      }
    };

    unawaited(VoiceService.instance.startListening(
      continuous: true,
      onResult: (words, isFinal, candidates) {
        if (_service.checkVoiceDisarm(words)) {
          if (mounted) Navigator.of(context).pop();
        }
      },
    ));
  }

  @override
  void dispose() {
    VoiceService.instance.onSpeechResult = null;
    VoiceService.instance.onListeningChanged = null;
    _glitchController.dispose();
    _flickerTimer?.cancel();
    super.dispose();
  }

  void _onCornerTapped() {
    final now = DateTime.now();
    if (_lastCornerTap == null || now.difference(_lastCornerTap!).inMilliseconds < 1200) {
      _secretCornerTaps++;
    } else {
      _secretCornerTaps = 1;
    }
    _lastCornerTap = now;

    HapticFeedback.mediumImpact();

    if (_secretCornerTaps >= 4) {
      _service.disarm();
      if (mounted) Navigator.of(context).pop();
    }
  }

  void _onEmergencyDoubleTap() {
    HapticFeedback.heavyImpact();
    _service.disarm();
    if (mounted) Navigator.of(context).pop();
  }

  void _onScreenTapped() {
    _service.recordIntruderTouch();
  }

  @override
  Widget build(BuildContext context) {
    // Always black, so always the dark look's colours.
    final look = AppTheme.dark();
    final scheme = look.colorScheme;
    const red = AppTheme.danger;
    const mono = TextStyle(color: red, fontFamily: 'monospace', fontWeight: FontWeight.w700);
    return Theme(data: look, child: PopScope(
      canPop: false, // Prevent back button exit
      child: Scaffold(
        // A lock screen: black whatever the look.
        backgroundColor: Colors.black,
        body: ListenableBuilder(
          listenable: _service,
          builder: (context, _) {
            final breaches = _service.breachAttemptCount;

            return Stack(
              children: [
                // Glitch background CRT Scanlines
                Positioned.fill(
                  child: CustomPaint(
                    painter: _CrtScanlinePainter(glitchValue: _glitchController.value),
                  ),
                ),

                SafeArea(
                  child: Column(children: [
                    // Main Alarm Content: it scrolls, so large text stays on the screen.
                    Expanded(
                      child: GestureDetector(
                        behavior: HitTestBehavior.opaque,
                        excludeFromSemantics: true,
                        onTap: _onScreenTapped,
                        child: Center(
                          child: SingleChildScrollView(
                            padding: const EdgeInsets.symmetric(horizontal: 24, vertical: HaleyDesign.gutter),
                            child: Column(
                              mainAxisAlignment: MainAxisAlignment.center,
                              children: [
                                // Alarming pulsing icon
                                AnimatedBuilder(
                                  animation: _glitchController,
                                  builder: (context, child) {
                                    final scale = 1.0 + (_glitchController.value * 0.12);
                                    return Transform.scale(
                                      scale: scale,
                                      child: Container(
                                        padding: const EdgeInsets.all(20),
                                        decoration: BoxDecoration(
                                          shape: BoxShape.circle,
                                          color: red.withValues(alpha: 0.15),
                                          border: Border.all(
                                            color: red.withValues(alpha: _flickerState ? 1 : 0.8),
                                            width: 2.5,
                                          ),
                                          boxShadow: [
                                            BoxShadow(
                                              color: red.withValues(alpha: 0.5),
                                              blurRadius: 30,
                                              spreadRadius: 4,
                                            ),
                                          ],
                                        ),
                                        child: const Icon(
                                          Icons.warning_amber_rounded,
                                          size: 64,
                                          color: red,
                                        ),
                                      ),
                                    );
                                  },
                                ),

                                const SizedBox(height: 28),

                                // Header
                                Text(
                                  'CODE BLACK',
                                  textAlign: TextAlign.center,
                                  style: mono.copyWith(fontSize: HaleyDesign.headline, fontWeight: FontWeight.w900, letterSpacing: 3.5),
                                ),
                                const SizedBox(height: 8),
                                Text(
                                  'HALEY SCREEN ACTIVE',
                                  textAlign: TextAlign.center,
                                  style: TextStyle(
                                    color: scheme.onSurfaceVariant,
                                    fontFamily: 'monospace',
                                    fontSize: HaleyDesign.small,
                                    letterSpacing: 2,
                                  ),
                                ),

                                const SizedBox(height: 28),

                                // Breach count card
                                Container(
                                  padding: const EdgeInsets.symmetric(horizontal: 20, vertical: 14),
                                  decoration: BoxDecoration(
                                    color: red.withValues(alpha: 0.1),
                                    borderRadius: BorderRadius.circular(HaleyDesign.radius),
                                    border: Border.all(color: red.withValues(alpha: 0.5)),
                                  ),
                                  child: Column(
                                    children: [
                                      Row(
                                        mainAxisAlignment: MainAxisAlignment.center,
                                        children: [
                                          const Icon(Icons.security, color: red, size: 16),
                                          const SizedBox(width: 8),
                                          Flexible(
                                            child: Text(
                                              'TOUCHES COUNTED: $breaches',
                                              style: mono.copyWith(fontSize: HaleyDesign.label, letterSpacing: 1.5),
                                            ),
                                          ),
                                        ],
                                      ),
                                      const SizedBox(height: 6),
                                      const CodeBlackScopeNotice(),
                                    ],
                                  ),
                                ),
                              ],
                            ),
                          ),
                        ),
                      ),
                    ),

                    // Bottom Emergency Override Bar (Double-Tap or Long-Press to Disarm)
                    Padding(
                      padding: const EdgeInsets.fromLTRB(24, 0, 24, 28),
                      child: Semantics(
                        button: true,
                        child: GestureDetector(
                          behavior: HitTestBehavior.opaque,
                          onDoubleTap: _onEmergencyDoubleTap,
                          onLongPress: _onEmergencyDoubleTap,
                          child: Container(
                            constraints: const BoxConstraints(minHeight: HaleyDesign.touch),
                            padding: const EdgeInsets.symmetric(vertical: 10, horizontal: 16),
                            decoration: BoxDecoration(
                              color: red.withValues(alpha: 0.08),
                              borderRadius: BorderRadius.circular(HaleyDesign.radius),
                              border: Border.all(
                                color: red.withValues(alpha: 0.35),
                                width: 1.0,
                              ),
                            ),
                            child: Row(
                              mainAxisAlignment: MainAxisAlignment.center,
                              children: [
                                const Icon(Icons.lock_open, size: 14, color: red),
                                const SizedBox(width: 8),
                                Flexible(
                                  child: Text(
                                    'EMERGENCY OVERRIDE // DOUBLE-TAP TO DISARM',
                                    textAlign: TextAlign.center,
                                    style: mono.copyWith(fontSize: HaleyDesign.small, letterSpacing: 1.2),
                                  ),
                                ),
                              ],
                            ),
                          ),
                        ),
                      ),
                    ),
                  ]),
                ),

                // Top Right corner: 4-tap secret override
                Positioned(
                  top: 0,
                  right: 0,
                  width: 90,
                  height: 90,
                  // Not read out: it is hidden from whoever holds the phone. Settings tells the owner of it.
                  child: ExcludeSemantics(
                    child: GestureDetector(
                      behavior: HitTestBehavior.opaque,
                      onTap: _onCornerTapped,
                      child: Container(
                        alignment: Alignment.topRight,
                        padding: const EdgeInsets.all(14),
                        color: Colors.transparent,
                        child: Container(
                          width: 14,
                          height: 14,
                          decoration: BoxDecoration(
                            shape: BoxShape.circle,
                            color: red.withValues(alpha: _flickerState ? 0.35 : 0.10),
                            border: Border.all(
                              color: red.withValues(alpha: 0.45),
                              width: 1.0,
                            ),
                          ),
                        ),
                      ),
                    ),
                  ),
                ),
              ],
            );
          },
        ),
      ),
    ));
  }
}

/// This notice is separate from any lock/unlock behavior or device permissions.
class CodeBlackScopeNotice extends StatelessWidget {
  const CodeBlackScopeNotice({super.key});

  @override
  Widget build(BuildContext context) => Text(
    'This screen only shows Code Black in Haley. It does not report Android security, camera, or network status.',
    textAlign: TextAlign.center,
    style: TextStyle(color: Theme.of(context).colorScheme.onSurfaceVariant, fontSize: HaleyDesign.small),
  );
}

class _CrtScanlinePainter extends CustomPainter {
  final double glitchValue;
  _CrtScanlinePainter({required this.glitchValue});

  @override
  void paint(Canvas canvas, Size size) {
    final paint = Paint()
      ..color = AppTheme.danger.withValues(alpha: 0.04 + (glitchValue * 0.02))
      ..strokeWidth = 1.0;

    for (double y = 0; y < size.height; y += 4) {
      canvas.drawLine(Offset(0, y), Offset(size.width, y), paint);
    }
  }

  @override
  bool shouldRepaint(covariant _CrtScanlinePainter oldDelegate) => true;
}
