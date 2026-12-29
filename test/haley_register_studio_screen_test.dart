import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:private_agent/screens/pipeline_studio/pipeline_studio_screen.dart';
import 'package:private_agent/pipeline_studio/studio_session.dart';
import 'package:private_agent/pipeline_studio/studio_voice.dart';
import 'package:shared_preferences/shared_preferences.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  late StudioSession studio;
  late StudioVoice voice;

  setUp(() async {
    SharedPreferences.setMockInitialValues({});
    studio = StudioSession(historyDir: () async => null)..screenOpen = true;
    addTearDown(studio.dispose);
    await studio.load();
    voice = StudioVoice(studio);
  });

  const rows = [
    ('add a document step', 'in.document'),
    ('add a pick a file step', 'in.file'),
    ('add a scan a page step', 'in.scan'),
    ('add a describe picture step', 'ai.describe'),
    ('add a make picture step', 'ai.image'),
    ('add a make sound step', 'ai.audio'),
    ('add a play sound step', 'out.play'),
    ('add a search notes step', 'tool.notes'),
    ('add a save to folder step', 'out.file'),
    ('add a rotate step', 'pic.rotate'),
  ];

  for (final (request, type) in rows) {
    test('the open canvas adds exactly $type for "$request"', () async {
      final before = studio.ordered.map((node) => node.id).toSet();
      expect(voice.wants(request), true);
      final response = await voice.handle(request);
      final added = studio.ordered.where((node) => !before.contains(node.id));
      expect(added.map((node) => node.type), [type], reason: response);
      expect(studio.running, isFalse);
    });
  }

  test(
    'bypass changes only the chosen step and does not run anything',
    () async {
      studio.newWorkflow();
      final first = studio.addNode('in.text')!;
      final second = studio.addNode('ai.audio')!;
      expect(await voice.handle('bypass step 2'), contains('bypassed'));
      expect(studio.isBypassed(studio.controller.graph.nodes[first]!), false);
      expect(studio.isBypassed(studio.controller.graph.nodes[second]!), true);
      expect(studio.running, isFalse);
    },
  );

  test('last-edit undo works on a headless draft and redo on the same visible canvas', () async {
    studio.newWorkflow();
    final node = studio.addNode('in.text')!;
    expect(studio.controller.graph.nodes.keys, contains(node));
    studio.screenOpen = false;
    expect(voice.wants('undo the last edit'), true);
    expect(await voice.handle('undo the last edit', headless:true), 'Undone.');
    expect(studio.controller.graph.nodes.keys, isNot(contains(node)));
    studio.screenOpen = true;
    expect(await voice.handle('redo the last edit'), 'Redone.');
    expect(studio.controller.graph.nodes.keys, contains(node));
  });
  testWidgets('mounted Studio reports the real undo history', (tester) async {
    await tester.binding.setSurfaceSize(const Size(420, 860));
    studio.screenOpen = false;
    studio.newWorkflow();
    final node = studio.addNode('in.text')!;
    await tester.pumpWidget(
      MaterialApp(
        theme: ThemeData.dark(),
        home: PipelineStudioScreen(session: studio),
      ),
    );
    await tester.pump(const Duration(milliseconds: 100));
    expect(studio.screenOpen, true);
    final reply = await tester.runAsync(
      () => voice.handle('undo the last edit'),
    );
    expect(reply, 'Undone.');
    expect(studio.controller.graph.nodes.keys, isNot(contains(node)));
    await tester.pumpWidget(const SizedBox.shrink());
    expect(studio.screenOpen, false);
  });
}
