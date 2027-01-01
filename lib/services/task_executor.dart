import 'dart:async';
import 'haley_bubble.dart';
import 'haley_sealed_prefs.dart';
import 'haley_questions.dart';
import 'haley_name_match.dart';
import 'dart:convert';

import 'package:flutter/foundation.dart';
import 'haley_run.dart' show HaleyRuns;
import 'haley_work.dart';
import 'package:flutter/services.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../models/chat_message.dart';
import '../models/screen_node.dart';
import '../models/task_history_entry.dart';
import '../models/task_step.dart';
import 'haley_skill_book.dart';
import 'jarvis_service.dart' show JarvisService;
import 'ai_service.dart';
import 'app_launcher_service.dart';
import 'haley_app_control.dart';
import 'haley_document_tools.dart';
import 'haley_permission_offer.dart';
import 'haley_ask.dart';
import 'haley_experience.dart';
import 'haley_picture_tools.dart';
import 'haley_setting_routes.dart' show SettingSet;
import 'haley_taught_skill.dart' show settingNamed;
import 'haley_skill_phone.dart';
import 'haley_screen_only.dart';
import 'haley_switch_watch.dart';
import 'haley_document_workspace.dart';
import 'haley_media_tools.dart';
import 'recovery_engine.dart';
import 'personality_service.dart';
import 'screen_automation_service.dart';
import 'settings_service.dart';
import 'skill_memory_service.dart';
import 'system_control_service.dart';
import 'voice_service.dart';
import 'haley_undo.dart';

enum ExecutorState { idle, running, paused }

/// The heart of PrivateAgent: the observe -> think -> act feedback loop.
///
/// 1. Verifies the accessibility service is enabled.
/// 2. Tries skill-memory replay (macro) before spending LLM tokens.
/// 3. Otherwise loops: dump screen -> ask LLM for one JSON action ->
///    execute -> repeat, with step caps, repeat-action detection and a
///    [RecoveryEngine] for stuck states.
class TaskExecutor extends ChangeNotifier {
  TaskExecutor._();
  static final TaskExecutor instance = TaskExecutor._();

  static const _historyKey = 'task_history_v1';
  static const _maxHistoryEntries = 50;
  static const _maxHistoryTurns = 6;

  final ScreenAutomationService _automation = ScreenAutomationService.instance;
  final AiService _ai = AiService.instance;
  final AppLauncherService _apps = AppLauncherService.instance;
  final SkillMemoryService _skills = SkillMemoryService.instance;
  final RecoveryEngine _recovery = RecoveryEngine();
  final HaleyDocumentTools _docs = HaleyDocumentTools.instance;
  final HaleyMediaTools _media = HaleyMediaTools.instance;
  bool _allowDocs = false;
  bool _allowMedia = false;
  final HaleyAppControl _app = HaleyAppControl.instance;
  bool _allowApp = false;
  final HaleyPictureTools _pictures = HaleyPictureTools.instance;
  bool _allowPictures = false;

  bool supportsLocalGoal(String goal) =>
      // A direct question about the visible screen is not a document plan.
      !HaleyScreenOnly.wantsVisibleScreenSummary(goal) &&
      ((_docs.routesGoal(goal) && !HaleyDocumentTools.wantsDirectReview(goal)) ||
          _media.wants(goal) ||
          HaleyAppControl.wantsGoal(goal) ||
          HaleyPictureTools.wantsGoal(goal));

  /// Set when a document action needs the owner (a read-back to confirm, a
  /// question about the table, a choice). The goal stops and this is spoken.
  String? ownerPrompt;
  String? _lastToolNote;
  String? _lastMediaNote;
  final List<Uint8List> _lastMediaImages = [];
  int _mediaMade = 0;

  /// What the last run generated (pictures or sounds), for the Haley view; null or empty when
  /// the run made no media.
  String? get lastMediaNote => _lastMediaNote;
  List<Uint8List> get lastMediaImages => List.unmodifiable(_lastMediaImages);
  int get lastMediaCount => _mediaMade;

  static const _countWords = {
    'a': 1, 'an': 1, 'one': 1, 'two': 2, 'a couple of': 2, 'three': 3, 'four': 4, 'five': 5,
    'six': 6, 'seven': 7, 'eight': 8, 'nine': 9, 'ten': 10,
  };

  /// How many pictures or sounds the owner asked for. A number ("5 pictures", "three
  /// images") is used as given, at most 10. A request that lists several different items
  /// ("a black rabbit, a red car, and then a sunset") returns null: Haley makes each one and
  /// stops when the planner says done, repeats an item, or reaches 10. Otherwise 1.
  static int? requestedMediaCount(String goal) {
    final m = RegExp(
      r'\b(\d{1,2}|a couple of|one|two|three|four|five|six|seven|eight|nine|ten)\s+(?:\w+\s+){0,3}?'
      r'(?:pictures?|images?|drawings?|photos?|sounds?|clips?|songs?)\b',
      caseSensitive: false,
    ).firstMatch(goal);
    if (m != null) {
      final word = m.group(1)!.toLowerCase();
      final n = int.tryParse(word) ?? _countWords[word] ?? 1;
      return n.clamp(1, 10);
    }
    final lower = goal.toLowerCase();
    final plural = RegExp(r'\b(pictures|images|drawings|photos|sounds|clips|songs)\b').hasMatch(lower);
    final mentions = RegExp(r'\b(picture|image|drawing|photo|sound|clip|song|draw)\b').allMatches(lower).length;
    final listed = RegExp(r'[,;]|\b(then|also|another|next|after that)\b').hasMatch(lower);
    return plural || mentions >= 2 || listed ? null : 1;
  }

  /// The small planner sometimes starts a correct picture or sound action and then repeats
  /// one word until it runs out of room ("a_picture_of_a_a_a..."), so the reply is not valid
  /// JSON. When the action itself is clear, keep it and take the subject from the owner's own
  /// words instead of the broken description.
  static TaskStep? salvageMediaStep(String raw, String goal) {
    final action = RegExp(r'"action"\s*:\s*"(media_(?:image|audio)_generate)"').firstMatch(raw)?.group(1);
    if (action == null) return null;
    final subject = mediaSubject(goal);
    if (subject.isEmpty) return null;
    return TaskStep(action: action, params: {'description': subject});
  }

  /// The thing to draw or play, from the owner's words: "generate me a picture of a green
  /// rabbit" gives "a green rabbit".
  static String mediaSubject(String goal) {
    var g = goal.trim().replaceAll(RegExp(r'[.!?]+$'), '');
    final of = RegExp(
      r'\b(?:pictures?|images?|drawings?|photos?|sounds?|clips?|songs?)\s+(?:of|showing|with)\s+(.+)$',
      caseSensitive: false,
    ).firstMatch(g);
    if (of != null) return of.group(1)!.trim();
    g = g.replaceFirst(
      RegExp(r'^(?:please\s+|hey\s+haley,?\s+|can you\s+|could you\s+)*'
          r'(?:generate|make|draw|create|paint|show|give)\s+(?:me\s+|may\s+)?',
          caseSensitive: false),
      '',
    );
    return g.trim();
  }

  final List<String> _mediaMadeDescriptions = [];
  static String _sameItem(String d) => d.toLowerCase().replaceAll(RegExp(r'[^a-z0-9 ]'), '').replaceAll(RegExp(r'\b(a|an|the|of|picture|image)\b'), '').replaceAll(RegExp(r'\s+'), ' ').trim();
  bool _docsOnly = false;

  /// Screen control is on but no cloud model may be used: the on-phone planner drives the screen.
  bool _screenLocal = false;

  /// The on-phone planner (not a cloud model) picks this run's steps.
  bool get _localPlanner => _docsOnly || _screenLocal;

  final List<ChatMessage> logs = [];
  final List<TaskHistoryEntry> historyEntries = [];

  ExecutorState state = ExecutorState.idle;
  String? currentGoal;
  int step = 0;

  bool _cancelRequested = false;
  bool _usedSkillReplay = false;
  final List<TaskStep> _executedSteps = [];
  final List<String> _runLogLines = [];
  DateTime? _startedAt;

  bool get isRunning => state == ExecutorState.running;
  bool get isPaused => state == ExecutorState.paused;
  bool get isBusy => state != ExecutorState.idle;

  /// Completes when no task is running, so a new goal can wait its turn
  /// instead of being refused.
  Future<void> whenIdle() {
    if (!isBusy) return Future.value();
    final done = Completer<void>();
    void check() {
      if (!isBusy && !done.isCompleted) {
        removeListener(check);
        done.complete();
      }
    }

    addListener(check);
    return done.future;
  }

  /// Called when a task finishes so external integrations (Telegram) can
  /// push results back to the originating chat.
  void Function(String chatId, TaskHistoryEntry entry)? onTaskFinished;

  Future<void> init() async {
    final prefs = await SharedPreferences.getInstance();
    final raw = await HaleySealedPrefs.read(prefs, _historyKey);
    if (raw != null && raw.isNotEmpty) {
      try {
        final decoded = jsonDecode(raw);
        if (decoded is List) {
          historyEntries
            ..clear()
            ..addAll(
              decoded.whereType<Map>().map(
                (e) => TaskHistoryEntry.fromJson(
                  e.map((k, v) => MapEntry('$k', v)),
                ),
              ),
            );
        }
      } catch (_) {}
    }
  }

  Future<void> _persistHistory() async {
    final prefs = await SharedPreferences.getInstance();
    final trimmed = historyEntries.take(_maxHistoryEntries).toList();
    await HaleySealedPrefs.write(
      prefs,
      _historyKey,
      jsonEncode(trimmed.map((e) => e.toJson()).toList()),
    );
  }

  Future<void> deleteHistoryEntry(String id) async {
    historyEntries.removeWhere((e) => e.id == id);
    await _persistHistory();
    notifyListeners();
  }

  Future<void> clearHistory() async {
    historyEntries.clear();
    await _persistHistory();
    notifyListeners();
  }

  // ------------------------------------------------------------------
  // Logging / broadcast helpers
  // ------------------------------------------------------------------

  void Function(String)? _narrate;

  /// Whether the last run used only Haley's local tools (no screen control).
  bool get lastRunDocsOnly => _docsOnly;

  /// With "voice feedback" on, says each step in a few words while the task runs,
  /// so the owner can follow it in the Haley view where the step list is hidden.
  /// The wake card says the result itself: no step and no summary is spoken over it.
  bool _quiet = false;

  Future<bool> screenControlOn() => _automation.isServiceEnabled();

  void _narrateStep(TaskStep step) {
    if (_quiet) return;
    if (!SettingsService.instance.voiceFeedback) return;
    final phrase = narrationFor(step);
    final say = _narrate;
    if (say != null) {
      say(phrase);
    } else {
      unawaited(VoiceService.instance.speak(phrase));
    }
  }

  /// A short spoken description of a step. No document contents, only names.
  static String narrationFor(TaskStep step) {
    String p(String key) => (step.params[key] ?? '').toString().trim();
    return switch (step.action) {
      'doc_list' => 'Checking your Haley folder.',
      'doc_open' => p('name').isEmpty ? 'Opening the document.' : 'Opening ${p('name')}.',
      'doc_set_cell' => 'Setting ${p('cell')} to ${p('value')}.',
      'doc_edit_cell' => 'Editing a cell.',
      'doc_edit_text' => 'Changing the text.',
      'doc_save' => 'Getting ready to save.',
      'doc_translate' => 'Translating.',
      'doc_read' => 'Reading the document.',
      _ => 'Working: ${step.action.replaceAll('_', ' ')}.',
    };
  }

  void _log(ChatMessage message) {
    logs.add(message);
    if (logs.length > 200) logs.removeAt(0);
    _runLogLines.add(
      '[${message.role.name}${message.step != null ? ' #${message.step}' : ''}] ${message.text}',
    );
    notifyListeners();
    _broadcastOverlay();
  }

  /// The floating bubble shows that she is working while another app is in front.
  void _broadcastOverlay() => HaleyBubble.instance.working('task', state == ExecutorState.running);

  // ------------------------------------------------------------------
  // Controls
  // ------------------------------------------------------------------

  void pause() {
    if (state == ExecutorState.running) {
      state = ExecutorState.paused;
      _log(ChatMessage.system('Task paused.'));
      notifyListeners();
      _broadcastOverlay();
    }
  }

  void resume() {
    if (state == ExecutorState.paused) {
      state = ExecutorState.running;
      _log(ChatMessage.system('Task resumed.'));
      notifyListeners();
      _broadcastOverlay();
    }
  }

  void cancel() {
    if (!isBusy) return;
    _cancelRequested = true;
    if (isPaused) state = ExecutorState.running; // unblock the wait loop
    _log(ChatMessage.system('Cancellation requested…'));
    notifyListeners();
  }

  /// Clears the live transcript so the user can start a fresh chat session.
  /// Ignored while a task is running (the transcript belongs to that run).
  void clearTranscript() {
    if (isBusy || _chatBusy) return;
    logs.clear();
    _chatHistory.clear();
    notifyListeners();
  }

  // ------------------------------------------------------------------
  // Chat mode (plain conversation, no device control)
  // ------------------------------------------------------------------

  /// Chat context is capped so long conversations stay within the
  /// model context window.
  static const _maxChatTurns = 20;

  bool _chatBusy = false;

  /// True while a Chat-mode message is waiting for the LLM reply.
  bool get isChatBusy => _chatBusy;

  /// Short-term conversational context for Chat mode.
  final List<Map<String, String>> _chatHistory = [];

  /// Sends a plain chat message and logs the LLM reply into the
  /// transcript. Unlike [executeTask] this never reads the screen,
  /// never touches the accessibility service and never replays skills.
  @visibleForTesting
  Stream<String> Function(String message)? chatTokensForTest;

  /// The last chat reply, for memory to keep after the turn.
  String? lastChatReply;

  /// A question memory answered, shown in the chat like any exchange.
  void addExchange(String asked, String answer) {
    logs.add(ChatMessage.user(asked));
    logs.add(ChatMessage.agent(answer));
    _chatHistory
      ..add({'role': 'user', 'content': asked})
      ..add({'role': 'assistant', 'content': answer});
    lastChatReply = answer;
    notifyListeners();
  }

  Future<void> sendChatMessage(String text) async {
    final message = text.trim();
    if (message.isEmpty || isBusy || _chatBusy) return;
    lastChatReply = null;

    _chatBusy = true;
    _log(ChatMessage.user(message));
    notifyListeners();

    final agentMsg = ChatMessage.agent('Preparing a reply…');
    _log(agentMsg);
    notifyListeners();

    final fullResponseBuffer = StringBuffer();

    try {
      final stream = chatTokensForTest?.call(message) ?? _ai.chatStream(
        message: message,
        history: List.of(_chatHistory),
      );

      // The complete reply must pass its claim check before any model text is
      // put on screen or shared with the overlay. Show a neutral status meanwhile.
      await for (final token in stream) {
        if (fullResponseBuffer.length + token.length > 131072) {
          throw const AiException('Reply too long.');
        }
        fullResponseBuffer.write(token);
      }

      // The chat model has no tools here: a reply that claims an action or a phone reading is
      // replaced by the plain truth (the same filter as voice chat).
      final reply = JarvisService.honestChatReply(fullResponseBuffer.toString().trim(), question: message);
      agentMsg.text = reply;
      if (reply.isEmpty) {
        // Fallback if model yielded nothing
        final directReply = JarvisService.honestChatReply(
          await _ai.chat(
            message: message,
            history: List.of(_chatHistory),
          ),
          question: message,
        );
        agentMsg.text = directReply;
        _chatHistory.add({'role': 'user', 'content': message});
        _chatHistory.add({'role': 'assistant', 'content': directReply});
      } else {
        _chatHistory.add({'role': 'user', 'content': message});
        _chatHistory.add({'role': 'assistant', 'content': reply});
      }
      lastChatReply = _chatHistory.isEmpty ? null : _chatHistory.last['content'];
      while (_chatHistory.length > _maxChatTurns * 2) {
        _chatHistory.removeRange(0, 2);
      }
    } catch (_) {
      logs.remove(agentMsg);
      _log(ChatMessage.error('The reply did not finish. Try again.'));
    } finally {
      _chatBusy = false;
      notifyListeners();
      _broadcastOverlay();
    }
  }

  // ------------------------------------------------------------------
  // Main loop
  // ------------------------------------------------------------------

  /// Executes [goal]. When [telegramChatId] is set, completion (with a
  /// screenshot) is reported back through [onTaskFinished].
  /// [offline]: the embedded model plans with document actions only.
  Future<TaskStatus> executeTask(
    String goal, {
    String? telegramChatId,
    bool offline = false,
    OfficeEditorPresenter? presentOfficeEditor,
    bool Function()? foregroundTurnActive,
    void Function(String)? narrate,
    bool quiet = false,
  }) => HaleyUndo.asOne(() async {
        _quiet = quiet;
        final marks = HaleyUndo.instance.marks;
        // In the queue card while it works (owner, Dec 8): a plain title, nothing of what was asked.
        // A run that owns this ask already lists it as its step, so then it gets no second row.
        // The home bar keeps its own pause and stop.
        Future<TaskStatus> work() => _executeTask(goal, telegramChatId: telegramChatId, offline: offline, presentOfficeEditor: presentOfficeEditor, foregroundTurnActive: foregroundTurnActive, narrate: narrate);
        final r = HaleyRuns.instance.active != null ? await work() : await HaleyWork.show('Working in your apps', work);
        // Taps in other apps have no way back, and "undo" must not reach for something older.
        final tapped = _executedSteps.any((s) => const {TaskStep.actionClickText, TaskStep.actionClickAt, TaskStep.actionTypeText, TaskStep.actionPressEnter}.contains(s.action));
        if (tapped && HaleyUndo.instance.marks != marks) HaleyUndo.instance.cannot('What I tapped in other apps stays as it is.');
        if (_executedSteps.isNotEmpty && HaleyUndo.instance.marks == marks) HaleyUndo.instance.cannot('I did that in other apps, so I have no way to undo it.');
        return r;
      });

  Future<TaskStatus> _executeTask(
    String goal, {
    String? telegramChatId,
    bool offline = false,
    OfficeEditorPresenter? presentOfficeEditor,
    bool Function()? foregroundTurnActive,
    void Function(String)? narrate,
  }) async {
    if (isBusy) {
      _log(ChatMessage.error('Another task is already running.'));
      return TaskStatus.failed;
    }
    _goalNow = goal;
    _offlineNow = offline;
    _narrate = narrate;
    // A reply to a waiting read-back ("Save ...? Say yes to save.") answers it;
    // it is not a new goal to plan from scratch.
    if (_docs.hasPendingReply) {
      final reply = await _docs.ownerReply(goal.trim().toLowerCase());
      if (reply != null) {
        logs.clear();
        _log(ChatMessage.user(goal));
        final failed = reply is DocFailed;
        _log(failed ? ChatMessage.error(reply.spoken) : ChatMessage.system(reply.spoken));
        notifyListeners();
        return failed ? TaskStatus.failed : TaskStatus.success;
      }
    }
    // A name and nothing to write: the empty document is made here, before any planning. The
    // planner alone loaded the big model for it (phone, Dec 11 5:46 AM: killed during that load).
    final named = HaleyDocumentTools.blankNamed(goal);
    if (named != null) {
      ownerPrompt = null;
      _lastMediaNote = null;
      _lastMediaImages.clear();
      final made = await HaleyDocumentWorkspace.instance.newDocument(named, '', blank: true);
      return made is DocDone ? TaskStatus.success : TaskStatus.failed;
    }
    final settings = SettingsService.instance;
    // The chart attachment is not available through the original-photo draft.
    // Do not give this private recipient to the planner, logs or notifications.
    final privatePhotoChart = HaleyDocumentTools.photoChartEmailGoal(goal);
    final root = HaleyAsk.root;
    final ownerChartRecipient = privatePhotoChart && telegramChatId == null &&
        root != null && root.surface == AskSurface.screen && !root.locked &&
        (root.source == AskSource.ownerVoice || root.source == AskSource.ownerTyped) &&
        root.words.trim() == goal.trim() && !HaleyExperience.locked &&
        Zone.current[HaleyDocumentTools.turnKey] == null
        ? HaleyDocumentTools.photoChartRecipient(root.words) : null;
    final plannerGoal = privatePhotoChart
        ? 'Scan this table and make a chart for email review.'
        : goal;

    state = ExecutorState.running;
    currentGoal = plannerGoal;
    HaleyDocumentTools.instance.goal = plannerGoal;
    step = 0;
    _cancelRequested = false;
    _usedSkillReplay = false;
    _executedSteps.clear();
    _runLogLines.clear();
    _recovery.reset();
    _startedAt = DateTime.now();
    ownerPrompt = null;
    _lastToolNote = null;
    _lastMediaNote = null;
    _lastMediaImages.clear();
    _mediaMade = 0;
    _mediaMadeDescriptions.clear();
    _docsOnly = offline || privatePhotoChart;
    _routesBefore = const {};
    _screenLocal = false;
    // An open workspace does not make an unrelated screen task a document
    // request. Document work uses its local tool planner even when Online
    // and Android Screen Control are both on.
    final wantsDocumentRoute = _docs.routesGoal(goal);
    final cloudAvailable = _ai.cloudModelAvailable;
    _allowDocs = wantsDocumentRoute || ((_docsOnly || !cloudAvailable) && _docs.wants(goal));
    if (wantsDocumentRoute && cloudAvailable) _docsOnly = true;
    _allowMedia = _media.wants(goal);
    _allowApp = HaleyAppControl.wantsGoal(goal);
    _allowPictures = HaleyPictureTools.wantsGoal(goal);
    logs.clear();
    _log(ChatMessage.user(plannerGoal));
    notifyListeners();
    _broadcastOverlay();

    TaskStatus status = TaskStatus.failed;
    try {
      // 0. One exact switch whose direct way is proven needs no screen control: the same lock, the same
      // reading back, and no second way after an unknown result. A request from Telegram still needs
      // screen control on for it: that switch is what lets a chat act on the phone.
      if (!_docsOnly && settings.skillsEnabled && (telegramChatId == null || await _automation.isServiceEnabled())) {
        // "Turn on reading mode" once its direct way is known, however the goal got here.
        final fast = await HaleySwitchWatch.instance.asked(goal);
        if (fast != null) {
          switch (await _replayDirect({'setting': 'learned:${fast.row.id}', 'value': fast.value})) {
            case _Direct.done:
              return status = TaskStatus.success;
            case _Direct.stop:
              return status;
            case _Direct.none:
              break;
          }
        }
      }

      // 1. Accessibility gate.
      // Document goals run on Haley's own document actions without it.
      if (_docsOnly || !await _automation.isServiceEnabled()) {
        if (!_allowDocs && !_allowMedia && !_allowApp && !_allowPictures) {
          _log(
            ChatMessage.error(
              'Screen control is unavailable. If this build provides an accessibility service, check its Android permission.',
            ),
          );
          return status;
        }
        _docsOnly = true;
        _log(ChatMessage.system('Screen control is off; using local tools.'));
      } else if (!_ai.cloudModelAvailable) {
        // Offline first: no cloud planner. Document and media goals use their own tools;
        // anything else is planned on the phone against the screen.
        if (_allowDocs || _allowMedia || _allowApp || _allowPictures) {
          _docsOnly = true;
        } else {
          _screenLocal = true;
          _log(ChatMessage.system('Planning on the phone.'));
        }
      }

      // Explicit navigation has no unknown decision for the planner. The same
      // executor and cancellation checks apply as on a learned replay.
      if (!_docsOnly && telegramChatId == null && !_cancelRequested) {
        final actions = TaskStep.navigation(goal, settings.maxSteps);
        if (actions != null) {
          final ran = await _replaySteps(actions, active:foregroundTurnActive, explicit:true);
          status = _cancelRequested || foregroundTurnActive?.call()==false ? TaskStatus.cancelled :
              ran ? TaskStatus.success : TaskStatus.failed;
          return status;
        }
      }

      // 2. Skill memory fast path.
      if (!_docsOnly && settings.skillsEnabled) {
        // What the direct setting routes read before anything is done, so that a goal which
        // turns out to be "this one switch" can be kept as that.
        _routesBefore = await HaleySkillPhone.routeReadings();
        final skill = await _skills.findMatch(goal);
        if (skill != null) {
          _usedSkillReplay = true;
          final direct = await _replayDirect(skill.direct);
          if (direct == _Direct.done) {
            status = TaskStatus.success;
            await _skills.markReplayOutcome(skill.id, success: true);
            return status;
          }
          if (direct == _Direct.stop) {
            // Sent and never answered: it may still happen. No taps and no new plan on top.
            status = TaskStatus.failed;
            return status;
          }
          _log(
            ChatMessage.system(
              'Found memorized skill for this goal (${skill.steps.length} '
              'steps, used ${skill.successCount}x). Replaying…',
            ),
          );
          final ok = await _replaySteps(skill.steps, active:foregroundTurnActive);
          if (ok) {
            status = TaskStatus.success;
            _log(ChatMessage.system('Skill replay completed successfully.'));
            await _skills.markReplayOutcome(skill.id, success: true);
            return status;
          }
          _log(
            ChatMessage.system(
              'Skill replay failed — falling back to AI planning.',
            ),
          );
          await _skills.markReplayOutcome(skill.id, success: false);
          _usedSkillReplay = false;
        }
      }

      // 3. AI loop.
      status = await _aiLoop(
        plannerGoal, settings, presentOfficeEditor, foregroundTurnActive,
        ownerChartRecipient: ownerChartRecipient,
      );
      return status;
    } catch (e) {
      _log(ChatMessage.error('Execution error: $e'));
      status = TaskStatus.failed;
      return status;
    } finally {
      await _finalize(plannerGoal, status, telegramChatId, privateTask: privatePhotoChart);
    }
  }

  Future<TaskStatus> _aiLoop(
    String goal, SettingsService settings, OfficeEditorPresenter? presentOfficeEditor,
    bool Function()? foregroundTurnActive, {String? ownerChartRecipient}
  ) async {
    // This run's own lease: renewed in place after doc_write, ended by this run only.
    final lease = _PlannerLease(_localPlanner ? await _ai.beginOfflinePlanner() : null);
    try {
      return await _aiLoopForTask(
        goal, settings, presentOfficeEditor, foregroundTurnActive, lease,
        ownerChartRecipient: ownerChartRecipient,
      );
    } finally {
      final id = lease.id;
      lease.id = null;
      if (id != null) await _ai.endOfflinePlanner(id);
    }
  }

  /// Characters left for the document group once the header, the [others] groups and the
  /// skill [hint] are in the final prompt (each joined by a newline).
  static int plannerRoomForDocuments(List<String> others, String? hint) =>
      AiService.plannerCap -
      AiService.plannerHeader.length -
      others.fold<int>(0, (n, g) => n + g.length + 1) -
      (hint == null ? 0 : hint.length + 1) -
      1;

  /// The document group for the final prompt: sized with the skill recipe in it, or, when
  /// the actions cannot fit beside the recipe, without it (the recipe is then left out by
  /// AiService.plannerSystem; the actions never are).
  /// Null when even the goal's needed actions cannot fit beside the other groups: the goal
  /// is then not planned at all (never planned without an action it needs). The result is
  /// always within the room, so the serialized prompt stays within AiService.plannerCap.
  static String? plannerDocumentGroup(HaleyDocumentTools docs, List<String> others, String? hint, {String? goal}) {
    final group = docs.plannerPromptFitting(plannerRoomForDocuments(others, hint));
    if (group != null) return group;
    // First the recipe gives way to the actions; then actions this goal does not need.
    final bare = plannerRoomForDocuments(others, null);
    return docs.plannerPromptFitting(bare) ?? (goal == null ? null : docs.plannerPromptFitting(bare, goal: goal));
  }

  /// Extra tool groups a test puts beside the document group.
  static List<String> extraToolGroupsForTest = const [];


  Future<TaskStatus> _aiLoopForTask(
    String goal,
    SettingsService settings,
    OfficeEditorPresenter? presentOfficeEditor,
    bool Function()? foregroundTurnActive,
    _PlannerLease lease, {String? ownerChartRecipient}
  ) async {
    // A new document goal ends as success only with a written draft read back (or saved).
    var documentDrafted = false;
    bool stillActive() => !_cancelRequested && foregroundTurnActive?.call() != false;
    final history = <Map<String, String>>[];
    var offlineAfterRefusal = false;
    var parseFailures = 0;
    String? lastStepKey;
    var sameStepRun = 0;
    String? lastPlannerResult;
    var lastActionFailed = false;
    final requiresCellWrite = _docsOnly && _allowDocs && RegExp(
      r'\b(?:edit|change|set|update)\s+(?:the\s+)?cell\b',
      caseSensitive: false,
    ).hasMatch(goal);
    var completedCellWrite = false;
    var awaitingNamedOpen = _allowDocs && HaleyDocumentTools.needsNamedOpen(goal);
    final failures = RepeatedFailure();
    final stepCounts = <String, int>{};
    final runId = DateTime.now().millisecondsSinceEpoch % 100000;

    while (step < settings.maxSteps) {
      if (!stillActive()) {
        _log(ChatMessage.system('Task cancelled by user.'));
        return TaskStatus.cancelled;
      }
      while (state == ExecutorState.paused) {
        await Future.delayed(const Duration(milliseconds: 300));
        if (!stillActive()) return TaskStatus.cancelled;
      }

      step++;
      notifyListeners();

      // --- Observe ---
      var nodes = const <ScreenNode>[];
      var description = '';
      var compactDescription = '';
      if (!_docsOnly) {
        try {
          nodes = await _automation.dumpScreen();
        } catch (e) {
          _log(ChatMessage.error('Failed to read screen: $e'));
          await Future.delayed(Duration(milliseconds: settings.stepDelayMs));
          continue;
        }
        if (nodes.isEmpty) {
          _log(ChatMessage.system('Screen appears empty (locked?). Waiting…'));
          await Future.delayed(const Duration(milliseconds: 1500));
          continue;
        }

        final fullDump = _automation.formatNodes(nodes);
        _recovery.recordScreen(fullDump);
        description = _automation.getCompressedScreenDescription(
          nodes,
          goal,
        );
      }
      if (_localPlanner && _allowDocs) {
        const waiting = 'DOCUMENT: open the document named in the request before reading or editing.';
        final docState = awaitingNamedOpen ? waiting : _docs.observe();
        if (_docsOnly) {
          _recovery.recordScreen(docState);
          compactDescription = awaitingNamedOpen ? waiting : _docs.observe(compact: true);
        }
        description = _docsOnly
            ? 'Screen control is off; use document actions.\n\n$docState'
            : '$description\n\n$docState';
      }

      if (_allowMedia) {
        final mediaState = _media.observe();
        description = '$description\n\n$mediaState';
        compactDescription = '$compactDescription\n$mediaState';
      }

      // --- Think ---
      String raw;
      // The final trusted prompt is budgeted as a whole (AiService.plannerCap): the document
      // group gets the room the header, the other groups and the skill recipe leave.
      final hint = _localPlanner ? HaleySkillBook.hintFor(goal, screenControl: _screenLocal) : null;
      final docGroup = _localPlanner && _allowDocs
          ? plannerDocumentGroup(
              _docs,
              goal: goal,
              [
                if (_screenLocal) AiService.offlineScreenTools,
                if (_allowMedia) HaleyMediaTools.prompt,
                if (_allowApp) HaleyAppControl.prompt,
                if (_allowPictures) HaleyPictureTools.prompt,
                ...extraToolGroupsForTest,
              ],
              hint,
            )
          : '';
      if (docGroup == null) {
        // The needed document actions cannot fit beside the other tools: nothing is planned
        // or done, and the owner is asked for less at once.
        const tooMuch = 'That needs more tools at once than the offline planner can hold, so I did nothing. '
            'Ask for the document part on its own.';
        ownerPrompt = tooMuch;
        _log(ChatMessage.error(tooMuch));
        return TaskStatus.failed;
      }
      try {
        raw = _localPlanner
            ? await _ai.completeTools(
                lease: lease.id!,
                // Approved document data and selected picture results stay local.
                localOnly: offlineAfterRefusal || _allowDocs || _allowPictures,
                goal: goal,
                state: _screenLocal ? 'SCREEN:\n$description' : description,
                compactState: _screenLocal ? 'SCREEN:\n$description' : compactDescription,
                lastResult: lastPlannerResult,
                hint: hint,
                // One entry per tool group whose wants(goal) is true.
                tools: [
                  if (_screenLocal) AiService.offlineScreenTools,
                  if (_allowDocs) docGroup,
                  if (_allowMedia) HaleyMediaTools.prompt,
                  if (_allowApp) HaleyAppControl.prompt,
                  if (_allowPictures) HaleyPictureTools.prompt,
                  ...extraToolGroupsForTest,
                ],
              )
            : await _ai.complete(
                goal: goal,
                screenDescription: description,
                history: history,
              );
      } on AiException catch (e) {
        if (!stillActive()) return TaskStatus.cancelled;
        final code = e.statusCode;
        // A provider/connection failure may fall back locally before a tool
        // is dispatched. Do not reroute a moderation/permission denial or
        // replay a goal that has already made changes in the other app.
        final unavailable = code == null || code == 401 || code == 408 ||
            code == 429 || code >= 500;
        if (!_localPlanner && _quiet && foregroundTurnActive != null &&
            unavailable && _executedSteps.isEmpty && step == 1 &&
            !_allowDocs && !_allowPictures && !_allowMedia) {
          try {
            lease.id = await _ai.beginOfflinePlanner();
          } on AiException {
            ownerPrompt = 'The online planner did not answer, and the phone model is not ready. Nothing was changed.';
            return TaskStatus.failed;
          }
          if (!stillActive()) return TaskStatus.cancelled;
          _screenLocal = true;
          offlineAfterRefusal = true;
          _log(ChatMessage.system('Continuing with the phone model.'));
          // Reobserve the current screen without consuming a tool step.
          step--;
          continue;
        }
        _log(ChatMessage.error('AI request failed: $e'));
        return TaskStatus.failed;
      }

      if (!stillActive()) return TaskStatus.cancelled;
      // The raw output can hold the goal, screen text and names: debug builds only.
      if (kDebugMode && !_docsOnly) debugPrint('[TaskExecutor] Model raw output step $step: "$raw"');

      final decision = TaskStep.tryParse(raw) ?? (_allowMedia ? salvageMediaStep(raw, goal) : null);
      if (decision == null) {
        parseFailures++;
        final preview = raw.trim().length > 80 ? '${raw.trim().substring(0, 80)}…' : raw.trim();
        _log(
          ChatMessage.error(
            'Could not parse AI output as an action JSON (attempt $parseFailures): "$preview"',
          ),
        );
        if (parseFailures >= 3) {
          _log(ChatMessage.error('Giving up: AI kept replying non-JSON.'));
          return TaskStatus.failed;
        }
        if (_localPlanner) {
          lastPlannerResult = 'Previous reply was not a valid action JSON.';
          continue;
        }
        _pushTurn(
          history,
          raw,
          'Your last reply was not valid JSON. Reply with ONLY the single JSON action object: '
          '{"action": "<action>", "params": {...}, "reasoning": "<explanation>", "is_complete": false}',
        );
        continue;
      }
      parseFailures = 0;

      // The same step three times in a row is a stuck planner, whether or not the step "worked"
      // (seen Dec 5: fifteen identical steps, then a failure). Stop and say so instead.
      final stepKey = '${decision.action} ${decision.params}';
      sameStepRun = stepKey == lastStepKey ? sameStepRun + 1 : 1;
      lastStepKey = stepKey;
      debugPrint('[HaleyGoal] step $step action=${decision.action} run=$sameStepRun');
      // In Haley's own log, so a test can tell one run's steps from the next run's.
      unawaited(const MethodChannel('com.local.haley/local_voice')
          .invokeMethod('diag', 'goal run=$runId step=$step action=${decision.action} same=$sameStepRun')
          .catchError((Object _) => null));
      // Going back and forth between the same steps is the same stuck planner: one exact
      // step chosen five times in a run stops it too.
      final chosen = stepCounts[stepKey] = (stepCounts[stepKey] ?? 0) + 1;
      // Making several pictures is the only repeat that gets somewhere: a list read thirteen times
      // with the same answer kept a second model loaded until Android stopped her (Dec 12).
      if ((sameStepRun >= 3 || chosen >= 5) && !(decision.action.startsWith('media_') && decision.action.endsWith('_generate'))) {
        const stuck = 'I kept choosing the same step and it was not getting anywhere, so I stopped. '
            'Tell me again in different words, or tell me what to do next.';
        ownerPrompt = stuck;
        _log(ChatMessage.error(stuck));
        return TaskStatus.waitingForOwner;
      }

      if (awaitingNamedOpen &&
          HaleyDocumentTools.actions.contains(decision.action) &&
          !const {'doc_open', 'doc_list', 'folder_list'}.contains(decision.action)) {
        const note = 'I did not open the requested document. No other document was read or changed.';
        ownerPrompt = note;
        _log(ChatMessage.error(note));
        return TaskStatus.waitingForOwner;
      }

      // --- Act ---
      _narrateStep(decision);
      _log(
        ChatMessage.agent(
          decision.reasoning.isEmpty
              ? '**${decision.action}** ${_briefParams(decision)}'
              : '**${decision.action}** ${_briefParams(decision)}\n\n'
                    '${decision.reasoning}',
          step: step,
        ),
      );

      if (decision.action == TaskStep.actionDone ||
          (!_docsOnly && decision.isComplete)) {
        if (_docsOnly && HaleyDocumentTools.newDocumentGoal(goal) && !documentDrafted) {
          // "Done" from the planner is not a document: say so, never claim one was made.
          final note = 'I could not write that document, so nothing was made. ${_lastToolNote ?? ''}'.trim();
          ownerPrompt = note;
          _log(ChatMessage.error(note));
          return TaskStatus.failed;
        }
        if (requiresCellWrite && !completedCellWrite) {
          const note = 'No spreadsheet cell was changed. Check the workbook and cell, then try again.';
          ownerPrompt = note;
          _log(ChatMessage.error(note));
          return TaskStatus.failed;
        }
        if (lastActionFailed) {
          final detail = _lastToolNote?.trim() ?? '';
          final note = detail.isEmpty ? 'I could not finish the request.' : 'I could not finish the request. $detail';
          ownerPrompt = note;
          _log(ChatMessage.error(note));
          return TaskStatus.failed;
        }
        if (awaitingNamedOpen) {
          const note = 'I did not finish opening the requested document.';
          ownerPrompt = note;
          _log(ChatMessage.error(note));
          return TaskStatus.failed;
        }
        _log(ChatMessage.system('Goal marked complete by the agent.'));
        await _learnSkillIfWorthIt(goal, settings);
        return TaskStatus.success;
      }

      final isGenerate = decision.action == 'media_image_generate' || decision.action == 'media_audio_generate' ||
          decision.action == 'media_song_generate';
      // A media list is finished once the planner asks for an item it already made.
      if (isGenerate && _mediaMade > 0 &&
          _mediaMadeDescriptions.contains(_sameItem((decision.params['description'] ?? '').toString()))) {
        if (!stillActive()) return TaskStatus.cancelled;
        return TaskStatus.success;
      }
      _lastToolNote = null;
      // A wait already sleeps. Background tools do not animate Android's screen.
      final watchesScreen = !_docsOnly && decision.action != TaskStep.actionWait &&
          !HaleyDocumentTools.actions.contains(decision.action) && !isGenerate;
      final before = watchesScreen ? await _automation.mark() : null;
      final ok = await _performAction(
        decision, nodes,
        presentOfficeEditor: presentOfficeEditor,
        documentTurnActive: stillActive,
        mediaTurnActive: stillActive,
        ownerChartRecipient: ownerChartRecipient,
      );
      if (!stillActive()) return TaskStatus.cancelled;
      // A standalone read is complete. Do not feed raw decoded text into another
      // planner turn or treat it as authorization for another action.
      if (ok && decision.action == 'qr_scan' && HaleyPictureTools.standaloneCodeRead(goal)) {
        _lastMediaNote = _lastToolNote;
        return TaskStatus.success;
      }
      if (!ok || decision.action != TaskStep.actionWait) lastActionFailed = !ok;
      if (decision.action == 'doc_write' && ok) documentDrafted = true;
      // doc_write wrote with the on-phone chat model, which makes the native side let the
      // planner go: this run takes its lease again before planning on.
      if (lease.id != null && decision.action == 'doc_write' && ownerPrompt == null) {
        try {
          lease.id = await _ai.beginOfflinePlanner();
        } on AiException catch (e) {
          _log(ChatMessage.error('AI request failed: $e'));
          return TaskStatus.failed;
        }
        if (!stillActive()) return TaskStatus.cancelled;
      }
      if (ok && decision.action == 'doc_open') awaitingNamedOpen = false;
      if (ok && decision.action == 'doc_set_cell') completedCellWrite = true;
      // No guessing: when the same action with the same details fails twice, stop and ask
      // instead of retrying it or inventing another target.
      if (!ok && ownerPrompt == null) {
        final stop = failures.record(decision, _lastToolNote);
        if (stop != null) {
          ownerPrompt = stop;
          _log(ChatMessage.error(stop));
          _executedSteps.add(decision);
          return TaskStatus.waitingForOwner;
        }
      }
      _executedSteps.add(decision);
      _recovery.recordAction(decision);
      if (ownerPrompt != null) {
        // The owner answers or confirms on their next turn; nothing is
        // memorized from a run that stopped for them.
        return TaskStatus.waitingForOwner;
      }
      // A media goal ends once it has made what was asked: the number given, one for a single
      // item, or for a list of different items when the planner marks the last one complete.
      final wanted = requestedMediaCount(goal);
      if (ok && _allowMedia && !_docs.routesGoal(goal) && isGenerate &&
          (wanted != null ? _mediaMade >= wanted : (decision.isComplete || _mediaMade >= 10))) {
        if (!stillActive()) return TaskStatus.cancelled;
        return TaskStatus.success;
      }
      if (_allowDocs && ok && (_docsOnly || _docs.routesGoal(goal)) &&
          _docs.verifiedTerminal(goal, decision)) {
        if (!stillActive()) return TaskStatus.cancelled;
        _log(ChatMessage.system('Verified the requested document result.'));
        await _learnSkillIfWorthIt(goal, settings);
        return TaskStatus.success;
      }
      if (!stillActive()) return TaskStatus.cancelled;
      final note = _lastToolNote;
      if (_localPlanner) {
        final made = _mediaMadeDescriptions.map((d) => '"$d"').join(', ');
        final progress = _mediaMade == 0
            ? ''
            : wanted != null
                ? ' Made $_mediaMade of $wanted; make the next one, a different picture.'
                : ' Made so far: $made. Make the next different item the owner asked for and set '
                    'is_complete true on the last one; if every item is made, reply done.';
        lastPlannerResult = '${decision.action}: ${ok ? "ok" : "failed"}. ${note ?? ""}$progress';
      } else {
        _pushTurn(
        history,
        raw,
        'ACTION RESULT: ${ok ? 'success' : 'FAILED'} for '
        '${decision.action}.${note == null ? '' : ' $note'} If the screen did not change, pick a '
        'different approach.',
        );
      }

      // --- Recovery safeguard ---
      if (!_docsOnly && _recovery.shouldRecover) {
        final recovery = _recovery.suggestRecovery();
        _log(ChatMessage.system('Recovery: ${recovery.reasoning}'));
        await _performAction(recovery, nodes);
      }

      // Work in a document has no screen to wait for.
      if (watchesScreen) await _automation.settle(before, Duration(milliseconds: settings.stepDelayMs));
      _broadcastOverlay();
    }

    _log(
      ChatMessage.error(
        'Reached the maximum of ${settings.maxSteps} steps without '
        'completing the goal.',
      ),
    );
    return TaskStatus.failed;
  }
  // ------------------------------------------------------------------
  // Action dispatch
  // ------------------------------------------------------------------

  /// A step whose tool asked the owner something (a question with yes and no, or names to pick
  /// from) ends the plan there: the question is put to the owner, never answered by running the
  /// step again (Dec 30: a model change "succeeded" with an offer three times over).
  String? _goalNow;
  bool _offlineNow = false;

  /// The step [done] asked the owner to pick a name (which of two apps called Clock, which
  /// contact): once they pick and it is done, the rest of [goal] carries on, planned again from
  /// there (Dec 30: "open the Clock app and show me the timer" ended at the question).
  void _carryOnAfterPick(String goal, TaskStep done, bool offline) {
    final steps = [for (final s in _executedSteps) '${s.action} ${_briefParams(s)}'.trim(), '${done.action} ${_briefParams(done)}'.trim()];
    HaleyNameMatch.instance.carryOn((picked) async {
      if (isBusy || HaleyExperience.locked) return null;
      if (!offline && !await screenControlOn()) return 'Turn on Haley Screen Control in Permissions, and I can do the rest in your apps.';
      final rest = '$goal\n\nAlready done for this request: ${steps.join('; ')}. The owner then chose: $picked '
          'Do only what is left of the request, without repeating those steps.';
      // Stopped by "stop", the stop button or a lock, like any run in the apps.
      final status = await executeTask(rest, offline: offline, quiet: _quiet,
          foregroundTurnActive: () => !HaleyExperience.locked && !_cancelRequested);
      return switch (status) {
        TaskStatus.success => ownerPrompt ?? 'Done.',
        TaskStatus.waitingForOwner => ownerPrompt ?? 'I need your input to continue.',
        TaskStatus.cancelled => 'I stopped that task.',
        _ => ownerPrompt ?? 'I could not finish the rest of that in the app. What I had already done there stays.',
      };
    });
  }

  Future<bool> _performAction(
    TaskStep step, List<ScreenNode> nodes, {
    OfficeEditorPresenter? presentOfficeEditor,
    bool Function()? documentTurnActive,
    bool Function()? mediaTurnActive,
    String? ownerChartRecipient,
  }) async {
    final before = HaleyQuestions.choicesOf;
    final picking = HaleyNameMatch.instance.questionId;
    final ok = await _performStep(step, nodes, presentOfficeEditor: presentOfficeEditor, documentTurnActive: documentTurnActive,
        mediaTurnActive: mediaTurnActive, ownerChartRecipient: ownerChartRecipient);
    if (ownerPrompt == null && HaleyQuestions.choicesOf != before &&
        (HaleyQuestions.instance.current != null || HaleyQuestions.choices.isNotEmpty)) {
      ownerPrompt = _lastToolNote ?? 'I need your answer before I go on.';
    }
    final asking = HaleyNameMatch.instance.questionId;
    if (ownerPrompt != null && asking != null && asking != picking && _goalNow != null) {
      _carryOnAfterPick(_goalNow!, step, _offlineNow);
    }
    return ok;
  }

  Future<bool> _performStep(
    TaskStep step, List<ScreenNode> nodes, {
    OfficeEditorPresenter? presentOfficeEditor,
    bool Function()? documentTurnActive,
    bool Function()? mediaTurnActive,
    String? ownerChartRecipient,
  }) async {
    if (_docsOnly &&
        !(_allowDocs && HaleyDocumentTools.actions.contains(step.action)) &&
        !(_allowMedia && HaleyMediaTools.actions.contains(step.action)) &&
        !(_allowApp && HaleyAppControl.actions.contains(step.action)) &&
        !(_allowPictures && HaleyPictureTools.actions.contains(step.action))) {
      _lastToolNote = 'This action is outside the active local tool groups.';
      return false;
    }
    /// A screen that is left to the owner's own hand is told, not tried again.
    Future<bool> hands(Future<bool> act) async {
      if (await act) return true;
      final why = await _automation.handsOff();
      if (why != null) ownerPrompt = why;
      return false;
    }

    try {
      switch (step.action) {
        case TaskStep.actionClickText:
          final text = step.stringParam('text') ?? '';
          return await hands(_automation.clickText(text, nodes: nodes));
        case TaskStep.actionClickAt:
          final x = step.intParam('x');
          final y = step.intParam('y');
          if (x == null || y == null) return false;
          return await hands(_automation.clickAt(x, y));
        case TaskStep.actionTypeText:
          final text = step.stringParam('text');
          if (text == null) return false;
          return await hands(_automation.typeText(text));
        case TaskStep.actionPressEnter:
          return _automation.pressEnter();
        case TaskStep.actionScroll:
          return _automation.scroll(step.stringParam('direction') ?? 'down');
        case TaskStep.actionSwipe:
          final sx = step.intParam('startX');
          final sy = step.intParam('startY');
          final ex = step.intParam('endX');
          final ey = step.intParam('endY');
          if ([sx, sy, ex, ey].any((v) => v == null)) return false;
          return _automation.swipe(
            startX: sx!,
            startY: sy!,
            endX: ex!,
            endY: ey!,
            durationMs: step.intParam('durationMs') ?? 350,
          );
        case TaskStep.actionPressBack:
          return _automation.pressBack();
        case TaskStep.actionPressHome:
          return _automation.pressHome();
        case TaskStep.actionOpenApp:
          final query =
              step.stringParam('app') ?? step.stringParam('package') ?? '';
          final launched = await _apps.launch(query);
          if (launched == null) {
            // Several apps go by that name and none is the phone's own for it: the owner is asked
            // which, once, and the pick opens and is remembered. Never "not there" when it is.
            final which = await _apps.askShared(query);
            if (which != null) {
              ownerPrompt = which;
              return false;
            }
            // The planner gets the real names back, so its next step can use one; with nothing
            // close the owner hears so at once (Dec 12: it tried "Google Drive" twice, 58 s).
            final close = await _apps.closeApps(query);
            _log(ChatMessage.error('App not found: "$query"'));
            if (close.isEmpty) {
              ownerPrompt = "I don't see an app called $query on this phone.";
            } else {
              _lastToolNote = 'No app is called "$query". Closest installed apps: ${close.join(', ')}. Use one of these names, or ask the owner which.';
            }
            return false;
          }
          _log(ChatMessage.system('Launched $launched.'));
          return true;
        case TaskStep.actionWait:
          final ms = (step.intParam('ms') ?? 1500).clamp(100, 10000);
          await Future.delayed(Duration(milliseconds: ms));
          return true;
        default:
          if (HaleyDocumentTools.actions.contains(step.action)) {
            if (!_localPlanner || !_allowDocs) {
              const note = 'Ask for the document action separately so I can handle it on this phone.';
              _lastToolNote = note;
              ownerPrompt = note;
              return false;
            }
            final r = await _docs.run(
              step,
              stillActive: documentTurnActive,
              ownerChartRecipient: ownerChartRecipient,
              presentOfficeEditor: presentOfficeEditor == null
                  ? null
                  : (workspace) async =>
                      !_cancelRequested && await presentOfficeEditor(workspace),
            );
            final note = step.action == 'doc_write' && r.waitForOwner &&
                DocToolResult.noFolderNotes.any((reason) => r.note.endsWith(reason))
                ? HaleyPermissionOffer.instance.offer(r.note) : r.note;
            _lastToolNote = r.note;
            _log(ChatMessage.system(r.note));
            if (r.waitForOwner) ownerPrompt = note;
            return r.ok;
          }
          if (HaleyAppControl.actions.contains(step.action)) {
            final r = await _app.run(step);
            _lastToolNote = r.note;
            _log(ChatMessage.system(r.note));
            if (r.waitForOwner) ownerPrompt = r.note;
            return r.ok;
          }
          if (HaleyPictureTools.actions.contains(step.action)) {
            final r = await _pictures.run(step);
            _lastToolNote = r.note;
            if (r.picture != null) _lastMediaImages.add(r.picture!);
            _log(ChatMessage.system(r.note, image: r.picture));
            return r.ok;
          }
          if (HaleyMediaTools.actions.contains(step.action)) {
            final r = await _media.run(step, stillActive: mediaTurnActive);
            _lastToolNote = r.note;
            final preview = _media.takePreview();
            if (r.ok && step.action != 'media_list') {
              _lastMediaNote = r.note;
              _mediaMade++;
              _mediaMadeDescriptions.add(_sameItem((step.params['description'] ?? '').toString()));
              if (preview != null) _lastMediaImages.add(preview);
            }
            _log(ChatMessage.system(r.note, image: preview));
            if (r.waitForOwner) ownerPrompt = r.note;
            return r.ok;
          }
          return false;
      }
    } catch (e) {
      _log(ChatMessage.error('Action ${step.action} threw: $e'));
      return false;
    }
  }

  String _briefParams(TaskStep step) {
    if (step.params.isEmpty) return '';
    final entries = step.params.entries
        .map((e) => '${e.key}=${e.value}')
        .join(' ');
    return '`$entries`';
  }

  void _pushTurn(
    List<Map<String, String>> history,
    String assistant,
    String userNote,
  ) {
    history.add({'role': 'assistant', 'content': assistant});
    history.add({'role': 'user', 'content': userNote});
    while (history.length > _maxHistoryTurns * 2) {
      history.removeRange(0, 2);
    }
  }

  // ------------------------------------------------------------------
  // Skill replay
  // ------------------------------------------------------------------

  Map<String, Object> _routesBefore = const {};

  /// A skill that came down to one setting with a direct route: asked for by that route.
  /// [_Direct.none] hands over to the memorized steps (no route now, or the phone said no,
  /// so nothing happened); [_Direct.stop] ends the task with nothing more done.
  Future<_Direct> _replayDirect(Map<String, Object?>? d) async {
    final name = d?['setting'], value = d?['value'];
    if (name is! String || value == null) return _Direct.none;
    if (await HaleySkillPhone.routeRead(name) == value) {
      _log(ChatMessage.system('It is already set that way. Nothing was changed.'));
      return _Direct.done;
    }
    if (_cancelRequested) return _Direct.stop;
    switch (await HaleySkillPhone.routeSet(name, value)) {
      case SettingSet.done:
        _log(ChatMessage.system('Set it directly, without the screen.'));
        return _Direct.done;
      case SettingSet.unknown:
        _log(ChatMessage.error(
            'I sent the direct command for that and never heard back, so I do not know whether it changed. '
            'I did not try it another way, because it could then happen twice. Please check it.'));
        return _Direct.stop;
      case SettingSet.notSent:
      case SettingSet.refused:
        return _Direct.none;
    }
  }

  static const _navigation = {
    TaskStep.actionClickText, TaskStep.actionClickAt, TaskStep.actionScroll, TaskStep.actionSwipe,
    TaskStep.actionPressBack, TaskStep.actionOpenApp, TaskStep.actionWait,
  };

  /// The one routed setting a run changed, when changing it is all the run did: every step
  /// was moving around the phone's Settings (nothing typed, no other app opened, no tool
  /// used) and exactly one such setting reads differently than before. Null otherwise.
  @visibleForTesting
  static Map<String, Object?>? directOutcomeOf(List<TaskStep> steps, Map<String, Object> before, Map<String, Object> after,
      {Map<String, String> labels = const {}, String said = ''}) {
    if (before.isEmpty) return null;
    // Every route read before must be read again: an unread one may be the one that changed.
    if (before.keys.any((k) => !after.containsKey(k))) return null;
    // The run starts by opening Settings and never leaves by Home or by opening another app.
    final first = steps.where((s) => s.action != TaskStep.actionDone && s.action != TaskStep.actionWait).firstOrNull;
    if (first?.action != TaskStep.actionOpenApp) return null;
    for (final s in steps) {
      if (s.action == TaskStep.actionDone) continue;
      if (!_navigation.contains(s.action)) return null;
      if (s.action == TaskStep.actionOpenApp &&
          !RegExp(r'\bsettings\b', caseSensitive: false).hasMatch(s.stringParam('app') ?? s.stringParam('package') ?? '')) {
        return null;
      }
    }
    final changed = [
      for (final e in after.entries)
        if (before.containsKey(e.key) && before[e.key] != e.value) e,
    ];
    if (changed.length != 1) return null;
    // The one that changed has to be the one that was asked for, by name: in the request or
    // on what was tapped. A switch that changed by itself meanwhile is not the outcome.
    final tapped = [
      for (final s in steps)
        if (s.stringParam('text') case final t?) t,
    ];
    if (!settingNamed(labels[changed.single.key], said, tapped)) return null;
    return {'setting': changed.single.key, 'value': changed.single.value};
  }

  Future<Map<String, Object?>?> _directOutcome(String goal) async {
    if (_routesBefore.isEmpty) return null;
    final now = await HaleySkillPhone.routeReadings();
    return directOutcomeOf(_executedSteps, _routesBefore, now, labels: HaleySkillPhone.routeLabels, said: goal);
  }

  Future<bool> _replaySteps(List<TaskStep> steps, {bool Function()? active, bool explicit=false}) async {
    bool stopped() => _cancelRequested || active?.call()==false;
    for (final s in steps) {
      if (stopped()) return false;
      while (state == ExecutorState.paused) {
        await Future.delayed(const Duration(milliseconds: 300));
        if (_cancelRequested) return false;
      }
      step++;
      final nodes = explicit ? const <ScreenNode>[] : await _automation.dumpScreen().catchError(
        (_) => <ScreenNode>[],
      );
      _log(
        ChatMessage.agent(
          '**${s.action}** ${_briefParams(s)}\n\n(${explicit ? 'requested' : 'memorized'} step)',
          step: step,
        ),
      );
      final wait = s.action != TaskStep.actionWait && (!explicit || step < steps.length);
      final before = wait ? await _automation.mark() : null;
      if (stopped()) return false;
      final ok = await _performAction(s, nodes);
      if (explicit) _executedSteps.add(s);
      if (!ok && s.action != TaskStep.actionWait) {
        _log(ChatMessage.error('Replayed step failed: ${s.action}'));
        return false;
      }
      notifyListeners();
      if (wait) await _automation.settle(before, Duration(milliseconds: SettingsService.instance.stepDelayMs));
    }
    return true;
  }

  Future<void> _learnSkillIfWorthIt(
    String goal,
    SettingsService settings,
  ) async {
    if (_docsOnly || !settings.skillsEnabled || _usedSkillReplay) return;
    if (_executedSteps.isEmpty) return;
    await _skills.saveOrUpdate(goal, List.of(_executedSteps), direct: await _directOutcome(goal));
    _log(
      ChatMessage.system(
        'Memorized ${_executedSteps.length} steps for this goal.',
      ),
    );
  }

  // ------------------------------------------------------------------
  // Finalization
  // ------------------------------------------------------------------

  Future<void> _finalize(
    String goal,
    TaskStatus status,
    String? telegramChatId, {
    required bool privateTask,
  }) async {
    if (privateTask) {
      state = ExecutorState.idle;
      currentGoal = null;
      HaleyDocumentTools.instance.goal = null;
      _cancelRequested = false;
      notifyListeners();
      _broadcastOverlay();
      return;
    }
    final entry = TaskHistoryEntry(
      goal: goal,
      status: status,
      steps: step,
      startedAt: _startedAt ?? DateTime.now(),
      finishedAt: DateTime.now(),
      logs: List.of(_runLogLines),
    );
    // The other engine (her screen, or the card) may have added to it: never written over.
    await (await SharedPreferences.getInstance()).reload();
    await init();
    historyEntries.insert(0, entry);
    if (historyEntries.length > _maxHistoryEntries) {
      historyEntries.removeRange(_maxHistoryEntries, historyEntries.length);
    }
    await _persistHistory();

    final summary = status.summary(step);
    _log(ChatMessage.system(summary));
    // A faster way found or lost on the way is said once, with the result.
    final news = HaleySkillPhone.settingBridge.learned.takeNews();
    if (news != null) _log(ChatMessage.system(news));

    // An offline document goal is spoken by the voice turn that started it.
    if (SettingsService.instance.voiceFeedback && !_docsOnly && !_quiet) {
      await VoiceService.instance.speak(
        switch (status) {
          TaskStatus.waitingForOwner => ownerPrompt ?? summary,
          TaskStatus.success => PersonalityService.instance.completedReceipt(step, baseline: summary),
          _ => summary,
        } + (news == null ? '' : ' $news'),
      );
    }
    await SystemControlService.instance.notify(
      'Haley: ${status.label}',
      '$goal\n$summary',
    );

    if (telegramChatId != null) {
      onTaskFinished?.call(telegramChatId, entry);
    }

    state = ExecutorState.idle;
    currentGoal = null;
    _cancelRequested = false;
    notifyListeners();
    _broadcastOverlay();
  }
}

/// Counts failures of one exact action (name plus params). The second failure of the same
/// one returns what to tell the owner; the caller stops and asks.
class RepeatedFailure {
  final Map<String, int> _counts = {};

  String? record(TaskStep step, String? note) {
    final keys = step.params.keys.map((k) => k.toString()).toList()..sort();
    final key = '${step.action}|${keys.map((k) => '$k=${step.params[k]}').join('|')}';
    final count = (_counts[key] ?? 0) + 1;
    _counts[key] = count;
    if (count < 2) return null;
    // A note written for the model ("media_audio_generate seconds must be between 2 and 11") is
    // not read to the owner; a plain one ("No file named a.xlsx.") is (review Dec 30, #22). The
    // model's note stays in the steps log and diagnostics.
    final note0 = (note ?? '').trim();
    final why = RegExp(r'[_{}<>=\[\]]|\b[a-z]+[A-Z][a-z]').hasMatch(note0) ? '' : note0;
    if (why.isEmpty && note0.isNotEmpty) debugPrint('[TaskExecutor] ${step.action} failed twice: $note0');
    final what = step.action.replaceAll('_', ' ');
    return why.isEmpty
        ? "I tried to $what twice and it didn't work. What would you like me to do instead?"
        : "I tried to $what twice and it didn't work: $why What would you like me to do instead?";
  }
}

/// One goal run's offline planner lease (null when the planner is online or off).
final class _PlannerLease {
  _PlannerLease(this.id);
  int? id;
}

enum _Direct { done, none, stop }
