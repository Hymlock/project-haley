import 'package:private_agent/services/haley_run.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'dart:io';
import 'dart:ui';

import 'package:fl_nodes_v2/fl_nodes_v2.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:private_agent/pipeline_studio/studio_session.dart';
import 'package:private_agent/services/haley_first_slice.dart';
import 'package:private_agent/services/haley_picture_board.dart';
import 'package:private_agent/services/haley_undo.dart';

void main() {
  final binding = TestWidgetsFlutterBinding.ensureInitialized();
  const channel = MethodChannel('haley/undo');
  final log = <MethodCall>[];

  /// What the phone's list does when it runs the way back [id].
  Future<Map<Object?, Object?>> reverse(Object? id) async {
    Object? out;
    await binding.defaultBinaryMessenger.handlePlatformMessage('haley/undo', const StandardMethodCodec().encodeMethodCall(MethodCall('reverse', id)),
        (data) => out = const StandardMethodCodec().decodeEnvelope(data!));
    return out! as Map<Object?, Object?>;
  }

  setUp(() {
    log.clear();
    HaleyUndo.instance = HaleyUndo();
    binding.defaultBinaryMessenger.setMockMethodCallHandler(channel, (call) async {
      log.add(call);
      return null;
    });
  });
  tearDown(() => binding.defaultBinaryMessenger.setMockMethodCallHandler(channel, null));

  test('undo and redo a finished queue without reviving stale work', () async {
    SharedPreferences.setMockInitialValues({});
    HaleyUndo.instance.listen();
    final runs = HaleyRuns.instance..resetForTest();
    final run = runs.begin('first', ['one', 'two']);
    for (final row in run.steps) { row.state = RunState.done; }
    run.touch();
    expect(runs.voice('dismiss the queue'), 'Okay.');
    await Future<void>.delayed(Duration.zero);
    final filed = log.singleWhere((c) => c.method == 'did').arguments as Map;
    expect(filed['kind'], HaleyUndo.tidied, reason: 'a plain undo still means what she did before the card was closed');
    final back = await reverse(filed['id']);
    expect(runs.queue, [run]);
    final redo = await reverse(back['redo']);
    expect(runs.queue, isEmpty);
    final second = runs.begin('next', ['three', 'four']);
    expect((await reverse(redo['redo']))['how'], 'gone');
    expect(runs.queue, [second]);
    runs.resetForTest();
  });

  test('the words are the same on both sides', () {
    final java = File('android/app/src/main/java/com/local/haley/agent/HaleyUndoLog.java').readAsStringSync();
    for (final (name, dart) in [('LEAD', HaleyUndo.lead), ('PLAIN', HaleyUndo.plain), ('REOPEN', HaleyUndo.reopen), ('REDO', HaleyUndo.redo), ('BACK', HaleyUndo.back), ('TAIL', HaleyUndo.tail)]) {
      expect(java, contains('String $name = "$dart";'), reason: name);
    }
    for (final yes in ['Undo.', 'Haley, undo that', 'put it back please', 'Go back', 'redo', 'undo that undo']) {
      expect(HaleyUndo.wants(yes), isTrue, reason: yes);
    }
    for (final no in ['go back to classic', 'undo the tidy-up', 'call him back', 'undo picture edit']) {
      expect(HaleyUndo.wants(no), isFalse, reason: no);
    }
  });

  test('an outcome with no words still says plainly it cannot be put back (W4.5)', () async {
    for (final (how, words) in [('gone', 'cannot be put back now'), ('failed', 'could not put that back')]) {
      binding.defaultBinaryMessenger.setMockMethodCallHandler(channel, (call) async {
        log.add(call);
        return {'how': how, 'say': ''};
      });
      final r = await HaleyUndo.instance.answer('undo');
      expect(r?.spoken, contains(words), reason: how);
    }
    binding.defaultBinaryMessenger.setMockMethodCallHandler(channel, (call) async {
      log.add(call);
      return null;
    });
    expect(await HaleyUndo.instance.answer('undo'), isNull, reason: 'nothing filed stays for the nothing route');
  });

  test('undo is asked first and answers last, with or without the screen', () {
    for (final bare in [true, false]) {
      final all = firstSliceAnswerers(withoutScreen: bare);
      expect(all.first.answerer.name, 'undo');
      expect(all.last.answerer.name, 'undo_nothing');
    }
  });

  test('there and back again, and one request is one group', () async {
    var on = true;
    Future<Undone> flip() async {
      on = !on;
      return Undone.done(on ? 'on' : 'off', redo: flip);
    }

    await HaleyUndo.asOne(() async {
      HaleyUndo.instance.did(flip);
      HaleyUndo.instance.cannot('gone out');
    });
    await Future<void>.delayed(Duration.zero);
    expect(log.map((c) => c.method), ['did', 'cannot']);
    expect((log[0].arguments as Map)['group'], isNotNull);
    expect((log[0].arguments as Map)['group'], (log[1].arguments as Map)['group']);
    var r = await reverse((log[0].arguments as Map)['id']);
    expect(r['say'], 'off');
    r = await reverse(r['redo']);
    expect((r['say'], on), ('on', true));
    expect((await reverse(999))['how'], 'gone');
  });

  testWidgets('the button follows the list', (tester) async {
    HaleyUndo.instance.listen();
    await binding.defaultBinaryMessenger.handlePlatformMessage('haley/undo', const StandardMethodCodec().encodeMethodCall(const MethodCall('button', 'Undo')), (_) {});
    expect(HaleyUndo.instance.button.value, 'Undo');
  });

  test('a way back that fails stays', () async {
    var ready = false;
    HaleyUndo.instance.did(() async => ready ? const Undone.done('back') : throw StateError('no'));
    await Future<void>.delayed(Duration.zero);
    final id = (log.single.arguments as Map)['id'];
    expect((await reverse(id))['how'], 'failed');
    ready = true;
    expect((await reverse(id))['how'], 'done');
  });

  test('cards closed together come back where they were, and redo closes them', () async {
    final board = HaleyPictureBoard(recent: (_) async => [], keep: (_, _) async => true)
      ..add([for (final n in ['fox', 'owl', 'cat']) (bytes: Uint8List.fromList(n.codeUnits), label: n)]);
    final first = board.cards.value.first..pos = const Offset(33, 44);
    final had = [...board.cards.value];
    board.command('close picture one and picture two');
    expect(board.cards.value, hasLength(1));
    await Future<void>.delayed(Duration.zero);
    final did = log.where((c) => c.method == 'did').toList();
    expect(did, hasLength(1));
    expect((did.single.arguments as Map)['kind'], 'closed');
    var r = await reverse((did.single.arguments as Map)['id']);
    expect(board.cards.value, unorderedEquals(had));
    expect(first.pos, const Offset(33, 44));
    expect(r['say'], 'The cards are back.');
    r = await reverse(r['redo']);
    expect(board.cards.value, [had.last]);
  });

  test('a notification is never read out or given to a model by a locked workflow', () {
    expect(StudioSession.harmless('ai.chat') && StudioSession.harmless('out.speak'), isTrue);
    expect(StudioSession.harmless('ai.something_new'), isFalse);
    NodeGraph of(List<String> types) =>
        NodeGraph(nodes: [for (final (i, t) in types.indexed) GraphNode(id: '$i', type: t, position: Offset.zero)]);

    for (final private in ['trigger.notification', 'in.file', 'in.camera', 'tool.memory', 'tool.notes', 'in.clipboard']) {
      final g = of([private, 'text.join', 'ai.chat', 'out.speak']);
      expect(StudioSession.harmlessIn(g, 'out.speak') || StudioSession.harmlessIn(g, 'ai.chat') || StudioSession.harmlessIn(g, 'out.show'), isFalse, reason: private);
    }
    expect(StudioSession.harmlessIn(of(['trigger.schedule', 'in.text', 'ai.chat', 'out.speak']), 'out.speak'), isTrue);
  });
}
