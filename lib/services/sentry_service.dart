import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:intl/intl.dart';
import 'package:permission_handler/permission_handler.dart';

import 'personality_service.dart';
import 'settings_service.dart';
import 'telegram_service.dart';
import 'voice_service.dart';

/// What the owner asked of Sentry.
enum SentryAsk { arm, disarm, status }

/// The one place that decides whether words are a Sentry command. The whole sentence has to be
/// the command: a question, a "don't", or a sentence that only mentions sentry, guarding or a
/// protocol changes nothing.
abstract final class SentryWords {
  static const _name = r'(?:(?:the|my|your) )?(?:(?:sentry|centry|watchdog|anti ?theft)(?: (?:mode|protocol|protocal|watchdog|alarm))*|century (?:mode|protocol|protocal))';
  static const _on = r'(?:arm|activate|start|turn on|switch on|enable|engage|begin|initiate|run|enter|go into|switch to|put (?:the |my )?phone (?:in|into|on))';
  static const _off = r'(?:disarm|unarm|de ?arm|(?:de|d|the) ?activate|turn off|switch off|shut down|shut off|stop|cancel|disable|exit|end|leave|stand down(?: from)?)';
  static final _lead = RegExp(r'^(?:(?:hey|ok|okay|haley|jarvis|please|now|go ahead and|(?:can|could|will|would) you) )+');
  static final _tail = RegExp(r'(?: (?:please|now|right now|for me|haley|jarvis|again))+$');
  static final _arm = RegExp('^(?:$_on $_name|(?:turn|switch) $_name on|$_name(?: on)?|(?:guard|watch) my phone(?: (?:while|until|till) .+)?)\$');
  static final _disarm = RegExp('^(?:$_off $_name|(?:turn|switch|shut) $_name (?:off|down)|$_name (?:off|stand down)|(?:stop|quit) (?:guarding|watching) my phone)\$');
  static final _disarmArmed = RegExp('^(?:disarm|unarm|de ?arm|(?:de|d|the) ?activate|stand down)(?: (?:it|the (?:protocol|protocal|alarm)|protocol|protocal))?\$');
  static final _bare = RegExp('^$_name\$');
  static final _status = RegExp('^(?:is $_name (?:on|off|armed|active|activated|running)|(?:what is |whats )?$_name status|(?:what is |whats )?(?:the )?status of $_name|are you (?:guarding|watching) my phone)\$');

  /// Null when [said] is not a Sentry command. [armed] allows a bare "stand down" or "disarm".
  static SentryAsk? askOf(String said, {bool armed = false}) {
    final words = said.toLowerCase().replaceAll(RegExp("['’]"), '').replaceAll(RegExp(r'[^a-z0-9]+'), ' ').trim();
    final s = words.replaceFirst(_lead, '').replaceFirst(_tail, '');
    // "Sentry mode?" asks; only "sentry mode" said as an order arms.
    if (_status.hasMatch(s) || said.trim().endsWith('?') && _bare.hasMatch(s)) return SentryAsk.status;
    if (_disarm.hasMatch(s) || armed && _disarmArmed.hasMatch(s)) return SentryAsk.disarm;
    if (_arm.hasMatch(s)) return SentryAsk.arm;
    return null;
  }
}

/// Sentry: the phone being moved sets off a spoken warning and a front camera photo.
/// The watching and the photo are Android's side (HaleySentry.java), so they go on with the phone
/// locked and with no internet; every photo is kept in Haley's own pictures. Telegram is an extra
/// while Online features are on.
class SentryService extends ChangeNotifier {
  SentryService._();
  static final SentryService instance = SentryService._();

  static const MethodChannel _channel = MethodChannel('com.privateagent/accessibility');

  bool _isArmed = false;
  bool get isArmed => _isArmed;

  bool _breachDetected = false;
  bool get breachDetected => _breachDetected;

  DateTime? _lastBreachTime;
  DateTime? get lastBreachTime => _lastBreachTime;

  /// What happened to the last photo, in words for the settings card.
  String? _lastPhoto;
  String? get lastPhoto => _lastPhoto;

  /// Whether it can take photos; asks Android's own question when it is not allowed yet.
  @visibleForTesting
  Future<bool> Function() cameraAllowed = () async {
    try {
      return (await Permission.camera.request()).isGranted;
    } on Object {
      return false;
    }
  };
  @visibleForTesting
  Future<void> Function(String words) say = (words) => VoiceService.instance.speak(words);
  @visibleForTesting
  Future<void> Function(String chat, Uint8List? photo, String caption) send = (chat, photo, caption) async => photo == null
      ? await TelegramService.instance.sendMessage(chat, caption)
      : await TelegramService.instance.sendPhoto(chat, photo, caption: caption);

  /// Her screen opened again while Sentry went on watching.
  Future<void> sync() async {
    try {
      final on = await _channel.invokeMethod<bool>('isSentryArmed') ?? false;
      if (on == _isArmed) return;
      _isArmed = on;
      notifyListeners();
    } on PlatformException catch (_) {
    } on MissingPluginException catch (_) {}
  }

  /// Handles incoming native sentry call dispatched by [NativeBridgeService].
  Future<void> handleNativeCall(MethodCall call) async {
    if (call.method != 'onSentryMovementDetected') return;
    final args = call.arguments as Map?;
    final photo = args?['jpeg'];
    await _handleBreach(photo is Uint8List && photo.isNotEmpty ? photo : null, args?['kept'] == true);
  }

  Future<bool> armSentry() async {
    final camera = await cameraAllowed();
    try {
      _isArmed = await _channel.invokeMethod<bool>('startSentryMode') ?? false;
    } catch (e) {
      debugPrint('[SentryService] Arm failed: $e');
      _isArmed = false;
    }
    _breachDetected = false;
    notifyListeners();
    if (_isArmed) {
      final ack = PersonalityService.instance.getSentryAck(arm: true);
      await say(camera ? ack : '$ack I can warn out loud, but I need the Camera permission to take photos.');
    }
    return _isArmed;
  }

  Future<bool> disarmSentry() async {
    try {
      await _channel.invokeMethod('stopSentryMode');
    } catch (e) {
      // Still armed as far as anyone knows: never called disarmed.
      debugPrint('[SentryService] stopSentryMode failed: $e');
      return false;
    }
    _isArmed = false;
    _breachDetected = false;
    notifyListeners();
    await say(PersonalityService.instance.getSentryAck(arm: false));
    return true;
  }

  Future<void> toggleSentry() async {
    if (_isArmed) {
      await disarmSentry();
    } else {
      await armSentry();
    }
  }

  Future<void> _handleBreach(Uint8List? photo, bool kept) async {
    _breachDetected = true;
    _lastBreachTime = DateTime.now();
    _lastPhoto = photo == null
        ? 'No photo was taken.'
        : kept ? "The photo is in Haley's pictures." : 'The photo could not be kept.';
    notifyListeners();

    HapticFeedback.heavyImpact();
    unawaited(say('Security alert. Movement detected. This device is being monitored.'));

    final settings = SettingsService.instance;
    final ownerChat = settings.telegramOwnerChatId;
    // The photo leaves the phone, so only while Online features are on (owner, Dec 9).
    if (ownerChat.isEmpty || !settings.onlineAllowed) return;
    final at = DateFormat('yyyy-MM-dd HH:mm:ss').format(_lastBreachTime!);
    await send(ownerChat, photo, '🚨 *Haley SENTRY ALERT*\n⚠️ *Unauthorized Movement Detected!*\n⏱ *Timestamp*: $at\n🛡 *Photo*: $_lastPhoto');
  }
}
