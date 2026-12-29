// 2FA auto-type. Off unless the owner turns it on (Permissions). The code is
// picked out of an incoming SMS or email notification natively (HaleyOtp.kt),
// kept in memory for three minutes and typed into the focused box of the app in
// front through Haley Screen Control. Dart never sees the code: it only asks
// for it to be typed and hears back where it went.
import 'package:flutter/services.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'haley_intercepts.dart' show HaleyTurnResult;

final class OtpStatus {
  const OtpStatus({this.on = false, this.auto = false, this.reader = false, this.screenControl = false, this.waiting = false, this.from = ''});
  final bool on, auto, reader, screenControl, waiting;
  final String from;
}

class HaleyOtp {
  HaleyOtp({MethodChannel? channel, Future<SharedPreferences> Function()? prefs})
      : _channel = channel ?? const MethodChannel('haley/otp'),
        _prefs = prefs ?? SharedPreferences.getInstance;

  static final instance = HaleyOtp();
  static const keyType = 'haley_otp_type';
  static const keyAuto = 'haley_otp_auto';

  final MethodChannel _channel;
  final Future<SharedPreferences> Function() _prefs;

  Future<void> setOn(bool on) async {
    final p = await _prefs();
    await p.setBool(keyType, on);
    if (!on) {
      await p.setBool(keyAuto, false);
      await _call('forget');
    }
  }

  Future<void> setAuto(bool on) async => (await _prefs()).setBool(keyAuto, on);

  Future<OtpStatus> status() async {
    final r = await _call('status');
    final p = await _prefs();
    if (r is! Map) return OtpStatus(on: p.getBool(keyType) ?? false, auto: p.getBool(keyAuto) ?? false);
    return OtpStatus(
      on: r['on'] == true,
      auto: r['auto'] == true,
      reader: r['reader'] == true,
      screenControl: r['screenControl'] == true,
      waiting: r['waiting'] == true,
      from: '${r['from'] ?? ''}',
    );
  }

  Future<Object?> _call(String m) async {
    try {
      return await _channel.invokeMethod<Object?>(m);
    } on PlatformException {
      return null;
    } on MissingPluginException {
      return null;
    }
  }

  static final _cue = RegExp(
      r'^(?:please )?(?:type|enter|fill in|put in|paste|use)(?: in)? (?:the |my |that )?(?:2fa |two factor |verification |security |login |sign in |one time |otp |sms |text )*(?:code|otp|passcode)(?: for me| in| here| from (?:the )?(?:text|sms|email|message))?$');
  static final _forget = RegExp(r'^(?:forget|clear|delete|ignore) (?:the |that |my )?(?:2fa |verification |security )?code$');

  static String _clean(String t) => t
      .toLowerCase()
      .replaceAll(RegExp(r'[?!.,]+$'), '')
      .replaceFirst(RegExp(r'^(?:hey\s+)?haley[\s,]+'), '')
      .replaceFirst(RegExp(r'^(?:can you|could you)\s+'), '')
      .replaceAll('-', ' ')
      .replaceAll(RegExp(r'\s+'), ' ')
      .trim();

  static bool wants(String text) {
    final t = _clean(text);
    return _cue.hasMatch(t) || _forget.hasMatch(t);
  }

  Future<HaleyTurnResult?> answer(String text) async {
    if (!wants(text)) return null;
    if (_forget.hasMatch(_clean(text))) {
      await _call('forget');
      return const HaleyTurnResult('Forgotten.');
    }
    final r = await _call('type');
    final status = r is Map ? r['status'] : null;
    return HaleyTurnResult(switch (status) {
      'OK' => 'Typed your code into ${r is Map ? r['app'] : 'the app'}.',
      'OFF' => '2FA auto-type is off. Turn it on in Permissions if you want me to type codes.',
      'NO_CODE' => 'No code has come in during the last three minutes. Haley needs the message reader allowed to see them.',
      'NEEDS_SCREEN_CONTROL' => 'Typing a code needs Haley Screen Control. Turn it on in Permissions.',
      'NO_FIELD' => 'Tap the code box first, then ask again.',
      'NOT_HERE' => 'Switch to the app that asked for the code, tap its code box, then ask again.',
      _ => 'I could not type the code.',
    });
  }
}
