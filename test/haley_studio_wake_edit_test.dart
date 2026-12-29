import 'package:flutter/material.dart';
import 'package:flutter/foundation.dart' show debugDefaultTargetPlatformOverride;
import 'package:flutter_test/flutter_test.dart';
import 'package:private_agent/app.dart';
import 'package:private_agent/services/proactive_agent_service.dart';
import 'package:private_agent/pipeline_studio/studio_session.dart';
import 'package:private_agent/pipeline_studio/studio_voice.dart';
import 'package:private_agent/screens/pipeline_studio/pipeline_studio_screen.dart';

import 'support/haley_both_ways.dart';

const studioWakeRows = <String, (String, String)>{
  'studio.node.in.document': ('add a document step', 'in.document'),
  'studio.node.in.file': ('add a pick a file step', 'in.file'),
  'studio.node.in.scan': ('add a scan a page step', 'in.scan'),
  'studio.node.ai.describe': ('add a describe picture step', 'ai.describe'),
  'studio.node.ai.image': ('add a make picture step', 'ai.image'),
  'studio.node.ai.audio': ('add a make sound step', 'ai.audio'),
  'studio.node.out.play': ('add a play sound step', 'out.play'),
  'studio.node.tool.notes': ('add a search notes step', 'tool.notes'),
  'studio.node.out.file': ('add a save to folder step', 'out.file'),
  'studio.node.pic.rotate': ('add a rotate step', 'pic.rotate'),
  'studio.bypass': ('bypass step 2', 'bypass'),
  'studio.undo_redo': ('undo the last edit', 'history'),
};

void main() => registerStudioWakeTests();

void registerStudioWakeTests() {
  final binding = TestWidgetsFlutterBinding.ensureInitialized();
  testWidgets('the 12 wake editing requests edit the Studio draft without opening the app', (tester) async {
    await tester.binding.setSurfaceSize(const Size(540, 890));
    final h = (await tester.runAsync(() => HaleyBothWays.start(binding, standIn: false)))!;
    final studio = StudioSession(historyDir: () async => null);
    final other = StudioSession(historyDir: () async => null);
    addTearDown(studio.dispose);
    addTearDown(other.dispose);
    StudioVoice.wakeEditVoiceForTest = StudioVoice(studio);
    addTearDown(() => StudioVoice.wakeEditVoiceForTest = null);
    await tester.runAsync(() async {
      await studio.load();
      await other.load();
    });
    studio.newWorkflow();
    final first = studio.addNode('in.text')!;
    final second = studio.addNode('ai.audio')!;
    other.newWorkflow();
    final old = other.addNode('in.list')!;
    await tester.pumpWidget(MaterialApp(
      navigatorKey: PrivateAgentApp.navigatorKey,
      theme: ThemeData.dark(),
      home: const Scaffold(body: Text('Back stack preserved')),
    ));
    await tester.pump();

    await tester.runAsync(() => h.card(studioWakeRows.values.first.$1, unlocked: false));
    expect(h.result['launch'], isNull);
    expect(studio.hasVisibleCanvas, isFalse);

    for (final (words, effect) in studioWakeRows.values) {
      if (effect == 'history') studio.addNode('in.number');
      final before = studio.ordered.map((n) => n.id).toSet();
      await tester.runAsync(() => h.card(words));
      expect(h.result['launch'], isNull, reason: words);
      expect(studio.hasVisibleCanvas, isFalse);
      expect(find.byType(PipelineStudioScreen), findsNothing);
      expect(studio.running, isFalse);
      expect(other.ordered.map((n) => n.id), [old]);
      switch (effect) {
        case 'bypass':
          expect(studio.isBypassed(studio.controller.graph.nodes[first]!), isFalse);
          expect(studio.isBypassed(studio.controller.graph.nodes[second]!), isTrue);
          expect(studio.ordered.map((n) => n.id).toSet(), before);
        case 'history':
          expect(studio.ordered.length, before.length - 1);
          expect(studio.controller.history.canRedo, isTrue);
        default:
          expect(studio.ordered.where((n) => !before.contains(n.id)).map((n) => n.type), [effect]);
      }
    }
    await tester.pumpAndSettle();
    expect(studio.hasVisibleCanvas, isFalse);
    expect(find.text('Back stack preserved'), findsOneWidget);
    await tester.pumpWidget(const SizedBox.shrink());
    ProactiveAgentService.instance.stopProactiveMonitor();
    await tester.pump(const Duration(seconds: 16));
    debugDefaultTargetPlatformOverride = null;
  });
}
