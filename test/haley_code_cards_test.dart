import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:private_agent/services/haley_code_voice.dart';
import 'package:private_agent/services/haley_code_preview.dart';
import 'package:private_agent/services/haley_code_workspace.dart';
import 'package:private_agent/services/haley_headless_turn.dart';
import 'package:shared_preferences/shared_preferences.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  late Directory root;
  late HaleyCodeVoice coding;
  setUp(() async {
    SharedPreferences.setMockInitialValues({});
    root = await Directory.systemTemp.createTemp('haley-code-cards');
    coding = HaleyCodeVoice(HaleyCodeWorkspace(root: root));
  });
  tearDown(() async {
    coding.view.dispose();
    await root.delete(recursive: true);
  });

  test('Home uses the actual coding answerer and attaches the exact saved project', () async {
    final home = HaleyHeadlessTurn(coding: coding, deviceFacts: (_, [__]) async => null);
    final first = await home.run('make a web page called Bake Sale');
    expect(first, containsPair('kind', 'code'));
    expect(first, containsPair('id', 'Bake Sale'));
    expect(first, containsPair('title', 'Bake Sale'));
    expect(await File('${root.path}/Bake Sale/index.html').exists(), isTrue);

    final other = await home.run('make a web page called Garden Show');
    expect(other, containsPair('id', 'Garden Show'));
    final duplicate = await home.run('make a web page called Bake Sale');
    expect(duplicate, containsPair('handled', true));
    expect(duplicate.containsKey('kind'), isFalse);
    expect(coding.ws.project, 'Garden Show');
  });

  test('result routing opens that workspace, never a similarly named project', () async {
    await coding.ws.create('Bake Sale');
    await coding.ws.create('Bake Sale 2');
    expect(await coding.openResult('Bake Sale', livePage: true), isTrue);
    expect(coding.view.value, CodeView.preview);
    expect(coding.ws.project, 'Bake Sale');
    expect(await coding.openResult('Bake'), isFalse);
    expect(await coding.openResult('../Bake Sale 2'), isFalse);
    expect(coding.ws.project, 'Bake Sale');
    expect(await coding.openResult('Bake Sale 2'), isTrue);
    expect(coding.view.value, CodeView.code);
    expect(coding.ws.project, 'Bake Sale 2');
  });
  test('native card opens and refreshes current project without starting a second server', () async {
    final ws = HaleyCodeWorkspace(root: root);
    final preview = HaleyCodePreview(() => ws.projectDir!);
    final voice = HaleyCodeVoice(ws, preview: preview);
    addTearDown(preview.stop);
    addTearDown(voice.view.dispose);
    final home = HaleyHeadlessTurn(coding: voice, deviceFacts: (_, [__]) async => null);
    final absent = await home.run('show the live preview');
    expect(absent['spoken'], contains('Open a coding project'));
    expect(absent['kind'], isNull);
    expect((await home.run('make a web page called Exact Preview'))['id'], 'Exact Preview');
    expect(preview.running, isFalse);
    final opened = await home.run('show the live preview');
    expect((opened['kind'], opened['id']), ('code', 'Exact Preview'));
    expect(preview.running, isFalse);
  });

}
