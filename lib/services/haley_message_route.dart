// A text message to a person, done the way phone assistants do it.
//
// "Send Alary a text", "text Sam that I am running late", "reply to that saying on my way".
// 1. The person: looked up in the contacts. A name that finds no one is matched to the close
//    names and asked about ("Did you mean Alary?"); the pick is remembered for next time.
// 2. The words: the owner's own, word for word. Nothing is written for them. With no words
//    yet she asks "What should it say?" and the next thing said is the message.
// 3. The read-back: "To Alary: "On my way." Send it?". The owner can say "change it to …",
//    "add …", "cancel", or yes. Only yes sends (SMS grant), or opens it in Messages when
//    sending is not possible here (WhatsApp, no grant).
// Each step waits 90 seconds for the owner's answer, on the screen and on the card alike.
// Chat apps ("reply to Sam on Discord saying ...", "reply to that" after Haley read a WhatsApp
// message): when that person's message is still in the notifications with a reply button and
// the owner turned on "Chat apps", the yes answers through that button
// (HaleyChatReply); the read-back names the app. A new message there is typed and sent on the
// app's own screen where the owner turned that on, else handed to the app for the owner to send.
import 'dart:async';

import 'haley_email_route.dart';
import 'haley_owner_check.dart';
import 'haley_chat_reply.dart';
import 'haley_default_services.dart';
import 'haley_document_tools.dart';
import 'haley_experience.dart';
import 'haley_message_attachment.dart';
import 'haley_name_match.dart';
import 'system_control_service.dart';
import 'haley_undo.dart';
import 'haley_questions.dart';

/// [loose]: said as "text" and the words, with nothing marking where the name ends.
/// [app]: a chat app named for it ("on Discord"), as Android labels it.
typedef MessageAsk = ({String name, String body, bool whatsapp, bool loose, String? app});
/// One message read out to the owner.
typedef ReadMessage = ({String from, String words, ChatMessage? chat});

typedef MessageAnswer = ({String spoken, Uri? launch});

enum _Step { pick, chat, number, app, person, body, confirm }

final class _Pending {
  _Pending(this.step, {required this.heard, this.options = const [], this.who, this.phone = '', this.body = '', this.whatsapp = false, this.phones = const [],
      this.chat, this.chats = const [], this.approval = '', this.into, this.copy = false, this.repair = false, this.openOnly = false, this.landed = false, this.attached, this.apps = const [],
      this.typed = false, this.here = false, this.strayed = false, this.learn = ''})
      : until = HaleyMessageRoute._now().add(const Duration(seconds: 90)),
        session = HaleyDocumentTools.sessionGeneration,
        attempt = '${HaleyMessageRoute._now().microsecondsSinceEpoch}-${_count++}';
  static int _count = 0;

  /// The card's session this was read back in, and this one read-back.
  final int session;
  final String attempt;
  final _Step step;
  final String heard;
  final List<String> options;
  final String? who;
  final String phone;
  final String body;
  final bool whatsapp;
  /// For [_Step.number]: the numbers to choose between, in the order offered.
  final List<String> phones;
  /// The chat-app notification this answers, when it goes through its reply button.
  final ChatMessage? chat;
  /// For [_Step.chat]: the chats to choose between.
  final List<ChatMessage> chats;
  /// The approval held for these words in that chat (HaleyChatReply.prepare).
  final String approval;
  /// The app this new message is handed to for the owner to send there.
  final ChatApp? into;
  /// The yes lets her type it there and press Send ([ChatApp.hands]). [here]: in the chat the
  /// owner has opened. [strayed]: the yes is to taking back what went to another chat.
  final bool typed, here, strayed;
  /// The name asked for, when the chat turned out to have a longer one: kept on the yes.
  final String learn;
  /// The yes is to copying the words, for an app that takes none from others.
  final bool copy;
  /// The yes is to starting a new note of what was sent, and to nothing else.
  final bool repair;
  /// The yes is to opening the chat, for an app whose replies went astray.
  final bool openOnly;
  /// She asked whether the app's first reply arrived in the right chat.
  final bool landed;
  /// The pictures or file that go with a new message.
  final Attached? attached;
  /// For [_Step.app]: the apps to choose between.
  final List<ChatApp> apps;
  final DateTime until;
}

final class HaleyMessageRoute {
  const HaleyMessageRoute._();

  static const _lead =
      r"(?:(?:no|nope|actually|sorry|wait),? |i (?:said|meant|mean|asked you to|told you to) |(?:hey |ok |okay )?haley,? |(?:hey |ok |okay )?(?:can|could|would|will) you |please |i (?:want|need|would like|'d like) (?:you )?to |go ahead and )*";
  static const _kind = r'(?:quick |short )?(text|sms|message|whatsapp|whats app)(?: message)?';
  static const _says =
      r"(?:saying|that says|which says|and say|to say|and tell (?:him|her|them)|telling (?:him|her|them)|that|:|,)";

  static final _to = RegExp('^$_lead(?:send|write|shoot|draft|compose) (?:a |an )?$_kind to (.+?)(?: $_says(?: that)? (.+))?\$',
      caseSensitive: false);
  // "send Alary a text", and heard without the "a": "send Alary text".
  static final _person = RegExp('^$_lead(?:send|write|shoot|drop) (.+?) (?:a |an )?$_kind(?: $_says(?: that)? (.+))?\$',
      caseSensitive: false);
  static final _verb = RegExp('^$_lead(text|message|whatsapp) (.+?)(?: $_says(?: that)? (.+))?\$', caseSensitive: false);
  static final _reply = RegExp(
      '^$_lead(?:reply|respond|answer|text (?:her|him|them) back|write back)(?: to (?:that|it|this|her|him|them|the last (?:one|text|message)))?(?: $_says(?: that)? (.+))?\$',
      caseSensitive: false);
  static final _notAPerson = RegExp(
      r"^(?:me|us|you|it|that|this|them|a|an|the|my|your|his|her|their|another|new|my (?:messages?|texts?|inbox)|messages?|texts?|inbox|from .*|back|to speech|size|file|files|.* (?:to|into) speech)$",
      caseSensitive: false);

  /// Said as "message", not "text": it goes by the owner's default message app, when one is chosen.
  static bool _plainMessage(String said) {
    final t = said.trim();
    if (wantsReply(t) || _forward.hasMatch(t)) return false;
    final kind = _to.firstMatch(t)?[1] ?? _person.firstMatch(t)?[2] ?? _verb.firstMatch(t)?[1];
    return kind?.toLowerCase() == 'message';
  }

  static String _clean(String s) => s.trim().replaceAll(RegExp(r'^[\s"“]+|[\s"”.!]+$'), '');

  /// What was read out last, for "reply to that" and "forward that to Sam": who, their words, and the
  /// chat when it was one. Always replaced as a whole, so a text never keeps the chat read before it.
  /// More than one when texts and chats were read together: then she asks which.
  static List<ReadMessage> get lastRead =>
      _lastReadAt != null && _now().difference(_lastReadAt!) < const Duration(minutes: 10) ? _lastRead : const [];
  static set lastRead(List<ReadMessage> read) {
    _lastRead = read;
    _lastReadAt = _now();
  }
  static List<ReadMessage> _lastRead = const [];
  static DateTime? _lastReadAt;

  /// " on Discord" after a name.
  static RegExp get _onApp => RegExp(' (?:on|in|over|via|through|using) (?:the )?${HaleyChatReply.spokenNames}(?: app)?\$', caseSensitive: false);
  static final _forward = RegExp(
      '^$_lead(?:forward|send|pass) (?:that|it|this|the last (?:one|text|message)|that (?:text|message))(?: on)? to (.+?)\$',
      caseSensitive: false);

  /// Reads a request to text someone, or null when [said] is not one. With no connecting word
  /// ("text Sam I'm late") the name and the words are still joined in [name]; [answer] splits
  /// them against the contacts.
  static MessageAsk? read(String said) {
    // Spoken punctuation ("Text Charlie, comma, I'm on my way, period") and a colon or comma
    // right after the name ("Text Morgan: the spare key is with me") (role-play, Dec 9).
    final t = said
        .trim()
        .replaceAll(RegExp(r',?\s+(?:comma)\b,?', caseSensitive: false), ',')
        .replaceAll(RegExp(r',?\s+(?:period|full stop)\b', caseSensitive: false), '.')
        .replaceAll(RegExp(r',?\s+question mark\b', caseSensitive: false), '?')
        .replaceAll(RegExp(r',?\s+exclamation (?:point|mark)\b', caseSensitive: false), '!')
        .replaceAll(RegExp(r',{2,}'), ',')
        .replaceFirstMapped(RegExp(r"^(.*?\b(?:text|message|whatsapp) [\w']+(?: [\w']+){0,2})([:,]) ", caseSensitive: false), (m) => '${m[1]} ${m[2]} ')
        .replaceAll(RegExp(r'\s+'), ' ')
        .replaceAll(RegExp(r'[.!?]+$'), '');
    if (t.isEmpty || t.length > 500) return null;
    String name, body = '', kind;
    var loose = false;
    var m = _forward.firstMatch(t);
    if (m != null) {
      final one = lastRead.firstOrNull;
      if (one == null || one.from.isEmpty || one.words.isEmpty) return null;
      final to = _clean(m[1]!);
      if (to.isEmpty || _notAPerson.hasMatch(to)) return null;
      return (name: to, body: 'From ${one.from}: ${one.words}', whatsapp: false, loose: false, app: null);
    }
    m = _reply.firstMatch(t);
    if (m != null) {
      final one = lastRead.firstOrNull;
      if (one == null || one.from.isEmpty) return null;
      return (name: one.from, body: _clean(m[1] ?? ''), whatsapp: false, loose: false, app: one.chat?.app);
    }
    // "Reply to Sam on Discord saying ...": a person named, in a chat app.
    m = _replyTo.firstMatch(t);
    if (m != null) {
      var name = _clean(m[1]!);
      final app = _onApp.firstMatch(name);
      if (app != null) name = name.substring(0, app.start);
      // "reply to that notification / the last WhatsApp": the chat read out last.
      if (RegExp(r'^(?:that|this|the|my|it|last)\b', caseSensitive: false).hasMatch(name)) {
        final chat = [for (final one in lastRead) ?one.chat].firstOrNull;
        if (chat == null) return null;
        return (name: chat.who, body: _clean(m[2] ?? ''), whatsapp: false, loose: false, app: chat.app);
      }
      if (name.isEmpty || _notAPerson.hasMatch(name)) return null;
      return (name: name, body: _clean(m[2] ?? ''), whatsapp: false, loose: false, app: app == null ? null : HaleyChatReply.named(app[1]!));
    }
    if ((m = _to.firstMatch(t)) != null) {
      kind = m![1]!; name = m[2]!; body = m[3] ?? '';
    } else if ((m = _person.firstMatch(t)) != null) {
      name = m![1]!; kind = m[2]!; body = m[3] ?? '';
    } else if ((m = _verb.firstMatch(t)) != null) {
      kind = m![1]!; name = m[2]!; body = m[3] ?? '';
      loose = body.isEmpty;
    } else {
      return null;
    }
    name = _clean(name).replaceFirst(RegExp(r' back$', caseSensitive: false), '');
    String? app;
    if (_onApp.firstMatch(name) case final a?) {
      app = HaleyChatReply.named(a[1]!);
      name = name.substring(0, a.start).replaceFirst(RegExp(r' back$', caseSensitive: false), '');
    }
    // Started over in mid-sentence ("send Chris send a text"): the second start is not a word of
    // the message.
    name = name.replaceFirst(RegExp(r' (?:send|text|message|write)$', caseSensitive: false), '');
    if (name.isEmpty || _notAPerson.hasMatch(name) || name.split(' ').length > 12) return null;
    final whatsapp = kind.toLowerCase().startsWith('whats') || app == 'WhatsApp';
    return (name: name, body: _clean(body), whatsapp: whatsapp, loose: loose && app == null, app: app ?? (whatsapp ? 'WhatsApp' : null));
  }

  static final _sentenceAfter = RegExp(
      r"^([\w'-]+(?: [\w'-]+)?) ((?:i|i'?m|i'?ll|i'?ve|i'?d|we|we'?re|we'?ll|can you|could you|will you|are you|do you|did you|you are|you'?re|on my way|happy birthday|thank you|thanks) .+|on my way|happy birthday|thank you|thanks)$",
      caseSensitive: false);

  static String _sentence(String s) => s.isEmpty ? s : s[0].toUpperCase() + s.substring(1);

  static List<ContactHit> _best(List<ContactHit> hits, String name) {
    final n = name.toLowerCase();
    final exact = [for (final h in hits) if (h.name.toLowerCase() == n) h];
    if (exact.isNotEmpty) return exact;
    final first = [for (final h in hits) if (h.name.toLowerCase().split(' ').first == n) h];
    return first.isNotEmpty ? first : hits;
  }

  /// Injected in tests.
  static Future<List<ContactHit>> Function(String name)? findForTest;
  static Future<List<String>> Function()? namesForTest;
  static Future<bool> Function(String to, String body)? sendForTest;
  static DateTime Function()? clockForTest;
  static DateTime _now() => (clockForTest ?? DateTime.now)();

  static _Pending? _asked;
  static Timer? _late;
  static _Pending? get _pending => _asked;
  static set _pending(_Pending? p) {
    _late?.cancel();
    _late = null;
    _asked = p;
    if (p != null) _asking('', free: p.step != _Step.confirm || p.landed);
    // No answer in time: the copies made for it go, also when nothing more is ever said.
    if (p?.attached != null) {
      _late = Timer(p!.until.difference(_now()), () {
        if (!identical(_asked, p)) return;
        _asked = null;
        _drop(p);
      });
    }
  }

  /// [words] end in the question now waiting. [always]: what "don't ask again" would allow.
  static String _asking(String words, {String? always, bool free = false}) {
    final p = _asked;
    return HaleyQuestions.instance.ask('texting', words,
        waiting: () => waiting && identical(_asked, p), drop: clear, verbs: _verbs, free: free, always: always);
  }

  /// A question about a text is waiting for the owner's answer.
  static bool get waiting => _pending != null && _now().isBefore(_pending!.until);

  static bool wantsReply(String said) => _reply.hasMatch(said.trim());

  /// What a message or an email still lacks, when that is all there is to say; null otherwise.
  static String? missing(String said) {
    if (wantsReply(said) && read(said) == null) {
      return "I haven't read you a message to reply to yet. Say read my messages, or reply to and the person's name.";
    }
    if (RegExp(r'\bforward\b', caseSensitive: false).hasMatch(said) && _forward.hasMatch(said.trim()) && read(said) == null) {
      return "I haven't read you a message to forward yet. Say read my messages first.";
    }
    final email = HaleyEmailRoute.read(said);
    return email != null && email.address == null ? HaleyEmailRoute.answer(said)!.spoken : null;
  }

  static final _replyTo = RegExp(
      '^$_lead(?:reply|respond|answer|write back) to (.+?)(?: $_says(?: that)? (.+))?\$',
      caseSensitive: false);

  /// The card closed or a new request began.
  static void clear() {
    if (_pending case final p?) _drop(p);
    _pending = null;
  }

  static void _drop(_Pending p) {
    if (p.approval.isNotEmpty) unawaited(_chats.cancel());
    if (p.attached case final a?) unawaited(_chats.unstage(a.files));
  }

  /// "That went to the wrong chat", at any time after a reply: the only words that count as saying so.
  static final _report = RegExp(
      r"^(?:(?:hey |ok |okay )?haley,? |no,? |sorry,? |actually,? )*(?:(?:that|it|this|(?:the|my|your|that|this) (?:last )?(?:[\w']+ ){0,2}(?:reply|message|one|answer))(?: (?:just|actually|has|was|got))* (?:went|gone|go|landed|ended up|sent|came|posted)|(?:you|haley) (?:just |actually )?(?:sent|replied|answered|posted|put)(?: (?:that|it|my (?:reply|message|answer)))?) (?:out )?(?:to|in|into|from|on) (?:the |a )?wrong (?:chat|person|place|account|conversation|group|channel|server|one)(?: .{1,40})?$",
      caseSensitive: false);
  static final _notThere = RegExp(
      r"^(?:no|nope|no it (?:did not|didn'?t|went .+)|it (?:did not|didn'?t)|(?:no )?(?:it was )?(?:the )?wrong (?:chat|person|place|account|conversation|group|one))$");

  static String _bare(String said) => said.trim().replaceAll(RegExp(r'[.!?]+$'), '');

  /// Sending a picture or file, and saying a reply went astray: asked for outright, whatever came before.
  static bool wantsMore(String said) => HaleyMessageAttachment.read(said) != null || _report.hasMatch(_bare(said));

  /// Any request to this route that needs no question of hers first.
  static bool wants(String said) => read(said) != null || wantsReply(said) || wantsMore(said);

  /// When she last sent a text here, so "that went to the wrong person" is not laid on a chat app.
  static DateTime? _textedAt;

  static Future<MessageAnswer> _astray(String package, String app) async => (
        spoken: switch (await _chats.setApp(package, astray: true)) {
          'OK' => 'Thanks for telling me. From now on I open $app chats for you instead of replying there. You can change that in Connected accounts.',
          'NOW' => "Thanks for telling me. I'll open $app chats for you instead of replying there, but your phone could not save that. After a restart, turn off replies for $app in Connected accounts.",
          _ => 'I could not change that, so I would still reply in $app. Turn off "Reply after my yes" for it in Connected accounts.',
        },
        launch: null
      );

  static Future<MessageAnswer?> _reported(String said) async {
    if (!_report.hasMatch(_bare(said))) return null;
    if (HaleyChatReply.appIn(said) case final named?) {
      final app = (await _chats.apps()).where((a) => a.label == named && !a.sms).firstOrNull;
      if (app != null) return _astray(app.package, app.label);
    }
    final last = await _chats.handed();
    if (last == null || (_textedAt?.isAfter(last.at) ?? false)) return null;
    return _astray(last.package, last.app);
  }

  /// "Send this photo to Sam on Messenger": copied now, read back, and handed over on the yes.
  static Future<MessageAnswer?> _withFiles(AttachmentAsk ask) async {
    if (Zone.current[HaleyDocumentTools.turnKey] != null) {
      return (spoken: 'Ask me to send that on its own. Nothing was sent.', launch: null);
    }
    if (HaleyExperience.locked) return (spoken: 'Nothing was sent. Unlock your phone and ask me again.', launch: null);
    final apps = await _chats.apps();
    var who = ask.name.split(' ').map(_sentence).join(' ');
    List<ChatApp> into;
    if (ask.app != null) {
      into = [for (final a in apps) if (a.label == ask.app) a];
      if (into.isEmpty) return (spoken: "I don't see ${ask.app} on this phone. Nothing was sent.", launch: null);
      if (!into.first.sms) {
        final s = (await _chats.status()).on;
        if (!s || !into.first.reply) return (spoken: 'Nothing was sent. ${HaleyChatReply.why(s ? 'REPLY_OFF' : 'OFF')}', launch: null);
      }
    } else {
      // No app named: only someone she knows, so "share that file with the printer" stays with Files.
      final known = _best(await _find(ask.name), ask.name);
      final sure = known.isNotEmpty ? known.first.name : (await _close(ask.name)).sure;
      if (sure == null && !ask.texted) return null;
      who = sure ?? who;
      final on = (await _chats.status()).on;
      into = [for (final a in apps) if (a.sms || (!ask.texted && on && a.reply)) a];
      if (into.isEmpty) return (spoken: 'Which app should it go through? Turn one on in Connected accounts. Nothing was sent.', launch: null);
    }
    final attached = await HaleyMessageAttachment.instance.gather(ask.what);
    if (attached.files.isEmpty) return (spoken: attached.say, launch: null);
    if (into.length == 1) return _readyInto(into.single, who, ask.body, attached);
    // The app picked for this person before (owner, Dec 12: every choice is remembered).
    final usual = await HaleyNameMatch.instance.taught('chat_app', who);
    final known = [for (final a in into) if (a.label == usual) a];
    if (known.length == 1) return _readyInto(known.single, who, ask.body, attached);
    _pending = _Pending(_Step.app, heard: who, who: who, body: ask.body, apps: into, attached: attached);
    final names = [for (final a in into) a.label];
    return (spoken: 'In which app: ${names.take(names.length - 1).join(', ')} or ${names.last}?', launch: null);
  }

  /// What the waiting question offers, for the card and the screen to show as buttons.
  static List<String> get choices {
    final p = _pending;
    if (p == null || !DateTime.now().isBefore(p.until)) return const [];
    return switch (p.step) {
      _Step.chat => [for (final c in p.chats) _whereIs(c)],
      _Step.app => [for (final a in p.apps) a.label],
      _Step.person || _Step.pick => p.options,
      _Step.number => [for (final n in p.phones) 'The one ending ${_ending(n)}'],
      _ => const [],
    };
  }

  /// Injected in tests.
  static HaleyChatReply? chatForTest;
  static HaleyChatReply get _chats => chatForTest ?? HaleyChatReply.instance;

  static Future<List<ContactHit>> _find(String n) =>
      (findForTest ?? (String n) => SystemControlService.instance.searchContacts(n, limit: 8))(n);

  /// The contact [heard] means, or the close ones to ask about. A remembered pick wins; whole
  /// names and first names both count ("ailery" is close to "Alary Smith").
  static Future<({String? sure, List<String> options})> _close(String heard) async {
    final names = namesForTest != null ? await namesForTest!() : await SystemControlService.instance.contactNames();
    if (names.isEmpty) return (sure: null, options: const <String>[]);
    final taught = await HaleyNameMatch.instance.resolve('contact', heard, names);
    if (taught.sure != null) return (sure: taught.sure, options: const <String>[]);
    final scored = <String, double>{};
    for (final n in names) {
      var s = HaleyNameMatch.score(heard, n);
      if (!heard.contains(' ')) {
        final f = HaleyNameMatch.score(heard, n.split(' ').first);
        if (f > s) s = f;
      }
      if (s >= HaleyNameMatch.closeScore && s > (scored[n] ?? 0)) scored[n] = s;
    }
    final ranked = scored.entries.toList()..sort((a, b) => b.value.compareTo(a.value));
    if (ranked.isEmpty) return (sure: null, options: const <String>[]);
    final best = ranked.first.value;
    // Sure only with a clear lead; the read-back still names the person before anything is sent.
    if (best >= HaleyNameMatch.sureScore && (ranked.length == 1 || best - ranked[1].value >= 0.06)) {
      return (sure: ranked.first.key, options: const <String>[]);
    }
    // A whole name, first and last, that only one contact is close to ("Kristen Bartlett" for
    // Cristin Bartlett) is that person: the read-back names them before anything is sent, so a
    // "did you mean" in between is one question too many (owner, Dec 11).
    if (heard.trim().contains(' ') && best >= 0.8 && (ranked.length == 1 || best - ranked[1].value >= 0.15)) {
      return (sure: ranked.first.key, options: const <String>[]);
    }
    return (sure: null, options: [for (final e in ranked) if (best - e.value <= 0.15) e.key].take(3).toList());
  }

  /// The reply for a request to text someone, or for the owner's answer to one of her
  /// questions about it. Null when [said] is neither.
  static Future<MessageAnswer?> answer(String said) async {
    final late = _pending, p = waiting ? late : null;
    _pending = null;
    if (p == null && late != null) _drop(late);
    if (p != null) {
      final next = await _continue(p, said);
      if (next != null) return next;
      _drop(p);
    }
    await _chats.learnNames(); // any messaging app on the phone can be named
    if (HaleyMessageAttachment.read(said) case final files?) {
      if (await _withFiles(files) case final reply?) return reply;
    }
    if (await _reported(said) case final reply?) return reply;
    final heard = read(said);
    if (heard == null) return null;
    // Texts and chats were read out together: which one is "that"?
    final could = lastRead, plain = said.trim().replaceAll(RegExp(r'[.!?]+$'), '');
    if (could.length > 1 && (_reply.hasMatch(plain) || _forward.hasMatch(plain))) {
      final names = [for (final one in could) one.chat == null ? 'the text from ${one.from}' : '${one.from} in ${one.chat!.app}'];
      return (spoken: HaleyNameMatch.instance.ask('read_message', 'that', names, (pick) async {
        lastRead = [could[names.indexOf(pick)]];
        return (await answer(said))?.spoken ?? 'Read it to me again, then say what to answer.';
      }, keep: false), launch: null);
    }
    var ask = heard;
    if (ask.app == null && !ask.whatsapp && _plainMessage(said)) {
      final app = await HaleyDefaultServices.instance.chosen(DefaultKind.message);
      // "Message Sam I'm late": the words have to be told from the name first.
      final apart = app != null && ask.loose ? await _apart(ask.name) : null;
      if (app != null && (!ask.loose || apart != null)) {
        ask = (name: apart?.name ?? ask.name, body: apart?.body ?? ask.body, whatsapp: app.name == 'WhatsApp', loose: false, app: app.name);
      }
    }
    var name = ask.name, body = ask.body;
    // A chat app named, or "reply to that" after a chat message: its own reply button when the
    // person's message is still there. Without one, WhatsApp falls back to its composer below;
    // other apps have no number to text, so they are said plainly.
    if (ask.app != null) {
      final last = [for (final one in lastRead) ?one.chat].firstOrNull;
      var chat = last != null && last.who == name && last.app == ask.app ? last : null;
      if (chat == null) {
        final found = await _chats.find(name, app: ask.app);
        if (found.unsure.isNotEmpty) return _whichChat(found.unsure, name, body);
        chat = found.chat;
      }
      if (chat != null) return _readyChat(chat, body);
      if (ask.app != 'WhatsApp' || (await _chats.apps()).any((a) => a.label == ask.app && a.hands)) {
        // No message of theirs to answer, so a new one: the words go into the app, and the owner
        // picks the person and presses Send there. Nothing proves to Haley which chat is open.
        final s = await _chats.recent(limit: 1);
        final into = (await _chats.apps()).where((a) => a.label == ask.app).firstOrNull;
        if (s.status == 'OFF' || s.status == 'LOCKED') return (spoken: HaleyChatReply.why(s.status), launch: null);
        if (into == null) return (spoken: "I don't see ${ask.app} on this phone. Nothing was sent.", launch: null);
        if (!into.hands && (!into.read || !into.reply)) return (spoken: HaleyChatReply.why('REPLY_OFF'), launch: null);
        return _readyNew(into, name.split(' ').map(_sentence).join(' '), body);
      }
    }
    // A number read from the inbox ("reply to that"): no lookup.
    if (RegExp(r'^\+?[\d\s().-]{5,}$').hasMatch(name)) {
      return _ready(name, name.replaceAll(RegExp(r'[^\d+]'), ''), body, ask.whatsapp);
    }
    var hits = await _find(name);
    if (hits.isEmpty && body.isEmpty) {
      if (await _apart(name) case final a?) {
        hits = a.hits;
        name = a.name;
        body = a.body;
      }
    }
    // "text size bigger" is not a message: with no name marked and no contact, it is someone else's request.
    // "Text Sam I am running late" is one all the same: after the name a sentence begins.
    if (hits.isEmpty && ask.loose) {
      final said = _sentenceAfter.firstMatch(name);
      if (said == null) return null;
      name = said[1]!;
      body = said[2]!;
    }
    if (hits.isEmpty) {
      final close = await _close(name);
      if (close.sure != null) return _withPerson(close.sure!, body, ask.whatsapp);
      if (close.options.isNotEmpty) {
        _pending = _Pending(_Step.pick, heard: name, options: close.options, body: body, whatsapp: ask.whatsapp);
        return (spoken: "I couldn't find $name. ${HaleyNameMatch.question(close.options)}", launch: null);
      }
      return (
        spoken: "I couldn't find $name in your contacts, so nothing was written. "
            'If the name is right, check that I am allowed to read your contacts.',
        launch: null
      );
    }
    return _choose(hits, name, body, ask.whatsapp);
  }

  /// "Sam I'm running late": the longest start of the words that is a contact is the person.
  static Future<({List<ContactHit> hits, String name, String body})?> _apart(String said) async {
    final words = said.split(' ');
    for (var n = words.length < 3 ? words.length : 3; n >= 1; n--) {
      final name = words.take(n).join(' '), found = await _find(name);
      if (found.isNotEmpty) return (hits: found, name: name, body: _clean(words.skip(n).join(' ')));
    }
    return null;
  }

  static Future<MessageAnswer> _withPerson(String name, String body, bool whatsapp) async {
    final hits = await _find(name);
    if (hits.isEmpty) return (spoken: "I couldn't find $name in your contacts, so nothing was written.", launch: null);
    return _choose(hits, name, body, whatsapp);
  }

  static Future<MessageAnswer> _choose(List<ContactHit> hits, String name, String body, bool whatsapp) async {
    hits = _best(hits, name);
    final names = {for (final h in hits) h.name}.toList();
    if (names.length > 1) {
      final shown = names.take(3).toList();
      _pending = _Pending(_Step.pick, heard: name, options: shown, body: body, whatsapp: whatsapp);
      return (spoken: HaleyNameMatch.question(shown), launch: null);
    }
    final who = hits.first;
    // Dot, Dec 8: two people with one name, or one person with two numbers, is asked about,
    // never settled by taking the first row.
    final phones = <String>[];
    for (final h in hits) {
      final n = (h.phone ?? '').replaceAll(RegExp(r'[^\d+]'), '');
      if (n.isNotEmpty && !phones.any((p) => _sameNumber(p, n))) phones.add(n);
    }
    if (phones.isEmpty) return (spoken: '${who.name} has no phone number in your contacts. Nothing was written.', launch: null);
    if (phones.length > 1) {
      final shown = phones.take(3).toList();
      final usual = await HaleyNameMatch.instance.taught('text_number', who.name);
      final known = [for (final p in phones) if (_ending(p) == usual) p];
      if (known.length == 1) return _ready(who.name, known.single, body, whatsapp);
      _pending = _Pending(_Step.number, heard: who.name, who: who.name, body: body, whatsapp: whatsapp, phones: shown);
      final ends = [for (final p in shown) _ending(p)];
      final list = ends.length == 2 ? '${ends[0]} or ${ends[1]}' : '${ends.take(ends.length - 1).join(', ')}, or ${ends.last}';
      return (spoken: '${who.name} has ${shown.length} numbers. The one ending $list?', launch: null);
    }
    return _ready(who.name, phones.single, body, whatsapp);
  }

  /// The same number written with or without a country code.
  static bool _sameNumber(String a, String b) {
    final x = a.replaceAll('+', ''), y = b.replaceAll('+', '');
    final n = x.length < y.length ? x.length : y.length;
    return n >= 7 && x.substring(x.length - n) == y.substring(y.length - n);
  }

  static String _ending(String phone) {
    final d = phone.replaceAll('+', '');
    return (d.length > 4 ? d.substring(d.length - 4) : d).split('').join(' ');
  }

  static String _whereIs(ChatMessage c) => '${c.who} in ${c.app}';

  static MessageAnswer _whichChat(List<ChatMessage> chats, String heard, String body) {
    _pending = _Pending(_Step.chat, heard: heard, chats: chats, body: body);
    final names = [for (final c in chats) _whereIs(c)];
    return (spoken: 'Which one: ${names.take(names.length - 1).join(', ')} or ${names.last}?', launch: null);
  }

  /// The read-back of a chat reply. The chat and these exact words are held natively until the
  /// yes, which uses that up once, whether the screen or the card hears it.
  static Future<MessageAnswer> _readyChat(ChatMessage chat, String body, {bool again = false}) async {
    if (body.isEmpty) {
      _pending = _Pending(_Step.body, heard: chat.who, who: chat.who, chat: chat);
      return (spoken: 'What should the reply to ${chat.who} in ${chat.app} say?', launch: null);
    }
    body = _sentence(body);
    final held = await _chats.prepare(chat.key, body);
    if (held.status == 'GONE' && !again) {
      // The chat moved on since it was read out: the same person's newest one, read back by name.
      final now = await _chats.find(chat.who, app: chat.app);
      if (now.unsure.isNotEmpty) return _whichChat(now.unsure, chat.who, body);
      if (now.chat != null) return _readyChat(now.chat!, body, again: true);
    }
    if (held.status == 'ASTRAY') {
      _pending = _Pending(_Step.confirm, heard: chat.who, who: chat.who, body: body, chat: chat, openOnly: true);
      return (spoken: "You told me a reply in ${chat.app} went to the wrong place. Shall I open ${chat.who}'s chat for you to answer there?", launch: null);
    }
    if (held.status != 'OK') return (spoken: 'Nothing was sent. ${HaleyChatReply.why(held.status)}', launch: null);
    if (held.before == 'UNREADABLE') {
      _pending = _Pending(_Step.confirm, heard: chat.who, who: chat.who, body: body, chat: chat, repair: true);
      return (
        spoken: 'My note of what I have sent is damaged, so I can\'t tell if this already went. Check the chat in ${chat.app} first. Shall I start a new note? Nothing is sent yet.',
        launch: null
      );
    }
    _pending = _Pending(_Step.confirm, heard: chat.who, who: chat.who, body: body, chat: chat, approval: held.approval);
    return (
      spoken: switch (held.before) {
        'HANDED' => 'I already gave ${chat.app} those words for ${chat.who}: "$body". Send them again?',
        'UNKNOWN' => 'Those words may already have gone to ${_whereIs(chat)}: "$body". Send them again?',
        _ => _asking('To ${_whereIs(chat)}: "$body". Send it?', always: 'send.chat'),
      },
      launch: null
    );
  }

  /// A new message in [app]: typed and sent on its screen where the owner allowed that, else handed over.
  static Future<MessageAnswer> _readyNew(ChatApp app, String who, String body, [Attached? attached]) async =>
      attached == null && app.hands ? _readyTyped(app, who, body) : _readyInto(app, who, body, attached);

  static String _kindFor(ChatApp app) => 'chat ${app.package}';

  /// The read-back of a new message she will type and send herself. [ask] replaces "Send it?" when
  /// something has to be said or done first.
  static Future<MessageAnswer> _readyTyped(ChatApp app, String who, String body, {bool here = false, String learn = '', String? ask}) async {
    if (body.isEmpty) {
      _pending = _Pending(_Step.body, heard: who, who: who, into: app, typed: true);
      return (spoken: 'What should the message to $who say?', launch: null);
    }
    body = _sentence(body);
    final name = learn.isEmpty && !here ? await HaleyNameMatch.instance.taught(_kindFor(app), who) ?? who : who;
    final held = await _chats.prepareNew(app.package, name, body);
    if (held.status == 'NEEDS_CONTROL' || held.status == 'HANDS_OFF') {
      final back = _readyInto(app, who, body);
      return (spoken: '${HaleyChatReply.why(held.status)} ${back.spoken}', launch: null);
    }
    if (held.status != 'OK') return (spoken: 'Nothing was sent. ${HaleyChatReply.why(held.status)}', launch: null);
    if (held.before == 'UNREADABLE') {
      _pending = _Pending(_Step.confirm, heard: who, who: name, body: body, into: app, typed: true, repair: true);
      return (
        spoken: "My note of what I have sent is damaged, so I can't tell if this already went. Check the chat in ${app.label} first. Shall I start a new note? Nothing is sent yet.",
        launch: null
      );
    }
    _pending = _Pending(_Step.confirm, heard: who, who: name, body: body, into: app, typed: true, approval: held.approval, here: here, learn: learn);
    return (
      spoken: ask ??
          switch (held.before) {
            'HANDED' => 'I already sent $name those words in ${app.label}: "$body". Send them again?',
            'UNKNOWN' => 'Those words may already have gone to $name in ${app.label}: "$body". Send them again?',
            _ => _asking('New message to $name in ${app.label}: "$body". Send it?', always: 'send.chat'),
          },
      launch: null
    );
  }

  /// "Stop" while she is typing in a chat app: nothing more is pressed.
  static void stop() {
    if (_typing) unawaited(_chats.stopTyping());
  }
  static bool _typing = false;

  static Future<MessageAnswer> _type(_Pending p) async {
    final app = p.into!, who = p.who!;
    _typing = true;
    final ({String status, List<String> names}) r;
    try {
      r = await _chats.type(p.approval, here: p.here);
    } finally {
      _typing = false;
    }
    final name = r.names.firstOrNull ?? '';
    if (const {'OK', 'UNSEEN', 'UNSURE', 'STRAYED'}.contains(r.status)) {
      HaleyUndo.instance.cannot('That message has gone to ${app.label}, so I cannot take it back. You can delete it there.');
    }
    if (r.status == 'OK' && p.learn.isNotEmpty) await HaleyNameMatch.instance.remember(_kindFor(app), p.learn, who);
    Future<MessageAnswer> byHand(String why) =>
        _readyTyped(app, who, p.body, here: true, ask: "$why Nothing was sent. Open $who's chat in ${app.label}, then say send it.");
    switch (r.status) {
      case 'OK':
        return (spoken: "It's in your chat with $who in ${app.label}.", launch: null);
      case 'UNSEEN' || 'UNSURE':
        return (spoken: "I pressed Send, but I can't see it in the chat. Look in ${app.label} before you send it again.", launch: null);
      case 'STRAYED':
        _pending = _Pending(_Step.confirm, heard: who, who: name, into: app, strayed: true);
        return (spoken: 'That went to $name, not $who. Shall I delete it there?', launch: null);
      case 'PICK' when r.names.length > 1:
        _pending = _Pending(_Step.person, heard: p.heard, options: r.names, body: p.body, into: app, typed: true);
        return (spoken: 'Nothing is sent yet. ${HaleyNameMatch.question(r.names)}', launch: null);
      case 'PICK':
        return _readyTyped(app, name, p.body, learn: p.heard, ask: 'I found $name in ${app.label}. Send it to $name?');
      case 'OTHER_CHAT' when name.isNotEmpty:
        return _readyTyped(app, name, p.body, here: true, learn: p.heard, ask: 'The chat that is open is $name. Nothing was sent. Send it to $name?');
      case 'TWINS':
        return byHand('There is more than one $who there.');
      case 'NOT_FOUND':
        return byHand("I couldn't find $who in ${app.label}.");
      case 'NO_WAY' || 'OTHER_CHAT':
        return byHand("I couldn't get to the chat.");
      case 'NO_SEND':
        final back = _readyInto(app, who, p.body);
        return (spoken: '${HaleyChatReply.why(r.status)} Nothing was sent. ${back.spoken}', launch: null);
      default:
        return (spoken: 'Nothing was sent. ${HaleyChatReply.why(r.status)}', launch: null);
    }
  }

  static MessageAnswer _readyInto(ChatApp app, String who, String body, [Attached? attached]) {
    if (attached != null) {
      body = _sentence(_clean(body));
      _pending = _Pending(_Step.confirm, heard: who, who: who, body: body, into: app, attached: attached);
      return (
        spoken: _asking('${_sentence(attached.say)} for $who in ${app.label}${body.isEmpty ? '' : ', with "$body"'}. Shall I bring up ${app.label} for you to send ${attached.files.length == 1 ? 'it' : 'them'}?', always: 'send.open'),
        launch: null
      );
    }
    if (body.isEmpty) {
      _pending = _Pending(_Step.body, heard: who, who: who, into: app);
      return (spoken: 'What should the message to $who say?', launch: null);
    }
    body = _sentence(body);
    _pending = _Pending(_Step.confirm, heard: who, who: who, body: body, into: app);
    return (spoken: _asking('For $who in ${app.label}: "$body". Shall I bring up ${app.label} for you to send it?', always: 'send.open'), launch: null);
  }

  /// Reads [body] back for wherever [p] was going.
  static Future<MessageAnswer> _readyFor(_Pending p, String body) async => p.chat != null
      ? await _readyChat(p.chat!, body)
      : p.into != null ? await (p.typed ? _readyTyped(p.into!, p.who!, body, here: p.here, learn: p.learn) : _readyNew(p.into!, p.who!, body, p.attached)) : _ready(p.who!, p.phone, body, p.whatsapp);

  static MessageAnswer _ready(String who, String phone, String body, bool whatsapp) {
    if (body.isEmpty) {
      _pending = _Pending(_Step.body, heard: who, who: who, phone: phone, whatsapp: whatsapp);
      return (spoken: 'What should the message to $who say?', launch: null);
    }
    body = _sentence(body);
    _pending = _Pending(_Step.confirm, heard: who, who: who, phone: phone, body: body, whatsapp: whatsapp);
    return (spoken: _asking('To $who: "$body". Send it?', always: whatsapp ? 'send.open' : 'send.text'), launch: null);
  }

  static const _verbs = {'send', 'and send', 'perfect', 'great', 'good', 'looks good', 'looks right', 'looks great', 'sounds right', 'thats perfect'};
  static bool _isNo(String plain, {bool holdOff = true}) =>
      HaleyReply.isNo(plain, verbs: _verbs, holdOff: holdOff) || RegExp(r'^(?:scrap|delete) (?:it|that)$').hasMatch(plain);
  static bool _isYes(String plain) => HaleyReply.isYes(plain, verbs: _verbs);
  static final _changeWords = RegExp(
      r"^(?:(?:no|nope|wait|actually) )?(?:change|edit|redo|fix|rewrite)(?: (?:it|that|this|the (?:message|text|words)|what it says))?(?: please)?$|^(?:no )?(?:that'?s (?:wrong|not right|not what i said)|try again|start over|let me (?:say it again|try again|redo it))$");
  static final _changeWho = RegExp(
      r"^(?:no,? |wait,? |actually,? )?(?:(?:send|text) (?:it|that|this) to|make (?:it|that) to|change (?:it to go to|the (?:person|name|contact|recipient) to)|i meant|it'?s for|not (?:him|her|them),?) (.+?)(?: instead)?$",
      caseSensitive: false);
  static final _wrongPerson = RegExp(
      r"^(?:no )?(?:(?:that'?s the )?wrong (?:person|one|contact|name)|not (?:him|her|them)|change the (?:person|name|contact|recipient)|someone else)$");
  static final _again = RegExp(
      r"^(?:(?:read|say|repeat) (?:it|that)(?: again| back| back to me)?|what does it say|what did (?:you|i) say|repeat|again)$");

  static final _correcting = RegExp(
      r"^(?:(?:no|nope|neither|none of (?:them|those)|not (?:him|her|them)|sorry|actually|yes|yeah|i (?:said|meant|mean)|it'?s|it is|the name is|send it to|to|for) )+");
  static final _notAName = RegExp(
      r"^(?:open|close|play|pause|stop|set|turn|show|read|find|search|make|create|take|go|add|start|tell|give|check|call|remind|what|who|where|when|why|how|is|are|do|does|can|could|will|would|the|a|an|my|yes|yeah|no|neither|none|i|you|it|that|this)\b");

  /// "Did you mean Chris Curry or Chris Garth?" answered with someone else's name: that name is
  /// looked up at once. Anything that fits no contact is left to the other routes.
  static Future<MessageAnswer?> _otherPerson(_Pending p, String plain) async {
    final name = plain.replaceFirst(_correcting, '').trim();
    if (name.isEmpty || name.split(' ').length > 3 || _notAName.hasMatch(name)) return null;
    final shown = name.split(' ').map(_sentence).join(' ');
    final hits = await _find(name);
    if (hits.isNotEmpty) return _choose(hits, shown, p.body, p.whatsapp);
    final close = await _close(name);
    if (close.sure != null) return _withPerson(close.sure!, p.body, p.whatsapp);
    if (close.options.isEmpty) return null;
    _pending = _Pending(_Step.pick, heard: shown, options: close.options, body: p.body, whatsapp: p.whatsapp);
    return (spoken: "I couldn't find $shown. ${HaleyNameMatch.question(close.options)}", launch: null);
  }

  static Future<MessageAnswer?> _continue(_Pending p, String said) async {
    final t = said.trim().replaceAll(RegExp(r'\s+'), ' ').replaceAll(RegExp(r'^(?:um|uh|oh),? ', caseSensitive: false), '');
    final plain = t.toLowerCase().replaceAll(RegExp(r'[.!?]+$'), '').replaceAll(',', '');
    // "Did it land in the right chat?": a no says it did not; "cancel" or "never mind" only ends the question.
    if (p.landed && _notThere.hasMatch(plain)) return _astray(p.chat!.package, p.chat!.app);
    if (p.landed && _isNo(plain)) return (spoken: 'Okay.', launch: null);
    if (p.strayed && _isNo(plain)) return (spoken: 'Okay, I left it there.', launch: null);
    // While she waits for the words of a message, "not today" or "hold on" may be those words.
    if (_isNo(plain, holdOff: p.step != _Step.body)) {
      _drop(p);
      return (spoken: "Okay, I didn't send anything.", launch: null);
    }
    switch (p.step) {
      case _Step.chat:
        final ord = RegExp(r'^(?:the )?(first|second|third|last)(?: one)?$').firstMatch(plain);
        var i = ord == null ? -1 : const {'first': 0, 'second': 1, 'third': 2}[ord[1]] ?? p.chats.length - 1;
        if (i < 0) {
          // "The Discord one", "Sam Carter", "Sam Lee in Discord".
          final app = HaleyChatReply.appIn(plain);
          final inApp = [for (var k = 0; k < p.chats.length; k++) if (p.chats[k].app == app) k];
          if (inApp.length == 1) i = inApp.single;
        }
        if (i < 0) {
          final names = [for (final c in p.chats) c.who];
          final r = HaleyNameMatch.rank(plain, names);
          if (r.isNotEmpty && (r.length == 1 || r.first.$2 - r[1].$2 >= 0.06)) i = names.indexOf(r.first.$1);
          if (i >= 0 && names.where((n) => n == names[i]).length > 1) i = -1;
        }
        return i < 0 || i >= p.chats.length ? null : _readyChat(p.chats[i], p.body);
      case _Step.app:
        final named = HaleyChatReply.appIn(plain);
        final ord = const {'first': 0, 'second': 1, 'third': 2}[RegExp(r'^(?:the )?(first|second|third)(?: one)?$').firstMatch(plain)?[1]];
        final picked = ord != null && ord < p.apps.length
            ? p.apps[ord]
            : p.apps.where((a) => a.label == named || plain.contains(a.label.toLowerCase()) ||
                (a.sms && RegExp(r'\b(?:text|texts|sms)\b').hasMatch(plain))).firstOrNull;
        if (picked == null) return null;
        await HaleyNameMatch.instance.remember('chat_app', p.who!, picked.label);
        return _readyInto(picked, p.who!, p.body, p.attached);
      case _Step.person:
        final i = const {'first': 0, 'second': 1, 'third': 2}[RegExp(r'^(?:the )?(first|second|third)(?: one)?$').firstMatch(plain)?[1]];
        final ranked = HaleyNameMatch.rank(plain, p.options);
        final who = i != null && i < p.options.length
            ? p.options[i]
            : ranked.isNotEmpty && (ranked.length == 1 || ranked.first.$2 - ranked[1].$2 >= 0.06) ? ranked.first.$1 : null;
        return who == null ? null : _readyTyped(p.into!, who, p.body, learn: p.heard);
      case _Step.pick:
        String? chosen;
        if (p.options.length == 1 && _isYes(plain)) chosen = p.options.single;
        final ord = RegExp(r'^(?:the )?(first|second|third|last)(?: one)?$').firstMatch(plain);
        if (chosen == null && ord != null) {
          final i = const {'first': 0, 'second': 1, 'third': 2}[ord[1]] ?? p.options.length - 1;
          if (i < p.options.length) chosen = p.options[i];
        }
        if (chosen == null) {
          final r = HaleyNameMatch.rank(plain.replaceFirst(RegExp(r'^(?:yes |yeah |no |i meant |i mean |the )'), ''), p.options);
          if (r.isNotEmpty && (r.length == 1 || r.first.$2 - r[1].$2 >= 0.06)) chosen = r.first.$1;
        }
        if (chosen == null) return _otherPerson(p, plain);
        await HaleyNameMatch.instance.remember('contact', p.heard, chosen);
        return _withPerson(chosen, p.body, p.whatsapp);
      case _Step.number:
        int? i;
        final ord = RegExp(r'^(?:the )?(first|second|third|last)(?: one)?$').firstMatch(plain);
        if (ord != null) i = const {'first': 0, 'second': 1, 'third': 2}[ord[1]] ?? p.phones.length - 1;
        final digits = plain.replaceAll(RegExp(r'[^0-9]'), '');
        if (i == null && digits.length >= 2) {
          final m = [for (var k = 0; k < p.phones.length; k++) if (p.phones[k].endsWith(digits)) k];
          if (m.length == 1) i = m.single;
        }
        if (i == null || i >= p.phones.length) return null;
        await HaleyNameMatch.instance.remember('text_number', p.who!, _ending(p.phones[i]));
        return _ready(p.who!, p.phones[i], p.body, p.whatsapp);
      case _Step.body:
        // A new request to text someone starts over; anything else is the message, word for word.
        if (read(t) != null) return null;
        final body = _clean(t.replaceFirst(RegExp(r'^(?:(?:just )?say|tell (?:him|her|them)|it says|saying)\s+', caseSensitive: false), ''));
        if (body.isEmpty) return null;
        return _readyFor(p, body);
      case _Step.confirm:
        if (p.strayed && !_isYes(plain)) return null;
        if (p.landed) return _isYes(plain) ? (spoken: 'Good.', launch: null) : null;
        if (_isYes(plain)) return _send(p);
        if (_again.hasMatch(plain)) return _readyFor(p, p.body);
        // "Change it" with no new words: she asks for them, and the next thing said is the message.
        if (_changeWords.hasMatch(plain)) {
          _pending = _Pending(_Step.body, heard: p.heard, who: p.who, phone: p.phone, whatsapp: p.whatsapp, chat: p.chat, into: p.into, attached: p.attached, typed: p.typed, here: p.here, learn: p.learn);
          return (spoken: 'What should it say instead?', launch: null);
        }
        // The words stay; only the person changes.
        if (p.chat == null && p.into == null && _wrongPerson.hasMatch(plain)) {
          _pending = _Pending(_Step.pick, heard: p.heard, options: const [], body: p.body, whatsapp: p.whatsapp);
          return (spoken: 'Who should it go to?', launch: null);
        }
        final to = p.chat == null ? _changeWho.firstMatch(plain) : null;
        if (to != null && p.into != null) return _readyNew(p.into!, _clean(to[1]!).split(' ').map(_sentence).join(' '), p.body, p.attached);
        if (to != null) {
          final other = await _otherPerson(p, to[1]!);
          if (other != null) return other;
          _pending = _Pending(_Step.pick, heard: p.heard, options: const [], body: p.body, whatsapp: p.whatsapp);
          return (spoken: "I couldn't find ${to[1]!.split(' ').map(_sentence).join(' ')}. Who should it go to?", launch: null);
        }
        final change = RegExp(r'^(?:no,? )?(?:change it to|change that to|change the message to|make it say|instead say|replace it with|it should say|say instead)\s+(.+)$',
                caseSensitive: false)
            .firstMatch(t);
        if (change != null) {
          return _readyFor(p, _clean(change[1]!));
        }
        final add = RegExp(r'^(?:and )?(?:add|also say|and say|add that)\s+(.+?)(?: at the end| to it)?$', caseSensitive: false).firstMatch(t);
        if (add != null) {
          final more = _clean(add[1]!);
          if (p.body.isEmpty) return _readyFor(p, more);
          final joined = RegExp(r'[.!?]$').hasMatch(p.body) ? '${p.body} ${_sentence(more)}' : '${p.body}. ${_sentence(more)}';
          return _readyFor(p, joined);
        }
        return null;
    }
  }

  static Future<MessageAnswer> _send(_Pending p) async {
    // Opening a chat or another app sends nothing by itself.
    if (!p.openOnly && !p.repair && (p.into == null || (p.typed && !p.strayed)) && HaleyOwnerCheck.aboutMoney(p.body)) {
      if (await HaleyOwnerCheck.instance.stops('Send a message about money') case final why?) {
        return (spoken: 'Nothing was sent. $why', launch: null);
      }
    }
    if (HaleyExperience.locked || p.session != HaleyDocumentTools.sessionGeneration) {
      return (spoken: 'Nothing was sent. Unlock your phone and ask me again.', launch: null);
    }
    if (p.chat case final chat?) {
      if (p.openOnly) {
        final status = await _chats.open(chat.key);
        return (spoken: status == 'OK' ? 'Opening that chat in ${chat.app}. Nothing was sent.' : 'Nothing was sent. ${HaleyChatReply.why(status)}', launch: null);
      }
      if (p.repair) {
        if (await _chats.repair()) return _readyChat(chat, p.body);
        return (spoken: 'I could not start a new note, so nothing was sent. Reply in ${chat.app} itself.', launch: null);
      }
      // The app took the words; only the app knows whether they were delivered, so never "sent".
      final status = await _chats.commit(p.approval);
      if (status == 'OK' || status == 'UNSURE') HaleyUndo.instance.cannot('That message has gone to ${chat.app}, so I cannot take it back. You can delete it there.');
      if (status == 'OK' && await _chats.firstReply(chat.package)) {
        _pending = _Pending(_Step.confirm, heard: chat.who, who: chat.who, chat: chat, landed: true);
        return (spoken: "I gave ${chat.app} your reply to ${chat.who}. It's my first one there, so when you look: did it land in the right chat, from the right account?", launch: null);
      }
      if (status == 'OK') return (spoken: 'I gave ${chat.app} your reply to ${chat.who}.', launch: null);
      if (status == 'UNSURE') {
        return (spoken: "I can't tell whether that went. Check the chat in ${chat.app} before you send it again.", launch: null);
      }
      if (status == 'GONE') {
        // Something new came in and nothing proves it is the same chat: she reads it back again.
        final now = await _chats.find(chat.who, app: chat.app);
        if (now.chat case final c?) {
          final back = await _readyChat(c, p.body, again: true);
          if (waiting) return (spoken: 'That chat just changed, so nothing was sent yet. ${back.spoken}', launch: null);
        }
      }
      return (spoken: 'Nothing was sent. ${HaleyChatReply.why(status)}', launch: null);
    }
    if (p.into case final app? when p.strayed) {
      return (
        spoken: switch (await _chats.takeBack()) {
          'GONE' => 'I unsent it, and it has gone from your chat with ${p.who}.',
          'HERE' => "It's gone from that chat on your phone, but I can't tell whether ${p.who} can still see it. Please look in ${app.label}.",
          _ => "I couldn't delete it. It's in your chat with ${p.who} in ${app.label}.",
        },
        launch: null
      );
    }
    if (p.into case final app? when p.typed) {
      if (!p.repair) return _type(p);
      if (await _chats.repair()) return _readyTyped(app, p.who!, p.body);
      return (spoken: 'I could not start a new note, so nothing was sent. Send it in ${app.label} itself.', launch: null);
    }
    if (p.into case final app?) {
      final status = await _chats.compose(app.package, p.body, copy: p.copy, files: p.attached?.files ?? const []);
      // Undo after this never reaches past it to something older.
      if (status == 'OK') HaleyUndo.instance.cannot('I only opened ${app.label} for that. If you sent it, you can delete it there.');
      if (p.attached case final a?) {
        // The copies stay for the app to read, and go within a day.
        if (status != 'OK') unawaited(_chats.unstage(a.files));
        return (
          spoken: switch (status) {
            'OK' => 'Tap ${app.label}, or ${p.who} if you see them, then press Send.${p.body.isEmpty ? '' : ' Check that your words came along.'}',
            'NO_SHARE' => 'Nothing was sent. ${app.label} does not take that from other apps.',
            _ => 'Nothing was sent. ${HaleyChatReply.why(status)}',
          },
          launch: null
        );
      }
      if (status == 'NO_SHARE') {
        _pending = _Pending(_Step.confirm, heard: p.heard, who: p.who, body: p.body, into: app, copy: true);
        return (spoken: '${app.label} takes no words from other apps. Shall I copy them and open it, for you to paste?', launch: null);
      }
      return (
        spoken: switch (status) {
          'OK' when p.copy => 'I copied your words and am opening ${app.label}. Go to ${p.who}, paste, and press Send.',
          'OK' => 'Tap ${app.label}, or ${p.who} if you see them, then press Send.',
          _ => 'Nothing was sent. ${HaleyChatReply.why(status)}',
        },
        launch: null
      );
    }
    final composer = p.whatsapp
        ? Uri.parse('https://wa.me/${p.phone.replaceAll('+', '')}?text=${Uri.encodeComponent(p.body)}')
        : Uri.parse('sms:${p.phone}?body=${Uri.encodeComponent(p.body)}');
    if (p.whatsapp) return (spoken: 'It is open in WhatsApp. Press send to send it.', launch: composer);
    _textedAt = _now();
    final outcome = sendForTest != null
        ? (await sendForTest!(p.phone, p.body) ? 'sent' : 'failed')
        : await SystemControlService.instance.sendSms(p.phone, p.body, who: p.who ?? '', attempt: p.attempt);
    if (outcome != 'failed') HaleyUndo.instance.cannot('That text has gone out, so I cannot take it back.');
    if (outcome == 'sent') return (spoken: 'Sent to ${p.who}.', launch: null);
    if (outcome == 'partial') {
      return (
        spoken: 'Only part of the text to ${p.who} went out. Look at the conversation before you send it again.',
        launch: null
      );
    }
    if (outcome == 'pending') {
      return (
        spoken: "Sending to ${p.who}. The phone hasn't confirmed it yet; I'll notify you if it fails.",
        launch: null
      );
    }
    return (
      spoken: "Nothing was sent. Review the draft in your messaging app and press Send if it looks right. "
          'To let me send texts myself, allow Text messages in Set up permissions.',
      launch: composer
    );
  }
}
