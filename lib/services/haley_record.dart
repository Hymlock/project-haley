import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:shared_preferences/shared_preferences.dart';

/// What both engines, her screen and the card, keep together on the phone: the last request and
/// reply, the owner's picks, what is always allowed. Each has its own copy of the storage in memory,
/// so one that writes back what it read a while ago would undo what the other wrote since. Here a
/// change is made to what is stored now, and lands only if that is still what is stored
/// (HaleyRecord.java, one lock for the one process); otherwise it is made again on the newer one.
abstract final class HaleyRecord {
  static MethodChannel channel = const MethodChannel('haley/record');

  /// Two engines share the storage here, so nothing is written past the lock.
  @visibleForTesting
  static bool onPhone = Platform.isAndroid;

  /// The stored text of [key] as it is now, whoever wrote it.
  static Future<String?> read(String key) async {
    final p = await SharedPreferences.getInstance();
    await p.reload();
    return p.getString(key);
  }

  /// [change] gets what is stored and gives what should be; the same text or null leaves it as it is.
  /// It may be called again, so it must do nothing else. True when it is stored.
  static Future<bool> update(String key, String? Function(String? now) change) async {
    final p = await SharedPreferences.getInstance();
    for (var i = 0; i < 8; i++) {
      await p.reload();
      final now = p.getString(key), next = change(now);
      if (next == null || next == now) return true;
      bool? landed;
      try {
        landed = await channel.invokeMethod<bool>('swap', {'key': key, 'old': now, 'new': next});
      } on PlatformException {
        continue; // read again and tried again; never written over what may be newer
      } on Object {
        if (onPhone) continue;
        // No phone behind it (a test, the PC): one engine, nobody to meet.
        return p.setString(key, next);
      }
      if (landed == true) {
        await p.reload();
        return true;
      }
    }
    return false;
  }
}
