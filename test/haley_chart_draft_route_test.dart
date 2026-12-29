import 'dart:async';
import 'dart:typed_data';

import 'package:crypto/crypto.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:private_agent/services/haley_ask.dart';
import 'package:private_agent/services/haley_document_voice.dart';
import 'package:private_agent/services/haley_document_workspace.dart';
import 'package:private_agent/services/haley_headless_turn.dart';

import 'support/haley_both_ways.dart';
import 'support/haley_register_receipt_fixture.dart';

const chartDraft = 'email this chart to chart-review@example.invalid';

Future<void> verifyChartDraft(HaleyBothWays h, {required bool wake}) async {
  final fixture = RegisterReceiptFixture();
  final ws = HaleyDocumentWorkspace.instance;
  var requests = 0;
  final saved = Map.of(h.answers);
  try {
    if (wake) {
      await h.card('what time is it');
      final turn = HaleyHeadlessTurn();
      Future<Map<String, Object?>> ask(String text) => HaleyAsk(text,
          surface: AskSurface.card, source: AskSource.ownerVoice).take(() => turn.run(text));
      final offer = await ask(chartDraft);
      expect(offer['spoken'], contains('Want me to open it?'));
      expect(offer['launch'], isNull);
      expect(h.trace.where((m) => m.startsWith('haley/document.review')), isEmpty);
      final confirmation = await ask('yes');
      expect((confirmation['launch'], confirmation['words']), ('haley-app', chartDraft));
    }
    await h.screen(chartDraft, before: () async {
      await fixture.seed(h);
      expect(await ws.read(), isA<DocDone>());
      h.answers['haley/document.reviewChart'] = (raw) {
        requests++;
        final args = raw as Map;
        final bytes = args['png'] as Uint8List;
        expect(bytes.take(8).toList(), [137, 80, 78, 71, 13, 10, 26, 10]);
        expect(args['captureId'], 'synthetic-receipt');
        expect(args['sha256'], '7a' * 32);
        expect(args['recipient'], 'chart-review@example.invalid');
        expect(args['pngSha256'], sha256.convert(bytes).toString());
        return {
          'status': 'EMAIL_PICKER_OPENED',
          'attachmentSha256': args['pngSha256'],
          'spoken': 'Android is showing your email apps. You send it yourself.'
        };
      };
    });
    expect(requests, 1, reason: h.spoken + ' / ' + h.trace.join(', '));
    expect(h.spoken, contains('You send it yourself'));
    expect(h.trace.where((m) => m == 'haley/document.reviewOriginal' ||
        m == 'haley/document.exportFile' || m.contains('.send') ||
        m.endsWith('.plan') || m.endsWith('.chat')), isEmpty);
  } finally {
    await ws.close();
    h.answers..clear()..addAll(saved);
  }
}

void main() {
  final binding = TestWidgetsFlutterBinding.ensureInitialized();
  for (final wake in [false, true]) {
    test('chart draft reaches only the private review (wake=$wake)', () async {
      final h = await HaleyBothWays.start(binding, standIn: false);
      await verifyChartDraft(h, wake: wake);
    });
  }

  test('chart draft rejects a changed digest and reports an already open picker', () async {
    final h = await HaleyBothWays.start(binding, standIn: false);
    final fixture = RegisterReceiptFixture();
    final ws = HaleyDocumentWorkspace.instance;
    await fixture.seed(h);
    expect(await ws.read(), isA<DocDone>());
    h.answers['haley/document.reviewChart'] = (_) => {
      'status': 'EMAIL_PICKER_OPENED',
      'attachmentSha256': 'bad',
    };
    final result = await ws.reviewDraft('chart-review@example.invalid', chartAttachment: true);
    expect(result, isA<DocFailed>());
    expect(result.spoken, contains('could not verify the chart attachment'));
    expect(h.trace.where((m) => m == 'haley/document.reviewOriginal'), isEmpty);
    await ws.close();
  });

  test('the prefill cannot survive a revised chart or expired document session', () async {
    final h = await HaleyBothWays.start(binding, standIn: false);
    final fixture = RegisterReceiptFixture();
    final ws = HaleyDocumentWorkspace.instance;
    await fixture.seed(h);
    expect(await ws.read(), isA<DocDone>());
    final old = ws.chart!;
    expect(ws.suggestChartEmail('one@example.invalid', old, sameSession: () => true), isTrue);
    await ws.editCell(1, 1, '20', owner: true);
    expect(await ws.takeChartEmailSuggestion(ws.chart!), isNull);
    var session = true;
    final current = ws.chart!;
    expect(ws.suggestChartEmail('two@example.invalid', current, sameSession: () => session), isTrue);
    final gate = Completer<Map<String, Object?>>();
    final entered = Completer<void>();
    h.answers.remove('haley/document.current');
    const channel = MethodChannel('haley/document');
    final messenger = binding.defaultBinaryMessenger;
    messenger.setMockMethodCallHandler(channel, (call) async {
      if (call.method != 'current') return null;
      if (!entered.isCompleted) entered.complete();
      return await gate.future;
    });
    addTearDown(() => messenger.setMockMethodCallHandler(channel, null));
    final pending = ws.takeChartEmailSuggestion(current);
    await entered.future;
    session = false;
    gate.complete({'status': 'OK', 'captureId': 'synthetic-receipt', 'sha256': '7a' * 32});
    expect(await pending, isNull);
    await ws.close();
  });

  test('chart draft matcher does not accept send or an ambiguous attachment', () {
    expect(matchChartEmailDraft(chartDraft), 'chart-review@example.invalid');
    expect(matchChartEmailDraft('send this chart to chart-review@example.invalid'), isNull);
    expect(matchChartEmailDraft('email this photo to chart-review@example.invalid'), isNull);
  });
}
