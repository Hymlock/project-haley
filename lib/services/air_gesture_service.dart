import 'dart:async';
import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'voice_service.dart';
import 'haley_undo.dart';

/// Air gestures: whether they are on, and the last one, for her screen and her voice. The sensor and
/// what a gesture does are on the phone side (HaleyAirGestures.java).
class AirGestureService extends ChangeNotifier {
  AirGestureService._();

  static final AirGestureService instance = AirGestureService._();
  static const MethodChannel _channel = MethodChannel('haley/air_gestures');

  bool _isEnabled = false;
  String _lastGesture = 'none';
  DateTime? _lastGestureTime;
  int _gestureCount = 0;
  String _statusMessage = 'Air gestures are off.';
  bool _voiceFeedback = true;
  int _sensorRequest = 0;

  final ValueNotifier<String?> activeGestureBanner = ValueNotifier<String?>(null);
  Timer? _bannerTimer;

  bool get isEnabled => _isEnabled;
  String get lastGesture => _lastGesture;
  DateTime? get lastGestureTime => _lastGestureTime;
  int get gestureCount => _gestureCount;
  String get statusMessage => _statusMessage;
  bool get voiceFeedback => _voiceFeedback;

  set voiceFeedback(bool val) {
    _voiceFeedback = val;
    notifyListeners();
  }

  /// Her screen starts: shows what the phone side did, and whether it is on (HaleyAirGestures.java
  /// watches and acts by itself, with her screen closed too).
  Future<void> sync() async {
    _channel.setMethodCallHandler(handleNativeCall);
    final request = _sensorRequest;
    try {
      final on = await _channel.invokeMethod<bool>('isOn') == true;
      if (request != _sensorRequest || on == _isEnabled) return;
      _isEnabled = on;
      _statusMessage = on ? 'Air gestures are on.' : 'Air gestures are off.';
      notifyListeners();
    } on Object {
      // No phone side here: as last known.
    }
  }

  Future<void> handleNativeCall(MethodCall call) async {
    if (call.method != 'gesture' || !_isEnabled) return;
    final args = call.arguments;
    if (args is Map) _show('${args['gesture'] ?? ''}', '${args['did'] ?? ''}');
  }

  static final _about = RegExp(r'^(?:what|how|why|explain|tell me)\b', caseSensitive: false);
  static final _ask = RegExp(r"^(?:are|is|do) .*\b(?:on|off|running|working|active)\b", caseSensitive: false);
  static final _off = RegExp(r'\b(?:off|disable|deactivate|stop|close|end)\b', caseSensitive: false);

  /// The spoken request, the same on her screen and on the card.
  Future<String> answer(String said) async {
    if (_about.hasMatch(said.trim())) {
      return 'Wave a hand over the top of the phone to skip a song, hold it there to pause or play, or wave twice for a screenshot. Say turn on air gestures to start.';
    }
    await sync();
    if (_ask.hasMatch(said.trim())) return _isEnabled ? 'Air gestures are on.' : 'Air gestures are off.';
    final want = !_off.hasMatch(said);
    final was = _isEnabled;
    want ? await start(announce: false) : await stop(announce: false);
    if (_isEnabled != was) {
      HaleyUndo.instance.did(() async {
        was ? await start(announce: false) : await stop(announce: false);
        return _isEnabled == was ? Undone.done(_statusMessage) : Undone.failed(_statusMessage);
      });
    }
    return _statusMessage;
  }

  /// Toggles Air Gestures active state.
  Future<bool> toggleAirGestures() async {
    if (_isEnabled) {
      return stop();
    } else {
      return start();
    }
  }

  /// Only Android can confirm that the proximity sensor registered.
  Future<bool> start({bool announce = true}) async {
    final request = ++_sensorRequest;
    var active = false;
    try { active = await _channel.invokeMethod<bool>('start') == true; }
    on Object { /* No verified hardware; do not advertise simulated gestures as active. */ }
    if (request != _sensorRequest) return _isEnabled;
    _isEnabled = active;
    _statusMessage = active
        ? 'Air gestures are on.'
        : 'Air gestures did not start. This phone may not have an available proximity sensor.';
    notifyListeners();
    if (_voiceFeedback && announce) unawaited(VoiceService.instance.announce(_statusMessage));
    return _isEnabled;
  }

  /// Refuse to report a confirmed stop when the bridge did not acknowledge it.
  Future<bool> stop({bool announce = true}) async {
    final request = ++_sensorRequest;
    var confirmed = false;
    try { confirmed = await _channel.invokeMethod<bool>('stop') == true; }
    on Object { /* Uncertain native state, even though Dart ignores later events. */ }
    if (request != _sensorRequest) return _isEnabled;
    _isEnabled = false;
    _bannerTimer?.cancel();
    activeGestureBanner.value = null;
    _statusMessage = confirmed ? 'Air gestures are off.' : 'I could not confirm that air gestures stopped.';
    notifyListeners();
    if (_voiceFeedback && announce) unawaited(VoiceService.instance.announce(_statusMessage));
    return _isEnabled;
  }

  void _show(String gesture, String did) {
    _lastGesture = gesture;
    _lastGestureTime = DateTime.now();
    _gestureCount++;
    HapticFeedback.heavyImpact();
    _statusMessage = 'Detected ${gesture.replaceAll('_', ' ')}: $did';
    activeGestureBanner.value = '${gesture.replaceAll('_', ' ')}: $did';
    _bannerTimer?.cancel();
    _bannerTimer = Timer(const Duration(milliseconds: 2500), () {
      activeGestureBanner.value = null;
    });
    notifyListeners();
  }

  /// The test buttons: the phone does what the gesture stands for.
  Future<String> simulateGesture(String gesture) async {
    var did = '';
    try { did = await _channel.invokeMethod<String>('try', gesture) ?? ''; }
    on Object { /* No phone side here. */ }
    if (did.isEmpty) did = 'Nothing happened. This phone could not do that.';
    _show(gesture, did);
    return did;
  }
}
