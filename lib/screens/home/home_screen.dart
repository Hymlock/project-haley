import '../../widgets/haley_motion.dart';
import '../../widgets/haley_symbol.dart';
import '../../theme/haley_look.dart';
import 'dart:async';

import '../../services/app_launcher_service.dart';
import '../../services/haley_calendar.dart' show HaleyCalendarTarget;
import '../../services/haley_notes_check.dart';
import '../../services/haley_ask.dart';
import '../../services/haley_name_match.dart';
import '../../services/haley_account_route.dart';

import 'dart:ui';
import 'package:flutter/scheduler.dart';
import 'package:flutter/services.dart';
import 'package:flutter/material.dart';
import '../settings/haley_memory_hub_sheet.dart';
import 'package:intl/intl.dart';

import '../../models/task_history_entry.dart';
import '../../services/haley_bubble.dart';
import '../../services/haley_conversation_log.dart';
import '../../services/haley_output_history.dart';
import '../../services/calendar_reminder_service.dart';
import '../../services/haley_app_control.dart';
import '../../services/haley_picture_tools.dart';
import '../../widgets/haley_output_history_view.dart';
import '../../widgets/haley_clear_conversation_button.dart';
import '../../widgets/haley_shelf.dart';
import '../../widgets/haley_picture_viewer.dart';
import '../../services/jarvis_service.dart';
import '../../services/macro_recorder_service.dart';
import '../../services/jarvis_memory_gate.dart' show JarvisTurnOrigin;
import '../../services/haley_share_inbox.dart';
import '../../services/haley_document_workspace.dart';
import '../../services/haley_captures.dart';
import '../../services/haley_shared_files.dart';
import '../haley_shared_files_screen.dart';
import '../settings/haley_document_screen.dart';
import '../settings/haley_settings_index.dart';
import '../settings/settings_screen.dart';
import '../../widgets/haley_tools_card.dart';
import '../../services/notes_knowledge_service.dart';
import '../../services/proactive_agent_service.dart';
import '../../services/screen_automation_service.dart' hide Size;
import '../../services/settings_service.dart';
import '../../services/task_executor.dart';
import '../../services/todo_service.dart';
import '../../services/voice_service.dart';
import '../../theme/app_theme.dart';
import '../../widgets/chat_bubble.dart';
import '../../widgets/glass_widgets.dart';
import '../../widgets/jarvis_hud_widget.dart';
import '../../widgets/status_chip.dart';
import '../pipeline_studio/pipeline_studio_screen.dart';
import '../haley_app_pages.dart';
import '../history/task_history_screen.dart';
import '../sessions/session_detail_screen.dart';
import '../../services/haley_run.dart';
import '../../services/haley_router.dart';
import '../../widgets/haley_run_card.dart';
import '../settings/haley_move_screen.dart';
import '../../pipeline_studio/studio_triggers.dart';
import '../../services/haley_undo.dart';
import '../../services/haley_questions.dart';

/// Main screen: live task transcript, task input with voice, overlay toggle.
class HomeScreen extends StatefulWidget {
  const HomeScreen({super.key});

  @override
  State<HomeScreen> createState() => _HomeScreenState();
}

class _HomeScreenState extends State<HomeScreen> with WidgetsBindingObserver implements HaleyAppHost, HaleySettingHost, HaleyMemorySearchHost {
  final _executor = TaskExecutor.instance;
  final _automation = ScreenAutomationService.instance;
  final _voice = VoiceService.instance;
  final _inputController = TextEditingController();
  final _inputFocus = FocusNode();
  final _scrollController = ScrollController();

  String? _sharedText;
  int _sharedFiles = 0;
  StreamSubscription<int>? _sharedFilesSub;
  Timer? _queueRefresh;
  bool _serviceEnabled = false;
  bool _overlayActive = false;
  bool _listening = false;
  AppMode _mode = AppMode.agent;

  /// True while either an agent task or a chat reply is in flight.
  bool get _busy => _executor.isBusy || _executor.isChatBusy;

  @override
  void initState() {
    super.initState();
    HaleyUndo.instance.listen();
    JarvisService.instance.onTypeHere = _inputFocus.requestFocus;
    WidgetsBinding.instance.addObserver(this);
    WidgetsBinding.instance.addPostFrameCallback((_) => JarvisService.instance.openTappedResult());
    // A result tapped while Haley is already in front (behind the panel) arrives without a resume.
    _tappedPort.setMethodCallHandler((call) async {
      if (call.method == 'arrived' && mounted) await JarvisService.instance.openTappedResult();
    });
    unawaited(JarvisService.instance.resumeCutOff());
    _executor.addListener(_onExecutorUpdate);
    JarvisService.instance.addListener(_onJarvisTypedReadBack);
    JarvisService.instance.addListener(_noteExchange);
    unawaited(HaleyConversationLog.instance.load());
    unawaited(HaleyRuns.instance.load());
    _queueRefresh = Timer.periodic(const Duration(seconds: 2), (_) {
      if (mounted && WidgetsBinding.instance.lifecycleState == AppLifecycleState.resumed) {
        unawaited(HaleyRuns.instance.load(quiet: true));
      }
    });
    unawaited(HaleyRuns.instance.loadTimes());
    HaleyRuns.instance.addListener(HaleyOutputHistory.instance.changed);
    HaleyOutputHistory.instance.present = (link) async {
      if (!mounted || WidgetsBinding.instance.lifecycleState != AppLifecycleState.resumed) return false;
      return _outputs.open(context, link);
    };
    HaleyOutputHistory.instance.presentAll = () async {
      if (!mounted || WidgetsBinding.instance.lifecycleState != AppLifecycleState.resumed) return false;
      unawaited(Navigator.of(context).push(MaterialPageRoute<void>(builder: (_) => HaleyOutputHistoryScreen(opener: _outputs))));
      return true;
    };
    HaleyAppControl.instance.host = this;
    // Picture tool results open in the picture viewer while Haley is in front.
    HaleyPictureTools.instance.display = (picture) async {
      if (!mounted || WidgetsBinding.instance.lifecycleState != AppLifecycleState.resumed) return;
      if (HaleyPictureViewer.isOpen) Navigator.of(context).pop();
      unawaited(HaleyPictureViewer.open(context, [picture], 0));
    };
    HaleyShareInbox.listen(_takeShare);
    _takeShare();
    _sharedFilesSub = HaleySharedFiles.instance.arrivals.listen((_) => _countSharedFiles());
    HaleySharedFiles.instance.presentReader = _presentSharedReader;
    _countSharedFiles();
    // Layout A (owner, Dec 6): the Haley screen is the only screen. The older Agent and Chat
    // modes are no longer offered; their routes are reached through Haley's own router.
    _mode = AppMode.jarvis;
    if (SettingsService.instance.appMode != AppMode.jarvis) {
      SettingsService.instance.setAppMode(AppMode.jarvis);
    }
    WidgetsBinding.instance.addPostFrameCallback((_) {
      unawaited(HaleyMoveScreen.afterMove(context));
    });

    // Connect Google Assistant style wake-word trigger to auto-switch into JARVIS HUD
    JarvisService.instance.onWakeWordTriggered = (words) {
      if (words != null) unawaited(StudioTriggers.instance.wake(words)); // Studio "When woken" steps, if the owner turned them on
      if (mounted && _mode != AppMode.jarvis) {
        setState(() => _mode = AppMode.jarvis);
        SettingsService.instance.setAppMode(AppMode.jarvis);
        JarvisService.instance.speakGreeting(force: true);
      }
    };

    if (_mode == AppMode.jarvis) {
      JarvisService.instance.onEnterJarvisMode();
      WidgetsBinding.instance.addPostFrameCallback((_) {
        JarvisService.instance.speakGreeting();
      });
    }
    if (SettingsService.instance.jarvisAlwaysOn) {
      JarvisService.instance.ensureAlwaysOnRunning();
    }
    _voice.listeningNotifier.addListener(_onVoiceListeningChanged);
    ProactiveAgentService.instance.addListener(_onProactiveUpdate);
    ProactiveAgentService.instance.evaluateProactiveNeeds();
    _refreshStates();
  }

  /// Haley opens her own pages by voice or from the planner, only while she is on screen.
  /// The phone's own calendar; what an older copy kept in Haley's list is moved there first.
  Future<void> _openCalendar() async {
    final tell = ScaffoldMessenger.of(context);
    final said = CalendarReminderService.instance.waiting == 0
        ? await AppLauncherService.instance.openCalendar(HaleyCalendarTarget.phone) ? null : 'No calendar app opened.'
        : await CalendarReminderService.instance.moveOld();
    if (said != null) tell.showSnackBar(SnackBar(content: Text(said)));
  }

  @override
  Future<bool> openPage(AppPage page) async {
    if (!mounted || WidgetsBinding.instance.lifecycleState != AppLifecycleState.resumed) return false;
    final nav = Navigator.of(context);
    final screen = haleyAppPage(page);
    if (screen != null) return pushHaleyPage(nav, page, screen);
    if (page == AppPage.newChat && _executor.isBusy) return false;
    nav.popUntil((r) => r.isFirst);
    switch (page) {
      case AppPage.tasks:
        _showTodosSheet();
      case AppPage.calendar:
        unawaited(_openCalendar());
      case AppPage.notes:
        _showNotesSheet();
      case AppPage.conversation:
        _showConversation();
      case AppPage.newChat:
        _executor.clearTranscript();
      default:
        return false;
    }
    return true;
  }

  @override
  Future<bool> openLocalMemorySearch(String query) async {
    if (!mounted || WidgetsBinding.instance.lifecycleState != AppLifecycleState.resumed) return false;
    Route<dynamic>? current;
    Navigator.of(context).popUntil((route) { current = route; return true; });
    if (current is PopupRoute<dynamic>) return false;
    unawaited(HaleyMemoryHubSheet.open(context, query: query));
    return true;
  }

  @override
  Future<bool> openSetting(String title) async {
    if (!mounted || WidgetsBinding.instance.lifecycleState != AppLifecycleState.resumed) return false;
    final row = exactHaleySetting(title);
    final screen = row == null
        ? SettingsScreen(search: title)
        : row.open(context) ?? HaleySettingInView(title: row.title, child: const SettingsScreen());
    return pushHaleyPage(Navigator.of(context), AppPage.settings, screen, routeKey: 'settings-find:$title');
  }

  Future<void> _takeShare() async {
    final text = await HaleyShareInbox.take();
    if (mounted && text != null) setState(() => _sharedText = text);
  }

  void _reviewShare() {
    final text = _sharedText;
    if (text == null) return;
    setState(() => _sharedText = null);
    Navigator.of(context).push<void>(MaterialPageRoute<void>(
      builder: (_) => Scaffold(
        appBar: AppBar(title: const Text('Review shared text')),
        body: ListView(
          padding: const EdgeInsets.all(16),
          children: [
            const Text('Review or edit this text before asking Haley to translate it. Nothing runs automatically.'),
            const SizedBox(height: 12),
            HaleyToolsCard(initialText: text, translationOnly: true),
          ],
        ),
      ),
    ));
  }

  void _onVoiceListeningChanged() {
    if (mounted && _listening != _voice.listeningNotifier.value) {
      setState(() => _listening = _voice.listeningNotifier.value);
    }
  }

  @override
  void dispose() {
    _exchangeScroll.dispose();
    _queueRefresh?.cancel();
    JarvisService.instance.onTypeHere = null;
    _inputFocus.dispose();
    if (identical(HaleyAppControl.instance.host, this)) HaleyAppControl.instance.host = null;
    HaleyPictureTools.instance.display = null;
    HaleyShareInbox.listen(null);
    unawaited(_sharedFilesSub?.cancel());
    if (HaleySharedFiles.instance.presentReader == _presentSharedReader) HaleySharedFiles.instance.presentReader = null;
    _tappedPort.setMethodCallHandler(null);
    _voice.listeningNotifier.removeListener(_onVoiceListeningChanged);
    ProactiveAgentService.instance.removeListener(_onProactiveUpdate);
    JarvisService.instance.onWakeWordTriggered = null;
    if (!SettingsService.instance.jarvisAlwaysOn) {
      JarvisService.instance.onExitJarvisMode();
    }
    WidgetsBinding.instance.removeObserver(this);
    _executor.removeListener(_onExecutorUpdate);
    JarvisService.instance.removeListener(_onJarvisTypedReadBack);
    JarvisService.instance.removeListener(_noteExchange);
    HaleyOutputHistory.instance.present = null;
    HaleyOutputHistory.instance.presentAll = null;
    _inputController.dispose();
    _scrollController.dispose();
    super.dispose();
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.resumed) {
      // A demonstration started by voice from the wake panel shows its Save chip here too.
      MacroRecorderService.instance.recordingNow();
      // Lists and notes changed by wake word while her screen was away show now (review Dec 30, #1).
      unawaited(HaleyRouter.refreshStores());
      _serviceRechecks = 0;
      _refreshStates();
      _countSharedFiles();
      JarvisService.instance.openTappedResult();
      unawaited(JarvisService.instance.resumeCutOff());
    } else {
      JarvisService.instance.expireTypedMemoryReadBack(reason: 'lifecycle:$state');
    }
  }

  static const _tappedPort = MethodChannel('com.local.haley/tapped');

  Future<void> _countSharedFiles() async {
    final n = (await HaleySharedFiles.instance.list()).length;
    if (mounted && n != _sharedFiles) setState(() => _sharedFiles = n);
    if (n == 0 || WidgetsBinding.instance.lifecycleState != AppLifecycleState.resumed) return;
    final asked = await HaleyCaptures.instance.arrived();
    if (asked != null) await JarvisService.instance.tell(asked);
  }

  /// Voice opened a shared file: show the reader while Haley is in front.
  Future<bool> _presentSharedReader() async {
    if (!mounted || WidgetsBinding.instance.lifecycleState != AppLifecycleState.resumed) return false;
    return HaleyDocumentScreen.present(Navigator.of(context), HaleyDocumentWorkspace.instance);
  }

  Future<void> _openSharedFiles() async {
    await Navigator.of(context).push(MaterialPageRoute<void>(builder: (_) => const HaleySharedFilesScreen()));
    await _countSharedFiles();
  }

  void _onJarvisTypedReadBack() => _rebuildSoon();

  /// A service can report a change while a page is still being built (opening a screen starts
  /// it): the redraw then waits for that frame to finish.
  void _rebuildSoon() {
    if (!mounted) return;
    if (SchedulerBinding.instance.schedulerPhase == SchedulerPhase.persistentCallbacks) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted) setState(() {});
      });
      return;
    }
    setState(() {});
  }

  Future<void> _refreshStates() async {
    final enabled = await _automation.isServiceEnabled();
    final overlay = await HaleyBubble.instance.look();
    await HaleyNotesCheck.refresh();
    if (mounted) {
      setState(() {
        _serviceEnabled = enabled;
        _overlayActive = overlay;
      });
    }
    // Android reconnects screen control a few seconds after an update or a restart. Keep
    // looking for a while so the warning does not stay up when the service is in fact on.
    if (!enabled && mounted && _serviceRechecks < 6) {
      _serviceRechecks++;
      Future<void>.delayed(Duration(seconds: 3 * _serviceRechecks), () {
        if (mounted && !_serviceEnabled) _refreshStates();
      });
    } else if (enabled) {
      _serviceRechecks = 0;
    }
  }

  int _serviceRechecks = 0;

  void _onExecutorUpdate() {
    if (!mounted) return;
    setState(() {});
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (_scrollController.hasClients) {
        _scrollController.animateTo(
          _scrollController.position.maxScrollExtent,
          duration: const Duration(milliseconds: 250),
          curve: Curves.easeOut,
        );
      }
    });
  }

  void _onProactiveUpdate() {
    if (mounted) setState(() {});
  }

  void _submit(String text) {
    final goal = text.trim();
    if (goal.isEmpty || _busy) return;
    _inputController.clear();
    if (_mode == AppMode.agent) {
      // One path (step G): Agent mode starts the one request at the planner stage;
      // the planner is reached only from processCommand.
      JarvisService.instance.processCommand(
        goal,
        origin: JarvisTurnOrigin.ownerTyped,
        surface: AskSurface.screen,
        source: AskSource.ownerTyped,
        stage: AskStage.planner,
      );
    } else if (_mode == AppMode.chat) {
      // Chat mode starts the one request at the talk stage: never device actions.
      JarvisService.instance.processCommand(
        goal,
        origin: JarvisTurnOrigin.ownerTyped,
        surface: AskSurface.screen,
        source: AskSource.ownerTyped,
        stage: AskStage.talk,
      );
    } else {
      // Owner-typed jarvis box only — not OCR/share/proactive.
      JarvisService.instance.processCommand(
        goal,
        origin: JarvisTurnOrigin.ownerTyped,
      );
    }
  }

  Future<void> _toggleListening() async {
    if (_listening) {
      await _voice.stopListening();
      setState(() => _listening = false);
      return;
    }
    final started = await _voice.startListening(
      continuous: false,
      onResult: (words, isFinal, candidates) {
        if (!mounted) return;
        setState(() {
          _inputController.text = words;
          if (isFinal) _listening = false;
        });
      },
    );
    if (!started && mounted) {
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(
          content: Text(
            'Speech recognition unavailable — check microphone permission.',
          ),
        ),
      );
    }
    setState(() => _listening = started);
  }

  Future<void> _toggleOverlay() async {
    final reply = await HaleyBubble.instance.change(!_overlayActive, ask: true);
    if (!mounted) return;
    ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(reply)));
    await _refreshStates();
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final isJarvis = _mode == AppMode.jarvis;

    return LiquidGlassScaffold(
      isJarvis: isJarvis,
      drawer: _sessionsDrawer(theme),
      appBar: AppBar(
        backgroundColor: Colors.transparent,
        elevation: 0,
        scrolledUnderElevation: 0,
        iconTheme:
            isJarvis ? IconThemeData(color: haleyAccent) : null,
        title: Row(
          children: [
            const HaleySymbol(size: 30),
            const SizedBox(width: 10),
            Text(
              'Haley',
              style: isJarvis
                  ? TextStyle(
                      color: haleyAccent,
                      fontWeight: FontWeight.w900,
                      fontFamily: 'monospace',
                    )
                  : const TextStyle(
                      fontWeight: FontWeight.w800,
                      letterSpacing: 0.4,
                    ),
            ),
            const SizedBox(width: 10),
            ServiceStatusDot(enabled: _serviceEnabled),
          ],
        ),
        actions: [
          IconButton(
            tooltip: _overlayActive
                ? 'Hide floating bubble'
                : 'Show floating bubble',
            onPressed: _toggleOverlay,
            icon: Icon(
              _overlayActive ? Icons.bubble_chart : Icons.bubble_chart_outlined,
              color: isJarvis ? haleyAccent : null,
            ),
          ),
        ],
      ),
      body: LayoutBuilder(
        builder: (context, box) => PopScope(
          canPop: false,
          onPopInvokedWithResult: (didPop, _) {
            if (didPop) return;
            if (!(_shelf.currentState?.close() ?? false)) SystemNavigator.pop();
          },
          child: Stack(
            children: [
              Padding(
                // Room for the closed shelf's handle.
                padding: EdgeInsets.only(bottom: box.maxHeight * HaleyShelf.resting(box.maxHeight)),
                child: _haleyBody(theme, isJarvis),
              ),
              HaleyShelf(
                key: _shelf,
                openPage: (page) {
                  JarvisService.instance.expireTypedMemoryReadBack(reason: 'shelf:${page.name}');
                  return openPage(page);
                },
                say: _submit,
              ),
            ],
          ),
        ),
      ),
    );
  }

  final GlobalKey<HaleyShelfState> _shelf = GlobalKey<HaleyShelfState>();

  /// The owner's last request and Haley's latest reply; the full history is one tap away.
  final _exchangeScroll = ScrollController(keepScrollOffset: false);
  double _historyPull = 0;

  bool _historyGesture(ScrollNotification n) {
    if (n.depth != 0 || n.metrics.axis != Axis.vertical) return false;
    if (n is ScrollStartNotification) _historyPull = 0;
    if (n is OverscrollNotification && n.dragDetails != null && n.metrics.extentBefore == 0) {
      _historyPull -= n.overscroll;
    }
    if (n is ScrollEndNotification && _historyPull >= 54 && n.metrics.extentBefore == 0) {
      _historyPull = 0;
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted) _showConversation();
      });
    }
    return false;
  }

  String get _latestExchangeReply => [
    HaleyAccountRoute.instance.display.value ?? '',
    JarvisService.instance.lastJarvisSpeech.trim(),
  ].where((text) => text.isNotEmpty).join('\n\n');

  void _showFullExchangeReply() {
    showDialog<void>(
      context: context,
      builder: (context) => ListenableBuilder(
        listenable: Listenable.merge([
          HaleyAccountRoute.instance.display,
          JarvisService.instance,
        ]),
        builder: (context, _) {
          final reply = _latestExchangeReply;
          return AlertDialog(
            title: const Text('Full reply'),
            content: SingleChildScrollView(
              key: const ValueKey('haley-full-reply-scroll'),
              child: Text(reply, key: const ValueKey('haley-full-reply-text')),
            ),
            actions: [
              TextButton(
                onPressed: () => Navigator.of(context).pop(),
                child: const Text('Close'),
              ),
            ],
          );
        },
      ),
    );
  }

  Widget _exchangeCard() {
    return ListenableBuilder(
      listenable: Listenable.merge([JarvisService.instance, HaleyAccountRoute.instance.display, HaleyNameMatch.instance.shown, HaleyQuestions.instance.changed]),
      builder: (context, _) {
        final asked = JarvisService.instance.lastUserSpeech.trim();
        // Both when one request had an account part and another.
        final reply = _latestExchangeReply;
        if (asked.isEmpty && reply.isEmpty) return const SizedBox.shrink();
        final question = HaleyQuestions.choicesOf; // a button of a question since replaced does nothing
        return Semantics(
          button: true,
          label: 'Last request and reply. Tap for history.',
          child: GestureDetector(
            behavior: HitTestBehavior.opaque,
            key: const ValueKey('haley-exchange'),
            onTap: _showConversation,
            child: Container(
              width: double.infinity,
              color: Colors.black,
              padding: const EdgeInsets.fromLTRB(18, 8, 18, 4),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  if (reply.length > 180)
                    TextButton(
                      key: const ValueKey('haley-open-full-reply'),
                      onPressed: _showFullExchangeReply,
                      child: const Text('Read full reply'),
                    ),
                  if (asked.isNotEmpty)
                    Text(
                      asked,
                      maxLines: 2,
                      overflow: TextOverflow.ellipsis,
                      style: TextStyle(color: Colors.white.withValues(alpha: 0.6), fontSize: HaleyDesign.small),
                    ),
                  if (reply.isNotEmpty)
                    Padding(
                      padding: const EdgeInsets.only(top: 4),
                      child: Text(
                        reply,
                        style: TextStyle(color: haleyAccent, fontSize: HaleyDesign.label, height: 1.3),
                      ),
                    ),
                  // Her "which one?": the same choices she says, one under the other.
                  for (final pick in HaleyQuestions.choices)
                    Padding(
                      padding: const EdgeInsets.only(top: 6),
                      child: SizedBox(
                        width: double.infinity,
                        child: OutlinedButton(
                          key: ValueKey('haley-choice-$pick'),
                          style: OutlinedButton.styleFrom(
                            foregroundColor: haleyAccent,
                            side: BorderSide(color: haleyAccent.withValues(alpha: 0.6)),
                            alignment: Alignment.centerLeft,
                          ),
                          onPressed: () {
                            if (question == HaleyQuestions.choicesOf) _submit(pick);
                          },
                          child: Text(pick[0].toUpperCase() + pick.substring(1)),
                        ),
                      ),
                    ),
                ],
              ),
            ),
          ),
        );
      },
    );
  }

  String _lastNotedReply = '';

  void _noteExchange() {
    final j = JarvisService.instance;
    // Words still being heard change with every syllable: they are noted once they are a request.
    if (j.phase == JarvisPhase.listening) return;
    unawaited(HaleyConversationLog.instance.note(j.lastUserSpeech, j.lastReplyPrivate ? 'I read it to you. It is not kept here.' : j.lastJarvisSpeech,
        settled: j.phase == JarvisPhase.speaking || j.phase == JarvisPhase.idle));
    // A new reply may mean a new output; the row re-reads the catalogs once per reply.
    if (j.lastJarvisSpeech != _lastNotedReply) {
      // Streaming extensions must not drag a reader back to the start.
      if (!j.lastJarvisSpeech.startsWith(_lastNotedReply) &&
          _exchangeScroll.hasClients && _exchangeScroll.offset > 0) {
        _exchangeScroll.jumpTo(0);
      }
      _lastNotedReply = j.lastJarvisSpeech;
      HaleyOutputHistory.instance.changed();
    }
  }

  late final HaleyOutputOpener _outputs = HaleyOutputOpener(openPage: openPage, say: _submit);

  /// The conversation so far, newest first, with the planner's step log behind a second tab.
  void _showConversation() {
    final theme = Theme.of(context);
    showModalBottomSheet<void>(
      context: context,
      isScrollControlled: true,
      backgroundColor: const Color(0xF2090E17),
      builder: (sheet) => DefaultTabController(
        length: 2,
        child: SizedBox(
          height: MediaQuery.of(sheet).size.height * 0.82,
          child: Column(
            children: [
              TabBar(
                labelColor: haleyAccent,
                unselectedLabelColor: Colors.white70,
                indicatorColor: haleyAccent,
                tabs: [Tab(text: 'Conversation'), Tab(text: 'Steps')],
              ),
              Expanded(
                child: TabBarView(
                  children: [
                    ListenableBuilder(
                      listenable: HaleyConversationLog.instance,
                      builder: (context, _) {
                        final turns = HaleyConversationLog.instance.entries.reversed.toList();
                        if (turns.isEmpty) {
                          return const Center(
                            child: Text('Nothing yet. Ask Haley something.', style: TextStyle(color: Colors.white70)),
                          );
                        }
                        return ListView.separated(
                          padding: const EdgeInsets.fromLTRB(18, 12, 18, 12),
                          itemCount: turns.length + 1,
                          separatorBuilder: (_, __) => const Divider(color: Colors.white12, height: 20),
                          itemBuilder: (context, i) {
                            if (i == turns.length) {
                              return HaleyClearConversationButton(
                                clear: HaleyConversationLog.instance.clear,
                              );
                            }
                            final turn = turns[i];
                            return HaleyArrives(key: ValueKey(turn.at), order: i, child: Column(
                              crossAxisAlignment: CrossAxisAlignment.start,
                              children: [
                                Text(
                                  TimeOfDay.fromDateTime(turn.at).format(context),
                                  style: const TextStyle(color: Colors.white38, fontSize: HaleyDesign.small),
                                ),
                                if (turn.asked.isNotEmpty)
                                  Text(turn.asked, style: const TextStyle(color: Colors.white70, fontSize: HaleyDesign.label)),
                                if (turn.reply.isNotEmpty)
                                  Padding(
                                    padding: const EdgeInsets.only(top: 4),
                                    child: SelectableText(
                                      turn.reply,
                                      style: TextStyle(color: haleyAccent, fontSize: HaleyDesign.label, height: 1.3),
                                    ),
                                  ),
                              ],
                            ));
                          },
                        );
                      },
                    ),
                    _transcript(theme),
                  ],
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }

  Widget _haleyBody(ThemeData theme, bool isJarvis) {
    return LayoutBuilder(
      builder: (context, box) => Column(
        children: [
          if (_sharedText != null)
            ListTile(
              leading: const Icon(Icons.share_outlined),
              title: const Text('Review shared text'),
              onTap: _reviewShare,
              trailing: IconButton(
                tooltip: 'Discard shared text',
                icon: const Icon(Icons.close),
                onPressed: () => setState(() => _sharedText = null),
              ),
            ),
          if (_sharedFiles > 0)
            ListTile(
              leading: const Icon(Icons.inbox_outlined),
              title: Text(_sharedFiles == 1 ? '1 file shared with Haley' : '$_sharedFiles files shared with Haley'),
              subtitle: const Text('Tap to read, view or remove'),
              onTap: _openSharedFiles,
            ),
          if (!_serviceEnabled &&
              (_mode == AppMode.agent || _mode == AppMode.jarvis))
            _warning('Screen control is unavailable',
                'Controls for other apps need Android accessibility. Tap to check again or turn it on.',
                // A tap looks again first (Android may have reconnected it); only when it is really
                // off does it open Android's accessibility page, where the owner flips the switch.
                () async {
              _serviceRechecks = 0;
              await _refreshStates();
              if (!mounted || _serviceEnabled) return;
              await _automation.openAccessibilitySettings();
            }),
          if (HaleyNotesCheck.off)
            _warning("Haley's notifications are off",
                'Reminders, alerts, finished work and shell pairing need them. Tap to allow.', () async {
              await HaleyNotesCheck.turnOn();
              if (mounted) setState(() {});
            }),
          if (_mode != AppMode.jarvis &&
              ProactiveAgentService.instance.currentSuggestion != null)
            _agentProactiveBanner(theme),
          if (JarvisService.instance.typedMemoryReadBack != null)
            TypedMemoryReadBackHost(
              key: ValueKey(JarvisService.instance.typedMemoryReadBack!.id),
              readBack: JarvisService.instance.typedMemoryReadBack!,
              hostIsJarvisMode: isJarvis,
              onShown: JarvisService.instance.acknowledgeTypedReadBack,
              onConfirm: JarvisService.instance.confirmTypedReadBack,
              onDismiss: (id) {
                final jarvis = JarvisService.instance;
                if (jarvis.typedMemoryReadBack?.id == id) {
                  jarvis.expireTypedMemoryReadBack(reason: 'dismiss');
                }
              },
            ),
          if (_executor.isBusy) _activeTaskBar(theme),
          // Size the reply shelf against the remaining space, after the input
          // and any large-text notices, rather than half the whole screen.
          Expanded(
            child: LayoutBuilder(
              builder: (context, middle) => Column(
                children: [
                  Expanded(
                    child: TickerMode(
                      enabled: !MediaQuery.disableAnimationsOf(context),
                      child: const JarvisHudWidget(),
                    ),
                  ),
                  ConstrainedBox(
                    constraints: BoxConstraints(maxHeight: middle.maxHeight * .62),
                    child: NotificationListener<ScrollNotification>(
                      onNotification: _historyGesture,
                      child: SingleChildScrollView(
                        controller: _exchangeScroll,
                        physics: const AlwaysScrollableScrollPhysics(parent: ClampingScrollPhysics()),
                        child: Column(
                          mainAxisSize: MainAxisSize.min,
                          children: [
                            _exchangeCard(),
                            HaleyRunCard(accent: haleyAccent, onResult: JarvisService.instance.openResult),
                            HaleyOutputRow(opener: _outputs),
                          ],
                        ),
                      ),
                    ),
                  ),
                ],
              ),
            ),
          ),
          _undoButton(theme),
          Container(color: Colors.black, child: _inputBar(theme)),
        ],
      ),
    );
  }

  // ------------------------------------------------------------------
  // Sessions sidebar (navigation drawer)
  // ------------------------------------------------------------------

  Widget _sessionsDrawer(ThemeData theme) {
    final entries = _executor.historyEntries;
    final isDark = theme.brightness == Brightness.dark;

    return Drawer(
      backgroundColor: isDark ? const Color(0xEE090E17) : const Color(0xEEFFFFFF),
      elevation: 0,
      child: SafeArea(
        child: ListView(
          padding: EdgeInsets.zero,
          children: [
            Padding(
              padding: const EdgeInsets.fromLTRB(20, 20, 20, 12),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Row(children: [
                    const HaleySymbol(size: 36),
                    const SizedBox(width: 12),
                    Text(
                      'Haley',
                      style: theme.textTheme.titleMedium?.copyWith(
                        fontWeight: FontWeight.w800,
                        letterSpacing: 0.5,
                      ),
                    ),
                  ]),
                  const SizedBox(height: 4),
                  Text(
                    'Chat sessions & task history',
                    style: theme.textTheme.bodySmall?.copyWith(
                      color: theme.colorScheme.onSurfaceVariant,
                    ),
                  ),
                ],
              ),
            ),
            if (_executor.isBusy)
              ListTile(
                dense: true,
                leading: const SizedBox(
                  width: 20,
                  height: 20,
                  child: CircularProgressIndicator(strokeWidth: 2.5),
                ),
                title: Text(
                  _executor.currentGoal ?? 'Running task…',
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: const TextStyle(
                    fontSize: HaleyDesign.label,
                    fontWeight: FontWeight.w600,
                  ),
                ),
                subtitle: const Text(
                  'Live session in progress',
                  style: TextStyle(fontSize: HaleyDesign.small),
                ),
                onTap: () => Navigator.of(context).pop(),
              ),
            ListTile(
              leading: const Icon(Icons.add_comment_outlined),
              title: const Text(
                'New chat',
                style: TextStyle(fontWeight: FontWeight.w600),
              ),
              subtitle: const Text(
                'Clear the live transcript',
                style: TextStyle(fontSize: HaleyDesign.small),
              ),
              enabled: !_executor.isBusy,
              onTap: () async {
                Navigator.of(context).pop();
                final reset = await HaleyAppControl.instance.answer('open new chat');
                if (!mounted || reset == null || reset.spoken.startsWith('Started')) return;
                ScaffoldMessenger.of(this.context).showSnackBar(SnackBar(content: Text(reset.spoken)));
              },
            ),
            const Divider(indent: 12, endIndent: 12),
            Padding(
              padding: const EdgeInsets.fromLTRB(20, 4, 20, 4),
              child: Text(
                'PRODUCTIVITY SUITE',
                style: TextStyle(
                  fontSize: HaleyDesign.small,
                  fontWeight: FontWeight.w800,
                  color: theme.colorScheme.onSurfaceVariant,
                ),
              ),
            ),
            ListTile(
              leading: const Icon(Icons.checklist_outlined),
              title: const Text('Tasks & To-Do', style: TextStyle(fontSize: HaleyDesign.label, fontWeight: FontWeight.w600)),
              subtitle: Text(
                '${TodoService.instance.pendingItems.length} pending items',
                style: const TextStyle(fontSize: HaleyDesign.small),
              ),
              onTap: () {
                Navigator.of(context).pop();
                _showTodosSheet();
              },
            ),
            ListTile(
              leading: const Icon(Icons.calendar_month_outlined),
              title: const Text('Calendar', style: TextStyle(fontSize: HaleyDesign.label, fontWeight: FontWeight.w600)),
              subtitle: Text(
                CalendarReminderService.instance.waiting == 0
                    ? "Open your phone's calendar"
                    : 'Move ${CalendarReminderService.instance.waiting} from Haley\'s old list to your phone\'s calendar',
                style: const TextStyle(fontSize: HaleyDesign.small),
              ),
              onTap: () {
                Navigator.of(context).pop();
                unawaited(_openCalendar());
              },
            ),
            ListTile(
              leading: const Icon(Icons.menu_book_outlined),
              title: const Text('Notes & Knowledge Base', style: TextStyle(fontSize: HaleyDesign.label, fontWeight: FontWeight.w600)),
              subtitle: Text(
                '${NotesKnowledgeService.instance.notes.length} notes stored',
                style: const TextStyle(fontSize: HaleyDesign.small),
              ),
              onTap: () {
                Navigator.of(context).pop();
                _showNotesSheet();
              },
            ),
            ListTile(
              leading: Icon(Icons.account_tree_outlined, color: haleyAccent),
              title: const Text('Pipeline Studio', style: TextStyle(fontSize: HaleyDesign.label, fontWeight: FontWeight.w600)),
              subtitle: const Text(
                'Build and run node workflows: text, AI, pictures, sound',
                style: TextStyle(fontSize: HaleyDesign.small),
              ),
              onTap: () {
                Navigator.of(context).pop();
                Navigator.of(context).push(
                  MaterialPageRoute(builder: (_) => const PipelineStudioScreen()),
                );
              },
            ),
            // Settings in the side menu too (UI audit, Dec 9: it was only reachable by asking).
            ListTile(
              leading: Icon(Icons.settings_outlined, color: haleyAccent),
              title: const Text('Settings', style: TextStyle(fontSize: HaleyDesign.label, fontWeight: FontWeight.w600)),
              subtitle: const Text('Haley, her voice, models, permissions and privacy',
                  style: TextStyle(fontSize: HaleyDesign.small)),
              onTap: () {
                Navigator.of(context).pop();
                Navigator.of(context).push(
                  MaterialPageRoute(builder: (_) => haleyAppPage(AppPage.settings)!),
                );
              },
            ),
            const Divider(indent: 12, endIndent: 12),
            Padding(
              padding: const EdgeInsets.fromLTRB(20, 4, 20, 4),
              child: Text(
                'RECENT SESSIONS',
                style: TextStyle(
                  fontSize: HaleyDesign.small,
                  fontWeight: FontWeight.w800,
                  color: theme.colorScheme.onSurfaceVariant,
                ),
              ),
            ),
            if (entries.isEmpty)
              Padding(
                padding: const EdgeInsets.fromLTRB(20, 8, 20, 20),
                child: Text(
                  'No saved sessions yet.\nRun a task and it will appear here.',
                  style: theme.textTheme.bodySmall?.copyWith(
                    color: theme.colorScheme.onSurfaceVariant,
                    height: 1.5,
                  ),
                ),
              ),
            for (final entry in entries) _sessionTile(theme, entry),
            const SizedBox(height: 12),
          ],
        ),
      ),
    );
  }

  Widget _sessionTile(ThemeData theme, TaskHistoryEntry entry) {
    final (icon, color) = switch (entry.status) {
      TaskStatus.success => (Icons.check_circle_outline, Colors.green),
      TaskStatus.failed => (Icons.error_outline, AppTheme.danger),
      TaskStatus.waitingForOwner => (Icons.pause_circle_outline, AppTheme.warning),
      TaskStatus.cancelled => (
        Icons.stop_circle_outlined,
        theme.colorScheme.onSurfaceVariant,
      ),
    };
    return ListTile(
      contentPadding: const EdgeInsets.symmetric(horizontal: 20),
      leading: Icon(icon, color: color, size: 22),
      title: Text(
        entry.goal,
        maxLines: 2,
        overflow: TextOverflow.ellipsis,
        style: const TextStyle(fontSize: HaleyDesign.label, fontWeight: FontWeight.w600),
      ),
      subtitle: Text(
        DateFormat.MMMd().add_Hm().format(entry.startedAt),
        style: theme.textTheme.bodySmall?.copyWith(
          color: theme.colorScheme.onSurfaceVariant,
        ),
      ),
      trailing: IconButton(
        tooltip: 'Delete session',
        icon: const Icon(Icons.delete_outline, size: 18),
        onPressed: () async {
          if (await confirmTaskHistoryDeletion(context, entry.goal) && mounted) {
            await _executor.deleteHistoryEntry(entry.id);
          }
        },
      ),
      onTap: () {
        Navigator.of(context).pop();
        Navigator.of(context).push(
          MaterialPageRoute(
            builder: (_) => SessionDetailScreen(entryId: entry.id),
          ),
        );
      },
    );
  }

  Widget _warning(String title, String detail, VoidCallback onTap) {
    return Padding(
      padding: const EdgeInsets.fromLTRB(16, 2, 16, 8),
      child: GlassCard(
        borderRadius: HaleyDesign.radius,
        padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 10),
        backgroundColor: AppTheme.danger.withValues(alpha: 0.14),
        borderColor: AppTheme.danger.withValues(alpha: 0.35),
        onTap: onTap,
        child: Row(
          children: [
            const Icon(
              Icons.warning_amber_rounded,
              color: AppTheme.danger,
              size: 22,
            ),
            const SizedBox(width: 12),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    title,
                    style: const TextStyle(
                      fontWeight: FontWeight.w700,
                      fontSize: HaleyDesign.label,
                      color: AppTheme.danger,
                    ),
                  ),
                  const SizedBox(height: 1),
                  Text(
                    detail,
                    style: const TextStyle(fontSize: HaleyDesign.small, color: Colors.white70), // the card is dark in every theme
                  ),
                ],
              ),
            ),
            Icon(
              Icons.arrow_forward_ios_rounded,
              size: 14,
              color: AppTheme.danger,
            ),
          ],
        ),
      ),
    );
  }

  Widget _activeTaskBar(ThemeData theme) {
    final maxSteps = SettingsService.instance.maxSteps;
    return Padding(
      padding: const EdgeInsets.fromLTRB(16, 4, 16, 6),
      child: GlassCard(
        borderRadius: HaleyDesign.radius,
        padding: const EdgeInsets.fromLTRB(14, 10, 8, 10),
        child: Row(
          children: [
            SizedBox(
              width: 32,
              height: 32,
              child: Stack(
                alignment: Alignment.center,
                children: [
                  CircularProgressIndicator(
                    strokeWidth: 2.8,
                    value: maxSteps == 0 ? null : _executor.step / maxSteps,
                  ),
                  Text(
                    '${_executor.step}',
                    style: const TextStyle(
                      fontSize: HaleyDesign.small,
                      fontWeight: FontWeight.w800,
                    ),
                  ),
                ],
              ),
            ),
            const SizedBox(width: 12),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    _executor.isPaused ? 'Paused' : 'Running task',
                    style: const TextStyle(
                      fontWeight: FontWeight.w700,
                      fontSize: HaleyDesign.label,
                    ),
                  ),
                  Text(
                    _executor.currentGoal ?? '',
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: theme.textTheme.bodySmall?.copyWith(
                      color: theme.colorScheme.onSurfaceVariant,
                    ),
                  ),
                ],
              ),
            ),
            IconButton(
              tooltip: _executor.isPaused ? 'Resume' : 'Pause',
              icon: Icon(
                _executor.isPaused
                    ? Icons.play_arrow_rounded
                    : Icons.pause_rounded,
              ),
              onPressed: () =>
                  _executor.isPaused ? _executor.resume() : _executor.pause(),
            ),
            IconButton(
              tooltip: 'Cancel task',
              icon: const Icon(Icons.stop_rounded, color: AppTheme.danger),
              onPressed: _executor.cancel,
            ),
          ],
        ),
      ),
    );
  }

  Widget _transcript(ThemeData theme) {
    if (_executor.logs.isEmpty) {
      final isAgent = _mode == AppMode.agent;
      return Center(
        child: SingleChildScrollView(
          padding: const EdgeInsets.symmetric(horizontal: 24, vertical: 20),
          child: GlassCard(
            borderRadius: HaleyDesign.radius,
            padding: const EdgeInsets.all(26),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                Container(
                  width: 60,
                  height: 60,
                  decoration: BoxDecoration(
                    shape: BoxShape.circle,
                    gradient: LinearGradient(
                      begin: Alignment.topLeft,
                      end: Alignment.bottomRight,
                      colors: [
                        theme.colorScheme.primary.withValues(alpha: 0.25),
                        theme.colorScheme.primary.withValues(alpha: 0.05),
                      ],
                    ),
                    border: Border.all(
                      color: theme.colorScheme.primary.withValues(alpha: 0.4),
                    ),
                  ),
                  child: const HaleySymbol(size: 56),
                ),
                const SizedBox(height: 18),
                Text(
                  isAgent
                      ? 'Autonomous Phone Agent'
                      : 'Private AI Assistant',
                  style: theme.textTheme.titleMedium?.copyWith(
                    fontWeight: FontWeight.w800,
                    letterSpacing: 0.3,
                  ),
                ),
                const SizedBox(height: 10),
                Text(
                  isAgent
                      ? '“Open WhatsApp and message Mom”\n'
                            '“Play Closer on YouTube”\n'
                            '“Open Settings and show storage info”'
                      : 'Ask anything — questions, ideas, coding, or writing.\n'
                            'Switch to Agent or Haley for supported assistant actions.',
                  textAlign: TextAlign.center,
                  style: theme.textTheme.bodySmall?.copyWith(
                    color: theme.colorScheme.onSurfaceVariant,
                    height: 1.6,
                    fontSize: HaleyDesign.small,
                  ),
                ),
                const SizedBox(height: 16),
                Wrap(
                  spacing: 8,
                  runSpacing: 8,
                  alignment: WrapAlignment.center,
                  children: [
                    _suggestionChip('“What’s flying above me?”', () => _submit("What's flying above me?"), theme),
                    _suggestionChip('“Activate air gestures”', () => _submit("Activate air gestures"), theme),
                    _suggestionChip('“Who is on my Wi-Fi?”', () => _submit("Scan devices on my wifi"), theme),
                    _suggestionChip('“Play Closer on YouTube”', () => _submit("Play Closer on YouTube"), theme),
                  ],
                ),
              ],
            ),
          ),
        ),
      );
    }
    return ListView.builder(
      controller: _scrollController,
      padding: const EdgeInsets.fromLTRB(16, 12, 16, 12),
      itemCount: _executor.logs.length,
      itemBuilder: (_, i) => HaleyArrives(
        key: ObjectKey(_executor.logs[i]),
        child: ChatBubble(message: _executor.logs[i]),
      ),
    );
  }

  Widget _suggestionChip(String label, VoidCallback onTap, ThemeData theme) {
    return ActionChip(
      label: Text(
        label,
        style: TextStyle(
          fontSize: HaleyDesign.small,
          color: theme.colorScheme.primary,
          fontWeight: FontWeight.w600,
        ),
      ),
      backgroundColor: theme.colorScheme.primary.withValues(alpha: 0.08),
      side: BorderSide(
        color: theme.colorScheme.primary.withValues(alpha: 0.25),
        width: 0.8,
      ),
      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(HaleyDesign.radius)),
      onPressed: onTap,
    );
  }

  /// The same Undo button as on the wake dock, then Redo after an undo.
  Widget _undoButton(ThemeData theme) => ValueListenableBuilder<String?>(
        valueListenable: HaleyUndo.instance.button,
        builder: (context, label, _) => label == null
            ? const SizedBox.shrink()
            : Align(
                alignment: Alignment.centerRight,
                child: Padding(
                  padding: const EdgeInsets.only(right: 14),
                  child: ActionChip(
                    key: const ValueKey('haley-undo'),
                    avatar: Icon(label == 'Redo' ? Icons.redo_rounded : Icons.undo_rounded, size: 18, color: theme.colorScheme.primary),
                    label: Text(label),
                    tooltip: label == 'Redo' ? 'Redo what was just undone' : 'Undo what Haley just did',
                    onPressed: () async {
                      final say = ScaffoldMessenger.of(context);
                      final r = await HaleyUndo.instance.answer(label) ?? await HaleyUndo.nothing(label);
                      if (r != null) say.showSnackBar(SnackBar(content: Text(r.spoken)));
                    },
                  ),
                ),
              ),
      );

  Widget _inputBar(ThemeData theme) {
    final isAgent = _mode == AppMode.agent;
    final isDark = theme.brightness == Brightness.dark;

    return SafeArea(
      top: false,
      child: Padding(
        padding: const EdgeInsets.fromLTRB(14, 6, 14, 12),
        child: Container(
          decoration: BoxDecoration(
            borderRadius: BorderRadius.circular(28),
            boxShadow: [
              BoxShadow(
                color: isDark
                    ? Colors.black.withValues(alpha: 0.35)
                    : Colors.black.withValues(alpha: 0.08),
                blurRadius: 16,
                offset: const Offset(0, 4),
              ),
            ],
          ),
          child: ClipRRect(
            borderRadius: BorderRadius.circular(28),
            child: BackdropFilter(
              filter: ImageFilter.blur(sigmaX: 16, sigmaY: 16),
              child: Container(
                padding: const EdgeInsets.fromLTRB(14, 4, 6, 4),
                decoration: BoxDecoration(
                  color: isDark
                      ? Colors.white.withValues(alpha: 0.06)
                      : Colors.white.withValues(alpha: 0.85),
                  borderRadius: BorderRadius.circular(28),
                  border: Border.all(
                    color: isDark
                        ? Colors.white.withValues(alpha: 0.14)
                        : Colors.black.withValues(alpha: 0.08),
                    width: 1.0,
                  ),
                ),
                child: Row(
                  children: [
                    Expanded(
                      child: TextField(
                        controller: _inputController,
                        focusNode: _inputFocus,
                        enabled: !_busy || _mode == AppMode.jarvis,
                        textInputAction: TextInputAction.send,
                        onSubmitted: _submit,
                        minLines: 1,
                        maxLines: 4,
                        style: const TextStyle(fontSize: HaleyDesign.label, color: Colors.white),
                        decoration: InputDecoration(
                          hintText: _busy
                              ? (_mode == AppMode.jarvis
                                  ? 'Type a draft while Haley works…'
                                  : (isAgent ? 'Agent is executing…' : 'Thinking…'))
                              : 'Type to Haley…',
                          hintStyle: TextStyle(
                            fontSize: HaleyDesign.label,
                            color: theme.colorScheme.onSurfaceVariant.withValues(alpha: 0.7),
                          ),
                          prefixIcon: Icon(
                            Icons.keyboard_alt_outlined,
                            size: 19,
                            color: theme.colorScheme.primary.withValues(alpha: 0.8),
                          ),
                          // The pill around the row is the box; the theme's own fill drew a rectangle inside it.
                          filled: false,
                          border: InputBorder.none,
                          enabledBorder: InputBorder.none,
                          focusedBorder: InputBorder.none,
                          contentPadding: const EdgeInsets.symmetric(horizontal: 8, vertical: 12),
                        ),
                      ),
                    ),
                    const SizedBox(width: 4),
                    IconButton(
                      tooltip: 'Voice input',
                      onPressed: _busy ? null : _toggleListening,
                      icon: Icon(
                        _listening ? Icons.mic : Icons.mic_none_rounded,
                        color: _listening ? AppTheme.danger : theme.colorScheme.primary,
                      ),
                    ),
                    Container(
                      margin: const EdgeInsets.only(right: 2),
                      decoration: BoxDecoration(
                        gradient: LinearGradient(
                          colors: [
                            theme.colorScheme.primary,
                            const Color(0xFF4F46E5),
                          ],
                        ),
                        shape: BoxShape.circle,
                        boxShadow: [
                          BoxShadow(
                            color: theme.colorScheme.primary.withValues(alpha: 0.35),
                            blurRadius: 8,
                            offset: const Offset(0, 2),
                          ),
                        ],
                      ),
                      child: IconButton(
                        tooltip: isAgent ? 'Run task' : 'Send',
                        onPressed: _busy ? null : () => _submit(_inputController.text),
                        icon: const Icon(Icons.arrow_upward_rounded, color: Colors.white, size: 20),
                        padding: const EdgeInsets.all(8),
                        constraints: const BoxConstraints(),
                      ),
                    ),
                  ],
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }

  Widget _agentProactiveBanner(ThemeData theme) {
    final proactive = ProactiveAgentService.instance;
    final suggestion = proactive.currentSuggestion;
    if (suggestion == null) return const SizedBox.shrink();

    return Padding(
      padding: const EdgeInsets.fromLTRB(16, 2, 16, 8),
      child: GlassCard(
        borderRadius: HaleyDesign.radius,
        padding: const EdgeInsets.all(12),
        backgroundColor: theme.colorScheme.primaryContainer.withValues(alpha: 0.25),
        borderColor: theme.colorScheme.primary.withValues(alpha: 0.35),
        child: Row(
          children: [
            Icon(Icons.auto_awesome, color: theme.colorScheme.primary, size: 20),
            const SizedBox(width: 10),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    suggestion.title,
                    style: const TextStyle(fontSize: HaleyDesign.small, fontWeight: FontWeight.w700),
                  ),
                  Text(
                    suggestion.description,
                    style: theme.textTheme.bodySmall?.copyWith(fontSize: HaleyDesign.small),
                  ),
                ],
              ),
            ),
            const SizedBox(width: 8),
            ElevatedButton(
              style: ElevatedButton.styleFrom(
                backgroundColor: theme.colorScheme.primary,
                foregroundColor: Colors.white,
                padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 6),
                minimumSize: const Size(0, 0),
                tapTargetSize: MaterialTapTargetSize.shrinkWrap,
                shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(HaleyDesign.radius)),
              ),
              onPressed: () {
                final goal = suggestion.actionGoal;
                proactive.dismissSuggestion();
                _submit(goal);
              },
              child: const Text('Execute', style: TextStyle(fontSize: HaleyDesign.small, fontWeight: FontWeight.w700)),
            ),
            const SizedBox(width: 4),
            IconButton(
              icon: const Icon(Icons.close, size: 16),
              padding: EdgeInsets.zero,
              constraints: const BoxConstraints(),
              onPressed: () => proactive.dismissSuggestion(),
            ),
          ],
        ),
      ),
    );
  }

  void _showTodosSheet() {
    final addController = TextEditingController();
    var priority = TodoPriority.medium;

    showModalBottomSheet(
      context: context,
      isScrollControlled: true,
      builder: (ctx) {
        return StatefulBuilder(
          builder: (context, setModalState) {
            final todoService = TodoService.instance;
            final items = todoService.items;

            return SafeArea(
              child: Padding(
                padding: EdgeInsets.only(
                  bottom: MediaQuery.of(context).viewInsets.bottom,
                  left: 16,
                  right: 16,
                  top: 16,
                ),
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Row(
                      children: [
                        const Icon(Icons.checklist_outlined),
                        const SizedBox(width: 8),
                        const Expanded(
                          child: Text(
                            'Tasks & To-Do Tracking',
                            style: TextStyle(
                              fontSize: HaleyDesign.title,
                              fontWeight: FontWeight.w700,
                            ),
                          ),
                        ),
                        IconButton(
                          icon: const Icon(Icons.close),
                          onPressed: () => Navigator.of(context).pop(),
                        ),
                      ],
                    ),
                    const SizedBox(height: 8),
                    Row(
                      children: [
                        Expanded(
                          child: TextField(
                            controller: addController,
                            decoration: const InputDecoration(
                              hintText: 'Add a new task...',
                              isDense: true,
                            ),
                          ),
                        ),
                        const SizedBox(width: 8),
                        DropdownButton<TodoPriority>(
                          value: priority,
                          underline: const SizedBox.shrink(),
                          items: const [
                            DropdownMenuItem(
                              value: TodoPriority.low,
                              child: Text('Low', style: TextStyle(fontSize: HaleyDesign.small)),
                            ),
                            DropdownMenuItem(
                              value: TodoPriority.medium,
                              child: Text('Med', style: TextStyle(fontSize: HaleyDesign.small)),
                            ),
                            DropdownMenuItem(
                              value: TodoPriority.high,
                              child: Text('High', style: TextStyle(fontSize: HaleyDesign.small, color: Colors.red)),
                            ),
                          ],
                          onChanged: (p) {
                            if (p != null) setModalState(() => priority = p);
                          },
                        ),
                        const SizedBox(width: 4),
                        IconButton.filled(
                          icon: const Icon(Icons.add, size: 20),
                          onPressed: () async {
                            final text = addController.text.trim();
                            if (text.isNotEmpty) {
                              await todoService.addTask(text, priority: priority);
                              addController.clear();
                              setModalState(() {});
                              setState(() {});
                            }
                          },
                        ),
                      ],
                    ),
                    const SizedBox(height: 12),
                    ConstrainedBox(
                      constraints: BoxConstraints(
                        maxHeight: MediaQuery.of(context).size.height * 0.45,
                      ),
                      child: items.isEmpty
                          ? const Center(
                              child: Padding(
                                padding: EdgeInsets.all(24),
                                child: Text('No tasks created yet.'),
                              ),
                            )
                          : HaleyMovingList(
                              items: items,
                              id: (item) => item.id,
                              line: (context, item) {
                                return ListTile(
                                  dense: true,
                                  leading: Checkbox(
                                    value: item.isDone,
                                    onChanged: (_) async {
                                      await todoService.toggleDone(item.id);
                                      setModalState(() {});
                                      setState(() {});
                                    },
                                  ),
                                  title: Text(
                                    item.title,
                                    style: TextStyle(
                                      fontSize: HaleyDesign.label,
                                      decoration: item.isDone ? TextDecoration.lineThrough : null,
                                      color: item.isDone ? Colors.grey : null,
                                    ),
                                  ),
                                  subtitle: Text(
                                    'Priority: ${item.priority.name.toUpperCase()}',
                                    style: TextStyle(
                                      fontSize: HaleyDesign.small,
                                      color: item.priority == TodoPriority.high
                                          ? Colors.red
                                          : (item.priority == TodoPriority.medium
                                              ? Colors.orange
                                              : Colors.blueGrey),
                                    ),
                                  ),
                                  trailing: IconButton(
                                    icon: const Icon(Icons.delete_outline, size: 18),
                                    onPressed: () async {
                                      await todoService.deleteTask(item.id);
                                      setModalState(() {});
                                      setState(() {});
                                    },
                                  ),
                                );
                              },
                            ),
                    ),
                  ],
                ),
              ),
            );
          },
        );
      },
    );
  }

  void _showNotesSheet() {
    final searchController = TextEditingController();
    String query = '';

    showModalBottomSheet(
      context: context,
      isScrollControlled: true,
      builder: (ctx) {
        return StatefulBuilder(
          builder: (context, setModalState) {
            final notesService = NotesKnowledgeService.instance;
            final notes = query.isEmpty
                ? notesService.notes
                : notesService.searchNotes(query);

            return SafeArea(
              child: Padding(
                padding: EdgeInsets.only(
                  bottom: MediaQuery.of(context).viewInsets.bottom,
                  left: 16,
                  right: 16,
                  top: 16,
                ),
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Row(
                      children: [
                        const Icon(Icons.menu_book_outlined),
                        const SizedBox(width: 8),
                        const Expanded(
                          child: Text(
                            'Notes & Knowledge Base',
                            style: TextStyle(
                              fontSize: HaleyDesign.title,
                              fontWeight: FontWeight.w700,
                            ),
                          ),
                        ),
                        IconButton(
                          icon: const Icon(Icons.close),
                          onPressed: () => Navigator.of(context).pop(),
                        ),
                      ],
                    ),
                    const SizedBox(height: 8),
                    Row(
                      children: [
                        Expanded(
                          child: TextField(
                            controller: searchController,
                            decoration: const InputDecoration(
                              hintText: 'Search notes & knowledge...',
                              prefixIcon: Icon(Icons.search, size: 18),
                              isDense: true,
                            ),
                            onChanged: (val) {
                              setModalState(() => query = val.trim());
                            },
                          ),
                        ),
                        const SizedBox(width: 8),
                        IconButton.filled(
                          icon: const Icon(Icons.note_add_outlined, size: 20),
                          tooltip: 'New note',
                          onPressed: () => _createNoteDialog(context, () {
                            setModalState(() {});
                            setState(() {});
                          }),
                        ),
                      ],
                    ),
                    const SizedBox(height: 12),
                    ConstrainedBox(
                      constraints: BoxConstraints(
                        maxHeight: MediaQuery.of(context).size.height * 0.45,
                      ),
                      child: notes.isEmpty
                          ? const Center(
                              child: Padding(
                                padding: EdgeInsets.all(24),
                                child: Text('No notes found.'),
                              ),
                            )
                          : HaleyMovingList(
                              items: notes,
                              id: (note) => note.id,
                              line: (context, note) {
                                return ListTile(
                                  dense: true,
                                  title: Text(
                                    note.title,
                                    style: const TextStyle(fontSize: HaleyDesign.label, fontWeight: FontWeight.w700),
                                  ),
                                  subtitle: Text(
                                    note.content,
                                    maxLines: 2,
                                    overflow: TextOverflow.ellipsis,
                                    style: const TextStyle(fontSize: HaleyDesign.small),
                                  ),
                                  trailing: IconButton(
                                    icon: const Icon(Icons.delete_outline, size: 18),
                                    onPressed: () async {
                                      await notesService.deleteNote(note.id);
                                      setModalState(() {});
                                      setState(() {});
                                    },
                                  ),
                                );
                              },
                            ),
                    ),
                  ],
                ),
              ),
            );
          },
        );
      },
    );
  }

  void _createNoteDialog(BuildContext context, VoidCallback onSaved) {
    final titleCtrl = TextEditingController();
    final contentCtrl = TextEditingController();

    showDialog(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('New Note'),
        content: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            TextField(
              controller: titleCtrl,
              decoration: const InputDecoration(labelText: 'Title'),
            ),
            const SizedBox(height: 10),
            TextField(
              controller: contentCtrl,
              maxLines: 4,
              decoration: const InputDecoration(labelText: 'Content'),
            ),
          ],
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.of(ctx).pop(),
            child: const Text('Cancel'),
          ),
          FilledButton(
            onPressed: () async {
              final title = titleCtrl.text.trim();
              final content = contentCtrl.text.trim();
              if (content.isNotEmpty) {
                await NotesKnowledgeService.instance.addNote(
                  title: title.isEmpty ? 'Untitled Note' : title,
                  content: content,
                );
                if (ctx.mounted) Navigator.of(ctx).pop();
                onSaved();
              }
            },
            child: const Text('Save Note'),
          ),
        ],
      ),
    );
  }
}

/// Dedicated on-screen typed memory confirmation. Arms yes only when this host
/// is the current route, app is resumed, and [readBack.id] is still active.
/// Yes typed before this card renders fails closed (gate unarmed).
final class TypedMemoryReadBackHost extends StatefulWidget {
  const TypedMemoryReadBackHost({
    super.key,
    required this.readBack,
    required this.hostIsJarvisMode,
    required this.onShown,
    required this.onConfirm,
    required this.onDismiss,
  });

  final TypedMemoryReadBack readBack;
  final bool hostIsJarvisMode;
  final ValueChanged<String> onShown;
  final Future<void> Function(String id) onConfirm;
  final ValueChanged<String> onDismiss;

  @override
  State<TypedMemoryReadBackHost> createState() => _TypedMemoryReadBackHostState();
}

class _TypedMemoryReadBackHostState extends State<TypedMemoryReadBackHost> {
  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    _tryAck();
  }

  @override
  void didUpdateWidget(covariant TypedMemoryReadBackHost oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.readBack.id != widget.readBack.id) _tryAck();
  }

  void _tryAck() {
    final id = widget.readBack.id;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted || widget.readBack.id != id) return;
      if (ModalRoute.of(context)?.isCurrent != true) return;
      if (WidgetsBinding.instance.lifecycleState != AppLifecycleState.resumed) {
        return;
      }
      widget.onShown(id);
    });
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final rb = widget.readBack;
    final jarvis = widget.hostIsJarvisMode;
    return Material(
      key: ValueKey('typed-memory-readback-${rb.id}'),
      color: jarvis
          ? const Color(0xFF003844).withValues(alpha: 0.92)
          : theme.colorScheme.secondaryContainer,
      child: SafeArea(
        bottom: false,
        child: Padding(
          padding: const EdgeInsets.fromLTRB(16, 10, 16, 10),
          child: Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Icon(
                Icons.privacy_tip_outlined,
                color: jarvis ? haleyAccent : theme.colorScheme.onSecondaryContainer,
              ),
              const SizedBox(width: 10),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      'Memory confirmation',
                      style: theme.textTheme.labelLarge?.copyWith(
                        fontWeight: FontWeight.w800,
                        color: jarvis ? haleyAccent : null,
                      ),
                    ),
                    const SizedBox(height: 4),
                    Text(
                      rb.text,
                      style: theme.textTheme.bodyMedium?.copyWith(
                        color: jarvis ? Colors.white : null,
                      ),
                    ),
                    const SizedBox(height: 6),
                    if (rb.armed)
                      TextButton(
                        key: const ValueKey('typed-memory-confirm'),
                        onPressed: () {
                          if (WidgetsBinding.instance.lifecycleState == AppLifecycleState.resumed &&
                              ModalRoute.of(context)?.isCurrent == true) {
                            unawaited(widget.onConfirm(rb.id));
                          }
                        },
                        child: Text('Confirm', style: TextStyle(color: jarvis ? haleyAccent : null)),
                      )
                    else
                      Text('Showing confirmation.', style: theme.textTheme.bodySmall),
                  ],
                ),
              ),
              IconButton(
                tooltip: 'Dismiss',
                onPressed: () => widget.onDismiss(rb.id),
                icon: Icon(Icons.close, color: jarvis ? Colors.white70 : null),
              ),
            ],
          ),
        ),
      ),
    );
  }
}
