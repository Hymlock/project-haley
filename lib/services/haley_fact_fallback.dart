import 'package:flutter/services.dart';
import 'haley_compass_words.dart';

/// Fails closed on a current-device question if the platform cannot read it.
/// This is a fallback, not a parser for device changes or general advice.
class HaleyFactFallback {
  static final _localIp = RegExp(
    r"^(?:(?:please |tell me |show me )*)(?:what(?:'s|s| is) )?(?:(?:my|the|this) )?(?:phone(?:'s|s)? |local |wi-?fi )*"
    r"ip(?: address| number)?(?: of (?:my|the|this) phone)?(?: right now| now)?[?.! ]*$",
    caseSensitive: false,
  );
  static bool asksLocalIp(String asked) => _localIp.hasMatch(asked.trim());

  static final _speed = RegExp(
    r"^(?:(?:please |tell me |show me )*)(?:how fast (?:am i|are we) (?:going|moving|travelling|traveling)"
    r"|what(?:'s|s| is) (?:my|our|the phone's) (?:current )?speed)(?: right now| now)?[?.! ]*$",
    caseSensitive: false,
  );
  static bool asksSpeed(String asked) => _speed.hasMatch(asked.trim());

  static Future<String> speedReply({required bool Function() allowed}) async {
    const unlock = 'Unlock your phone to check its GPS speed.';
    const unavailable = 'I could not get a fresh GPS speed just now.';
    if (!allowed()) return unlock;
    try {
      final reading = await const MethodChannel('com.local.haley/location').invokeMapMethod<String, Object?>('speed');
      if (!allowed()) return unlock;
      switch (reading?['status']) {
        case 'locked': return unlock;
        case 'disabled': return 'Turn on Speed in Sensors if you want me to read it.';
        case 'denied': return 'I need precise Location permission to check GPS speed.';
        case 'off': return 'GPS is unavailable. I did not get a speed reading.';
        case 'stopped': return 'I stopped checking GPS speed.';
        case 'ok':
          final speed = reading?['mps'];
          if (speed is! num || !speed.isFinite || speed < 0 || speed > 400) return unavailable;
          String visible(double v) => v == 0 ? '0' : v < 10 ? v.toStringAsFixed(1) : v.round().toString();
          return 'The phone GPS estimates about ${visible(speed * 2.236936292)} mph (${visible(speed * 3.6)} km/h).';
        default:
          return unavailable;
      }
    } on Object {
      return allowed() ? unavailable : unlock;
    }
  }

  static final _what = RegExp(
    r"^(?:(?:please|tell me|can you tell me|what is|what's|whats|check|show(?: me)?|give me|what are) +)*(?:(?:my|the|this|our) +)?"
    r"(?:battery(?: (?:status|level|percentage|temperature|health|voltage))?|charging (?:status|telemetry|stats|details|power|wattage)|(?:phone |device )?temperature|"
    r"(?:(?:internal |free |available )?(?:storage|disk space|ram)(?: (?:left|free|available))?|(?:free |available )memory|memory (?:left|free|available))|"
    r"(?:media |alarm |ringtone |system )?volume(?: (?:level|at))?|(?:network|internet|wi-?fi) (?:status|connection)|"
    r"(?:sensor readings|ambient temperature|light level|accelerometer|gyroscope|compass heading)|"
    r"(?:hardware diagnostics|system diagnostics|phone(?:'s)? specs|device specs))"
    r"(?: right now| now)?$",
  );
  static final _question = RegExp(
    r'^(?:please )?(?:how much (?:battery|charge|storage|disk space|ram|memory) (?:is left|is free|do i have(?: left)?)|'
    r'how many watts is (?:my|the|this) phone charging at|'
    r'am i (?:charging|online|connected to (?:wi-?fi|the internet))|'
    r'is (?:my |the |this )?(?:phone|battery|device) (?:charging|online|connected to (?:wi-?fi|the internet))|'
    r'is (?:my |the )?(?:wi-?fi|internet) connected|is (?:my |the )?(?:media )?volume muted)'
    r'(?: right now| now)?$',
  );

  static final _sensorQuestion = RegExp(
    r"^(?:(?:please|tell me) +)*(?:how (?:bright|dark) is it(?: in here| here| right now)?|"
    r"what(?:'s|s| is) the light level(?: in here| here)?|"
    r"what(?:'s|s| is) the (?:air |barometric |atmospheric )?pressure(?: here| right now)?|"
    r"what(?:'s|s| is) (?:my|our|the) (?:altitude|elevation)(?: here| right now)?|"
    r"what(?:'s|s| is) the (?:room|air) temperature(?: in here| here| in this room)?|"
    r"how (?:hot|cold|warm) is it in here|how far above sea level (?:am i|are we))$",
  );

  static String? unavailable(String asked) {
    if (asksLocalIp(asked)) return 'I could not read the local network address from this phone.';
    final t = asked
        .toLowerCase()
        .trim()
        .replaceAll('’', "'")
        .replaceFirst(RegExp(r'[?.!]+$'), '')
        .replaceAll(RegExp(r'\s+'), ' ');
    if (asksMagneticHeading(t)) return 'I could not get a reliable magnetic compass reading. Hold the phone flat and away from metal, then try again.';
    if (!_what.hasMatch(t) && !_question.hasMatch(t) && !_sensorQuestion.hasMatch(t)) return null;
    return 'I could not read that from this device just now.';
  }

  static Future<String> localIpReply(String asked, Future<Object?> Function() read,
      {required bool Function() allowed}) async {
    const unlock = 'Unlock your phone to check its local network address.';
    if (!allowed()) return unlock;
    final reply = await answer(asked, read);
    return allowed() ? reply ?? 'I could not read the local network address from this phone.' : unlock;
  }

  static Future<String?> answer(
    String asked,
    Future<Object?> Function() read,
  ) async {
    if (wantsCompass(asked)) return null; // the visual instrument, not a spoken reading
    try {
      final reply = await read();
      if (reply is String && reply.trim().isNotEmpty) return reply;
    } on PlatformException {
      // The device channel reported no usable reading.
    } on MissingPluginException {
      // This build has no device channel.
    } catch (_) {
      // No engine binding (host tests) or an unexpected failure: the same as no reading.
    }
    return unavailable(asked);
  }
}
