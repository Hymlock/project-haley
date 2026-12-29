import 'dart:async';

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:private_agent/services/chart_data.dart';
import 'package:private_agent/services/haley_artifact_store.dart';
import 'package:private_agent/services/haley_document_workspace.dart';
import 'package:private_agent/services/haley_continuation.dart';
import 'package:private_agent/services/haley_run.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'support/haley_both_ways.dart';

void main() {
  final binding = TestWidgetsFlutterBinding.ensureInitialized();
  test('Find in this PDF uses only its checked ticket, reporting scope, not global files', () async {
    final h = await HaleyBothWays.start(binding, standIn: false);
    final ws = HaleyDocumentWorkspace.instance;
    addTearDown(ws.close);
    final hash = 'c' * 64;
    void open() {
      ws.source = const ArtifactSource(kind: 'pdf', name: 'Selected fixture.pdf', page: 3, pages: 16);
      ws.capture = CaptureRef('open-pdf', hash);
    }
    final calls = <Object?>[];
    var result = <String, Object>{'status': 'OK', 'found': [2, 9], 'checked': 12, 'last': 12, 'total': 16};
    h.answers['haley/document.findText'] = (args) {
      calls.add(args);
      return result;
    };
    for (final route in [h.screen, h.card]) {
      await route('find the word invoice in this document', before: open);
      expect(h.spoken, contains('pages 2 and 9'));
      expect(h.spoken, contains('1–12 of 16'));
      expect(ws.source?.page, 3, reason: 'search does not change the visible page');
      expect(h.asked, isEmpty);
      expect(calls.last, {'captureId': 'open-pdf', 'sha256': hash, 'query': 'invoice', 'first': 1, 'last': 16});
    }
    await h.card('find invoice in this PDF', unlocked: false, before: open);
    expect(h.spoken, contains('Unlock'));
    expect(calls, hasLength(2));
    await h.screen('find invoice in this document');
    expect(h.spoken, contains('Open the document'));
    expect(calls, hasLength(2));
    result = {'status': 'OK', 'found': <int>[], 'checked': 4, 'last': 16, 'total': 16};
    await h.card('find invoice in this PDF from page 13 to 16', before: open);
    expect(h.spoken, contains('pages 13–16'));
    expect(h.spoken, isNot(contains('not in the document')));
    expect((calls.last as Map)['first'], 13);
    expect((calls.last as Map)['last'], 16);
  });


  test('private PDF search does not run or persist within a compound request', () async {
    final h = await HaleyBothWays.start(binding, standIn: false);
    final prefs = await SharedPreferences.getInstance();
    final ws = HaleyDocumentWorkspace.instance;
    addTearDown(ws.close);
    void open() {
      ws.source = const ArtifactSource(kind: 'pdf', name: 'Synthetic.pdf', page: 3, pages: 16);
      ws.capture = CaptureRef('fake-pdf', 'c' * 64);
    }
    final calls = <Object?>[];
    h.answers['haley/document.findText'] = (args) {
      calls.add(args);
      return {'status': 'OK', 'found': [2, 9], 'checked': 12, 'last': 12, 'total': 16};
    };
    const ask = 'find the phrase quartz scarlet in this document';
    const multi = 'brain dump: $ask; what time is it';
    for (final wake in [false, true]) {
      HaleyRuns.instance.resetForTest();
      if (wake) {
        await h.card(multi, fresh: false, before: open, dispatchFromHome: true);
      } else {
        await h.screen(multi, fresh: false, before: open);
      }
      final run = HaleyRuns.instance.runs.firstWhere((r) => r.steps.length == 2);
      for (var i = 0; !run.over && i < 100; i++) {
        await Future<void>.delayed(const Duration(milliseconds: 20));
      }
      expect(run.toJson().toString(), isNot(contains('pages 2 and 9')));
      expect(run.steps.map((s) => s.state), [RunState.failed, RunState.done]);
      expect(run.steps.first.note, contains('Search the open document separately'));
      expect(calls, isEmpty);
      final id = '"id":' + run.id.toString();
      String? saved;
      for (var i = 0; i < 100; i++) {
        await prefs.reload();
        saved = prefs.getString('haley_runs_v1');
        if (saved?.contains(id) == true) break;
        await Future<void>.delayed(const Duration(milliseconds: 20));
      }
      expect(saved, contains(id));
      expect(saved, isNot(contains('quartz scarlet')));
      expect(saved, isNot(contains('pages 2 and 9')));
    }
    for (final route in [h.screen, h.card]) {
      await route(ask, before: open);
      expect(h.spoken, contains('pages 2 and 9'));
      expect(await HaleyOpenTurn.read(), isNull);
      expect(ws.source?.page, 3);
      expect((calls.last as Map)['query'], 'quartz scarlet');
    }
    expect(calls, hasLength(2));
  });

  test('closed captures hide late matches and invalid native scope is refused', () async {
    final binding = TestWidgetsFlutterBinding.ensureInitialized();
    const channel = MethodChannel('test/open-find');
    final ws = HaleyDocumentWorkspace(document: channel);
    const source = ArtifactSource(kind: 'pdf', name: 'Synthetic.pdf', page: 0, pages: 8);
    void open() {
      ws.source = source;
      ws.capture = CaptureRef('open-fixture', 'c' * 64);
    }
    final entered = Completer<void>();
    final result = Completer<Map<String, Object>>();
    binding.defaultBinaryMessenger.setMockMethodCallHandler(channel, (call) async {
      if (call.method == 'findText') {
        entered.complete();
        return result.future;
      }
      return null;
    });
    addTearDown(() => binding.defaultBinaryMessenger.setMockMethodCallHandler(channel, null));
    open();
    final pending = ws.findInOpenDocument('invoice', pageOnly: false);
    await entered.future;
    await ws.close();
    result.complete({'status': 'OK', 'found': [8], 'checked': 8, 'last': 8, 'total': 8});
    expect((await pending).spoken, contains('No result was shown'));
    binding.defaultBinaryMessenger.setMockMethodCallHandler(channel, (_) async =>
        {'status': 'OK', 'found': [8], 'checked': 2, 'last': 2, 'total': 8});
    open();
    expect((await ws.findInOpenDocument('invoice', pageOnly: false)).spoken,
        contains('could not verify the pages'));
  });

  test('open text uses exact whole words with no native or model request', () async {
    final ws = HaleyDocumentWorkspace()
      ..source = const ArtifactSource(kind: 'text', name: 'Synthetic.txt')
      ..text = 'Invoice totals, invoices, preinvoice and INVOICE.';
    expect((await ws.findInOpenDocument('invoice', pageOnly: false)).spoken,
        'I found 2 exact matches in the open text.');
  });
}
