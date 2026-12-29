// "Opened" is said only when something really came to the front (owner's phone, Dec 12: she said
// opened and nothing was there). Every place that starts another app's screen goes through here.
import 'package:flutter/services.dart';

typedef Opener = Future<bool> Function();

final class HaleyArrival {
  const HaleyArrival._();
  static const channel = MethodChannel('haley/arrival');

  /// Runs [start] and looks whether a screen followed. If none did, the app is tried the other
  /// ways in (as a home screen starts it, then by her shell), and the one that worked is used first
  /// next time; what is not an app's own start ([app] false) is started once more instead. False when
  /// nothing came up. Where Android gives no way to tell, the start itself is the answer, as before.
  static Future<bool> open(Opener start, {String? package, bool app = false}) async {
    if (app && package != null) {
      final door = await _ask('known', {'package': package});
      if (door is int && door > 0 && await _ask('again', {'package': package, 'door': door}) == true) return true;
    }
    for (var go = 0; go < 2; go++) {
      final mark = await _ask('mark');
      if (!await start()) return false;
      if (mark == null) return true;
      if (await _ask('came', {'mark': mark, 'package': package}) != false) return true;
      if (app) return await _ask('again', {'package': package, 'door': 1}) == true;
    }
    return false;
  }

  /// True once a phone call runs, false when none started within two minutes.
  static Future<bool> callStarted() async => await _ask('callStarted') == true;

  static Future<Object?> _ask(String method, [Object? arguments]) async {
    try {
      return await channel.invokeMethod<Object?>(method, arguments);
    } on Object {
      return null;
    }
  }
}
