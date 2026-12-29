import 'dart:async';
import 'dart:io';

import 'package:flutter/foundation.dart' show visibleForTesting;

import 'haley_approvals.dart';
import 'haley_standard_commands.dart';
import 'settings_service.dart';
import 'haley_questions.dart';

/// When something needs the internet and Haley's Online features switch is off, she
/// offers to turn it on instead of only explaining how (owner, Dec 6: "it should offer
/// to turn the internet on if you want"). A spoken or typed yes on the very next turn
/// turns the switch on; if the phone itself has no connection, Android's internet panel
/// opens for one tap (Android does not let apps switch Wi-Fi on by themselves). Then the
/// original request runs again. Anything else on the next turn drops the offer.
final class HaleyInternetOffer {
  HaleyInternetOffer({
    Future<void> Function(bool on)? setOnline,
    Future<bool> Function()? reachable,
    bool Function()? onlineAllowed,
    IntentLauncher? launch,
    DateTime Function()? clock,
    Duration waitForPanel = const Duration(seconds: 30),
  })  : _setOnline = setOnline ?? SettingsService.instance.setOnlineAllowed,
        _reachable = reachable ?? _lookup,
        _onlineAllowed = onlineAllowed ?? (setOnline == null ? (() => SettingsService.instance.onlineAllowed) : (() => true)),
        _launch = launch ?? HaleyStandardCommands.androidLaunch,
        _clock = clock ?? DateTime.now,
        _waitForPanel = waitForPanel;

  static final HaleyInternetOffer instance = HaleyInternetOffer();

  static const _yes = {'please', 'turn it on', 'turn them on', 'go online for that'};

  @visibleForTesting
  static Future<bool> Function()? reachabilityForTest;

  static const lead = 'That needs the internet, and my online features are off.';
  static const offerText = '$lead Want me to turn them on?';
  static const _panel = IntentSpec('android.settings.panel.action.INTERNET_CONNECTIVITY');

  final Future<void> Function(bool on) _setOnline;
  final Future<bool> Function() _reachable;
  final bool Function() _onlineAllowed;
  final IntentLauncher _launch;
  final DateTime Function() _clock;
  final Duration _waitForPanel;

  String? _pending;
  DateTime? _offeredAt;
  int _offerVersion = 0;
  int _offeredOnlineEpoch = 0;

  /// The request waiting on the owner's answer, if the offer is still fresh.
  String? get pending {
    final at = _offeredAt;
    if (_pending == null || at == null || _clock().difference(at) > const Duration(minutes: 2)) return null;
    return _pending;
  }

  /// Set by Jarvis: speaks the result of an automatic yes (Always allow) and runs the request again.
  Future<void> Function(({String spoken, String? retry}) result)? onAuto;

  /// Says the offer and remembers [request] for a yes. With Always allow for going online
  /// (HaleyApprovals 'online.turn_on') it turns them on straight away instead of asking.
  String offer(String request, {String lead = lead}) {
    _pending = request;
    _offerVersion++;
    _offeredOnlineEpoch = SettingsService.instance.onlineTurn;
    _offeredAt = _clock();
    final auto = onAuto;
    if (auto != null && HaleyApprovals.instance.isAlways('online.turn_on')) {
      unawaited(answer('yes').then((r) => r == null ? null : auto(r)));
      return '$lead Turning them on, as you asked me to.';
    }
    return HaleyQuestions.instance.ask('online', '$lead Want me to turn them on?',
        waiting: () => pending != null, drop: () => _pending = null, verbs: _yes,
        always: 'online.turn_on', keeps: true);
  }

  /// A plain spoken or typed yes / no, shared by Haley's other yes-before-acting offers.
  static bool isYes(String said) => HaleyReply.isYes(said, verbs: _yes);
  static bool isNo(String said) => HaleyReply.isNo(said);

  /// The answer to a fresh offer: what to say, and the request to run again (null when
  /// nothing should run). Returns null when [said] is not an answer, and drops the offer.
  Future<({String spoken, String? retry})?> answer(String said,
      {Future<void> Function(String doing)? say, bool Function()? active}) async {
    final request = pending;
    final version = _offerVersion;
    final offered = _offeredOnlineEpoch;
    if (request == null || active?.call() == false) return null;
    final settings = SettingsService.instance;
    await settings.reread();
    final epoch = settings.onlineTurn;
    const ended = (spoken: 'That Online request ended. Ask again to start a new one.', retry: null);
    const disabled = (spoken: 'Online features are off. I will not retry the request.', retry: null);
    const changed = (spoken: 'Online permissions changed. Ask again for a new lookup.', retry: null);
    Future<({String spoken, String? retry})?> stopped({bool needsOnline = true}) async {
      await settings.reread();
      if (active?.call() == false) return ended;
      if (needsOnline && !_onlineAllowed()) return disabled;
      if (settings.onlineTurn != epoch) return changed;
      return null;
    }
    if (active?.call() == false || pending != request || _offerVersion != version) return null;
    final t = said.trim();
    _pending = null;
    _offeredAt = null;
    if (isNo(t)) return (spoken: 'Okay, I will stay offline.', retry: null);
    // "yes, and don't ask again" also switches this offer to Always allow.
    if (await HaleyApprovals.instance.rememberFromAnswer('online.turn_on', t)) {
      // falls through as a yes
    } else if (!isYes(t)) {
      return null;
    }
    // Never silent while she works: say it first, then do it.
    if (offered != epoch) return changed;
    if (await stopped(needsOnline: false) case final refusal?) return refusal;
    await say?.call('Turning online features on.');
    if (offered != epoch) return changed;
    if (await stopped(needsOnline: false) case final refusal?) return refusal;
    await _setOnline(true);
    if (await stopped() case final refusal?) return refusal;
    final check = await _reachable();
    if (await stopped() case final refusal?) return refusal;
    if (check) return (spoken: 'Online features are on.', retry: request);
    // The probe may be unavailable even if other services still work.
    final opened = await _launch(_panel);
    if (await stopped() case final refusal?) return refusal;
    if (opened) {
      await say?.call('I couldn’t verify the connection, so I opened Android’s internet panel. Check Wi-Fi or mobile data.');
      if (await stopped() case final refusal?) return refusal;
      final until = _clock().add(_waitForPanel);
      while (_clock().isBefore(until)) {
        await Future<void>.delayed(const Duration(seconds: 2));
        if (await stopped() case final refusal?) return refusal;
        final responded = await _reachable();
        if (await stopped() case final refusal?) return refusal;
        if (responded) return (spoken: 'The connection check now responds.', retry: request);
      }
    }
    return (
      spoken: opened
          ? 'Online features are on, but the connection check didn’t respond. Check Wi-Fi or mobile data in Android’s internet panel, then ask again.'
          : 'Online features are on, but the connection check didn’t respond. Check Wi-Fi or mobile data, then ask again.',
      retry: null,
    );
  }

  /// Only after the owner's yes: a name lookup is a limited reachability probe.
  static Future<bool> _lookup() async {
    final test = reachabilityForTest;
    if (test != null) return test();
    try {
      final r = await InternetAddress.lookup('connectivitycheck.gstatic.com').timeout(const Duration(seconds: 3));
      return r.isNotEmpty;
    } on Object {
      return false;
    }
  }
}
