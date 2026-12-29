import 'package:flutter/services.dart';

/// A one-time, volatile share. Treat as display or explicit translation input
/// only: never send it through chat, tools, memory or a workflow dispatcher.
final class HaleyShareInbox {
  static const _channel = MethodChannel('haley/share');

  static String? validate(Object? value) =>
      value is String && value.length <= 20000 && value.trim().isNotEmpty
      ? value
      : null;

  static Future<String?> take() async {
    try {
      return validate(await _channel.invokeMethod<Object?>('take'));
    } on PlatformException {
      return null;
    } on MissingPluginException {
      return null;
    }
  }

  static void listen(Future<void> Function()? onArrived) {
    _channel.setMethodCallHandler(
      onArrived == null
          ? null
          : (call) async {
              if (call.method == 'arrived') await onArrived();
            },
    );
  }
}
