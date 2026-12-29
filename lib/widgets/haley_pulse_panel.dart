import 'dart:async';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:permission_handler/permission_handler.dart';
import '../services/haley_pulse.dart';
import '../services/haley_files_access.dart';
import '../services/haley_sensor_live.dart';
import 'haley_sensor_chart.dart';

// Deliberately fixed names: never send frames, estimates, native IDs or error text to diagnostics.
enum _PulsePhase {
  permissionRequested,
  permissionDenied,
  streamRequested,
  firstFrame,
  sensorOff,
  cameraUnavailable,
  backCameraUnavailable,
  noFlash,
  torchUnavailable,
  noStableEstimate,
  foregroundEnded,
  streamEnded,
  stopped,
  reset,
  estimateReady,
  saveAccepted,
  saveNotAccepted,
}

void _tracePulse(_PulsePhase phase) =>
    HaleyFilesAccess.trace('pulse phase=${phase.name}');

class HaleyPulsePanel extends StatefulWidget {
  const HaleyPulsePanel({super.key});
  @override
  State<HaleyPulsePanel> createState() => _PulsePanel();
}

class _PulsePanel extends State<HaleyPulsePanel> {
  final window = PulseWindow();
  StreamSubscription<dynamic>? subscription;
  StreamSubscription<SensorResetEvent>? _resets;
  String message =
      'Cover the rear lens and light with a fingertip. The light turns on for up to 18 seconds. Stop if uncomfortable.';
  int? estimate;
  int? measurement;
  bool busy = false;
  int epoch = 0;
  void stop(String text, _PulsePhase phase) {
    _tracePulse(phase);
    epoch++;
    subscription?.cancel();
    subscription = null;
    if (mounted)
      setState(() {
        busy = false;
        message = text;
      });
  }

  @override
  void initState() {
    super.initState();
    _resets = SensorLive.resets
        .where((event) => event.key == 'camera_bpm')
        .listen((_) {
          if (!mounted) return;
          estimate = null;
          window.clear();
          stop(
            'Pulse estimate reset. Start a new measurement when ready.',
            _PulsePhase.reset,
          );
        }, onError: (Object _) {});
  }

  @override
  void dispose() {
    epoch++;
    unawaited(_resets?.cancel());
    subscription?.cancel();
    super.dispose();
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    if (ModalRoute.isCurrentOf(context) == false && busy) {
      stop('Measurement stopped.', _PulsePhase.foregroundEnded);
    }
  }

  Future<void> start() async {
    _tracePulse(_PulsePhase.permissionRequested);
    final session = ++epoch;
    var sawFrame = false;
    window.clear();
    setState(() {
      busy = true;
      estimate = null;
      measurement = null;
      message = 'Waiting for camera access.';
    });
    try {
      final grant = await Permission.camera.request();
      if (!mounted || epoch != session) return;
      if (!grant.isGranted) {
        stop(
          'Allow the camera in Permissions to try again.',
          _PulsePhase.permissionDenied,
        );
        return;
      }
      _tracePulse(_PulsePhase.streamRequested);
      setState(() => message = 'Hold still while I check the signal.');
      subscription = const EventChannel('haley/pulse')
          .receiveBroadcastStream()
          .listen(
            (v) {
              if (!mounted || session != epoch) return;
              if (v is int) {
                measurement = v;
                return;
              }
              if (v is String) {
                final phase = switch (v) {
                  'The back camera is unavailable.' =>
                    _PulsePhase.backCameraUnavailable,
                  'This camera has no light.' => _PulsePhase.noFlash,
                  'Could not turn on the camera light.' =>
                    _PulsePhase.torchUnavailable,
                  'I could not get a clear reading.' =>
                    _PulsePhase.noStableEstimate,
                  'Keep Haley open to measure.' ||
                  'Measurement stopped.' => _PulsePhase.foregroundEnded,
                  _ => _PulsePhase.cameraUnavailable,
                };
                stop(v, phase);
                return;
              }
              if (v case [num time, num light, num red]) {
                if (!sawFrame) {
                  sawFrame = true;
                  _tracePulse(_PulsePhase.firstFrame);
                }
                estimate = window.add(
                  time.toDouble(),
                  light.toDouble(),
                  red.toDouble(),
                );
              } else {
                return;
              }
              if (estimate != null) {
                stop(
                  'Estimated pulse: $estimate bpm',
                  _PulsePhase.estimateReady,
                );
                return;
              }
              if (window.trace.length % 4 == 0) setState(() {});
            },
            onError: (Object e) {
              if (session != epoch) return;
              final error = e is PlatformException ? e : null;
              stop(
                error?.message ?? 'Camera unavailable.',
                switch (error?.code) {
                  'off' => _PulsePhase.sensorOff,
                  'permission' => _PulsePhase.permissionDenied,
                  _ => _PulsePhase.cameraUnavailable,
                },
              );
            },
            onDone: () {
              if (mounted && session == epoch && busy) {
                stop(
                  'Camera stopped before an estimate. Try again.',
                  _PulsePhase.streamEnded,
                );
              }
            },
          );
    } on Exception {
      if (session == epoch)
        stop(
          'Camera unavailable. Check permissions.',
          _PulsePhase.cameraUnavailable,
        );
    }
  }

  Future<void> save() async {
    final value = estimate;
    if (value == null) return;
    final session = ++epoch;
    setState(() => estimate = null);
    bool ok = false;
    try {
      ok =
          await const MethodChannel('haley/sensor_record').invokeMethod<bool>(
            'keepPulse',
            {'bpm': value, 'session': measurement},
          ) ==
          true;
    } on Exception {
      ok = false;
    }
    if (mounted && !busy && session == epoch) {
      _tracePulse(ok ? _PulsePhase.saveAccepted : _PulsePhase.saveNotAccepted);
      setState(() {
        message = ok
            ? 'Saved the $value bpm estimate.'
            : 'Could not save. Check sensor settings and measure again.';
        measurement = null;
      });
    }
  }

  @override
  Widget build(BuildContext context) => Column(
    children: [
      const Text(
        'Experimental estimate only. This is not a medical measurement. No images are saved.',
      ),
      if (window.trace.length > 2)
        SizedBox(
          height: 68,
          width: double.infinity,
          child: FittedBox(
            fit: BoxFit.fill,
            child: SensorSpark([
              ...window.trace,
            ], color: Theme.of(context).colorScheme.primary),
          ),
        ),
      Semantics(liveRegion: true, child: Text(message)),
      FilledButton(
        onPressed: busy ? () => stop('Stopped.', _PulsePhase.stopped) : start,
        child: Text(busy ? 'Stop' : 'Measure pulse'),
      ),
      if (estimate != null)
        TextButton(
          onPressed: save,
          child: const Text('Save estimate to sensor history'),
        ),
    ],
  );
}
