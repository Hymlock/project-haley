import 'package:flutter/services.dart';

/// Formats only readings from the existing Android diagnostics channel.
class SystemDiagnosticsService {
  SystemDiagnosticsService._();
  static final SystemDiagnosticsService instance = SystemDiagnosticsService._();

  static const MethodChannel _channel = MethodChannel(
    'com.privateagent/accessibility',
  );

  Future<Map<String, dynamic>?> getDiagnostics() async {
    try {
      return await _channel.invokeMapMethod<String, dynamic>(
        'getSystemDiagnostics',
      );
    } catch (_) {
      return null;
    }
  }

  Future<String> getDiagnosticsSpoken() async =>
      describe(await getDiagnostics());

  static num? _number(Object? value, {num? minimum, num? maximum}) =>
      value is num &&
          value.isFinite &&
          (minimum == null || value >= minimum) &&
          (maximum == null || value <= maximum)
      ? value
      : null;

  static String describe(Map<String, Object?>? diag) {
    if (diag == null) return 'I could not read hardware diagnostics just now.';
    final identity = [
      diag['manufacturer'],
      diag['model'],
      diag['androidVersion'],
    ].whereType<String>().where((s) => s.trim().isNotEmpty).join(' ');
    final totalRam = _number(diag['totalRamMb'], minimum: 1);
    final availRam = totalRam == null
        ? null
        : _number(diag['availRamMb'], minimum: 0, maximum: totalRam);
    final totalRom = _number(diag['totalRomGb'], minimum: 1);
    final freeRom = totalRom == null
        ? null
        : _number(diag['freeRomGb'], minimum: 0, maximum: totalRom);
    final level = _number(diag['batteryLevel'], minimum: 0, maximum: 100);
    final charging = diag['isCharging'];
    final temp = _number(diag['batteryTempC']);
    final parts = [
      if (identity.isNotEmpty) 'Device: $identity.',
      if (totalRam != null && availRam != null)
        'Memory: ${(availRam / 1024).toStringAsFixed(1)} GiB free of ${(totalRam / 1024).toStringAsFixed(1)} GiB.'
      else
        'I could not read memory.',
      if (freeRom != null)
        'Internal storage: $freeRom GiB available of $totalRom GiB.'
      else
        'I could not read internal storage.',
      if (level != null)
        'Battery is at $level percent.'
      else
        'I could not read the battery level.',
      if (charging == true)
        'Android reports that the battery is charging.'
      else if (charging == false)
        'Android reports that the battery is not charging.'
      else
        'I could not tell whether the battery is charging.',
      if (temp != null)
        'Battery temperature is ${temp.toStringAsFixed(1)} degrees Celsius.'
      else
        'I could not read battery temperature.',
    ];
    return parts.join(' ');
  }
}
