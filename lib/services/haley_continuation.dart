import 'dart:convert';

import 'package:shared_preferences/shared_preferences.dart';

import 'ai_service.dart';
import 'haley_audio_voice_intent.dart';
import 'haley_image_voice_intent.dart';
import 'haley_picture_options.dart';
import 'haley_record.dart';

/// One request spread over two turns.
///
/// Two cases, one mechanism:
/// * Haley asked something ("What would you like the message to say?") and the owner's next
///   words are the answer, not a new request.
/// * The owner corrects what they just asked ("no, the grapes of wrath").
///
/// Nothing here knows about messages, books or any other feature. It only decides whether the
/// new words might belong to the earlier request ([mayContinue], cheap, no model), and has the
/// on-phone model write the request out in full ([question], [read]). The full request then
/// takes its normal route, so every feature gets follow-up answers and corrections for free.
final class HaleyContinuation {
  const HaleyContinuation._();

  /// "Set an alarm for noon, not midnight", "make a picture, not a search result, of a bike":
  /// the ", not ..." aside only says what is not wanted, so the request is read without it
  /// (role-play, Dec 9). Left alone where the words are content to keep: a message, a note,
  /// something to remember or say.
  static String dropContrast(String said) {
    if (RegExp(r'\b(?:text|message|sms|whatsapp|email|e-mail|note|write|remember|forget|tell|reply|say|saying|says|type|dictate)\b|:',
            caseSensitive: false)
        .hasMatch(said)) {
      return said;
    }
    final out = said
        .replaceAllMapped(RegExp(r",\s+not\s+(?:a |an |the |my |in |on )?[\w' -]{1,40}?,\s+(?=(?:of|for|in|on|to|with|from|about)\b)", caseSensitive: false), (_) => ' ')
        .replaceFirst(RegExp(r",\s+not\s+(?:a |an |the |my |in |on |yet\b)?[\w' -]{0,40}[.!?]?$", caseSensitive: false), '')
        .trim();
    return out.isEmpty ? said : out;
  }

  /// How long an open question or a just-made request stays open.
  static const questionWindow = Duration(seconds: 90);
  static const correctionWindow = Duration(seconds: 60);

  /// Something she made (a picture, a song) can be put right for this long after it came out: it
  /// took two minutes to make, and "no, that's not right" then came too late (phone, Dec 12).
  static const madeWindow = Duration(minutes: 10);

  static final _yesNo = RegExp(
      r"^(?:yes|yeah|yep|yup|no|nope|ok|okay|sure|cancel|stop|never ?mind|go ahead|do it|please do|not now|thanks|thank you)(?: please| thanks)?[.!]*$",
      caseSensitive: false);
  static final _correcting = RegExp(
      r"^(?:no|nope|not that|sorry|actually|wait|i meant|i mean|i said|that'?s wrong|that is wrong|wrong"
      r"|(?:that|this|it)(?:'?s| is| was| looks?) (?:not|too|more like|like)|(?:that|it) (?:isn'?t|wasn'?t|doesn'?t|didn'?t)|not (?:quite|what|like)|i (?:wanted|asked for|was asking for)|try (?:it |that )?again)\b[,.]?\s+\S",
      caseSensitive: false);

  /// Whether [said] may be an answer to Haley's question or a correction of [earlier].
  /// A bare yes or no is left to whoever asked the yes-or-no question.
  static final _command = RegExp(
      r"^(?:(?:hey |ok |okay )?haley,? )?(?:please )?(?:go (?:home|back|to)|open|close|quit|exit|launch|start|stop|pause|resume|play|skip|turn|switch|set|call|text|message|lock|unlock|mute|unmute|take|show me my|show my|navigate|take me|press|scroll|cancel|delete|remove)\b",
      caseSensitive: false);

  // A request that begins the way requests begin, with enough words to be one, is a new request
  // even right after a question of Haley's (owner's phone, Dec 10: after "Shall I save it as ...?"
  // "read my latest email" and "what's the weather like" each waited 17 to 20 seconds on a
  // model that answered NEW, and the card closed first).
  static final _asking = RegExp(
      r"^(?:(?:hey |ok |okay )?haley,? )?(?:please )?(?:read|what|whats|what's|how|where|when|who|which|create|find|search|look up|directions|remind|check|translate|convert|list)\b(?:\s+\S+){2,}",
      caseSensitive: false);

  /// Words that begin as a command of their own.
  // Owner, Dec 8: "make me a picture of a deer" from the home screen was first sent to the chat
  // model to check it was not an answer, which loaded Gemma on the processor beside the picture
  // models and Android killed Haley. A picture, a sound or the clock is always a new request.
  static bool standsAlone(String said) {
    final t = said.trim();
    return _command.hasMatch(t) || _asking.hasMatch(t) ||
        JarvisIntent.clockAsked(t) ||
        HaleyAudioVoiceIntent.fromOwnerTranscript(t) != null ||
        HaleyImageVoiceIntent.fromOwnerTranscript(t) is GenerateLocalImage;
  }

  static bool mayContinue({
    required String said,
    required String? earlier,
    required String hayleyReply,
    required Duration age,
    Duration? madeAge,
  }) {
    final t = said.trim();
    if (earlier == null || earlier.trim().isEmpty || t.isEmpty || _yesNo.hasMatch(t)) return false;
    // A plain command stands on its own, even right after a question: "go home" after a story
    // went to the model as part of the story (owner, Dec 8).
    if (standsAlone(t)) return false;
    if (age <= questionWindow && hayleyReply.trimRight().endsWith('?')) return true;
    return (age <= correctionWindow || (madeAge != null && madeAge <= madeWindow)) && _correcting.hasMatch(t);
  }

  /// What the on-phone model is asked.
  static String question({required String earlier, required String hayleyReply, required String said}) =>
      'The owner asked: "$earlier"\n'
      'The assistant replied: "$hayleyReply"\n'
      'The owner now says: "$said"\n'
      'If the owner is answering the assistant\'s question, or correcting or finishing what they asked, '
      'write the whole request as the owner now means it: one line, in plain words, starting with REQUEST: \n'
      'Keep every name and detail the owner gave; add nothing they did not say.\n'
      'Speech is sometimes misheard: where their new words make no sense, use the words of the earlier request that sound like them.\n'
      'If the owner is asking for something new that stands on its own, reply with exactly: NEW';

  /// Whether [said] puts right something she made [madeAge] ago.
  static bool corrects(String said, Duration madeAge) =>
      madeAge <= madeWindow && _correcting.hasMatch(said.trim()) && !standsAlone(said);

  static final _maker = RegExp(
      r'^(.*?\b(?:pictures?|images?|photos?|drawings?|paintings?|songs?|tunes?|sounds?) (?:of|about|with|for|showing) )\S',
      caseSensitive: false);
  static final _instead = RegExp(r'\bi (?:want(?:ed)?|need(?:ed)?|asked for|was asking for|meant|said)(?: it to be| to see)? (.{3,200})$', caseSensitive: false);

  /// [earlier] asked again for what [said] wants instead, without a model.
  static String? pictureFollow(String earlier, String said) {
    final first = HaleyImageVoiceIntent.fromOwnerTranscript(earlier);
    if (first is! GenerateLocalImage) return null;
    final t=said.trim().toLowerCase().replaceFirst(RegExp(r'[.!?]+$'),'');
    final ask=HaleyPictureOptions.read(first.description);
    final subject=ask.prompt;
    if(subject.isEmpty) return null;
    if(RegExp(r'^(?:make |draw |give me )?(?:another one|one more)(?: like (?:that|this|it))?$').hasMatch(t)) {
      final size=ask.width==null?'':' at ${ask.width} by ${ask.height}';
      return 'make a picture of $subject$size';
    }
    final size=RegExp(r'^make (?:it|this|that|the picture) (wider|taller|wide|tall|square|landscape|portrait)$').firstMatch(t);
    if(size!=null) return 'make a ${const {'wider':'wide','taller':'tall'}[size[1]] ?? size[1]} picture of $subject';
    final style=RegExp(r'^(?:change (?:its|the) style(?: to (.+))?|make (?:it|that) (?:in )?(?:a )?(.+?) style)$').firstMatch(t);
    if(style!=null) {
      final look=style[1]??style[2]??'a different artistic';
      if(RegExp(r'^[a-z -]{1,60}$').hasMatch(look)) return 'make a picture of $subject in $look style';
    }
    final file=RegExp(r'^(save|share) (?:it|that|this|that picture|this picture)$').firstMatch(t);
    return file==null?null:'${file[1]} my last picture';
  }

  static String? redo(String earlier, String said) {
    final maker = _maker.firstMatch(earlier.trim())?[1], want = _instead.firstMatch(said.trim())?[1];
    if (maker == null || want == null) return null;
    return '$maker${want.replaceFirst(RegExp(r'[.!?]+$'), '')}';
  }

  /// The full request from the model's reply, or null for NEW or anything unclear.
  static String? read(String reply) {
    for (final line in reply.split('\n')) {
      final m = RegExp(r'^\W*REQUEST:\s*(.+)$', caseSensitive: false).firstMatch(line.trim());
      if (m == null) continue;
      final out = m[1]!.replaceAll(RegExp(r'^["“]+|["”.]+$'), '').trim();
      return out.isEmpty || out.length > 300 ? null : out;
    }
    return null;
  }
}

/// A shared generation for the transient conversation, never stored chat text.
abstract final class HaleyChatBoundary {
  static const _key = 'haley_live_chat_boundary_v1';

  static Future<int?> current() async {
    try {
      final saved = await HaleyRecord.read(_key);
      return saved == null ? 0 : int.tryParse(saved);
    } on Object {
      return null;
    }
  }

  static Future<bool> startNew() async {
    try {
      return await HaleyRecord.update(_key, (old) {
        final time = DateTime.now().microsecondsSinceEpoch;
        final prior = int.tryParse(old ?? '') ?? 0;
        return (time > prior ? time : prior + 1).toString();
      });
    } on Object {
      return false;
    }
  }
}

/// The owner's last request and what Haley said to it: one record for the screen and for the
/// card outside it, so a follow-up or a correction joins the right request whichever of the
/// two heard it. Kept in the app's own storage; replaced by every new request.
final class HaleyOpenTurn {
  const HaleyOpenTurn._();

  static const _key = 'haley_open_turn_v2';
  // v1 has no provenance. Discard only this one replaceable conversation slot.
  static Future<void> migrate(SharedPreferences prefs) async {
    if (prefs.containsKey('haley_open_turn_v1')) await prefs.remove('haley_open_turn_v1');
  }

  static Future<void> clear() async {
    final prefs = await SharedPreferences.getInstance();
    await prefs.remove(_key);
    await migrate(prefs);
  }
  static const screen = 'screen', card = 'card';

  /// Private turns store only an ordering marker, not a readable turn.
  static Future<({String request, String reply, DateTime at, String by})?> read() async {
    final open = await _readStored();
    return _ended(open) ? null : open;
  }

  static bool _ended(({String request, String reply, DateTime at, String by})? open) =>
      open != null && open.request.isEmpty && open.reply.isEmpty;

  static Future<({String request, String reply, DateTime at, String by})?> _readStored() async {
    try {
      final m = _in(await HaleyRecord.read(_key));
      final boundary = await HaleyChatBoundary.current();
      final asked = ((m?['asked'] ?? m?['at']) as num?)?.toInt() ?? 0;
      if (boundary == null || (boundary > 0 && asked <= boundary ~/ 1000)) {
        // Suppress fallback to a prior in-memory reply as well as the
        // shared public turn. A late answer cannot make either current.
        return (request: '', reply: '', at: DateTime.fromMicrosecondsSinceEpoch(boundary ?? 0), by: screen);
      }
      if (m == null) return null;
      return (
        request: m['request'] as String,
        reply: '${m['reply'] ?? ''}',
        at: DateTime.fromMillisecondsSinceEpoch((m['at'] as num?)?.toInt() ?? 0),
        by: '${m['by'] ?? screen}',
      );
    } on Object {
      return null;
    }
  }

  static Map<Object?, Object?>? _in(String? raw) {
    final Object? m = raw == null ? null : jsonDecode(raw);
    return m is Map && m['request'] is String ? m : null;
  }

  /// [asked]: when the owner said it, where that is not now. An answer that took long never takes the
  /// place of a request made after it, here or on the other surface.
  static Future<void> write({required String request, required String reply, required String by, DateTime? at, DateTime? asked}) async {
    final now = at ?? DateTime.now(), from = asked ?? now;
    String short(String s, int most) => s.length > most ? s.substring(0, most) : s;
    try {
      await HaleyRecord.update(_key, (stored) {
        Map<Object?, Object?>? old;
        try { old = _in(stored); } on Object { old = null; }
        final before = ((old?['asked'] ?? old?['at']) as num?)?.toInt() ?? 0;
        if (asked != null && before > from.millisecondsSinceEpoch) return null;
        return jsonEncode({
          'request': short(request, 600),
          'reply': short(reply, 1200),
          'at': now.millisecondsSinceEpoch,
          'asked': from.millisecondsSinceEpoch,
          'by': by,
        });
      });
    } on Object {
      // storage not reachable: the next turn simply stands on its own
    }
  }

  /// End the preceding public turn without storing private words. An older late answer cannot replace it.
  static Future<void> endPrivate({required String by, DateTime? asked}) =>
      write(request: '', reply: '', by: by, asked: asked ?? DateTime.now());

  /// What she answered to the request made at [asked], once it is known. A newer request keeps its place.
  static Future<void> replied(String reply, {required DateTime asked, required String by}) async {
    final open = await read();
    if (open == null || open.by != by) return;
    await write(request: open.request, reply: reply, by: by, asked: asked);
  }

  /// What she said last, on her screen or on the card, for "say that again" and "copy that". [own] is
  /// what this surface ([by]) said last, empty when that was private.
  static Future<String> lastReply({required String by, required String own}) async {
    final open = await _readStored();
    if (_ended(open)) return '';
    return open == null || open.by == by || open.reply.isEmpty ? own : open.reply;
  }

  /// An exact position is said and can be said again, but it is never given to a model: the joined
  /// request may go on to an online one.
  static String withoutPlace(String reply) =>
      reply.replaceAll(RegExp(r'-?\d{1,3}\.\d{3,},\s*-?\d{1,3}\.\d{3,}'), 'that spot');

  /// The request as the owner means it: [said] itself, or [said] joined to the open request
  /// when it answers Haley's question or corrects that request. [ask] is the on-phone model.
  /// [ownReply] is what this engine last said, when it was the one that answered ([by]).
  static Future<String> resolve(
    String said, {
    required String by,
    required Future<String> Function(String prompt) ask,
    String? ownReply,
    DateTime? now,
    ({String request, DateTime at})? made,
  }) async {
    final open = await _readStored();
    final ended = _ended(open);
    final at = now ?? DateTime.now();
    var earlier = ended ? null : open?.request;
    var reply = open == null || ended ? '' : open.by == by && ownReply != null && ownReply.isNotEmpty ? ownReply : open.reply;
    var age = open == null ? const Duration(days: 1) : at.difference(open.at);
    Duration? madeAge;
    // What she made last came out after that turn: the owner is looking at it now.
    if (made != null && (open == null || made.at.isAfter(open.at)) && !(age <= HaleyContinuation.questionWindow && reply.trimRight().endsWith('?'))) {
      earlier = made.request;
      reply = 'It is ready.';
      age = madeAge = at.difference(made.at);
    }
    if (!ended && made != null && at.difference(made.at) <= HaleyContinuation.madeWindow &&
        (earlier == made.request || open == null) && !reply.trimRight().endsWith('?')) {
      final follow=HaleyContinuation.pictureFollow(made.request,said);
      if(follow!=null) return follow;
    }
    reply = withoutPlace(reply);
    if (earlier == null || !HaleyContinuation.mayContinue(said: said, earlier: earlier, hayleyReply: reply, age: age, madeAge: madeAge)) return said;
    try {
      final whole = HaleyContinuation.read(await ask(
          HaleyContinuation.question(earlier: earlier, hayleyReply: reply, said: said)));
      return whole ?? (madeAge == null ? null : HaleyContinuation.redo(earlier, said)) ?? said;
    } on Object {
      // No model, or too slow: what they want instead, put to the same maker; otherwise the
      // words are taken as they were said.
      return (madeAge == null ? null : HaleyContinuation.redo(earlier, said)) ?? said;
    }
  }
}
