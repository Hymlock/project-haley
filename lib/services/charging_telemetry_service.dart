import 'dart:async';
import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'settings_service.dart';
import 'voice_service.dart';

/// ⚡ Arc Reactor Charging Telemetry Service
///
/// Monitors power cell coupling, real-time charging wattage, thermal stability,
/// voltage, and battery percentage. Automatically triggers holographic Arc Reactor
/// HUD visuals and vocal Stark telemetry upon charger connection.
class ChargingTelemetryService extends ChangeNotifier {
  ChargingTelemetryService._();

  static final ChargingTelemetryService instance = ChargingTelemetryService._();
  static const MethodChannel _channel = MethodChannel('com.privateagent/accessibility');

  bool _isCharging = false;
  int _powerEvent = 0, _telemetryRequest = 0;
  int _batteryLevel = -1;
  int _voltageMv = 0;
  double _temperatureC = 0.0;
  int _currentMa = 0;
  double _wattage = 0.0;
  String _chargeType = 'Not read yet';
  DateTime? _lastCoupledTime;

  final ValueNotifier<bool> showCinematicHud = ValueNotifier<bool>(false);

  bool get isCharging => _isCharging;
  int get batteryLevel => _batteryLevel;
  int get voltageMv => _voltageMv;
  double get temperatureC => _temperatureC;
  int get currentMa => _currentMa;
  double get wattage => _wattage;
  String get chargeType => _chargeType;
  DateTime? get lastCoupledTime => _lastCoupledTime;
  @visibleForTesting
  Future<void> Function(String words) say = VoiceService.instance.announce;

  /// Handles native charging events dispatched by [NativeBridgeService].
  Future<void> handleNativeCall(MethodCall call) async {
    if (call.method != 'onPowerConnected' && call.method != 'onPowerDisconnected') return;
    final args = call.arguments;
    if (args is! Map) return;
    _powerEvent++;
    _applyTelemetryMap(args);
    final plugged = call.method == 'onPowerConnected';
    if (plugged) {
      _lastCoupledTime = DateTime.now();
      showCinematicHud.value = true;
    }
    final settings = SettingsService.instance;
    if (settings.jarvisAutoSpeakEnabled && settings.proactiveCharging) {
      unawaited(say(
        '${plugged ? 'Power connected.' : 'Power disconnected.'} ${describe(args)}',
      ));
    }
  }

  void _applyTelemetryMap(Map data) {
    _isCharging = data['isCharging'] == true;
    _batteryLevel = _number(data['batteryLevel'], min: 0, max: 100)?.toInt() ?? -1;
    _voltageMv = _number(data['voltageMv'], min: 1)?.toInt() ?? 0;
    _temperatureC = _number(data['temperatureC'])?.toDouble() ?? 0;
    _currentMa = _number(data['currentMa'])?.toInt() ?? 0;
    _chargeType = data['chargeType'] is String ? data['chargeType'] as String : 'Power source unknown';
    _wattage = _number(data['wattage'])?.toDouble() ?? 0;
    notifyListeners();
  }

  /// Pulls a fresh measurement. An event snapshot is not a live answer.
  Future<Map<String, dynamic>> queryTelemetry() async {
    final event = _powerEvent, request = ++_telemetryRequest;
    try {
      final res = await _channel.invokeMapMethod<String, dynamic>('getChargingTelemetry');
      if (res != null && event == _powerEvent && request == _telemetryRequest) {
        _applyTelemetryMap(res);
        return res;
      }
    } catch (_) {}
    return {};
  }

  static num? _number(Object? value, {num? min, num? max}) =>
      value is num && value.isFinite && (min == null || value >= min) &&
          (max == null || value <= max) ? value : null;

  Future<String> getSpokenTelemetry() async => describe(await queryTelemetry());

  static String describe(Map telemetry) {
    final level = _number(telemetry['batteryLevel'], min: 0, max: 100);
    final temp = _number(telemetry['temperatureC']);
    final power = _number(telemetry['wattage']);
    final charging = telemetry['isCharging'];
    return [
      if (telemetry['isFull'] == true) 'The battery is full.'
      else if (charging == true) 'The battery is charging.'
      else if (charging == false) 'The battery is not charging.'
      else 'I could not tell whether the battery is charging.',
      if (level != null) 'Battery is at $level percent.' else 'I could not read the battery level.',
      if (temp != null) 'Battery temperature is ${temp.toStringAsFixed(1)} degrees Celsius.'
      else 'I could not read the battery temperature.',
      if (power != null) 'Measured battery power is ${power.toStringAsFixed(1)} watts.'
      else 'I could not read battery power.',
    ].join(' ');
  }
}