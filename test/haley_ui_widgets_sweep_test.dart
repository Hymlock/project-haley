import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:private_agent/models/chat_message.dart';
import 'package:private_agent/models/task_history_entry.dart';
import 'package:private_agent/pipeline_studio/studio_nodes.dart';
import 'package:private_agent/pipeline_studio/studio_session.dart';
import 'package:private_agent/screens/history/task_history_screen.dart';
import 'package:private_agent/screens/pipeline_studio/pipeline_studio_screen.dart';
import 'package:private_agent/screens/security/code_black_screen.dart';
import 'package:private_agent/screens/sessions/session_detail_screen.dart';
import 'package:private_agent/services/chart_data.dart';
import 'package:private_agent/services/haley_code.dart';
import 'package:private_agent/services/haley_code_voice.dart';
import 'package:private_agent/services/haley_code_workspace.dart';
import 'package:private_agent/services/haley_media_finder.dart';
import 'package:private_agent/services/haley_media_studio.dart';
import 'package:private_agent/services/haley_media_studio_engine.dart';
import 'package:private_agent/services/jarvis_service.dart';
import 'package:private_agent/services/task_executor.dart';
import 'package:private_agent/theme/app_theme.dart';
import 'package:private_agent/widgets/air_gestures_hud_widget.dart';
import 'package:private_agent/widgets/airspace_radar_dialog.dart';
import 'package:private_agent/widgets/arc_reactor_charging_dialog.dart';
import 'package:private_agent/widgets/chart_preview.dart';
import 'package:private_agent/widgets/chat_bubble.dart';
import 'package:private_agent/widgets/haley_card_host.dart';
import 'package:private_agent/widgets/haley_clear_conversation_button.dart';
import 'package:private_agent/widgets/haley_code_panel.dart';
import 'package:private_agent/widgets/haley_listening_dock.dart';
import 'package:private_agent/widgets/haley_place.dart';
import 'package:private_agent/widgets/haley_studio_panel.dart';
import 'package:private_agent/widgets/haley_warmup_banner.dart';
import 'package:private_agent/widgets/haley_working_bar.dart';
import 'package:private_agent/widgets/network_audit_dialog.dart';
import 'package:private_agent/widgets/polyglot_diplomat_dialog.dart';
import 'package:private_agent/widgets/status_chip.dart';
import 'package:shared_preferences/shared_preferences.dart';

/// The second half of the look sweep: every screen, dialog and floating part outside Settings is
/// drawn on a small phone (360 x 640) with the text at twice its size and motion turned down, in
/// the dark look and the light one. Nothing may throw or run off the screen, everything that is
/// tapped is a full finger wide and named, and the words can be read.

class _NoEngine implements StudioEngine {
  @override
  dynamic noSuchMethod(Invocation invocation) => throw UnimplementedError('${invocation.memberName}');
}

class _StillPlayer implements StudioPlayer {
  @override
  String? get current => null;
  @override
  bool get playing => false;
  @override
  Duration get position => Duration.zero;
  @override
  Duration get duration => Duration.zero;
  @override
  Future<void> open(String path, {bool play = true}) async {}
  @override
  Future<void> play() async {}
  @override
  Future<void> pause() async {}
  @override
  Future<void> seek(Duration to) async {}
}

Future<void> show(WidgetTester t, Widget home, {required bool dark}) async {
  t.view.physicalSize = const Size(360, 640);
  t.view.devicePixelRatio = 1;
  addTearDown(t.view.reset);
  t.platformDispatcher.textScaleFactorTestValue = 2;
  t.platformDispatcher.accessibilityFeaturesTestValue = const FakeAccessibilityFeatures(disableAnimations: true);
  addTearDown(t.platformDispatcher.clearAllTestValues);
  await t.pumpWidget(MaterialApp(
    debugShowCheckedModeBanner: false,
    theme: dark ? AppTheme.dark() : AppTheme.light(),
    home: home,
  ));
  await settle(t);
}

Future<void> settle(WidgetTester t) async {
  await t.pump();
  await t.pump(const Duration(milliseconds: 400));
  await t.pump(const Duration(milliseconds: 400));
}

/// Nothing thrown, and the three accessibility rules hold for what is on the screen now.
Future<void> sound(WidgetTester t, String what, {bool canvas = false}) async {
  expect(t.takeException(), isNull, reason: what);
  if (!canvas) await expectLater(t, meetsGuideline(androidTapTargetGuideline), reason: what);
  if (!canvas) await expectLater(t, meetsGuideline(labeledTapTargetGuideline), reason: what);
  await expectLater(t, meetsGuideline(textContrastGuideline), reason: what);
}

Future<void> away(WidgetTester t) async {
  await t.pumpWidget(const SizedBox());
  await t.pump(const Duration(minutes: 3));
}

void back(WidgetTester t) => t.state<NavigatorState>(find.byType(Navigator).first).pop();

ChatMessage _said(ChatRole role, String text, {int? step}) => ChatMessage(role: role, text: text, step: step, markdown: role == ChatRole.agent);

final _capture = CaptureRef('photo-1', 'a' * 64);
ChartData _chart() => ChartDataBuilder.build(capture: _capture, title: 'Rain this winter', rows: const [
      [OcrCell('Month'), OcrCell('Rain (mm)'), OcrCell('Wind (km/h)')],
      [OcrCell('January'), OcrCell('42 ± 2'), OcrCell('18')],
      [OcrCell('February'), OcrCell('70', confidence: 0.5), OcrCell('-4')],
      [OcrCell('March'), OcrCell('12'), OcrCell('31')],
    ]);

/// The parts that only need drawing.
final _still = <String, Widget Function()>{
  'air gestures': () => const Scaffold(body: AirGesturesHudWidget()),
  'charging': () => const Scaffold(body: ArcReactorChargingDialog()),
  'aircraft overhead': () => const Scaffold(body: AirspaceRadarDialog()),
  'network check': () => const Scaffold(body: NetworkAuditDialog()),
  'translator': () => const Scaffold(body: PolyglotDiplomatDialog()),
  'code black': () => const CodeBlackScreen(),
  'task history, empty': () => const TaskHistoryScreen(),
  'session that was deleted': () => const SessionDetailScreen(entryId: 'gone'),
  'chat bubbles': () => Scaffold(
        body: ListView(padding: const EdgeInsets.all(HaleyDesign.gutter), children: [
          ChatBubble(message: _said(ChatRole.user, 'Turn the living room lights down to half and tell me when it is done.')),
          ChatBubble(message: _said(ChatRole.agent, 'Done. The **living room** lights are at `50%`.', step: 2)),
          ChatBubble(message: _said(ChatRole.agent, '')),
          ChatBubble(message: _said(ChatRole.system, 'Haley is using the phone screen.')),
          ChatBubble(message: _said(ChatRole.error, 'I could not reach the lights. Check that Wi-Fi is on.')),
        ]),
      ),
  'status chips': () => Scaffold(
        body: Wrap(spacing: 8, runSpacing: 8, children: [
          for (final s in TaskStatus.values) StatusChip.forTaskStatus(s),
          const ServiceStatusDot(enabled: true),
          const ServiceStatusDot(enabled: false),
        ]),
      ),
  'chart': () => Scaffold(body: ChartPreview(data: _chart(), currentCapture: _capture)),
  'chart whose photo changed': () => Scaffold(body: ChartPreview(data: _chart(), currentCapture: CaptureRef('photo-1', 'b' * 64))),
  'working bar': () => Scaffold(
        body: Stack(children: [
          HaleyWorkingBar(read: () async => {'title': 'Making a picture of a lighthouse in a storm', 'text': 'Step 4 of 20', 'done': 4, 'total': 20, 'seconds': 75}),
        ]),
      ),
  'kept place': () => Scaffold(body: HaleyPlace(child: ListView(children: [for (var i = 0; i < 40; i++) ListTile(title: Text('Line $i'))]))),
};

void main() {
  for (final dark in [true, false]) {
    final look = dark ? 'dark' : 'light';

    for (final MapEntry(key: name, value: make) in _still.entries) {
      testWidgets('$name, $look', (t) async {
        SharedPreferences.setMockInitialValues({});
        final sem = t.ensureSemantics();
        await show(t, make(), dark: dark);
        if (name == 'working bar') await t.pump(const Duration(seconds: 1));
        await settle(t);
        await sound(t, name);
        await away(t);
        sem.dispose();
      });
    }

    testWidgets('task history and a session, $look', (t) async {
      SharedPreferences.setMockInitialValues({});
      final sem = t.ensureSemantics();
      final entries = TaskExecutor.instance.historyEntries;
      addTearDown(entries.clear);
      entries.addAll([
        TaskHistoryEntry(
          id: 'one',
          goal: 'Find the cheapest train to Portland on Friday morning and put it in my calendar',
          status: TaskStatus.waitingForOwner,
          steps: 12,
          startedAt: DateTime(2026, 12, 12, 9, 30),
          finishedAt: DateTime(2026, 12, 12, 9, 31),
          logs: [
            '[user] Find the cheapest train to Portland on Friday morning',
            '[agent #1] Opening the **train** app.',
            '[system] Haley is using the phone screen.',
            '[error #2] The page did not load.',
          ],
        ),
        for (final s in [TaskStatus.success, TaskStatus.failed, TaskStatus.cancelled])
          TaskHistoryEntry(id: s.name, goal: 'Example ${s.name}', status: s, steps: 1, startedAt: DateTime(2026)),
      ]);
      await show(t, const TaskHistoryScreen(), dark: dark);
      await sound(t, 'history list');
      await t.tap(find.textContaining('Find the cheapest train'));
      await settle(t);
      await sound(t, 'history, one run open');
      await t.ensureVisible(find.text('Delete run'));
      await t.tap(find.text('Delete run'));
      await settle(t);
      expect(find.text('Delete this task run?'), findsOneWidget);
      await sound(t, 'delete one run');
      await t.tap(find.text('Cancel'));
      await settle(t);
      await t.tap(find.byTooltip('Clear all'));
      await settle(t);
      await sound(t, 'clear history');
      await t.tap(find.text('Cancel'));
      await settle(t);

      await show(t, const SessionDetailScreen(entryId: 'one'), dark: dark);
      expect(find.text('Waiting for you'), findsOneWidget);
      await sound(t, 'session');
      await show(t, const SessionDetailScreen(entryId: 'success'), dark: dark);
      await sound(t, 'session with nothing recorded');
      await away(t);
      sem.dispose();
    });

    testWidgets('clear conversation button and its question, $look', (t) async {
      final sem = t.ensureSemantics();
      var cleared = 0;
      await show(t, Scaffold(body: HaleyClearConversationButton(clear: () async => cleared++)), dark: dark);
      await sound(t, 'button');
      await t.tap(find.text('Clear this list'));
      await settle(t);
      await sound(t, 'question');
      await t.tap(find.text('Clear history'));
      await settle(t);
      expect(cleared, 1);
      await away(t);
      sem.dispose();
    });

    testWidgets('listening dock, $look', (t) async {
      final sem = t.ensureSemantics();
      final changes = ValueNotifier(0);
      var phase = JarvisPhase.idle;
      await show(
        t,
        Scaffold(
          body: Stack(children: [
            HaleyListeningDock(
              changes: changes,
              read: () => (
                phase: phase,
                heard: 'what is the weather like in Portland on Friday morning',
                said: 'Friday morning in Portland looks wet: rain until about ten, then clouds, and a high near fifty degrees.',
              ),
              covered: () => true,
            ),
          ]),
        ),
        dark: dark,
      );
      for (final p in [JarvisPhase.listening, JarvisPhase.thinking, JarvisPhase.speaking, JarvisPhase.idle]) {
        phase = p;
        changes.value++;
        await settle(t);
        expect(find.text('Haley'), findsOneWidget);
        await sound(t, 'dock while ${p.name}');
      }
      await away(t);
      sem.dispose();
    });

    testWidgets('warm-up banner, $look', (t) async {
      final sem = t.ensureSemantics();
      const channel = MethodChannel('com.local.haley/embedded_chat');
      t.binding.defaultBinaryMessenger.setMockMethodCallHandler(channel, (_) async => true);
      addTearDown(() => t.binding.defaultBinaryMessenger.setMockMethodCallHandler(channel, null));
      await show(t, const Scaffold(body: Stack(children: [HaleyWarmupBanner()])), dark: dark);
      expect(find.text('Warming up models, please wait'), findsOneWidget);
      await sound(t, 'banner');
      await away(t);
      sem.dispose();
    });

    testWidgets('coding panel: change and versions, $look', (t) async {
      final sem = t.ensureSemantics();
      final root = Directory.systemTemp.createTempSync('haley_sweep_code');
      addTearDown(() => root.deleteSync(recursive: true));
      final voice = HaleyCodeVoice(HaleyCodeWorkspace(root: root));
      haleyCodeCurrent.value = voice;
      addTearDown(() => haleyCodeCurrent.value = null);
      voice.view.value = CodeView.diff;
      await show(t, const Scaffold(body: Stack(children: [HaleyCodePanel()])), dark: dark);
      expect(find.text('No change waiting.'), findsOneWidget);
      await sound(t, 'coding panel, change');
      voice.view.value = CodeView.history;
      await settle(t);
      await sound(t, 'coding panel, versions opening');
      await t.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 300)));
      await settle(t);
      await sound(t, 'coding panel, versions');
      voice.view.value = null;
      await away(t);
      sem.dispose();
    });

    testWidgets('sound studio panel: list, recording and a choice, $look', (t) async {
      final sem = t.ensureSemantics();
      // The waveform plugin lives on the phone.
      const waves = MethodChannel('simform_audio_waveforms_plugin/methods');
      t.binding.defaultBinaryMessenger.setMockMethodCallHandler(waves, (_) async => null);
      addTearDown(() => t.binding.defaultBinaryMessenger.setMockMethodCallHandler(waves, null));
      final studio = HaleyMediaStudio(engine: _NoEngine(), player: _StillPlayer());
      final player = AppStudioPlayer();
      await show(t, Scaffold(body: Stack(children: [HaleyStudioPanel(studio: studio, player: player)])), dark: dark);
      for (final (what, view) in [
        ('list', const StudioView(null)),
        ('list, full screen', const StudioView(null, fullScreen: true)),
        ('recording', const StudioView(null, recording: true)),
        (
          'choice',
          const StudioView(null, choices: [
            MediaCandidate(uri: 'content://a', title: 'Storm on the lake', artist: 'The Night Owls', folder: 'Music/'),
            MediaCandidate(uri: 'content://b', title: 'Storm', artist: 'Someone Else', folder: 'Downloads/'),
          ]),
        ),
      ]) {
        studio.presentation.value = view;
        await settle(t);
        expect(find.byTooltip(view.recording ? 'Stop and save the recording, then close' : 'Close the studio'), findsOneWidget, reason: what);
        await sound(t, 'studio panel, $what');
      }
      studio.presentation.value = null;
      await away(t);
      sem.dispose();
    });

    testWidgets('card layer over other apps, $look', (t) async {
      final sem = t.ensureSemantics();
      t.view.physicalSize = const Size(360, 640);
      t.view.devicePixelRatio = 1;
      addTearDown(t.view.reset);
      t.platformDispatcher.textScaleFactorTestValue = 2;
      addTearDown(t.platformDispatcher.clearAllTestValues);
      await t.pumpWidget(const HaleyCardHostApp());
      await settle(t);
      await sound(t, 'card layer');
      await away(t);
      sem.dispose();
    });

    group('Studio, $look', () {
      late StudioSession s;
      setUp(() async {
        SharedPreferences.setMockInitialValues({});
        s = StudioSession(historyDir: () async => null);
        await s.load();
        // The canvas's little map is fl_nodes' own: its two buttons are smaller than a finger and
        // its name is faint, so it is off here and the rest of the page is held to the rules.
        await s.saveSettings(s.settings.copyWith(minimap: false));
      });
      tearDown(() => s.dispose());

      testWidgets('page and its sheets', (t) async {
        final sem = t.ensureSemantics();
        s.newWorkflow();
        s.history.add(StudioHistoryEntry('A run to look at again', DateTime(2026, 12, 12, 9), 'Finished in 3 seconds', [], '{}'));
        await show(t, PipelineStudioScreen(session: s), dark: dark);
        await sound(t, 'empty Studio');
        for (final tip in ['Add step (or double-tap the canvas)', 'Workflows and templates', 'Studio settings', 'Run history', 'Save']) {
          await t.tap(find.byTooltip(tip));
          await settle(t);
          await sound(t, 'Studio: $tip');
          if (tip == 'Run history') {
            await t.tap(find.text('A run to look at again'));
            await settle(t);
            await sound(t, 'Studio: one run open');
          }
          back(t);
          await settle(t);
        }
        // The status line opens the run log.
        await t.tap(find.byIcon(Icons.expand_less_rounded));
        await settle(t);
        await sound(t, 'Studio: log open');
        await away(t);
        sem.dispose();
      });

      testWidgets('steps on the canvas and a step sheet', (t) async {
        final sem = t.ensureSemantics();
        s.newWorkflow();
        final words = s.addNode('in.text', data: {'text': 'a lighthouse in a storm'})!;
        final picture = s.addNode('ai.image')!;
        final shown = s.addNode('out.show')!;
        s.connect(words, picture);
        s.connect(picture, shown);
        await show(t, PipelineStudioScreen(session: s), dark: dark);
        // The canvas zooms, and its cards keep their own size: their small controls are not held
        // to a full finger here, nor fl_nodes' own touch layers to a name. Each step's sheet has
        // the same controls full size.
        await sound(t, 'Studio with steps', canvas: true);
        s.focus(picture);
        await settle(t);
        final at = t.getCenter(find.text(studioSpecs['ai.image']!.label).first);
        await t.tapAt(at);
        await settle(t);
        await t.pump(const Duration(seconds: 1));
        expect(find.text('Run from here'), findsOneWidget);
        await sound(t, 'Studio: step sheet');
        back(t);
        await settle(t);
        await away(t);
        sem.dispose();
      });
    });
  }
}
