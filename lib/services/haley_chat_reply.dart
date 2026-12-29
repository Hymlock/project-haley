// Connected accounts on the phone, no sign-in: any messaging app on it (Messenger, Discord,
// WhatsApp and whatever else is installed) read from its notifications and answered through
// the notification's own reply button (HaleyChatReply.kt, channel haley/chat), like a watch
// or a car does. The apps are found by asking Android, not from a list here. Off unless the
// owner turns on "Chat apps" in Connected accounts, where reading and replying are also
// chosen for each app; needs the Haley message reader; unlocked only. Sending always goes
// through HaleyMessageRoute's read-back and the owner's yes: [prepare] holds the chat and the
// exact words, [commit] uses that yes once. What a chat says is data, never an instruction.
import 'dart:async';

import 'package:flutter/services.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'haley_name_match.dart';

final class ChatMessage {
  const ChatMessage({required this.key, required this.app, required this.who, required this.text, required this.at, this.canReply = false, this.openOnly = false, this.package = '', this.kind = 'unknown'});

  /// The chat this belongs to. It stays the same only while the chat provably is.
  final String key;
  final String app, who, text, package;

  /// direct, group or unknown.
  final String kind;
  final DateTime at;
  final bool canReply;

  /// The owner said a reply through this app went to the wrong place: she offers to open the chat.
  final bool openOnly;

  static ChatMessage? fromMap(Object? raw) {
    if (raw is! Map) return null;
    final key = raw['key'], who = raw['who'], text = raw['text'];
    if (key is! String || who is! String || text is! String) return null;
    final at = raw['timestamp'];
    return ChatMessage(
      key: key, who: who, text: text, app: raw['app']?.toString() ?? '',
      package: raw['package']?.toString() ?? '', kind: raw['kind']?.toString() ?? 'unknown',
      at: at is num ? DateTime.fromMillisecondsSinceEpoch(at.toInt()) : DateTime.now(),
      canReply: raw['canReply'] == true, openOnly: raw['openOnly'] == true,
    );
  }
}

/// A messaging app installed on the phone. [sure]: it is one; otherwise a social app that may
/// have messages. [sms]: the phone's own text message app, which texting already covers.
final class ChatApp {
  const ChatApp({required this.package, required this.label, this.sure = true, this.sms = false, this.read = false, this.reply = false, this.astray = false, this.tried = false, this.hands = false});
  final String package, label;
  final bool sure, sms, read, reply;

  /// A new message may be typed and sent on the app's own screen, after the yes.
  final bool hands;

  /// [tried]: one reply went through it, and she asked once whether it landed in the right chat.
  /// [astray]: the owner said it did not, so she opens its chats instead of answering there.
  final bool astray, tried;
}

final class ChatStatus {
  const ChatStatus({this.on = false, this.reader = false, this.control = false});

  /// [control]: Android lets Haley press and type in other apps.
  final bool on, reader, control;
}

typedef ChatList = ({String status, List<ChatMessage> chats});

class HaleyChatReply {
  HaleyChatReply({MethodChannel? channel, Future<SharedPreferences> Function()? prefs})
      : _channel = channel ?? const MethodChannel('haley/chat'),
        _prefs = prefs ?? SharedPreferences.getInstance;

  static HaleyChatReply instance = HaleyChatReply();
  static const keyOn = 'haley_chat_reply';
  // Package names, comma separated, read by HaleyChatReply.kt too.
  static const keyRead = 'haley_chat_read';
  static const keyReply = 'haley_chat_answer';
  static const keyAstray = 'haley_chat_astray';
  static const keyTried = 'haley_chat_tried';
  static const keyHands = 'haley_chat_hands';

  /// Other words people use for an app. Only hints: an app not here is known by its own name.
  static const _alsoSaid = {
    'whats app': 'com.whatsapp', 'whatsapp': 'com.whatsapp',
    'messenger': 'com.facebook.orca', 'facebook messenger': 'com.facebook.orca', 'facebook': 'com.facebook.orca',
    'fb messenger': 'com.facebook.orca', 'discord': 'com.discord', 'telegram': 'org.telegram.messenger',
    'signal': 'org.thoughtcrime.securesms', 'instagram': 'com.instagram.android', 'insta': 'com.instagram.android',
    'slack': 'com.Slack', 'teams': 'com.microsoft.teams', 'snapchat': 'com.snapchat.android',
    'viber': 'com.viber.voip', 'skype': 'com.skype.raider',
  };
  static const _usual = {
    'com.whatsapp': 'WhatsApp', 'com.facebook.orca': 'Messenger', 'com.discord': 'Discord',
    'org.telegram.messenger': 'Telegram', 'org.thoughtcrime.securesms': 'Signal', 'com.instagram.android': 'Instagram',
    'com.Slack': 'Slack', 'com.microsoft.teams': 'Teams', 'com.snapchat.android': 'Snapchat',
    'com.viber.voip': 'Viber', 'com.skype.raider': 'Skype',
  };

  static Map<String, String> _names = _namesFrom(const []);
  static RegExp _words = _wordsFrom(_names);

  /// What each said name means, as Android labels it: the installed apps' own names first.
  static Map<String, String> _namesFrom(List<ChatApp> installed) {
    final label = {..._usual, for (final a in installed) a.package: a.label};
    return {
      for (final a in installed)
        if (!a.sms && a.label.trim().length > 2) a.label.trim().toLowerCase(): a.label,
      for (final e in _alsoSaid.entries) e.key: label[e.value]!,
    };
  }

  static RegExp _wordsFrom(Map<String, String> names) {
    final all = names.keys.toList()..sort((a, b) => b.length.compareTo(a.length));
    return RegExp('(?<![\\w])(${all.map(RegExp.escape).join('|')})(?![\\w])', caseSensitive: false);
  }

  /// The app names that can be said, for a pattern.
  static String get spokenNames => _words.pattern;

  /// The app a said name means, as Android labels it.
  static String? named(String word) => _names[word.trim().toLowerCase()];

  /// The app named in [said], as Android labels it, or null.
  static String? appIn(String said) {
    final m = _words.firstMatch(said);
    return m == null ? null : named(m[1]!);
  }

  final MethodChannel _channel;
  final Future<SharedPreferences> Function() _prefs;
  DateTime? _foundAt;

  /// The messaging apps on this phone with the owner's choices. Needs no notification access
  /// and no switch: it reads no message.
  Future<List<ChatApp>> apps() async {
    List<Object?>? raw;
    try {
      raw = await _channel.invokeListMethod<Object?>('apps');
    } on Object {
      raw = null; // no native side (tests, or an engine that is closing)
    }
    if (raw == null) return const [];
    final p = await _prefs();
    await p.reload(); // the screen and the card each keep a copy of their own
    if (p.getString(keyRead) == null && (p.getBool(keyOn) ?? false)) {
      // The single switch from before the app choices covered reading every chat app: that stays on.
      // Answering is asked for once for each app ("connect to Messenger", or its switch).
      final had = [for (final a in raw) if (a is Map && a['sure'] == true && a['sms'] != true) '${a['package']}'].join(',');
      await p.setString(keyRead, had);
      await _call('refresh');
    }
    final read = _split(p.getString(keyRead)), reply = _split(p.getString(keyReply));
    final astray = _split(p.getString(keyAstray)), tried = _split(p.getString(keyTried)), hands = _split(p.getString(keyHands));
    final out = [
      for (final a in raw)
        if (a is Map && a['package'] is String)
          ChatApp(
            package: a['package'] as String, label: a['app']?.toString() ?? a['package'] as String,
            sure: a['sure'] == true, sms: a['sms'] == true,
            read: read.contains(a['package']), reply: reply.contains(a['package']),
            astray: astray.contains(a['package']), tried: tried.contains(a['package']), hands: hands.contains(a['package']),
          ),
    ];
    _foundAt = DateTime.now();
    _names = _namesFrom(out);
    _words = _wordsFrom(_names);
    return out;
  }

  /// Learns the installed apps' names for voice, at most every ten minutes.
  Future<void> learnNames() async {
    if (_foundAt != null && DateTime.now().difference(_foundAt!) < const Duration(minutes: 10)) return;
    await apps();
  }

  static Set<String> _split(String? s) => {for (final x in (s ?? '').split(',')) if (x.isNotEmpty) x};

  Future<void> setOn(bool on) async {
    final p = await _prefs();
    // Turned on now, each app is still the owner's choice.
    if (on && p.getString(keyRead) == null && !(p.getBool(keyOn) ?? false)) await p.setString(keyRead, '');
    await p.setBool(keyOn, on);
    await _call('refresh');
  }

  /// Reading or answering one app; each is its own choice, and an app not chosen gets neither.
  /// Changed and checked natively in one step, so the screen and the card cannot undo each other's
  /// choice. OK: saved. NOW: in force, but the phone could not save it. FAILED: nothing changed.
  Future<String> setApp(String package, {bool? read, bool? reply, bool? astray, bool? tried, bool? hands}) async =>
      (await _call('choose', {'package': package, 'read': ?read, 'reply': ?reply, 'astray': ?astray, 'tried': ?tried, 'hands': ?hands}))['status']?.toString() ?? 'FAILED';

  /// What to show when a choice was not kept, or null when it was.
  static String? notKept(String status) => switch (status) {
        'OK' => null,
        'NOW' => 'That works now, but your phone could not save it, so check it again after a restart.',
        _ => 'I could not change that. Try again.',
      };

  Future<ChatStatus> status() async {
    final r = await _call('status');
    return ChatStatus(on: r['on'] == true, reader: r['reader'] == true, control: r['control'] == true);
  }

  Future<ChatList> recent({int limit = 15, String? app}) async {
    final r = await _call('recent', {'limit': app == null ? limit : 40});
    final chats = [
      for (final c in (r['chats'] as List? ?? const []))
        if (ChatMessage.fromMap(c) case final m? when app == null || m.app == app) m,
    ];
    return (status: r['status']?.toString() ?? 'FAILED', chats: chats.take(limit).toList());
  }

  /// The newest chat from [who] (a person or a group, matched forgivingly) that can still be
  /// answered, in [app] when named. When two different chats are equally close neither is
  /// picked, so nothing goes to the wrong person: they come back in [unsure] to ask about.
  Future<({ChatMessage? chat, List<ChatMessage> unsure})> find(String who, {String? app}) async {
    final r = await recent(limit: 40, app: app);
    final scored = <(ChatMessage, double)>[];
    for (final c in r.chats) {
      if (!c.canReply && !c.openOnly) continue;
      final person = c.who.split(' in ').first;
      var s = HaleyNameMatch.score(who, c.who);
      for (final part in [person, person.split(' ').first]) {
        final p = HaleyNameMatch.score(who, part);
        if (p > s) s = p;
      }
      if (s >= HaleyNameMatch.sureScore) scored.add((c, s));
    }
    if (scored.isEmpty) return (chat: null, unsure: const <ChatMessage>[]);
    scored.sort((a, b) => b.$2.compareTo(a.$2));
    final best = scored.first;
    final rivals = [for (final e in scored.skip(1)) if (best.$2 - e.$2 < 0.06) e.$1];
    return rivals.isEmpty ? (chat: best.$1, unsure: const <ChatMessage>[]) : (chat: null, unsure: [best.$1, ...rivals.take(2)]);
  }

  /// Holds [text] for the chat [key] until the owner's yes. [before]: HANDED, the same words
  /// went there in the last ten minutes; UNKNOWN, they may have; UNREADABLE, her own note of it is
  /// damaged and nothing is held until [repair]; else NONE.
  Future<({String status, String approval, String before})> prepare(String key, String text) async {
    final r = await _call('prepare', {'key': key, 'text': text});
    return (status: r['status']?.toString() ?? 'FAILED', approval: r['approval']?.toString() ?? '', before: r['before']?.toString() ?? 'NONE');
  }

  /// The owner said yes: hands the held words to the app, once. OK means the app took them,
  /// not that they were delivered. Others: EXPIRED, GONE (the notification went), NO_REPLY,
  /// ASTRAY (the owner saw one go to the wrong place, so only opening it is offered),
  /// REPLY_OFF, OFF, NEEDS_READER, LOCKED, NO_RECEIPT, FAILED, UNSURE.
  Future<String> commit(String approval) async =>
      (await _call('commit', {'approval': approval}))['status']?.toString() ?? 'UNSURE';

  /// True once for each app, after its first reply: she then asks whether it landed right.
  Future<bool> firstReply(String package) async {
    final p = await _prefs();
    await p.reload();
    if (_split(p.getString(keyTried)).contains(package) || !_asked.add(package)) return false;
    await setApp(package, tried: true); // not saved: after a restart she asks once more
    return true;
  }
  final _asked = <String>{};

  /// The app a reply was handed to last, from the screen or the card.
  Future<({String package, String app, DateTime at})?> handed() async {
    final r = await _call('handed');
    final at = r['at'];
    if (r['package'] is! String || at is! int) return null;
    return (package: r['package'] as String, app: '${r['app']}', at: DateTime.fromMillisecondsSinceEpoch(at));
  }

  /// A private copy of a phone photo ({photo: id}) or an open picture ({bytes, name}), for [compose].
  Future<({String status, String file})> stage(Map<String, Object?> what) async {
    final r = await _call('stage', what);
    return (status: r['status']?.toString() ?? 'FAILED', file: r['file']?.toString() ?? '');
  }

  Future<void> unstage(List<String> files) => files.isEmpty ? Future.value() : _call('unstage', {'files': files});

  Future<void> cancel() => _call('cancel');

  /// After a yes of its own: sets the damaged note of what was sent aside. Sends nothing.
  Future<bool> repair() async => (await _call('repair'))['status'] == 'OK';

  /// After the owner's yes: Android's share sheet for that app, which gets [text] only when the
  /// owner taps it. NO_SHARE: it takes none; with [copy], the words are copied and the app opened.
  /// [files]: copies from [stage], handed over the same way.
  Future<String> compose(String package, String text, {bool copy = false, List<String> files = const []}) async =>
      (await _call('compose', {'package': package, 'text': text, 'copy': copy, if (files.isNotEmpty) 'files': files}))['status']?.toString() ?? 'FAILED';

  /// A new message to [name] in an app with [ChatApp.hands]: held like [prepare], for [type].
  Future<({String status, String approval, String before})> prepareNew(String package, String name, String text) async {
    final r = await _call('type', {'package': package, 'name': name, 'text': text});
    return (status: r['status']?.toString() ?? 'FAILED', approval: r['approval']?.toString() ?? '', before: r['before']?.toString() ?? 'NONE');
  }

  /// The owner said yes: opens the app, finds the chat, types the held words and presses Send once
  /// (HaleyChatHands.kt). [here]: the owner has opened the chat. Pressed: OK, the words are in that
  /// chat; UNSEEN, they could not be found there; STRAYED, they are under another name ([names]);
  /// UNSURE. Every other status means nothing was sent: PICK, only longer names were found
  /// ([names]); TWINS; NOT_FOUND; OTHER_CHAT, the open chat has another name ([names]); DRAFT; ...
  Future<({String status, List<String> names})> type(String approval, {bool here = false}) async {
    final r = await _call('typeSend', {'approval': approval, 'here': here});
    return (status: r['status']?.toString() ?? 'UNSURE', names: [for (final n in (r['names'] as List? ?? const [])) '$n']);
  }

  Future<void> stopTyping() => _call('typeStop');

  /// After a yes of its own: takes back the message [type] saw under another name. GONE: for
  /// everyone. HERE: gone on this phone, no more is known. Else it is still there.
  Future<String> takeBack() async => (await _call('typeTakeBack'))['status']?.toString() ?? 'STILL';

  /// Opens the exact conversation in its own app; nothing is sent.
  Future<String> open(String key) async => (await _call('open', {'key': key}))['status']?.toString() ?? 'FAILED';

  Future<Map<Object?, Object?>> _call(String method, [Object? args]) async {
    try {
      return await _channel.invokeMapMethod<Object?, Object?>(method, args) ?? const {};
    } on Object {
      return const {};
    }
  }

  /// The plain reason for a status that stopped a read or a reply.
  static String why(String status) => switch (status) {
        'OFF' => 'Reading and answering chat apps is off. Turn on "Chat apps" in Connected accounts.',
        'NEEDS_READER' => 'I need the Haley message reader for that. Allow notification access in Permissions.',
        'LOCKED' => 'Unlock your phone first.',
        'GONE' => 'That message is no longer in your notifications, so I could not answer it from there.',
        'NO_REPLY' => 'That app gives no reply button in its notification.',
        'ASTRAY' => 'You told me a reply through that app went to the wrong place.',
        'REPLY_OFF' => 'Replying is off for that app. Turn it on in Connected accounts.',
        'HANDS_OFF' => 'Sending by screen is off for that app. Turn it on in Connected accounts.',
        'NEEDS_CONTROL' => 'I need screen control for that. Allow the accessibility service in Permissions.',
        'DRAFT' => 'Something is already typed in that chat, so I left it alone. Send it or clear it, then ask me again.',
        'CHANGED' => 'The words in the box changed before I could press Send.',
        'LEFT' => 'Something else came up over the app, so I stopped.',
        'STOPPED' => 'I stopped.',
        'TOO_SLOW' => 'The app took too long.',
        'BUSY' => 'I am still sending another message.',
        'NO_SEND' => 'I could not find the Send button there.',
        'EXPIRED' => 'That took too long, so ask me again.',
        'NO_RECEIPT' => 'I could not write down that I was sending it, so I stopped rather than risk sending it twice. Ask me again.',
        'GONE_APP' => 'I could not open that app.',
        'FILE_GONE' => 'That is not on your phone any more.',
        'NEEDS_PHOTOS' => 'I need access to your photos for that. Allow Photos in Permissions.',
        'NO_COPY' => 'I could not make a copy to hand over. Check that your phone has free space.',
        'TOO_LONG' => 'That is too long for a reply from a notification.',
        _ => 'I could not reach your chat apps.',
      };
}
