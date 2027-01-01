import 'dart:async';
import 'dart:convert';

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:flutter/widgets.dart' show AppLifecycleState, WidgetsBinding;
import 'package:intl/intl.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'ai_service.dart';
import 'calendar_reminder_service.dart';
import 'commute_traffic_service.dart';
import 'conversational_memory_service.dart';
import 'jarvis_service.dart';
import 'jarvis_tools_service.dart';
import 'haley_experience.dart';
import 'settings_service.dart';
import 'todo_service.dart';

class ProactiveSuggestion {
  final String id;
  final String title;
  final String description;
  final String actionGoal;
  final String spokenPrompt;
  final String actionLabel;
  final DateTime timestamp;

  const ProactiveSuggestion({
    required this.id,
    required this.title,
    required this.description,
    required this.actionGoal,
    required this.spokenPrompt,
    this.actionLabel = 'Execute',
    required this.timestamp,
  });
}

/// Advanced Jarvis-level intelligence:
/// - Proactive autonomous suggestions & scheduled voice prompts.
/// - Anticipates user needs based on temporal, calendar & battery context.
/// - Hands-free conversational confirmation daemon.
/// - Continuous preference learning.
/// - Multi-step agentic task planning.
/// - Vision: Screen & UI visual understanding.
class ProactiveAgentService extends ChangeNotifier {
  ProactiveAgentService._();
  static final ProactiveAgentService instance = ProactiveAgentService._();

  ProactiveSuggestion? _currentSuggestion;
  ProactiveSuggestion? get currentSuggestion => _currentSuggestion;

  Timer? _monitorTimer;

  bool get isMonitoring => _monitorTimer != null;

  /// Starts the autonomous periodic monitor daemon (runs every 45 seconds).
  void startProactiveMonitor({Duration interval = const Duration(seconds: 45)}) {
    _monitorTimer?.cancel();
    _monitorTimer = Timer.periodic(interval, (_) {
      unawaited(checkAndTriggerProactiveAlert());
    });
  }

  /// Stops the periodic monitor daemon.
  void stopProactiveMonitor() {
    _monitorTimer?.cancel();
    _monitorTimer = null;
  }

  /// Clears deduplication cache (useful for testing or day transitions).
  Future<void> clearDeduplicationHistory() async {
    await (await SharedPreferences.getInstance()).remove(_saidKey);
  }

  /// What was said in the last day, kept so a restart does not ask the same thing again.
  static const _saidKey = 'haley_proactive_said';

  /// Kept with both engines in mind: her screen and the card each read what the other has said.
  Future<Map<String, int>> _said() async {
    try {
      final prefs = await SharedPreferences.getInstance();
      await prefs.reload();
      final raw = jsonDecode(prefs.getString(_saidKey) ?? '{}') as Map;
      final day = DateTime.now().subtract(const Duration(days: 1)).millisecondsSinceEpoch;
      return {for (final e in raw.entries) if (e.value is int && e.value as int > day) '${e.key}': e.value as int};
    } on Object {
      return {};
    }
  }

  Future<void> _markSaid(String id) async {
    final said = await _said();
    said[id] = DateTime.now().millisecondsSinceEpoch;
    await (await SharedPreferences.getInstance()).setString(_saidKey, jsonEncode(said));
  }

  static bool _tooSoon(Map<String, int> said) =>
      said.values.any((at) => DateTime.now().millisecondsSinceEpoch - at < const Duration(minutes: 15).inMilliseconds);

  ({ProactiveSuggestion suggestion, String receipt})? _voiceDue;
  int _reminderRequest = 0;
  bool _evaluatingForeground = false;

  static bool _promptEnabled(SettingsService s, String id) => switch (id.split('_').first) {
        'commute' => s.proactiveCommuteEnabled,
        'meeting' => s.proactiveMeetingReminders,
        'battery' => s.proactiveBatteryAlert,
        'night' => s.proactiveNightModePrompt,
        'study' => s.proactiveStudyPrompt,
        'todo' => s.proactiveTaskReminderPrompt,
        'morning' => s.proactiveMorningBriefingPrompt,
        _ => false,
      };

  /// With her screen closed (HaleyAway.java): what is due now and was not said yet, or null.
  /// [locked]: nothing that names what it is about, as anyone could read it on the lock screen.
  Future<Map<String, Object?>?> due({required bool locked, bool forVoice = false, DateTime? now}) async {
    final request = ++_reminderRequest;
    _voiceDue = null;
    final settings = SettingsService.instance;
    await settings.reread();
    if (!settings.jarvisAutoSpeakEnabled) return null;
    final said = await _said();
    if (_tooSoon(said)) return null;
    final at = now ?? DateTime.now();
    if (locked && settings.proactiveMeetingReminders) {
      final begin = await CalendarReminderService.instance.nextBegin(const Duration(minutes: 30));
      if (begin != null && !said.keys.any((id) => id.startsWith('meeting_') && id.endsWith('_$begin'))) {
        await settings.reread();
        if (request != _reminderRequest || !settings.jarvisAutoSpeakEnabled || !settings.proactiveMeetingReminders) return null;
        final when = DateFormat('h:mm a').format(DateTime.fromMillisecondsSinceEpoch(begin));
        return {'id': 'meeting_at_$begin', 'notice': 'Something on your calendar starts at $when.', 'locked': true};
      }
    }
    if (settings.proactiveTaskReminderPrompt) await TodoService.instance.refresh();
    final s = await evaluateProactiveNeeds(nowOverride: now, skip: said.keys.toSet());
    await settings.reread();
    if (s == null || request != _reminderRequest ||
        !settings.jarvisAutoSpeakEnabled || !_promptEnabled(settings, s.id)) return null;
    final voice = !locked && forVoice;
    final receipt = voice ? '${DateTime.now().microsecondsSinceEpoch}-$request' : null;
    if (receipt != null) _voiceDue = (suggestion: s, receipt: receipt);
    return {
      'id': s.id,
      if (voice) 'spoken': s.spokenPrompt,
      if (receipt != null) 'receipt': receipt,
      'notice': !locked
          ? '${s.title}. ${s.description}'
          : s.id.startsWith('battery_') ? 'Your battery is low.' : 'Haley has a reminder for you. Unlock your phone to see it.',
      'locked': locked,
      'at': at.millisecondsSinceEpoch,
    };
  }

  /// Both notification and voice receipts deduplicate. Only the exact
  /// receipt from an actual spoken/card prompt can offer a later yes.
  Future<({String words, String goal})?> told(String id, {String? voiceReceipt}) async {
    final pending = _voiceDue;
    final matched = pending != null && pending.suggestion.id == id &&
        voiceReceipt != null && pending.receipt == voiceReceipt;
    if (matched || (voiceReceipt == null && pending?.suggestion.id == id)) _voiceDue = null;
    final request = _reminderRequest;
    await _markSaid(id);
    if (!matched) return null;
    final settings = SettingsService.instance;
    await settings.reread();
    final s = pending!.suggestion;
    if (request != _reminderRequest || !settings.jarvisAutoSpeakEnabled ||
        !settings.proactiveVoiceConfirmationEnabled || !_promptEnabled(settings, s.id) ||
        HaleyExperience.locked) return null;
    return (words: s.spokenPrompt, goal: s.actionGoal);
  }

  /// Her card is up, or a conversation has the microphone.
  Future<bool> _cardTalking() async {
    try {
      return await const MethodChannel('haley/bubble').invokeMethod<bool>('cardUp') ?? false;
    } on Object {
      return false; // no phone side here
    }
  }

  /// Evaluates context to generate an intelligent proactive recommendation.
  /// Optional [nowOverride] allows deterministic unit testing across any hour of the day.
  Future<ProactiveSuggestion?> evaluateProactiveNeeds({DateTime? nowOverride, Set<String> skip = const {}}) async {
    await null; // asked while a screen is being built: its listeners are told afterwards
    final now = nowOverride ?? DateTime.now();

    // 1. Proactive Meeting Commute Departure Warning (High urgency)
    if (SettingsService.instance.proactiveCommuteEnabled) {
      try {
        final commute = await CommuteTrafficService.instance.checkUpcomingMeetingCommute();
        if (commute != null && commute.isUrgent) {
          final dedupId = 'commute_${commute.destination}';
          _currentSuggestion = skip.contains(dedupId) ? null : ProactiveSuggestion(
          id: dedupId,
            title: 'Departure Alert: ${commute.destination}',
            description: commute.spokenSummary,
            // The yes checks the drive to this place, not the drive to work (review Dec 30, #38).
            actionGoal: 'drive time to ${commute.destination}',
            spokenPrompt: commute.spokenSummary,
            actionLabel: 'View Route',
            timestamp: now,
          );
          if (_currentSuggestion != null) {
            notifyListeners();
            return _currentSuggestion;
          }
        }
      } catch (_) {}
    }

    // 2. Upcoming Meeting / Calendar Alert (15 - 30 minutes prior)
    if (SettingsService.instance.proactiveMeetingReminders) {
      try {
        final upcomingMeetings = await CalendarReminderService.instance.soon(now, const Duration(minutes: 30));

        if (upcomingMeetings.isNotEmpty) {
          final meeting = upcomingMeetings.first;
          final timeStr = DateFormat('h:mm a').format(meeting.dateTime);
          final hasLoc = meeting.location != null && meeting.location!.trim().isNotEmpty;
          final spoken = hasLoc
              ? "Pardon the interruption. You have an upcoming event, '${meeting.title}', at $timeStr located at ${meeting.location}. Would you like me to check the drive there?"
              : "Pardon the interruption. You have an upcoming event, '${meeting.title}', scheduled for $timeStr. Would you like me to prepare your briefing?";

          final begin = meeting.dateTime.millisecondsSinceEpoch;
          // Told already on the lock screen, without its name: not told twice.
          final dedupId = skip.contains('meeting_at_$begin') ? 'meeting_at_$begin' : 'meeting_${meeting.id}';
          _currentSuggestion = skip.contains(dedupId) ? null : ProactiveSuggestion(
          id: dedupId,
            title: 'Upcoming Meeting: ${meeting.title}',
            description: 'Scheduled for $timeStr${hasLoc ? ' (${meeting.location})' : ''}.',
            actionGoal: hasLoc ? 'drive time to ${meeting.location!.trim()}' : 'Show calendar',
            spokenPrompt: spoken,
            actionLabel: 'Review',
            timestamp: now,
          );
          if (_currentSuggestion != null) {
            notifyListeners();
            return _currentSuggestion;
          }
        }
      } catch (_) {}
    }

    // 3. Critical Battery check (< 20%)
    if (SettingsService.instance.proactiveBatteryAlert) {
      try {
        final battery = await JarvisToolsService.instance.getBatteryStatus();
        final level = battery['level'] as int;
        final isCharging = battery['isCharging'] as bool;
        if (level > 0 && level <= 20 && !isCharging) {
          final dedupId = 'battery_${now.year}_${now.month}_${now.day}_${level <= 10 ? '10' : '20'}';
          _currentSuggestion = skip.contains(dedupId) ? null : ProactiveSuggestion(
          id: dedupId,
            title: 'Power Telemetry Critical ($level%)',
            description: 'Power reserves are low. Would you like to enable Battery Saver?',
            actionGoal: 'Turn on battery saver',
            spokenPrompt: 'Power reserves have reached $level percent. Should I activate Battery Saver protocol to preserve power?',
            actionLabel: 'Battery Saver',
            timestamp: now,
          );
          if (_currentSuggestion != null) {
            notifyListeners();
            return _currentSuggestion;
          }
        }
      } catch (_) {}
    }

    // 4. Night Mode / Sleep Protocol check (Between 9 PM and 3 AM)
    if (SettingsService.instance.proactiveNightModePrompt) {
      if (now.hour >= 21 || now.hour < 3) {
        final dedupId = 'night_prompt_${now.year}_${now.month}_${now.day}';
        _currentSuggestion = skip.contains(dedupId) ? null : ProactiveSuggestion(
          id: dedupId,
          title: 'Night Mode Available',
          description: "It's late evening. Shall I engage Night Protocol and prepare your environment for sleep?",
          actionGoal: 'turn on night mode',
          spokenPrompt: "It's night time. Should I turn on the night mode?",
          actionLabel: 'Turn On',
          timestamp: now,
        );
        if (_currentSuggestion != null) {
          notifyListeners();
          return _currentSuggestion;
        }
      }
    }

    // 5. Study & Focus Protocol check (Afternoon focus block: 2 PM - 4:59 PM)
    if (SettingsService.instance.proactiveStudyPrompt) {
      if (now.hour >= 14 && now.hour <= 16) {
        final dedupId = 'study_prompt_${now.year}_${now.month}_${now.day}';
        _currentSuggestion = skip.contains(dedupId) ? null : ProactiveSuggestion(
          id: dedupId,
          title: 'Study Protocol Session',
          description: 'Time for your afternoon focus session. Ready to silence distractions and adjust luminosity.',
          actionGoal: 'study mode',
          spokenPrompt: 'It is time for your afternoon study and focus session. Shall I engage Study Protocol and silence distractions?',
          actionLabel: 'Engage',
          timestamp: now,
        );
        if (_currentSuggestion != null) {
          notifyListeners();
          return _currentSuggestion;
        }
      }
    }

    // 6. Pending high-priority / remaining tasks check (Evening review: 5 PM - 8:59 PM)
    if (SettingsService.instance.proactiveTaskReminderPrompt) {
      if (now.hour >= 17 && now.hour <= 20) {
        final pendingTodos = TodoService.instance.pendingItems;
        if (pendingTodos.isNotEmpty) {
          final top = pendingTodos.where((t) => t.priority == TodoPriority.high).firstOrNull ?? pendingTodos.first;
          final count = pendingTodos.length;
          final taskWord = count == 1 ? 'task' : 'tasks';
          final dedupId = 'todo_prompt_${now.year}_${now.month}_${now.day}';
          _currentSuggestion = skip.contains(dedupId) ? null : ProactiveSuggestion(
          id: dedupId,
            title: '$count $taskWord Pending on Agenda',
            description: 'Reminder: "${top.title}" requires your attention.',
            actionGoal: 'Show my tasks',
            spokenPrompt: "You have $count $taskWord remaining on your agenda today, including '${top.title}'. Shall I read your pending to-do list?",
            actionLabel: 'Review Tasks',
            timestamp: now,
          );
          if (_currentSuggestion != null) {
            notifyListeners();
            return _currentSuggestion;
          }
        }
      }
    }

    // 7. Morning Routine check (Between 7 AM and 9:59 AM)
    if (SettingsService.instance.proactiveMorningBriefingPrompt) {
      if (now.hour >= 7 && now.hour <= 9) {
        final dedupId = 'morning_prompt_${now.year}_${now.month}_${now.day}';
        _currentSuggestion = skip.contains(dedupId) ? null : ProactiveSuggestion(
          id: dedupId,
          title: 'Morning Briefing Available',
          description: 'Ready to deliver weather, schedule, and today’s top headlines.',
          actionGoal: 'Good morning',
          spokenPrompt: "Good morning. Would you like your morning briefing with today's weather, schedule, and headlines?",
          actionLabel: 'Briefing',
          timestamp: now,
        );
        if (_currentSuggestion != null) {
          notifyListeners();
          return _currentSuggestion;
        }
      }
    }

    _currentSuggestion = null;
    notifyListeners();
    return null;
  }

  static const _reminderDelivery = MethodChannel('haley/away');

  Future<int> _claimDelivery() async {
    try {
      return await _reminderDelivery.invokeMethod<int>('claimReminder') ?? 0;
    } on Object {
      return 0; // never fall back to an uncoordinated Android dispatch
    }
  }

  Future<void> _finishDelivery(int ticket, bool attempted) async {
    try {
      await _reminderDelivery.invokeMethod<bool>('finishReminder', {
        'ticket': ticket,
        'attempted': attempted,
      });
    } on Object {
      // The native reservation is already durable. An unknown finish cannot retry it.
    }
  }

  /// Evaluates triggers and autonomously vocalizes proactive prompts when appropriate.
  Future<void> checkAndTriggerProactiveAlert({bool forceSpeak = false}) async {
    final settings = SettingsService.instance;
    bool foreground() {
      final state = WidgetsBinding.instance.lifecycleState;
      return !HaleyExperience.locked && (forceSpeak || state == null || state == AppLifecycleState.resumed);
    }
    if (_evaluatingForeground || !foreground()) return;
    _evaluatingForeground = true;
    try {
      await settings.reread();
      if (!foreground() || (!forceSpeak && !settings.jarvisAutoSpeakEnabled)) return;
      final said = await _said();
      final suggestion = await evaluateProactiveNeeds(skip: forceSpeak ? const {} : said.keys.toSet());
      if (suggestion == null) return;
      bool active() => foreground() && (forceSpeak ||
          settings.jarvisAutoSpeakEnabled && _promptEnabled(settings, suggestion.id));
      if (!active()) return;

      // Do not interrupt a real conversation or repeat a reminder given
      // while the calendar, battery or current card was being read.
      if (!forceSpeak && (_tooSoon(said) || await _cardTalking() ||
          JarvisService.instance.phase != JarvisPhase.idle)) return;
      await settings.reread();
      if (!active()) return;
      if (!forceSpeak) {
        final recent = await _said();
        if (!active() || recent.containsKey(suggestion.id) || _tooSoon(recent)) return;
      }
      var ticket = 0;
      var attempted = false;
      try {
        if (!forceSpeak && defaultTargetPlatform == TargetPlatform.android) {
          ticket = await _claimDelivery();
          if (ticket == 0) return;
          await settings.reread();
        }
        if (!active() || JarvisService.instance.phase != JarvisPhase.idle) return;
        await JarvisService.instance.proactivelySpeakAndAwaitConfirmation(
          suggestion,
          stillActive: active,
          onDispatch: () => attempted = true,
        );
      } finally {
        try {
          if (attempted && !forceSpeak) await _markSaid(suggestion.id);
        } finally {
          if (ticket != 0) await _finishDelivery(ticket, attempted);
        }
      }
    } finally {
      _evaluatingForeground = false;
    }
  }

  /// Triggers a test proactive prompt for user verification from settings or testing.
  Future<void> testProactivePrompt(String type) async {
    final now = DateTime.now();
    ProactiveSuggestion suggestion;
    switch (type.toLowerCase()) {
      case 'night':
        suggestion = ProactiveSuggestion(
          id: 'test_night_${now.millisecondsSinceEpoch}',
          title: 'Night Mode Prompt (Test)',
          description: "It's late evening. Shall I engage Night Protocol and prepare for sleep?",
          actionGoal: 'turn on night mode',
          spokenPrompt: "It's night time. Should I turn on the night mode?",
          actionLabel: 'Turn On',
          timestamp: now,
        );
        break;
      case 'study':
        suggestion = ProactiveSuggestion(
          id: 'test_study_${now.millisecondsSinceEpoch}',
          title: 'Study Protocol Session (Test)',
          description: 'Ready to silence distractions and adjust luminosity.',
          actionGoal: 'study mode',
          spokenPrompt: 'It is time for your afternoon study and focus session. Shall I engage Study Protocol and silence distractions?',
          actionLabel: 'Engage',
          timestamp: now,
        );
        break;
      case 'meeting':
        suggestion = ProactiveSuggestion(
          id: 'test_meeting_${now.millisecondsSinceEpoch}',
          title: 'Upcoming Meeting: Product Review (Test)',
          description: 'Scheduled for 10:30 AM in Conference Room B.',
          actionGoal: 'show calendar',
          spokenPrompt: "Pardon the interruption. You have an upcoming meeting, 'Product Review', scheduled for 10:30 AM. Would you like me to prepare your briefing?",
          actionLabel: 'Review',
          timestamp: now,
        );
        break;
      case 'todo':
      case 'tasks':
        suggestion = ProactiveSuggestion(
          id: 'test_todo_${now.millisecondsSinceEpoch}',
          title: '3 Remaining Tasks on Agenda (Test)',
          description: 'Pending: "Finalize client proposal" and 2 others.',
          actionGoal: 'show my tasks',
          spokenPrompt: "You have 3 tasks remaining on your agenda today, including 'Finalize client proposal'. Shall I read your pending to-do list?",
          actionLabel: 'View Tasks',
          timestamp: now,
        );
        break;
      case 'morning':
        suggestion = ProactiveSuggestion(
          id: 'test_morning_${now.millisecondsSinceEpoch}',
          title: 'Morning Briefing (Test)',
          description: 'Weather, schedule and top news headlines ready.',
          actionGoal: 'good morning',
          spokenPrompt: "Good morning. Would you like your morning briefing with today's weather, schedule, and headlines?",
          actionLabel: 'Briefing',
          timestamp: now,
        );
        break;
      case 'battery':
      default:
        suggestion = ProactiveSuggestion(
          id: 'test_battery_${now.millisecondsSinceEpoch}',
          title: 'Power Telemetry Critical (18%) (Test)',
          description: 'Power reserves are low. Would you like to enable Battery Saver?',
          actionGoal: 'turn on battery saver',
          spokenPrompt: 'Power reserves have reached 18 percent. Should I activate Battery Saver protocol to preserve power?',
          actionLabel: 'Battery Saver',
          timestamp: now,
        );
        break;
    }

    _currentSuggestion = suggestion;
    notifyListeners();
    await JarvisService.instance.proactivelySpeakAndAwaitConfirmation(suggestion);
  }

  void dismissSuggestion() {
    if (JarvisService.instance.isAwaitingProactiveConfirmation) {
      JarvisService.instance.dismissProactiveConfirmation();
    }
    _currentSuggestion = null;
    notifyListeners();
  }

  /// Multi-step agentic decomposition: breaks down complex goals into actionable sub-steps.
  Future<List<String>> planMultiStepGoal(String highLevelGoal) async {
    final prompt = '''
You are an autonomous Chief of Staff AI.
Break down this high-level user goal into 3 to 5 clear, sequential, actionable steps:
"$highLevelGoal"

Output ONLY a JSON array of strings:
["Step 1: ...", "Step 2: ...", "Step 3: ..."]
''';

    try {
      final raw = await AiService.instance.chat(message: prompt);
      final start = raw.indexOf('[');
      final end = raw.lastIndexOf(']');
      if (start != -1 && end != -1) {
        final decoded = jsonDecode(raw.substring(start, end + 1));
        if (decoded is List) {
          return decoded.map((e) => e.toString()).toList();
        }
      }
    } catch (_) {}

    return [
      '1. Research relevant requirements for: $highLevelGoal',
      '2. Outline detailed itinerary and action items',
      '3. Schedule calendar reminders for execution',
    ];
  }

  /// The old optical intent shares the on-device screen reader and never
  /// sends an accessibility dump, screenshot, or browser address elsewhere.
  Future<String?> analyzeCurrentScreen({required bool Function() active}) {
    return JarvisToolsService.instance.summarizeForegroundScreen(
      active: () => active() && !HaleyExperience.locked,
      visibleOnly: true,
    );
  }

  /// Continuous learning: learns user preferences from actions taken.
  Future<void> recordObservedPreference(String preferenceKey, String value) async {
    final fact = 'User preference: $preferenceKey is "$value"';
    await ConversationalMemoryService.instance.addFact(fact, category: 'preference');
  }
}
