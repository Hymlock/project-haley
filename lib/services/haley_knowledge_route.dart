import 'haley_intercepts.dart';
import 'haley_reply_claims.dart';

/// One definition of the legacy screen conversation prefix and its knowledge
/// answer. Dedicated device/owner tools retain priority, and the caller owns
/// the online switch, presentation, dialogue history, and lifecycle.
abstract final class HaleyKnowledgeRoute {
  static final _lead = RegExp(
    r'^(what\s+is|what\s+are|what\x27s|who\s+is|who\s+was|who\s+were|why\s+is|why\s+do|why\s+does|why\s+are|how\s+does|how\s+do|how\s+can|how\s+to|explain|tell\s+me\s+about|describe|define|can\s+you\s+explain|what\s+do\s+you\s+know\s+about)\b',
    caseSensitive: false,
  );
  static final _ownerData = RegExp(
    r"\b(?:calendar|my (?:schedule|agenda|appointments?|meetings?|reminders?|notes?|to-?dos?|tasks?|day))\b",
  );
  static final _myQuestion = RegExp(r"^what(?:'s|s| is| are) my\b");

  static bool mightMatch(String said) {
    final lower = said.toLowerCase();
    return _lead.hasMatch(said) &&
        !const [
          'what time',
          'what day',
          'what date',
          'what song',
          'what is on my screen',
          'what is this',
          'what do you see',
          'battery',
        ].any((cue) => lower.contains(cue)) &&
        !_ownerData.hasMatch(lower);
  }

  static bool wants(String said, {required bool hasTool}) =>
      !hasTool && mightMatch(said) && !_myQuestion.hasMatch(said.toLowerCase());

  static String topicFor(String said) {
    final prefix = _lead.firstMatch(said);
    final rest = prefix == null ? '' : said.substring(prefix.end);
    final body = rest.isNotEmpty && rest.trimLeft() != rest ? rest : said;
    final topic = body.replaceAll(RegExp(r'[?.,!]+$'), '').trim();
    return topic.isEmpty ? said : topic;
  }

  static TurnAnswerer answerer({
    required bool hasTool,
    required bool Function() onlineAllowed,
    required Future<void> Function(String said) acknowledge,
    required Future<String> Function(String topic) search,
    required Future<void> Function(String said) beforeReply,
    required Future<String> Function(String said, String source) fromTool,
    required Future<String> Function(String said) fromChat,
  }) => TurnAnswerer('knowledge', (said) async {
    if (!wants(said, hasTool: hasTool)) return null;
    final spoke = acknowledge(said);
    final source = onlineAllowed() ? await search(topicFor(said)) : '';
    await beforeReply(said);
    final found = source.trim().isNotEmpty;
    final reply = found ? fromTool(said, source) : fromChat(said);
    await spoke;
    final words = await reply;
    return HaleyTurnResult(
      found ? words : HaleyReplyClaims.filter(words, question: said),
    );
  });
}
