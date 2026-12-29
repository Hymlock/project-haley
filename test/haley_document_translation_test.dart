// Goal 1 translation-to-PDF: translate reviewed text, keep the original,
// save a new PDF only through the confirmed export.
import 'dart:async';
import 'dart:convert';

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:private_agent/services/ai_service.dart';
import 'package:private_agent/services/haley_experience.dart';
import 'package:private_agent/services/settings_service.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:private_agent/services/haley_document_voice.dart';
import 'package:private_agent/services/haley_document_workspace.dart';
import 'package:private_agent/services/routine_dispatch.dart'
    show ConfirmationSource;

const _doc = MethodChannel('test/document');
const _folder = MethodChannel('test/folder');
const _office = MethodChannel('test/office');

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  final messenger =
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
  final docCalls = <MethodCall>[];
  late List<List<String>> asked;

  HaleyDocumentWorkspace make(DocTranslate translate) => HaleyDocumentWorkspace(
    document: _doc,
    folder: _folder,
    office: _office,
    translate: (pieces, from, to) {
      asked.add(pieces);
      return translate(pieces, from, to);
    },
  );

  Future<List<String>?> upper(List<String> p, String from, String to) async => [
    for (final s in p) '[$to] ${s.toUpperCase()}',
  ];

  setUp(() {
    docCalls.clear();
    asked = [];
    messenger.setMockMethodCallHandler(_doc, (call) async {
      docCalls.add(call);
      return {'status': 'OK'};
    });
    messenger.setMockMethodCallHandler(_folder, (call) async =>
        {'status': 'OK', 'tree': 'content://synthetic/tree/approved', 'generation': 4});
    messenger.setMockMethodCallHandler(_office, (call) async => {'status': 'OK'});
  });

  group('voice match', () {
    test('document requests only', () {
      expect(
        matchDocumentTranslation(
          'Translate this document to Spanish and save it as a PDF.',
        ),
        (from: 'en', to: 'es', pdf: true),
      );
      expect(
        matchDocumentTranslation('translate the text into french'),
        (from: 'en', to: 'fr', pdf: false),
      );
      expect(
        matchDocumentTranslation('translate this document from French to English'),
        (from: 'fr', to: 'en', pdf: false),
      );
      expect(matchDocumentTranslation('translate hello to Spanish'), isNull);
      expect(matchDocumentTranslation('translate this document to Klingon'), isNull);
      expect(matchDocumentTranslation('translate this document to English'), isNull);
    });
  });

  test('translates in place, keeps blank lines, keeps the original', () async {
    final w = make(upper);
    w.editText('Hello.\n\nGood morning.');
    final out = await w.translateText('es');
    expect(out, isA<DocDone>());
    expect(out.spoken, contains('Translated to Spanish'));
    expect(w.text, '[es] HELLO.\n\n[es] GOOD MORNING.');
    expect(asked.single, ['Hello.', 'Good morning.']);
    expect(w.canRestoreTranslation, isTrue);
    expect(w.saveFormats, contains('pdf'));
    expect(w.restoreUntranslated(), isA<DocDone>());
    expect(w.text, 'Hello.\n\nGood morning.');
    expect(w.canRestoreTranslation, isFalse);
  });

  test('private document text stays local even when Online is selected first', () async {
    SharedPreferences.setMockInitialValues({
      'haley_online_allowed': true,
      'ai_provider': 'ollama',
    });
    await SettingsService.instance.reloadFlags();
    const models = MethodChannel('haley/models');
    const bridge = MethodChannel('haley/translate');
    const memory = MethodChannel('haley/memory');
    messenger.setMockMethodCallHandler(models, (_) async => ['online', 'm2m100']);
    messenger.setMockMethodCallHandler(memory, (_) async => {'available': 8 << 30, 'low': false});
    var requests = 0;
    var privateOutbound = 0;
    messenger.setMockMethodCallHandler(bridge, (call) async {
      expect((call.arguments as Map)['text'], 'Good morning.');
      requests++;
      return {'ok': true, 'result': 'Hola, buenos dias.'};
    });
    AiService.instance.onlineForTest = (_) async {
      privateOutbound++;
      return 'Buenos dias.';
    };
    addTearDown(() async {
      AiService.instance.onlineForTest = null;
      for (final channel in [models, bridge, memory]) {
        messenger.setMockMethodCallHandler(channel, null);
      }
      SharedPreferences.setMockInitialValues({});
      await SettingsService.instance.reloadFlags();
    });
    final w = HaleyDocumentWorkspace(document: _doc, folder: _folder, office: _office);
    w.editText('Good morning.');
    expect(await w.translateText('es'), isA<DocDone>());
    expect(privateOutbound, 0);
    expect(requests, 1);
    expect(w.text, 'Hola, buenos dias.');
  });

  test('a translation finishing after lock does not replace reviewed text', () async {
    var locked = false;
    final gate = Completer<List<String>?>();
    final w = make((p, f, t) => gate.future);
    w.editText('Good morning.');
    final pending = runZoned(() => w.translateText('es'),
        zoneValues: {HaleyExperience.lockedZoneKey: () => locked});
    locked = true;
    gate.complete(['Buenos dias.']);
    expect(await pending, isA<DocFailed>());
    expect(w.text, 'Good morning.');
    expect(w.canRestoreTranslation, isFalse);
  });

  test('a failed translation changes nothing', () async {
    final w = make((p, f, t) async => null);
    w.editText('Hello.');
    final out = await w.translateText('es');
    expect(out, isA<DocFailed>());
    expect(out.spoken, contains('unchanged'));
    expect(w.text, 'Hello.');
    expect(w.canRestoreTranslation, isFalse);
  });

  test('a throwing translator changes nothing', () async {
    final w = make((p, f, t) async => throw StateError('engine'));
    w.editText('Hello.');
    expect(await w.translateText('es'), isA<DocFailed>());
    expect(w.text, 'Hello.');
  });

  test('long lines are cut into translator-sized pieces', () async {
    final w = make(upper);
    final line = List.filled(40, 'This sentence is about forty letters long.').join(' ');
    w.editText(line);
    await w.translateText('de');
    final pieces = asked.single;
    expect(pieces.length, greaterThan(1));
    expect(pieces.every((p) => p.isNotEmpty && p.length <= 400), isTrue);
    expect(pieces.join(' '), line);
  });

  test('closing during translation keeps nothing', () async {
    final gate = Completer<List<String>?>();
    final w = make((p, f, t) => gate.future);
    w.editText('Hello.');
    final pending = w.translateText('es');
    expect(w.busy, isTrue);
    expect(w.editText('Changed', owner: true), isA<DocFailed>());
    await w.close();
    gate.complete(['Hola.']);
    expect(await pending, isA<DocFailed>());
    expect(w.text, isNull);
  });

  test('over 24,000 characters is refused before translating', () async {
    final w = make(upper);
    w.editText('a' * 24001);
    expect(await w.translateText('es'), isA<DocFailed>());
    expect(asked, isEmpty);
    expect(w.prepareSave('pdf'), isA<DocFailed>());
  });

  test('saving the PDF sends the reviewed text only after the yes', () async {
    final w = make(upper);
    w.editText('Hello.');
    await w.translateText('es');
    final ask = await w.prepareNewSave('pdf', name: 'Letter (Spanish)');
    expect(ask, isA<DocConfirm>());
    expect(ask.spoken, contains('PDF'));
    expect(ask.spoken, contains('The original stays as it is'));
    expect(docCalls, isEmpty);
    final out = await w.confirm(
      (ask as DocConfirm).token,
      ConfirmationSource.onScreenTap,
    );
    expect(out, isA<DocDone>());
    final call = docCalls.single;
    expect(call.method, 'exportFile');
    final args = call.arguments as Map;
    expect(args['format'], 'pdf');
    expect(args['name'], 'Letter (Spanish)');
    expect(utf8.decode(args['bytes'] as Uint8List), '[es] HELLO.');
  });

  test('source/target codes and RTL/CJK text reach the PDF export exactly', () async {
    const out = {'ar': 'مرحبا بالعالم.', 'ja': 'こんにちは、世界。'};
    final seen = <String>[];
    for (final to in out.keys) {
      docCalls.clear();
      final w = make((p, from, target) async {
        seen.add('$from>$target');
        return [out[target]!];
      });
      w.editText('Hello, world.');
      await w.translateText(to, from: 'en');
      expect(w.text, out[to]);
      final ask = (await w.prepareNewSave('pdf')) as DocConfirm;
      await w.confirm(ask.token, ConfirmationSource.onScreenTap);
      final bytes = (docCalls.single.arguments as Map)['bytes'] as Uint8List;
      expect(utf8.decode(bytes), out[to]);
    }
    expect(seen, ['en>ar', 'en>ja']);
  });

  test('a PDF is not offered for sharing as raw text', () async {
    final w = make(upper);
    w.editText('Hello.');
    expect(await w.share('pdf'), isA<DocFailed>());
  });
}
