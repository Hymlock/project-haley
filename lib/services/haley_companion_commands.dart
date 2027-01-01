// The companion-app commands left after the standard-command map
// (the standard commands map): contact lookup and adding a contact, who
// is calling, clearing notifications, and clipboard copy, read and paste.
// Jarvis keeps "call X" (SystemControlService.dial, which now places the call
// directly only when the owner's "Place calls directly" switch is on) and the
// message intent for texts. Contact details are the owner's own data, spoken to
// the owner only; nothing here sends anything anywhere.
import 'haley_form_intent.dart';
import 'dart:async';
import 'haley_continuation.dart';
import 'haley_name_match.dart';
import 'package:android_intent_plus/android_intent.dart';
import 'package:flutter/services.dart';
import 'package:flutter_contacts/flutter_contacts.dart';

import 'haley_intercepts.dart' show HaleyTurnResult;
import 'haley_arrival.dart';
import 'haley_ask.dart';
import 'haley_document_tools.dart' show HaleyDocumentTools;
import 'haley_experience.dart';
import 'haley_questions.dart';
import 'jarvis_service.dart';
import 'system_control_service.dart';
import 'haley_polite.dart';

final class ContactInfo {
  const ContactInfo(this.name, {this.phones = const [], this.emails = const [], this.addresses = const []});
  final String name;
  final List<String> phones, emails, addresses;
}

typedef ContactSearch = Future<List<ContactInfo>?> Function(String name);

class HaleyCompanionCommands {
  HaleyCompanionCommands({
    MethodChannel? channel,
    ContactSearch? contacts,
    Future<bool> Function(String action, Map<String, Object> extras)? launch,
    Future<String?> Function()? readClipboard,
    Future<void> Function(String text)? writeClipboard,
    FutureOr<String> Function()? lastReply,
    Future<String?> Function(String number, {required bool direct, required bool endFirst})? place,
  })  : _channel = channel ?? const MethodChannel('haley/companion'),
        _contacts = contacts ?? _deviceContacts,
        _callContacts = contacts ?? ((name) => _deviceContacts(name, askPermission: false)),
        _launch = launch ?? _androidLaunch,
        _place = place, // ignore: prefer_initializing_formals
        _readClipboard = readClipboard, // ignore: prefer_initializing_formals
        _writeClipboard = writeClipboard, // ignore: prefer_initializing_formals
        _lastReply = lastReply ?? (() {
          final app = JarvisService.instance;
          return app.lastReplyPrivate || HaleyExperience.locked
              ? ''
              : HaleyOpenTurn.lastReply(by: HaleyOpenTurn.screen, own: app.lastJarvisSpeech);
        });

  static final instance = HaleyCompanionCommands();

  /// "Call Sam" on Haley's own screen: the same questions as on the card, and the call or the
  /// dialer opened from here.
  // Leave contact lookup on the same phone-only, check-first path. Injecting
  // the full address-book reader also requested email and postal addresses.
  static final onScreen = HaleyCompanionCommands(place: _placeHere);

  /// Opens the dialer or places the call itself; null when that went well, or what to say.
  /// Without it the result carries the number, for the card to open.
  final Future<String?> Function(String number, {required bool direct, required bool endFirst})? _place;

  static Future<String?> _placeHere(String number, {required bool direct, required bool endFirst}) async {
    if (direct && endFirst) {
      String? r;
      try {
        r = await const MethodChannel('haley/phone_commands').invokeMethod<String>('call', {'action': 'end'});
      } on PlatformException {
        r = null;
      } on MissingPluginException {
        r = null;
      }
      if (r != 'OK' && r != 'NO_CALL') return 'The first call may still be going, and I could not end it. Hang up, and ask me again.';
    }
    return await SystemControlService.instance.dial(number, direct: direct) ? null : 'I could not open the phone app. No call was started.';
  }

  final MethodChannel _channel;
  final ContactSearch _contacts;
  final ContactSearch _callContacts;
  final Future<bool> Function(String action, Map<String, Object> extras) _launch;
  // The clipboard goes through haley/companion (Android's ClipboardManager) on both engines:
  // the engine without a window has no Flutter platform plugin, so Flutter's Clipboard
  // answers nothing there. Tests pass their own.
  final Future<String?> Function()? _readClipboard;
  final Future<void> Function(String text)? _writeClipboard;
  final FutureOr<String> Function() _lastReply;

  static const _notificationOwner = 'notification-dismiss';
  static const _notificationVerbs = {'clear', 'dismiss'};
    ({String token, int count, int session, DateTime ready, DateTime deadline})? _dismiss;
  int _dismissGeneration = 0;
  bool get _dismissWaiting => _dismiss != null && _dismiss!.session == HaleyDocumentTools.sessionGeneration &&
      DateTime.now().isBefore(_dismiss!.deadline) && !HaleyExperience.locked;

  static bool clearsNotifications(String said) => _clear.hasMatch(_clean(said));

  bool wantsClearReply(String said) {
    if (_dismiss == null) return false;
    if (_dismissWaiting && HaleyQuestions.instance.current?.owner == _notificationOwner &&
        HaleyReply.read(said, verbs: _notificationVerbs) != null) return true;
    _dismiss = null;
    return false;
  }

  static Future<List<ContactInfo>?> _deviceContacts(String name, {bool askPermission = true}) async {
    try {
      final allowed = askPermission ? await SystemControlService.instance.requestContactsPermission()
          : await FlutterContacts.permissions.has(PermissionType.read);
      if (!allowed) return null;
      final q = name.toLowerCase();
      final all = await FlutterContacts.getAll(properties: {
        ContactProperty.phone, if (askPermission) ...{ContactProperty.email, ContactProperty.address},
      });
      return [
        for (final c in all)
          if ((c.displayName ?? '').toLowerCase().contains(q))
            ContactInfo(c.displayName ?? '',
                phones: [for (final p in c.phones) p.number],
                emails: [for (final e in c.emails) e.address],
                addresses: [for (final a in c.addresses) (a.formatted ?? [a.street, a.city].whereType<String>().join(', '))]),
      ]; // An arbitrary cutoff can hide an identically named contact.
    } on Object {
      return null;
    }
  }

  static Future<bool> _androidLaunch(String action, Map<String, Object> extras) async {
    try {
      return await HaleyArrival.open(() async {
        await AndroidIntent(action: action, type: 'vnd.android.cursor.dir/raw_contact', arguments: extras).launch();
        return true;
      });
    } on Object {
      return false;
    }
  }

  static const _digitWords = {'zero': '0', 'oh': '0', 'o': '0', 'one': '1', 'two': '2', 'three': '3', 'four': '4',
    'five': '5', 'six': '6', 'seven': '7', 'eight': '8', 'nine': '9'};

  /// "nine one one" as "911"; null unless every word is a digit (three at least) or already digits.
  static String? spokenDigits(String said) {
    final words = said.toLowerCase().split(RegExp(r'[\s,-]+')).where((w) => w.isNotEmpty).toList();
    if (words.length < 3 || words.any((w) => !_digitWords.containsKey(w) && !RegExp(r'^\d+$').hasMatch(w))) return null;
    return words.map((w) => _digitWords[w] ?? w).join();
  }

  static String _clean(String t) => t
      .toLowerCase()
      .replaceAll('’', "'")
      .replaceAll(RegExp(r'[?!.]+$'), '')
      .replaceFirst(RegExp(r'^(?:hey\s+)?haley[\s,]+'), '')
      .replaceFirst(HaleyPolite.opener, '').replaceFirst(HaleyPolite.closer, '')
      .replaceAll(RegExp(r'\s+'), ' ')
      .trim();

  static final _lookup = RegExp(
      r"^(?:what(?:'s|s| is) |tell me |give me |read me |find |look up |get )(?:the )?(?!(?:my |the |this )?(?:phone'?s? |local |wi-?fi )*(?:ip|mac|web|wi-?fi) )(.{2,40}?)(?:'s|s|')? (phone number|number|mobile|cell|email address|email|e-mail|address|home address|contact details|details)$");
  static final _lookup2 = RegExp(
      r'^(?:what(?:\x27s|s| is) the |find the |look up the )?(?:(phone number|email address|email|address|contact details) (?:for|of)|(number) for) (.{2,40})$');
  static final _have = RegExp(r'^(?:do i have|is there|find|look up) (.{2,40}?) (?:in|on) my (?:contacts|phone|address book)$');
  static final _add = RegExp(
      r'^(?:add|save|create) (?:a )?(?:new )?contact (?:for |called |named )?(.{2,40}?)(?:,? (?:with |number |phone |on |at )*([+\d][\d \-()]{5,20}))?$|^(?:add|save) (.{2,40}?) (?:to|in) my contacts(?:,? (?:with |number |phone )*([+\d][\d \-()]{5,20}))?$|^save (?:this |the )?number ([+\d][\d \-()]{5,20}) as (.{2,40})$');
  static final _who = RegExp(r"^(?:who(?:'s| is) (?:calling|ringing|on the phone)(?: me)?|who is it|who's that calling)$");
  static final _clear = RegExp(r'^(?:clear|dismiss|remove|delete) (?:all )?(?:of )?(?:my |the )?notifications$');
  static final _copy = RegExp(r'^copy (?:that|what you (?:just )?said|your (?:last )?(?:answer|reply)|it)(?: to (?:the |my )?clipboard)?$');
  /// The words selected in the app in front, not Haley's last reply.
  static final _copySelected = RegExp(r"^copy (?:(?:the |my |this |that )?(?:selected|highlighted) (?:text|words?|part|bit|lines?|paragraph)|(?:the |my |this |that )?selection|(?:what|the (?:text|words?) (?:that )?)(?: ?i(?:'ve| have)?) (?:just )?(?:selected|highlighted)|what(?:'s| is) (?:selected|highlighted))(?: to (?:the |my )?clipboard)?$");
  static final _readClip = RegExp(r"^(?:what(?:'s| is) (?:on|in) (?:my |the )?clipboard|read (?:me )?(?:my |the )?clipboard|what did i copy)$");
  static final _clearClip = RegExp(r'^(?:clear|empty|wipe|erase) (?:out )?(?:my |the )?clipboard$');
  static final _call = RegExp(r"^(?:(?:call|phone|dial|ring) (?:up )?(.{2,40}?)|give (.{2,40}?) a (?:call|ring))(?: (?:on (?:the |my )?phone|now|please|for me|back))*$");
  /// "Video call Sam", "start a video call with Sam", "call Sam on video".
  static final _video = RegExp(r"^(?:video ?call (.{2,40}?)|(?:start|make|place) a video ?call (?:with|to) (.{2,40}?)|call (.{2,40}?) (?:on|over|by) video)(?: now| please)?$");

  /// Video: Google Meet's call request when Meet is installed; otherwise the dialer, with the
  /// plain reason (Android has no standard video call request).
  static Future<bool> Function(String number)? videoForTest;
  static Future<bool> _meetCall(String number) async {
    try {
      await AndroidIntent(action: 'com.google.android.apps.tachyon.action.CALL', data: 'tel:$number',
          package: 'com.google.android.apps.tachyon', flags: [0x10000000]).launch();
      return true;
    } catch (_) {
      return false;
    }
  }
  static final _paste = RegExp(r'^paste(?: it| that| (?:my |the )?clipboard)?(?: here| in| there)?$');

  static bool readsClipboard(String text) => _readClip.hasMatch(_clean(text));
  static bool readsCaller(String text) => _who.hasMatch(_clean(text));

  /// Answers that read out the owner's own data (clipboard, contact details, the caller):
  /// shown only while the phone is unlocked and never kept for "say that again".
  static bool privateRead(String text) {
    final t = _clean(text);
    return [_lookup, _lookup2, _have, _who, _readClip].any((r) => r.hasMatch(t));
  }

  static bool wants(String text) {
    if (wantsWebsiteContactForm(text)) return false;
    final t = _clean(text);
    return [_lookup, _lookup2, _have, _add, _who, _clear, _copy, _copySelected, _readClip, _paste, _clearClip].any((r) => r.hasMatch(t));
  }

    Future<HaleyTurnResult?> answer(String text, {bool Function()? active}) async {
    if (wantsClearReply(text)) {
      final request = _dismiss!;
      _dismiss = null;
      if (HaleyReply.isNo(text, verbs: _notificationVerbs)) {
        return const HaleyTurnResult('I left your notifications alone.');
      }
      final ask = HaleyAsk.current;
      if (HaleyExperience.locked || active?.call() == false ||
          (ask != null && ask.at.isBefore(request.ready)) ||
          Zone.current[HaleyDocumentTools.turnKey] != null) {
        return const HaleyTurnResult('That notification approval ended. Nothing was cleared.');
      }
      final result = await _invoke('clearNotifications', {'token': request.token});
      if (HaleyExperience.locked || active?.call() == false ||
          request.session != HaleyDocumentTools.sessionGeneration) {
        return const HaleyTurnResult('I could not confirm what cleared. Check Android’s notifications.');
      }
      final count = result?['count'];
      final status = result?['status'];
      final spoken = switch (status) {
        'OK' when count == request.count => 'Cleared $count notifications.',
        'PARTIAL' when count is int && count > 0 && count < request.count =>
          'Cleared $count of ${request.count} notifications. I could not confirm the rest.',
        'CHANGED' => 'Your notifications changed. Nothing was cleared. Ask again to review the current ones.',
        'LOCKED' => 'Unlock your phone to clear notifications.',
        'NEEDS_READER' => 'The Haley message reader is no longer available. Nothing was cleared.',
        _ => 'I could not confirm the notifications cleared. Check Android’s notifications.',
      };
      return HaleyTurnResult(spoken);
    }
    if (wantsWebsiteContactForm(text)) return null;
    final t = _clean(text);
    String? spoken;
    if (_who.hasMatch(t)) {
      return _whoIsCalling(active);
    } else if (_clear.hasMatch(t)) {
      spoken = await _prepareNotificationClear(active);
    } else if (_copy.hasMatch(t)) {
      final last = (await _lastReply()).trim();
      if (last.isEmpty) {
        spoken = 'There is nothing to copy yet.';
      } else {
        spoken = await _copyText(last) ? 'Copied.' : 'I could not copy that.';
      }
    } else if (_copySelected.hasMatch(t)) {
      spoken = await _copySelection();
    } else if (_readClip.hasMatch(t)) {
      final c = (await _clipboard())?.trim();
      spoken = c == null || c.isEmpty
          ? 'I could not read any clipboard text here. Android may hide it when Haley is not in focus.'
          : 'Your clipboard says: ${c.length > 400 ? '${c.substring(0, 400)}…' : c}';
    } else if (_clearClip.hasMatch(t)) {
      spoken = await _copyText('') ? 'The clipboard is cleared.' : 'I could not clear the clipboard.';
    } else if (_paste.hasMatch(t)) {
      spoken = await _pasteHere();
    } else if (_add.firstMatch(t) case final m?) {
      final name = (m.group(1) ?? m.group(3) ?? m.group(6))?.trim();
      final number = (m.group(2) ?? m.group(4) ?? m.group(5))?.replaceAll(RegExp(r'[^\d+]'), '');
      spoken = await _addContact(_title(name ?? ''), number);
    } else {
      final m1 = _lookup.firstMatch(t), m2 = _lookup2.firstMatch(t), m3 = _have.firstMatch(t);
      final name = m1?.group(1) ?? m2?.group(3) ?? m3?.group(1);
      final what = m1?.group(2) ?? m2?.group(1) ?? m2?.group(2) ?? 'details';
      if (name == null || RegExp(r'^(?:my|your|the|this|that)$').hasMatch(name)) return null;
      spoken = await lookup(name, what);
    }
    return HaleyTurnResult(spoken);
  }

  /// "Call Mom" outside Haley's screen: the phone's dialer opens with the number and the
  /// owner presses call (no call is placed from here). Screen-side calls stay Jarvis's.
  static bool wantsCall(String text) {
    if (_video.hasMatch(_clean(text))) return true;
    final m = _call.firstMatch(_clean(text));
    if (m == null) return false;
    final who = (m.group(1) ?? m.group(2))!;
    return !RegExp(r'^(?:(?:it|that|this|me|you|him|her|them|us)\b|a taxi|an uber|the shots)').hasMatch(who) &&
        !RegExp(r'\b(?:function|meeting|it a day|off|out|up)\b').hasMatch(who);
  }

  static const contactsOffer = 'I need access to your contacts for that. Allow Contacts for Haley in Permissions.';

  static const _callEnded = HaleyTurnResult('That call request ended. Check your phone before trying again.');

  Future<HaleyTurnResult?> call(String text, {bool Function()? stillActive}) async {
    bool active() => stillActive?.call() != false;
    final v = _video.firstMatch(_clean(text));
    final m = v == null ? _call.firstMatch(_clean(text)) : null;
    final video = v != null;
    final named = (v != null ? (v.group(1) ?? v.group(2) ?? v.group(3)) : (m?.group(1) ?? m?.group(2)))?.trim();
    if (named == null) return null;
    // A number said digit by digit ("call nine one one") is a number, never a contact's name
    // (review Dec 30, #20).
    final who = spokenDigits(named) ?? named;
    if (!active()) return _callEnded;
    final digits = who.replaceAll(RegExp(r'[^\d+]'), '');
    if (digits.length >= 3 && RegExp(r'^[+\d][\d \-()]*$').hasMatch(who)) {
      return video ? _videoCall(who, digits, active: active) : _dial(who, digits, active: active);
    }
    var hits = await _callContacts(who);
    if (!active()) return _callEnded;
    if (hits == null) return const HaleyTurnResult(contactsOffer);
    // Nobody has those letters in their name: whoever's name sounds like it ("Jon" for John Smith).
    if (hits.isEmpty) hits = _soundsLike(who, await _callContacts('') ?? const []);
    if (!active()) return _callEnded;
    if (hits.isEmpty) return HaleyTurnResult('I did not find $who in your contacts, so I did not dial anything.');
    final exact = [for (final h in hits) if (_nameIs(h.name, who, whole: true)) h];
    // Their first or last name is their name (owner's rule, Dec 12): the only Sam is certain.
    final byName = [for (final h in hits) if (_nameIs(h.name, who)) h];
    final certain = exact.length == 1 ? exact.single : exact.isEmpty && byName.length == 1 ? byName.single : null;
    final matches = exact.length > 1 ? exact : byName.length > 1 ? byName : certain != null ? [certain, for (final h in hits) if (h != certain) h] : hits;
    final before = await HaleyNameMatch.instance.taught('call', who);
    if (!active()) return _callEnded;
    if (matches.length != 1) {
      // The same person saved twice is told apart by the number.
      final labels = HaleyNameMatch.unique([for (final m in matches)
        matches.where((o) => o.name == m.name).length == 1 || m.phones.isEmpty ? m.name : '${m.name}, ending ${_ending(m.phones.first)}']);
      return _chosen('call', who, labels, (i) => _callOne(matches[i], video: video, allowDirect: true, active: active),
          sure: certain == null ? null : labels.first);
    }
    final one = matches.single;
    final known = certain != null || before == one.name;
    final r = await _callOne(one, video: video, allowDirect: known, active: active);
    if (!active()) return _callEnded;
    // Only part of the name, or it just sounded like it: the dialer, and once the owner makes
    // that call it is remembered like any other pick.
    if (!known && '${r.result?['launch']}'.startsWith('tel:')) {
      unawaited(callMade().then((made) async {
        if (made) await HaleyNameMatch.instance.remember('call', who, one.name);
      }));
    }
    return r;
  }

  /// Whether the owner made the call the dialer was opened for.
  static Future<bool> Function() callMade = HaleyArrival.callStarted;

  static bool _nameIs(String name, String who, {bool whole = false}) {
    final n = HaleyNameMatch.plain(name), w = HaleyNameMatch.plain(who);
    if (n == w || whole) return n == w;
    final parts = n.split(' ');
    return parts.first == w || parts.last == w;
  }

  static List<ContactInfo> _soundsLike(String who, List<ContactInfo> all) {
    double near(ContactInfo c) {
      final parts = HaleyNameMatch.plain(c.name).split(' ');
      return [c.name, parts.first, parts.last].map((n) => HaleyNameMatch.score(who, n)).reduce((a, b) => a > b ? a : b);
    }

    final close = [for (final c in all) if (c.name.isNotEmpty) (c, near(c))].where((e) => e.$2 >= HaleyNameMatch.sureScore).toList()
      ..sort((a, b) => b.$2.compareTo(a.$2));
    return [for (final e in close.take(4)) e.$1];
  }

  static String _ending(String phone) {
    final d = phone.replaceAll(RegExp(r'[^0-9]'), '');
    return (d.length > 4 ? d.substring(d.length - 4) : d).split('').join(' ');
  }

  /// "Which one?", with what the pick opens carried along ([HaleyNameMatch.did]).
  static Future<HaleyTurnResult> _chosen(String kind, String heard, List<String> labels, Future<HaleyTurnResult> Function(int i) run, {String? sure}) async {
    final names = HaleyNameMatch.instance..did(null);
    final said = await names.choose(kind, heard, labels, (pick) async {
      final r = await run(labels.indexOf(pick));
      names.did(r.result);
      return r.spoken;
    }, sure: sure);
    return HaleyTurnResult(said, result: names.takeDid());
  }

  Future<HaleyTurnResult> _callOne(ContactInfo c, {
    required bool video, required bool allowDirect, required bool Function() active,
  }) async {
    if (!active()) return _callEnded;
    final phones = {
      for (final p in c.phones)
        if (RegExp(r'^[+\d][\d .()\-]*$').hasMatch(p.trim()))
          p.replaceAll(RegExp(r'[^\d+]'), ''),
    }..removeWhere((n) => n.length < 3);
    if (phones.isEmpty) return HaleyTurnResult('${c.name} has no phone number saved.');
    if (phones.length > 1) {
      final list = phones.toList();
      return _chosen('call_number', c.name, [for (final p in list) 'the one ending ${_ending(p)}'],
          (i) => video ? _videoCall(c.name, list[i], active: active)
              : _dial(c.name, list[i], allowDirect: allowDirect, active: active));
    }
    return video ? _videoCall(c.name, phones.single, active: active)
        : _dial(c.name, phones.single, allowDirect: allowDirect, active: active);
  }

  Future<HaleyTurnResult> _videoCall(String who, String number, {required bool Function() active}) async {
    if (!active()) return _callEnded;
    final started = await (videoForTest ?? _meetCall)(number);
    if (!active()) return _callEnded;
    if (started) return HaleyTurnResult('Starting a video call with $who in Google Meet.');
    return HaleyTurnResult('Android has no standard way to start a video call, and Google Meet is not installed. '
        'Here is the dialer with $who; your phone app may show a video button.', result: {'launch': 'tel:$number', 'video': true});
  }

  /// The dialer with the number, or the call itself when "Place calls directly" is on
  /// (Permissions; the card still dials instead unless the phone permission is granted and
  /// the phone is unlocked).
  Future<HaleyTurnResult> _dial(String who, String number, {
    bool allowDirect = true, required bool Function() active,
  }) async {
    if (!active()) return _callEnded;
    final direct = allowDirect && await (directCallsForTest?.call() ?? SystemControlService.instance.directCallsOn());
    if (!active()) return _callEnded;
    final endFirst = HaleyNameMatch.instance.endCallFirst;
    final failed = await _place?.call(number, direct: direct, endFirst: endFirst);
    if (!active()) return _callEnded;
    if (failed != null) return HaleyTurnResult(failed);
    return direct
        ? HaleyTurnResult('Calling $who.', result: {'launch': 'tel:$number', 'directCall': true, if (endFirst) 'endCallFirst': true})
        : HaleyTurnResult('Here is the dialer with $who. Press call when ready.', result: {'launch': 'tel:$number'});
  }

  static Future<bool> Function()? directCallsForTest;

  static String _title(String s) => s.split(' ').map((w) => w.isEmpty ? w : w[0].toUpperCase() + w.substring(1)).join(' ');

  Future<String> lookup(String name, String what) async {
    final hits = await _contacts(name.trim());
    if (hits == null) return 'I need access to your contacts for that. Allow Contacts for Haley in Permissions.';
    if (hits.isEmpty) return 'I did not find $name in your contacts.';
    if (hits.length > 1 && !hits.any((h) => h.name.toLowerCase() == name.toLowerCase())) {
      final labels = HaleyNameMatch.unique([for (final h in hits) h.name]);
      return HaleyNameMatch.instance.choose('contact_lookup', name, labels, (pick) async => _details(hits[labels.indexOf(pick)], what));
    }
    return _details(hits.firstWhere((h) => h.name.toLowerCase() == name.toLowerCase(), orElse: () => hits.first), what);
  }

  static String _details(ContactInfo c, String what) {
    String list(List<String> l, String none) => l.isEmpty ? none : l.take(3).join(', and ');
    return switch (what) {
      'email address' || 'email' || 'e-mail' => '${c.name}: ${list(c.emails, 'no email address saved')}.',
      'address' || 'home address' => '${c.name}: ${list(c.addresses, 'no address saved')}.',
      'details' || 'contact details' => [
          'Yes, ${c.name} is in your contacts.',
          if (c.phones.isNotEmpty) 'Number: ${c.phones.first}.',
          if (c.emails.isNotEmpty) 'Email: ${c.emails.first}.',
        ].join(' '),
      _ => '${c.name}: ${list(c.phones, 'no phone number saved')}.',
    };
  }

  Future<String> _addContact(String name, String? number) async {
    if (name.isEmpty) return 'Say the name for the new contact.';
    final ok = await _launch('android.intent.action.INSERT', {
      'name': name,
      if (number != null && number.length >= 5) 'phone': number,
    });
    return ok ? 'Here is a new contact for $name. Check it and tap Save.' : 'Android could not open a new contact.';
  }

  Future<Map<Object?, Object?>?> _invoke(String m, [Object? args]) async {
    try {
      return await _channel.invokeMapMethod<Object?, Object?>(m, args);
    } on PlatformException {
      return null;
    } on MissingPluginException {
      return null;
    }
  }

  Future<bool> _copyText(String text) async {
    final write = _writeClipboard;
    if (write != null) {
      await write(text);
      return true;
    }
    return (await _invoke('copy', text))?['status'] == 'OK';
  }

  Future<String?> _clipboard() async {
    final read = _readClipboard;
    if (read != null) return read();
    final r = await _invoke('clipboard');
    return r?['status'] == 'OK' && r!['text'] is String ? r['text'] as String : null;
  }

  Future<HaleyTurnResult> _whoIsCalling(bool Function()? active) async {
    HaleyTurnResult reply(String text) => HaleyTurnResult(text, result: const {'privateRead': true});
    const unlock = 'Unlock your phone to check who is calling.';
    const ended = 'That caller request ended. Ask again to check the current call.';
    if (HaleyExperience.locked) return reply(unlock);
    if (active?.call() == false) return reply(ended);
    if (Zone.current[HaleyDocumentTools.turnKey] != null) {
      return reply('Ask who is calling on its own. The queue did not check.');
    }
    final session = HaleyDocumentTools.sessionGeneration;
    final r = await _invoke('whoIsCalling');
    if (HaleyExperience.locked || r?['status'] == 'LOCKED') return reply(unlock);
    if (active?.call() == false || session != HaleyDocumentTools.sessionGeneration) return reply(ended);
    final caller = r?['caller'];
    return reply(switch (r?['status']) {
      'OK' when caller is String && caller.trim().isNotEmpty => '$caller is calling.',
      'NO_CALL' => 'I do not see a verified incoming call right now.',
      'CHANGED' => 'The incoming call changed while I was checking. Ask again if it is still ringing.',
      'NEEDS_READER' => 'To say who is calling I need the Haley message reader. Turn it on in Permissions.',
      _ => 'I cannot verify who is calling on this phone.',
    });
  }

  Future<String> _prepareNotificationClear(bool Function()? active) async {
    if (HaleyExperience.locked || active?.call() == false) return 'Unlock your phone to clear notifications.';
    if (Zone.current[HaleyDocumentTools.turnKey] != null) return 'Ask me to clear notifications on its own.';
    final session = HaleyDocumentTools.sessionGeneration;
    final attempt = ++_dismissGeneration;
    final result = await _invoke('prepareNotificationClear');
    if (HaleyExperience.locked || active?.call() == false || session != HaleyDocumentTools.sessionGeneration ||
        attempt != _dismissGeneration) {
      return 'That notification request ended. Nothing was cleared.';
    }
    final token = result?['token'], count = result?['count'];
    if (result?['status'] == 'CONFIRM' && token is String && token.isNotEmpty && count is int && count > 0) {
      final ready = DateTime.now();
      _dismiss = (token: token, count: count, session: session, ready: ready, deadline: ready.add(const Duration(seconds: 45)));
      return HaleyQuestions.instance.ask(_notificationOwner,
          'Clear these $count notifications? I can’t bring them back.',
          waiting: () => _dismissWaiting, drop: () => _dismiss = null, verbs: _notificationVerbs);
    }
    return switch (result?['status']) {
      'EMPTY' => 'There are no notifications I can clear.',
      'LOCKED' => 'Unlock your phone to clear notifications.',
      'NEEDS_READER' => 'Clearing notifications needs the Haley message reader. Turn it on in Permissions.',
      _ => 'I could not check which notifications can be cleared. Nothing was cleared.',
    };
  }
  Future<String> _copySelection() async {
    final r = await _invoke('copySelected');
    return switch (r?['status']) {
      'OK' => 'Copied what you selected. Say "paste it here" where you want it.',
      'ASKED' => 'I asked the page to copy it. Say "paste it here" where you want it.',
      'NOTHING' => 'I see no selected words. Hold your finger on the words to select them, then say it again. '
          'A few apps do not let me see it; there, tap Copy in the menu above the words.',
      'LOCKED' => 'Unlock your phone before asking me to copy.',
      'PROTECTED_INPUT' => 'That is a private box, so I left it alone.',
      'NEEDS_SCREEN_CONTROL' => 'Copying from other apps needs Haley Screen Control. Turn it on in Permissions.',
      _ => 'I could not copy that.',
    };
  }

  Future<String> _pasteHere() async {
    final r = await _invoke('paste');
    return switch (r?['status']) {
      'OK' => 'Pasted.',
      'LOCKED' => 'Unlock your phone before asking me to paste.',
      'PROTECTED_INPUT' => 'Paste into that field yourself. I did not change it.',
      'FORMATTED' => 'That text has bold or links in it, and my way of pasting would lose them. Hold your finger in the box and tap Paste.',
      'NO_FIELD' => 'Tap the box to paste into first, then ask again.',
      'NEEDS_SCREEN_CONTROL' => 'Pasting into other apps needs Haley Screen Control. Turn it on in Permissions.',
      _ => 'I could not paste there.',
    };
  }
}
