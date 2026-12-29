import 'package:flutter/services.dart';

/// Small secrets sealed by an Android Keystore key (HaleySecrets.kt). Fixed names only.
class HaleySecrets {
  static const _channel = MethodChannel('haley/secrets');
  static const homeAssistantToken = 'home_assistant_token';
  static const telegramToken = 'telegram_token';

  /// The name a model provider's key is sealed under.
  static String modelKey(String provider) => 'model_key_$provider';

  static Future<String?> get(String name) async {
    try {
      return await _channel.invokeMethod<String>('get', {'name': name});
    } on PlatformException {
      return null;
    } on MissingPluginException {
      return null;
    }
  }

  /// The token and its endpoint are committed together. Checked writes are
  /// only used to migrate what is still the exact old local credential.
  static Future<bool> writeHomeAccess(String value, {bool checked = false, String? expected}) async {
    try {
      return await _channel.invokeMethod<bool>('writeHomeAccess', {
        'name': homeAssistantToken, 'value': value, 'checked': checked,
        if (expected != null) 'expected': expected,
      }) ?? false;
    } on PlatformException {
      return false;
    } on MissingPluginException {
      return false;
    }
  }

  /// True when the value is sealed and stored (an empty value removes it).
  static Future<bool> put(String name, String value) async {
    try {
      return await _channel.invokeMethod<bool>('put', {'name': name, 'value': value}) ?? false;
    } on PlatformException {
      return false;
    } on MissingPluginException {
      return false;
    }
  }
}
