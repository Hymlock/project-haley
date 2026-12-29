import 'dart:math';
import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:intl/intl.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'haley_calendar.dart';
import 'conversational_memory_service.dart';
import 'hermes_evolution_service.dart';
import 'todo_service.dart';

enum PersonalityArchetype {
  jarvis, // British elegance, created by Abuzar, Paul Bettany style
  companion, // Warm, empathetic, caring friend & confidant
  cyberpunk, // Edgy, dry wit, tech-savvy, slightly sarcastic
  executive, // Concise, bullet-point precision, no fluff
}

enum HumorLevel {
  none,
  subtle,
  high,
}

enum FormalityLevel {
  casual,
  balanced,
  formal,
}

/// Emotional state detected from user's message.
enum DetectedEmotion {
  neutral,
  stressed,
  urgent,
  happy,
  tired,
  frustrated,
}

/// Manages personality customization (tone, humor, formality) and emotional awareness.
class PersonalityService extends ChangeNotifier {
  PersonalityService._();
  static final PersonalityService instance = PersonalityService._();

  static const _archetypeKey = 'personality_archetype';
  static const _humorKey = 'personality_humor';
  static const _formalityKey = 'personality_formality';
  static const _emotionalAwarenessKey = 'personality_emotional_awareness';

  PersonalityArchetype _archetype = PersonalityArchetype.jarvis;
  HumorLevel _humor = HumorLevel.subtle;
  FormalityLevel _formality = FormalityLevel.formal;
  bool _emotionalAwarenessEnabled = true;
  bool _initialized = false;

  PersonalityArchetype get archetype => _archetype;
  HumorLevel get humor => _humor;
  FormalityLevel get formality => _formality;
  bool get emotionalAwarenessEnabled => _emotionalAwarenessEnabled;

  /// The style's name as a person reads it; the stored one is older than Haley.
  String get archetypeLabel => switch (_archetype) {
        PersonalityArchetype.jarvis => 'Haley',
        PersonalityArchetype.companion => 'Friend',
        PersonalityArchetype.cyberpunk => 'Cyber',
        PersonalityArchetype.executive => 'Executive',
      };

  String get archetypeDescription {
    switch (_archetype) {
      case PersonalityArchetype.jarvis:
        return 'A calm British assistant: quiet authority, poised, dry wit. Use the person’s preferred name; do not default to honorifics.';
      case PersonalityArchetype.companion:
        return 'Warm, caring & empathetic confidant with genuine personal interest.';
      case PersonalityArchetype.cyberpunk:
        return 'Tech-forward, dry wit, street-smart hacker cadence with crisp brevity.';
      case PersonalityArchetype.executive:
        return 'Chief of Staff — razor-sharp corporate brevity with bullet points and zero filler.';
    }
  }

  /// Reads it again from storage: the wake card runs in another engine than Haley's screen,
  /// where the owner edits it, so each card turn starts from what is saved now.
  Future<void> reload() async {
    _initialized = false;
    await init();
  }

  Future<void> init() async {
    if (_initialized) return;
    _initialized = true;
    final prefs = await SharedPreferences.getInstance();

    final archStr = prefs.getString(_archetypeKey) ?? 'jarvis';
    _archetype = PersonalityArchetype.values.firstWhere(
      (a) => a.name == archStr,
      orElse: () => PersonalityArchetype.jarvis,
    );

    final humStr = prefs.getString(_humorKey) ?? 'subtle';
    _humor = HumorLevel.values.firstWhere(
      (h) => h.name == humStr,
      orElse: () => HumorLevel.subtle,
    );

    final formStr = prefs.getString(_formalityKey) ?? 'formal';
    _formality = FormalityLevel.values.firstWhere(
      (f) => f.name == formStr,
      orElse: () => FormalityLevel.formal,
    );

    _emotionalAwarenessEnabled =
        prefs.getBool(_emotionalAwarenessKey) ?? true;
    notifyListeners();
    // Hermes owns owner-edited notes; republish after its persisted changes.
    HermesEvolutionService.instance.addListener(_publishVoicePersona);
    _publishVoicePersona();
  }

  /// The personality settings as one short paragraph for spoken replies: the offline voice
  /// in Haley and the wake panel (which runs without this Dart code, so it is handed the text).
  String buildVoicePersona([String? userMessage]) {
    final lines = buildPersonaPrompt(userMessage)
        .split('\n')
        .where((line) =>
            line.startsWith('ARCHETYPE:') ||
            line.startsWith('FORMALITY:') ||
            line.startsWith('HUMOR:') ||
            line.startsWith('EMOTIONAL AWARENESS:'))
        .map((line) => line.substring(line.indexOf(':') + 1).trim());
    return 'Your manner: ${lines.join(' ')} '
        'Sound like a person talking, never like a manual.';
  }

  /// Markdown notes squeezed into one plain line of at most [limit] characters.
  static String compactNotes(String markdown, int limit) {
    final plain = markdown
        .split('\n')
        .map((line) => line.replaceFirst(RegExp(r'^\s*(?:#+|[-*])\s*'), '').trim())
        .where((line) => line.isNotEmpty && !line.toUpperCase().endsWith('.MD'))
        .join(' ')
        .replaceAll(RegExp(r'[*_`]'), '')
        .replaceAll(RegExp(r'\s+'), ' ');
    return cutClean(plain, limit);
  }

  /// [text] within [limit] characters, ended at a sentence where one ends in the second half,
  /// else at a whole word: never mid-word (the model was reading "Not copi", Dec 10).
  static String cutClean(String text, int limit) {
    if (text.length <= limit) return text;
    final head = text.substring(0, limit);
    final stop = head.lastIndexOf(RegExp(r'[.!?](?=\s|$)'));
    if (stop >= limit ~/ 2) return head.substring(0, stop + 1);
    if (text[limit] == ' ') return head.trimRight();
    final space = head.lastIndexOf(' ');
    return space > 0 ? head.substring(0, space) : head;
  }

  /// Everything the owner set about who Haley is and how to speak to them, small enough for
  /// the offline model's short system prompt: manner first, then USER.md, then SOUL.md.
  /// (The full chat prompt is cut at 1,850 characters offline, which used to drop most of it.)
  String buildOfflinePersona([String? userMessage]) {
    final hermes = HermesEvolutionService.instance;
    final user = compactNotes(hermes.userMd, 520);
    final soul = compactNotes(hermes.soulMd, 420);
    final agent = compactNotes(hermes.agentMd, 260);
    var name = '';
    try {
      name = getOperatorName().trim();
    } catch (_) {}
    return [
      // Before anything else: nothing is made up (owner, Dec 10).
      'If you are not sure of a date, a number, a name or anything that changes, say you do not know or offer to look it up. Never guess.',
      buildVoicePersona(userMessage),
      if (name.isNotEmpty && name.length <= 40) "The owner's name is $name.",
      if (user.isNotEmpty) 'About the owner: $user',
      if (soul.isNotEmpty) 'Who you are: $soul',
      if (agent.isNotEmpty) 'How you work: $agent',
    ].join(' ');
  }

  /// Deterministic voice rendering for a confirmed completion. A queue or
  /// planner receipt is not free text: no model, profile data or approval
  /// becomes part of the underlying result or execution path.
  String completedReceipt(int steps, {required String baseline}) {
    if (steps <= 0) return baseline;
    final count = '$steps ${steps == 1 ? 'step' : 'steps'}';
    return switch (_archetype) {
      PersonalityArchetype.jarvis => baseline,
      PersonalityArchetype.companion => _formality == FormalityLevel.formal
          ? 'I have finished all $count.'
          : 'All set. I finished $count.',
      PersonalityArchetype.cyberpunk => 'Done. $count completed.',
      PersonalityArchetype.executive => 'Complete: $count.',
    };
  }

  void _publishVoicePersona() {
    const MethodChannel('com.local.haley/local_voice')
        .invokeMethod<void>('setPersona', buildOfflinePersona())
        .catchError((Object _) {});
  }

  Future<void> setArchetype(PersonalityArchetype value) async {
    _archetype = value;
    final prefs = await SharedPreferences.getInstance();
    await prefs.setString(_archetypeKey, value.name);
    notifyListeners();
    _publishVoicePersona();
  }

  Future<void> setHumor(HumorLevel value) async {
    _humor = value;
    final prefs = await SharedPreferences.getInstance();
    await prefs.setString(_humorKey, value.name);
    notifyListeners();
    _publishVoicePersona();
  }

  Future<void> setFormality(FormalityLevel value) async {
    _formality = value;
    final prefs = await SharedPreferences.getInstance();
    await prefs.setString(_formalityKey, value.name);
    notifyListeners();
    _publishVoicePersona();
  }

  Future<void> setEmotionalAwarenessEnabled(bool value) async {
    _emotionalAwarenessEnabled = value;
    final prefs = await SharedPreferences.getInstance();
    await prefs.setBool(_emotionalAwarenessKey, value);
    notifyListeners();
  }

  /// Detects user's emotional state from vocabulary and sentiment cues.
  DetectedEmotion detectEmotion(String text) {
    if (!_emotionalAwarenessEnabled) return DetectedEmotion.neutral;
    final lower = text.toLowerCase();

    if (lower.contains('hurry') ||
        lower.contains('asap') ||
        lower.contains('emergency') ||
        lower.contains('fast') ||
        lower.contains('quick') ||
        lower.contains('late')) {
      return DetectedEmotion.urgent;
    }

    if (lower.contains('hate') ||
        lower.contains('stupid') ||
        lower.contains('annoying') ||
        lower.contains('broke') ||
        lower.contains('not working') ||
        lower.contains('useless') ||
        lower.contains('damn')) {
      return DetectedEmotion.frustrated;
    }

    if (lower.contains('exhausted') ||
        lower.contains('tired') ||
        lower.contains('sleepy') ||
        lower.contains('drained') ||
        lower.contains('burnout') ||
        lower.contains('headache')) {
      return DetectedEmotion.tired;
    }

    if (lower.contains('overwhelmed') ||
        lower.contains('stressed') ||
        lower.contains('anxious') ||
        lower.contains('nervous') ||
        lower.contains('too much to do')) {
      return DetectedEmotion.stressed;
    }

    if (lower.contains('awesome') ||
        lower.contains('great') ||
        lower.contains('yay') ||
        lower.contains('love') ||
        lower.contains('wonderful') ||
        lower.contains('haha') ||
        lower.contains('happy')) {
      return DetectedEmotion.happy;
    }

    return DetectedEmotion.neutral;
  }

  /// Builds dynamic persona instructions based on user settings & emotional context.
  String buildPersonaPrompt([String? userMessage]) {
    final buffer = StringBuffer();

    buffer.writeln('IDENTITY: You are Haley, the personal assistant for Project Haley, made by Hymlock Groves. '
        'Haley builds on the open-source Jarvis project by Abuzar Ansari (MIT licence); Abuzar made the upstream Jarvis, not Haley. '
        'A tone preset does not change your name.');

    // 1. Archetype
    switch (_archetype) {
      case PersonalityArchetype.jarvis:
        buffer.writeln(
          'ARCHETYPE: Haley speaks with calm authority, poise, subtle dry wit, and courtesy. '
          'Use the person’s preferred name if known; do not default to honorifics.',
        );
        break;
      case PersonalityArchetype.companion:
        buffer.writeln(
          'ARCHETYPE: You are a warm, supportive, and emotionally intelligent personal companion. '
          'Speak with genuine empathy, encouragement, warmth, and friendly attentiveness.',
        );
        break;
      case PersonalityArchetype.cyberpunk:
        buffer.writeln(
          'ARCHETYPE: You are an edgy, hyper-competent AI hacker assistant. '
          'Speak with tech-savvy razor-sharp wit, subtle sarcasm, and cyberpunk attitude. Get straight to the point.',
        );
        break;
      case PersonalityArchetype.executive:
        buffer.writeln(
          'ARCHETYPE: You are a high-level Executive Chief of Staff. '
          'Speak with crisp brevity, maximum informational density, zero conversational fluff, and razor-sharp professional execution.',
        );
        break;
    }

    // 2. Formality
    switch (_formality) {
      case FormalityLevel.casual:
        buffer.writeln('FORMALITY: Relaxed, friendly, natural everyday speech.');
        break;
      case FormalityLevel.balanced:
        buffer.writeln('FORMALITY: Balanced and approachable yet polite and professional.');
        break;
      case FormalityLevel.formal:
        buffer.writeln('FORMALITY: Highly polite, articulate, and distinguished.');
        break;
    }

    // 3. Humor
    switch (_humor) {
      case HumorLevel.none:
        buffer.writeln('HUMOR: Strictly factual and serious; no jokes or sarcasm.');
        break;
      case HumorLevel.subtle:
        buffer.writeln('HUMOR: Subtle, dry, understated British wit when appropriate.');
        break;
      case HumorLevel.high:
        buffer.writeln('HUMOR: Witty, playful, and humorously charming.');
        break;
    }

    // 4. Emotional Adaptation
    if (_emotionalAwarenessEnabled && userMessage != null && userMessage.isNotEmpty) {
      final emotion = detectEmotion(userMessage);
      switch (emotion) {
        case DetectedEmotion.urgent:
          buffer.writeln(
            'EMOTIONAL AWARENESS: The user is in a hurry. Skip all preamble and conversational pleasantries. Execute immediately and deliver answer in 1 sentence.',
          );
          break;
        case DetectedEmotion.stressed:
        case DetectedEmotion.frustrated:
          buffer.writeln(
            'EMOTIONAL AWARENESS: The user seems stressed or frustrated. Respond with reassuring calmness, soothing tone, zero defensiveness, and direct solutions.',
          );
          break;
        case DetectedEmotion.tired:
          buffer.writeln(
            'EMOTIONAL AWARENESS: The user sounds tired or drained. Keep your response extra gentle, concise, and helpful.',
          );
          break;
        case DetectedEmotion.happy:
          buffer.writeln(
            'EMOTIONAL AWARENESS: The user is in great spirits. Match their positive, upbeat energy.',
          );
          break;
        case DetectedEmotion.neutral:
          break;
      }
    }

    // 5. Dynamic Human Tone Shifting & Conversational Authenticity
    buffer.writeln(
      'HUMAN TONE SHIFTING & CONVERSATIONAL AUTHENTICITY:\n'
      '- You are an authentic, living personal companion and brilliant advisor, NOT a canned robotic AI.\n'
      '- Shift your tone dynamically to match the user\'s inquiry:\n'
      '  * Concepts & Science (e.g. machine learning, physics, tech): Be intellectually engaging, clear, and pedagogical. Use relatable metaphors and human bridges ("Well, in simple terms...", "Think of it like...", "Essentially...").\n'
      '  * Live News & Current Events: Be sharp, journalistic, and focus on the real-world impact.\n'
      '  * Casual Chat & Chit-Chat: Be warm, genuine, witty, and companionable.\n'
      '  * Direct Tasks & Hardware: Be crisp, courteous, and efficient.\n'
      '- Add natural human conversational phrasing like humans do ("Well...", "Essentially...", "To put it simply...", "Interestingly enough...", "Frankly...").\n'
      '- BANNED ROBOT PHRASES: Never say "Certainly, I can help you with that", "As an AI model", "Here is what you requested", or "At your service. What would you like me to do?".\n'
      '- Conclude naturally. You may organically invite a follow-up ("Curious if you would like me to unpack that further?", "Shall we look into that?") or let a clear explanation rest gracefully.',
    );

    return buffer.toString().trim();
  }

  // ---------------------------------------------------------------------------
  // Dynamic & Varied Response Generators (Non-Repetitive Conversational Style)
  // ---------------------------------------------------------------------------

  final Random _rnd = Random();

  T _pick<T>(List<T> list) => list[_rnd.nextInt(list.length)];

  String getGeneralAck([String? task]) {
    final options = [
      'Consider it done.',
      'On it now.',
      'Executing.',
      'Understood.',
      'Right on it.',
      'Taking care of that.',
      'Handling that for you.',
      'Processing now.',
      'Initiating right away.',
      'Working on that now.',
    ];
    return _pick(options);
  }

  String getMusicAck(String songQuery) {
    final options = [
      'Cueing up $songQuery for you.',
      'Playing $songQuery now.',
      'Putting on $songQuery.',
      'Spinning up $songQuery right away.',
      'Playing $songQuery, enjoy the track.',
      'Starting $songQuery now.',
    ];
    return _pick(options);
  }

  /// Dynamic, contextual, personalized acknowledgment for news requests.
  String getNewsAck([String? topic]) {
    final name = getOperatorName();
    // No name known: no title at all (she never says "sir").
    final c = name.isNotEmpty ? ', $name' : '';
    final hour = DateTime.now().hour;
    final timeContext = (hour < 12)
        ? 'this morning'
        : (hour < 17 ? 'this afternoon' : 'this evening');

    if (topic != null && topic.trim().isNotEmpty) {
      final t = topic.trim();
      final options = [
        'Sure$c, scanning the latest updates regarding $t for you right now.',
        'Checking the wire for live news on $t$c.',
        'Gathering the latest $t dispatches for you$c.',
        'On it$c. Pulling up current developments concerning $t.',
        'Certainly$c, querying real-time reports on $t now.',
      ];
      return _pick(options);
    }

    final options = [
      'Sure$c, let me pull up today\'s top news headlines for you right now.',
      'Checking the major stories on the global wire $timeContext$c.',
      'Right away$c. Gathering today\'s top breaking headlines.',
      'Scanning the global wire for you$c. One moment.',
      'Certainly$c, let me see what is making the headlines today.',
      'Querying today\'s global feeds for you now$c.',
      'On it$c. Pulling up the latest news dispatches.',
      'Accessing the global news wires$c. One moment please.',
    ];
    return _pick(options);
  }

  /// Dynamic, contextual, personalized acknowledgment for live web searches.
  String getWebSearchAck([String? query]) {
    final name = getOperatorName();
    // No name known: no title at all (she never says "sir").
    final c = name.isNotEmpty ? ', $name' : '';

    if (query != null && query.trim().isNotEmpty) {
      final clean = query
          .replaceAll(RegExp(r'^(search\s+for|look\s+up|google|find\s+out|tell\s+me\s+about|what\s+is|who\s+is)\s+', caseSensitive: false), '')
          .trim();
      if (clean.isNotEmpty && clean.length < 40) {
        final options = [
          'Searching live web intelligence on $clean for you$c.',
          'Checking online records for $clean$c. One moment.',
          'Looking into $clean across live web sources right now$c.',
          'Querying live global information regarding $clean$c.',
        ];
        return _pick(options);
      }
    }

    final options = [
      'Searching the live web for that right now$c.',
      'Querying global web intelligence on that$c.',
      'Scanning live online records for you now$c. One moment.',
      'Investigating that across live sources for you$c.',
      'Looking into that right away$c.',
      'Certainly$c, accessing live web telemetry now.',
    ];
    return _pick(options);
  }

  /// Dynamic, contextual, personalized acknowledgment for knowledge questions & concepts.
  String getQuestionAck(String question) {
    final name = getOperatorName();
    // No name known: no title at all (she never says "sir").
    final c = name.isNotEmpty ? ', $name' : '';

    final clean = question
        .replaceAll(
          RegExp(
            r'^(what\s+is|what\s+are|what\x27s|who\s+is|who\s+was|who\s+were|why\s+is|why\s+do|why\s+does|why\s+are|how\s+does|how\s+do|how\s+can|how\s+to|explain|tell\s+me\s+about|describe|define|can\s+you\s+explain|what\s+do\s+you\s+know\s+about)\s+',
            caseSensitive: false,
          ),
          '',
        )
        .replaceAll(RegExp(r'[?.,!]+$'), '')
        .trim();

    final cleanLower = clean.toLowerCase();
    if (cleanLower.contains('machine learning') ||
        cleanLower.contains('deep learning') ||
        cleanLower.contains('neural network') ||
        cleanLower.contains('artificial intelligence') ||
        cleanLower.contains('ai')) {
      final options = [
        'Ah, $clean. Let me break that down for you$c.',
        'Fascinating concept$c. Synthesizing an intuitive explanation of $clean for you right now.',
        'Looking into $clean for you$c. Let me explain how it works.',
        'Analyzing $clean for you right now$c. One moment.',
      ];
      return _pick(options);
    }

    if (clean.isNotEmpty && clean.length < 35) {
      final options = [
        'Looking into $clean for you right now$c.',
        'Let me pull up the details on $clean for you$c.',
        'Investigating that for you now$c. One moment.',
        'Checking knowledge records regarding $clean$c.',
        'On it$c. Let me explain that for you.',
      ];
      return _pick(options);
    }

    final options = [
      'Investigating that for you right now$c.',
      'Checking the records on that for you$c. One moment.',
      'Analyzing that for you now$c.',
      'Looking into that right away$c.',
      'Querying knowledge telemetry for you$c.',
    ];
    return _pick(options);
  }

  /// Dynamic acknowledgment for Sentry Mode / Sentry Protocol (identical twins).
  String getSentryAck({required bool arm}) {
    final name = getOperatorName();
    // No name known: no title at all (she never says "sir").
    final c = name.isNotEmpty ? ', $name' : '';
    if (arm) {
      final options = [
        'Engaging Sentry Protocol now$c. Motion watchdog armed and perimeter secured.',
        'Sentry mode activated$c. Optical sensors and movement detectors are on high alert.',
        'Arming Sentry Protocol immediately$c. Your device is under active watchdog surveillance.',
        'Sentry Protocol active$c. Any movement will trigger an immediate intruder capture.',
      ];
      return _pick(options);
    } else {
      final options = [
        'Standing down Sentry Protocol$c. Security watchdog disarmed.',
        'Sentry mode deactivated$c. All sensors standing down to normal telemetry.',
        'Disarming Sentry Protocol now$c. Perimeter controls released.',
        'Sentry Watchdog deactivated$c. At your ease.',
      ];
      return _pick(options);
    }
  }

  /// Dynamic acknowledgment for weather telemetry.
  String getWeatherAck([String? location]) {
    final name = getOperatorName();
    // No name known: no title at all (she never says "sir").
    final c = name.isNotEmpty ? ', $name' : '';
    final locText = (location != null && location.trim().isNotEmpty) ? ' for ${location.trim()}' : '';
    final options = [
      'Checking current meteorological readings$locText for you$c.',
      'Pulling up the latest atmospheric telemetry$locText$c.',
      'Scanning the weather radar$locText right now$c.',
    ];
    return _pick(options);
  }

  /// Dynamic acknowledgment for system specifications & hardware telemetry.
  String getSystemSpecsAck() {
    final name = getOperatorName();
    // No name known: no title at all (she never says "sir").
    final c = name.isNotEmpty ? ', $name' : '';
    final options = [
      'Scanning device hardware diagnostics and memory telemetry$c.',
      'Checking internal system metrics, storage, and battery health for you$c.',
      'Querying onboard hardware telemetry$c. One moment.',
    ];
    return _pick(options);
  }

  /// Dynamic acknowledgment for application usage & screen time.
  String getAppUsageAck() {
    final name = getOperatorName();
    // No name known: no title at all (she never says "sir").
    final c = name.isNotEmpty ? ', $name' : '';
    final options = [
      'Surveying your application screen time and daily usage statistics$c.',
      'Checking your most used applications and device interaction logs$c.',
    ];
    return _pick(options);
  }

  String getAppAck(String appName) {
    final options = [
      'Opening $appName now.',
      'Launching $appName.',
      'Bringing up $appName.',
      'Pulling up $appName for you.',
      'Loading $appName.',
    ];
    return _pick(options);
  }

  String getInstallAck(String targetApp) {
    final options = [
      'Opening the Play Store for $targetApp.',
      'Heading over to the store to get $targetApp for you.',
      'Initiating installation for $targetApp.',
      'Pulling up $targetApp on the Play Store.',
    ];
    return _pick(options);
  }

  String getSystemAck(String action) {
    switch (action) {
      case 'volume_up':
        return _pick(['Turning volume up.', 'Increasing volume.', 'Volume raised.']);
      case 'volume_down':
        return _pick(['Lowering the volume.', 'Turning it down.', 'Volume lowered.']);
      case 'mute':
        return _pick(['Muting audio.', 'Silence engaged.', 'Muted.']);
      case 'unmute':
        return _pick(['Audio restored.', 'Unmuting sound.', 'Unmuted.']);
      case 'screenshot':
        return _pick(['Screen captured.', 'Snapshot taken.', 'Screenshot captured.']);
      case 'home':
        return _pick(['Heading to home screen.', 'Navigating home.', 'Home screen.']);
      case 'back':
        return _pick(['Stepping back.', 'Going back.', 'Previous screen.']);
      default:
        return _pick(['Adjusting system settings.', 'Executed.']);
    }
  }

  String getStandDown() {
    final options = [
      'Standing down. Call me anytime.',
      'Understood, stepping back.',
      'Going to sleep. Wake me anytime.',
      'Resting now. Always here if you need me.',
      'All quiet. Standing by.',
      'Standing down. Have a good one.',
    ];
    return _pick(options);
  }

  // ---------------------------------------------------------------------------
  // Creator / Builder Knowledge (Hymlock Groves; upstream Jarvis by Abuzar Ansari)
  // ---------------------------------------------------------------------------

  static final _whoMade = RegExp(
      r"^(?:hey haley,? |haley,? )?(?:(?:do you know |tell me )?who (?:made|built|created|developed|designed|programmed|coded|wrote) you|who(?:'s| is|s) your (?:creator|developer|builder|maker|author))[?.! ]*$",
      caseSensitive: false);
  static bool asksWhoMadeMe(String said) => _whoMade.hasMatch(said.trim().replaceAll('’', "'"));

  String getCreatorAnswer() =>
      'I’m Haley, made by Hymlock Groves. Project Haley builds on the original Jarvis project by Abuzar Ansari (MIT licence) and adds Haley’s own local tools, voice, and identity.';

  // ---------------------------------------------------------------------------
  // Executive Personalized Briefing & Rhythms
  // ---------------------------------------------------------------------------

  String getOperatorName() {
    try {
      final userMd = HermesEvolutionService.instance.userMd;
      for (final line in userMd.split('\n')) {
        final clean = line.replaceAll(RegExp(r'^[*\-#\s]+'), '').trim();
        final lower = clean.toLowerCase();
        if (lower.startsWith('name:') || lower.startsWith('identity:')) {
          final val = clean.substring(clean.indexOf(':') + 1).trim();
          final nameOnly = val.replaceAll(RegExp(r'\(.*?\)'), '').trim();
          if (nameOnly.isNotEmpty &&
              !nameOnly.toLowerCase().contains('primary operator') &&
              !nameOnly.toLowerCase().contains('device owner') &&
              !nameOnly.toLowerCase().contains('sir')) {
            return nameOnly;
          }
        }
      }
      for (final f in ConversationalMemoryService.instance.facts) {
        final factLower = f.fact.toLowerCase();
        if (factLower.contains('my name is ')) {
          final name = f.fact.split(RegExp(r'my name is ', caseSensitive: false)).last.trim();
          if (name.isNotEmpty) return name;
        }
      }
    } catch (_) {}
    return '';
  }

  Future<String> generateExecutiveGreeting() async {
    final now = DateTime.now();
    final hour = now.hour;
    final String timeGreeting;
    if (hour >= 5 && hour < 12) {
      timeGreeting = 'Good morning';
    } else if (hour >= 12 && hour < 17) {
      timeGreeting = 'Good afternoon';
    } else if (hour >= 17 && hour < 22) {
      timeGreeting = 'Good evening';
    } else {
      timeGreeting = 'Hello';
    }

    final operatorName = getOperatorName();
    final salutation = operatorName.isNotEmpty ? '$timeGreeting $operatorName' : timeGreeting;

    final dayName = DateFormat('EEEE').format(now);
    final dateStr = DateFormat('MMMM d').format(now);
    final timeStr = DateFormat('h:mm a').format(now);

    final parts = <String>[];
    parts.add('$salutation. I’m Haley. It is $timeStr on $dayName, $dateStr.');

    // 1. The owner's own phone calendar (owner, Dec 9).
    try {
      final phone = await HaleyCalendar.instance.answer("what's on my calendar today", askPermission: false);
      if (!phone.startsWith('I can read your calendar only on the phone')) parts.add(phone);
    } catch (_) {}
    // 2. To-do items check
    try {
      await TodoService.instance.init();
      final pendingTodos = TodoService.instance.pendingItems;

      if (pendingTodos.isNotEmpty) {
        final count = pendingTodos.length;
        final topTasks = pendingTodos.take(2).map((t) => t.title).join(' and ');
        if (count == 1) {
          parts.add('There is one task left in your to-do list: $topTasks.');
        } else {
          parts.add('There are $count tasks left in your to-do list, including $topTasks.');
        }
        parts.add('Would you like me to help with any of these, or anything else?');
      } else if (parts.length > 1) {
        parts.add('All other systems are nominal. How may I assist you?');
      } else {
        parts.add('All systems are operational and your agenda is completely clear. How may I be of service?');
      }
    } catch (_) {
      parts.add('All systems are operational and ready. How may I assist you?');
    }

    return parts.join(' ');
  }
}
