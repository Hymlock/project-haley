import 'ai_service.dart';
import 'commute_traffic_service.dart';
import 'jarvis_tools_service.dart';
import 'haley_experience.dart';
import 'settings_service.dart';

/// The news, the weather and a web search, answered from what the tool found: the same words on her
/// own screen and on the wake card. Who asks checks first that online features are on.
abstract final class HaleyLookUp {
  static const kinds = {
    JarvisIntentType.news,
    JarvisIntentType.weather,
    JarvisIntentType.webSearch,
  };

  static final _judge = RegExp(
    r'\b(?:need|should|bring|wear|take|jacket|coat|umbrella|sweater|shorts|good day|nice enough|warm enough|cold enough)\b',
    caseSensitive: false,
  );

  /// The screen and wake card bind the same destination before asking for
  /// traffic. Mere uses of "traffic" don't make this a commute.
  static JarvisIntent? commuteRequest(String said) =>
      CommuteTrafficService.wants(said)
      ? JarvisIntent(
          type: JarvisIntentType.commute,
          spoken: '',
          toolArg: CommuteTrafficService.placeIn(said),
        )
      : null;

  /// Screen-only recognition fallback. The selected news or web capability
  /// is the same one that also handles the card and later model intent.
  static JarvisIntent? screenShortcut(
    String said, {
    required bool onlineAllowed,
  }) {
    if (!onlineAllowed) return null;
    final lower = said.toLowerCase();
    if (lower.contains('news') ||
        lower.contains('headline') ||
        lower.contains('what happened today') ||
        lower.contains('what is happening in the world')) {
      final topic = const [
        'tech',
        'technology',
        'sports',
        'cricket',
        'football',
        'business',
        'crypto',
        'world',
        'science',
        'politics',
        'ai',
        'space',
      ].where(lower.contains).firstOrNull;
      return JarvisIntent(
        type: JarvisIntentType.news,
        spoken: '',
        toolArg: topic,
      );
    }
    if (!searchAsked(lower)) return null;
    final trimmed = said
        .replaceFirst(
          RegExp(
            r'^(search\s+for|search\s+the\s+web\s+for|search\s+online\s+for|search|look\s+up|google|find\s+out|tell\s+me\s+about|check\s+online\s+for)\s+',
            caseSensitive: false,
          ),
          '',
        )
        .trim();
    return JarvisIntent(
      type: JarvisIntentType.webSearch,
      spoken: '',
      toolArg: trimmed.isEmpty ? said : trimmed,
    );
  }

  static Future<String> answer(
    JarvisIntent intent,
    String said, {
    List<Map<String, String>> history = const [],
    void Function()? onEvidence,
    Future<String> Function(String? topic)? readNews,
    Future<String> Function(String query)? search,
    Future<String> Function(String evidence)? respond,
    Future<String> Function(String? place)? readCommute,
  }) async {
    final settings = SettingsService.instance;
    await settings.reloadFlags();
    final epoch = settings.onlineTurn;
    Future<String?> refusal() async {
      await settings.reloadFlags();
      if (HaleyExperience.locked) return 'Unlock your phone first.';
      if (!settings.onlineAllowed || settings.localFirstPrivacyMode) return JarvisToolsService.webOff;
      if (settings.onlineTurn != epoch) return 'Online permissions changed. Ask again for a new lookup.';
      return null;
    }
    if (await refusal() case final denied?) return denied;
    final tools = JarvisToolsService.instance;
    Future<String> told(String found) async {
      if (await refusal() case final denied?) return denied;
      onEvidence?.call();
      final reply = await (respond?.call(found) ??
          AiService.instance.answerWithToolResult(
            userQuestion: said,
            toolResult: found,
            history: history,
            refusal: refusal,
          ));
      return await refusal() ?? reply;
    }

    switch (intent.type) {
      case JarvisIntentType.commute:
        final result = readCommute != null
            ? await readCommute(intent.toolArg)
            : (await CommuteTrafficService.instance.checkCommute(
                destination: intent.toolArg,
              )).spokenSummary;
        return await refusal() ?? result;
      case JarvisIntentType.news:
        return told(await (readNews ?? tools.getLiveNews)(intent.toolArg));
      case JarvisIntentType.weather:
        final found = await tools.getWeather(intent.toolArg ?? '');
        if (await refusal() case final denied?) return denied;
        // The weather itself is the tool's own sentence, said as it is: no model in between
        // (owner's phone, Dec 10: "I searched, but I could not find a clear answer" when the
        // model could not be asked). Only a judgement ("do I need a jacket") goes to the model,
        // and the tool's sentence still stands if it gives nothing.
        if (found.trim().isNotEmpty && !_judge.hasMatch(said)) return found;
        final judged = await told(found);
        return found.trim().isNotEmpty && judged.startsWith('I searched, but')
            ? found
            : judged;
      default:
        return told(await (search ?? tools.searchWeb)(intent.toolArg ?? said));
    }
  }
}
