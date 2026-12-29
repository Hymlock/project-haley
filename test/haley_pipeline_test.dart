import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:private_agent/services/haley_pipeline.dart';
import 'package:private_agent/services/haley_headless_turn.dart';
import 'package:private_agent/services/haley_ask.dart';
import 'package:private_agent/services/haley_voice_runtime.dart';
import 'package:shared_preferences/shared_preferences.dart';

String graph(List<Map<String, Object>> nodes, String output, {String name = 'Shout'}) =>
    jsonEncode({'version': 2, 'name': name, 'output': output, 'nodes': nodes});
Map<String, Object> node(String id, String op, List<String> inputs, [String contains = '']) =>
    {'id': id, 'operation': op, 'inputs': inputs, 'contains': contains};

void main() {
  Future<String> noModel(String op, String t, String p) async => throw StateError('model not expected');

  test('pure text DAG runs like Studio TextGraph', () async {
    final g = HaleyPipeline.decode(graph([
      node('n1', 'trim', ['input']),
      node('n2', 'uppercase', ['n1']),
      node('n3', 'if-contains', ['n1', 'n2', 'n1'], 'urgent'),
      node('n4', 'concat', ['n3', 'n5']),
      node('n5', 'character-count', ['n1']),
    ], 'n4'));
    expect(await g.run('  urgent call  ', noModel), 'URGENT CALL11');
    expect(await g.run(' hi ', noModel), 'hi2');
  });

  test('model nodes go through the caller; screen-only nodes refuse by voice', () async {
    final g = HaleyPipeline.decode(graph([node('n1', 'javascript', ['input'], 'input.length'), node('n2', 'number-lines', ['n1'])], 'n2'));
    expect(await g.run('abc', (op, t, p) async => '$op:$p:$t'), '1. javascript:input.length:abc');
    final img = HaleyPipeline.decode(graph([node('n1', 'trim', ['input']), node('n2', 'image-ocr', ['input'])], 'n1'));
    await expectLater(img.run('x', noModel), throwsA(isA<PipelineError>()));
  });

  test('strict decode: cycles, unknown ops, bad ids and sizes are refused', () {
    for (final bad in [
      graph([node('n1', 'trim', ['n2']), node('n2', 'trim', ['n1'])], 'n1'),
      graph([node('n1', 'shell', ['input'])], 'n1'),
      graph([node('x1', 'trim', ['input'])], 'x1'),
      graph([node('n1', 'trim', ['input'])], 'n9'),
      graph([node('n1', 'concat', ['input'])], 'n1'),
      'not json',
    ]) {
      expect(() => HaleyPipeline.decode(bad), throwsA(isA<PipelineError>()), reason: bad);
    }
  });

  test('app runtime and real wake entry run the same exact saved text graph', () async {
    TestWidgetsFlutterBinding.ensureInitialized();
    final raw = graph([node('n1', 'uppercase', ['input'])], 'n1', name: 'Synthetic Preview');
    SharedPreferences.setMockInitialValues({'haley.studio.legacyImported': true, 'haley.pipelines.v2': jsonEncode({'Synthetic Preview': raw})});
    HaleyHeadlessTurn.cardUnlocked = true;
    addTearDown(() => HaleyHeadlessTurn.cardUnlocked = false);
    final card = HaleyHeadlessTurn(documentReply: (_) async => null, documentGoal: (_) async => null);
    const words = 'run workflow Synthetic Preview with fixture text';
    final output = await card.run(words);
    expect(output['spoken'], 'Workflow result: FIXTURE TEXT');
    expect(await HaleyVoiceRuntime.instance.legacyPipeline.answer(words), output['spoken']);
    final external = HaleyAsk(words, surface: AskSurface.telegram, source: AskSource.ownerRemote);
    expect((await external.take(() => card.run(words)))['spoken'], contains('directly'));

  });

  test('case-ambiguous old text workflows are not chosen by list order', () async {
    var ran = 0;
    final raw = graph([node('n', 'local-chat', ['input'])], 'n');
    final v = HaleyPipelineVoice(saved: () => {'Work': raw, 'work': raw}, modelAction: (_, __, ___) async {
      ran++;
      return 'unexpected';
    });
    expect(await v.answer('run workflow work with words'), contains('More than one'));
    expect(ran, 0);
  });

  test('voice: "run workflow Shout with hello"', () async {
    final v = HaleyPipelineVoice(saved: () => {'Shout': graph([node('n1', 'uppercase', ['input'])], 'n1')}, modelAction: noModel);
    expect(await v.answer('run workflow shout with hello there'), 'Workflow result: HELLO THERE');
    expect(await v.answer('run workflow Missing'), contains('no workflow'));
    expect(await v.answer('run workflow Missing with data', onlySaved: true), isNull);
    expect(await v.answer('run the workflow with a red fox'), isNull);
    expect(await v.answer('run workflow on my text'), isNull);
    expect(HaleyPipelineVoice.hasExplicitInput('run workflow Shout with a sample'), isTrue);
    expect(HaleyPipelineVoice.hasExplicitInput('run workflow Shout'), isFalse);
    expect(await v.answer('run a bath'), isNull);
  });
}
