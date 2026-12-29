// The floating Haley bubble over other apps (HaleyBubble.java). It is a plain Android view that
// opens her card, so this side only turns it on and off and says when she is working.
import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:flutter/widgets.dart';

import 'haley_undo.dart';
import 'inbox_service.dart';

class HaleyBubble extends ChangeNotifier {
  HaleyBubble._();
  static final HaleyBubble instance = HaleyBubble._();

  static const _channel = MethodChannel('haley/bubble');

  bool _on = false;
  bool get on => _on;

  /// Voice may change the bubble only on an explicit instruction of its own; the permission it
  /// needs stays with the person, on the screen.
  static bool? voiceAction(String request) {
    final words = request.toLowerCase().trim().replaceFirst(RegExp(r'[.!?]+$'), '').trim();
    final match = RegExp(
      r'^(?:please )?(show|open|turn on|activate|hide|close|turn off|stop|dismiss) (?:the |my |your )?'
      r'(?:haley )?(?:floating (?:haley |helper )?(?:bubble|co-?pilot|assistant)|screen (?:co-?pilot|assistant)|bubble)$',
    ).firstMatch(words);
    if (match == null) return null;
    return const {'show', 'open', 'turn on', 'activate'}.contains(match[1]);
  }

  Future<bool> look() async {
    try {
      _set(await _channel.invokeMethod<bool>('isOn') ?? false);
    } on PlatformException {
      // As last known.
    } on MissingPluginException {
      // No phone side here.
    }
    return _on;
  }

  Future<bool> allowed() async {
    try {
      return await _channel.invokeMethod<bool>('allowed') ?? false;
    } on PlatformException {
      return false;
    } on MissingPluginException {
      return false;
    }
  }

  /// On or off, and what to say. From a switch on screen ([ask]) a missing permission opens
  /// Android's own page for it, and the bubble comes on when the person returns with it given.
  Future<String> change(bool show, {bool ask = false}) async {
    if (await look() == show) return show ? 'The floating bubble is already on.' : 'The floating bubble is already off.';
    if (show && !await allowed()) {
      if (!ask) return 'Allow Display over other apps in Haley’s Permissions screen to use the floating bubble.';
      _whenBack();
      await InboxService.instance.openOverlaySettings();
      return 'Turn on Haley in the list, then come back. The bubble comes on by itself.';
    }
    if (!await _do(show)) return show ? 'I couldn’t start the floating bubble.' : 'I couldn’t close the floating bubble.';
    HaleyUndo.instance.did(() async => await _do(!show)
        ? Undone.done(show ? 'The floating bubble is off again.' : 'The floating bubble is back.')
        : const Undone.failed('I could not change the floating bubble just now.'));
    return show ? 'The floating bubble is on. You will see it when you leave Haley. Tap it to talk, or hold it for more.' : 'The floating bubble is off.';
  }

  Future<bool> _do(bool show) async {
    try {
      final ok = await _channel.invokeMethod<bool>(show ? 'show' : 'hide') ?? false;
      if (ok) _set(show);
      return ok;
    } on PlatformException {
      return false;
    } on MissingPluginException {
      return false;
    }
  }

  AppLifecycleListener? _back;
  void _whenBack() {
    _back?.dispose();
    _back = AppLifecycleListener(onResume: () async {
      _back?.dispose();
      _back = null;
      if (await allowed()) await _do(true);
    });
  }

  final _busy = <String>{};

  /// [who] started or finished work that goes on while another app is in front.
  void working(String who, bool on) {
    final was = _busy.isNotEmpty;
    on ? _busy.add(who) : _busy.remove(who);
    if (_busy.isNotEmpty == was) return;
    unawaited(_tell(_busy.isNotEmpty));
  }

  Future<void> _tell(bool working) async {
    try {
      await _channel.invokeMethod<void>('working', working);
    } catch (_) {
      // The ring round the bubble is only a picture of it.
    }
  }

  /// "Stop what she is doing" from the bubble, for work her own screen started.
  void onStop(void Function() stop) => _channel.setMethodCallHandler((call) async {
        if (call.method == 'stop') stop();
      });

  void _set(bool on) {
    if (_on == on) return;
    _on = on;
    notifyListeners();
  }
}
