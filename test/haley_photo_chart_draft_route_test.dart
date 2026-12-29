import 'package:flutter_test/flutter_test.dart';
import 'package:private_agent/services/haley_ask.dart';
import 'package:private_agent/services/haley_document_tools.dart';
import 'package:private_agent/services/haley_document_workspace.dart';
import 'package:private_agent/services/haley_headless_turn.dart';
import 'package:private_agent/services/task_executor.dart';

import 'support/haley_both_ways.dart';

void main() {
  final binding = TestWidgetsFlutterBinding.ensureInitialized();

  test('photo-to-chart request reaches the document camera before any draft', () async {
    final h = await HaleyBothWays.start(binding, standIn: false);
    const native = 'com.local.haley/embedded_chat';
    var camera = 0;
    var draft = 0;
    const command = 'take a photo of this table, chart it and email it to sample@example.com';
    await h.screen(command, before: () {
      h.answers.addAll({
        '$native.beginPlanner': (_) => 9,
        '$native.endPlanner': (_) => null,
        '$native.plan': (_) => {
          'reply': '{"action":"doc_capture","params":{},"is_complete":false}',
          'timing': {},
        },
        'haley/document.camera': (_) {
          camera++;
          return {'status': 'CAMERA_PERMISSION'};
        },
        'haley/document.reviewOriginal': (_) {
          draft++;
          return {'status': 'CANCELLED'};
        },
      });
    });
    expect(camera, 1, reason: 'actual reply: ${h.spoken}; calls: ${h.trace}');
    expect(draft, 0);
    expect(h.spoken.toLowerCase(), contains('camera permission'));
  });

  test('wake asks before foreground replay, with no camera, draft or model call', () async {
    final h = await HaleyBothWays.start(binding, standIn: false);
    await h.card('what time is it');
    HaleyHeadlessTurn.cardUnlocked = true;
    final turn = HaleyHeadlessTurn();
    Future<Map<String, Object?>> card(String words) =>
        HaleyAsk(words, surface: AskSurface.card, source: AskSource.ownerVoice)
            .take(() => turn.run(words));
    const request = 'scan this receipt and graph it';
    final offered = await card(request);
    expect(offered['spoken'], contains('Want me to open it?'));
    expect(offered['launch'], isNull);
    expect(h.trace.where((m) => m == 'haley/document.camera' ||
        m == 'haley/document.reviewOriginal' || m.endsWith('.plan')), isEmpty);
    final accepted = await card('yes');
    expect((accepted['launch'], accepted['words']), ('haley-app', request));
    expect(h.trace.where((m) => m == 'haley/document.camera'), isEmpty);
  });

  test('a completed photo chart is reviewed without drafting the original photo', () async {
    final h = await HaleyBothWays.start(binding, standIn: false);
    const native = 'com.local.haley/embedded_chat';
    const address = 'private-recipient@example.com';
    const request = 'take a picture of this receipt, graph it and email it to $address';
    final marker = {'status': 'OK', 'captureId': 'sample-receipt',
      'sha256': '7a' * 32, 'kind': 'image/jpeg', 'name': 'Sample receipt.jpg'};
    var plans = 0;
    await h.screen(request, before: () {
      h.answers.addAll({
        '$native.beginPlanner': (_) => 9,
        '$native.endPlanner': (_) => null,
        '$native.plan': (args) {
          expect('$args', isNot(contains(address)));
          return {'reply': plans++ == 0
              ? '{"action":"doc_capture","params":{},"is_complete":false}'
              : '{"action":"doc_draft","params":{"to":"other@example.com"},"is_complete":false}',
            'timing': {}};
        },
        'haley/document.camera': (_) => marker,
        'haley/document.current': (_) => marker,
        'haley/document.read': (args) {
          expect(args, {'captureId': marker['captureId'], 'sha256': marker['sha256']});
          return {
            'status': 'OK', 'captureId': marker['captureId'], 'captureSha256': marker['sha256'],
            'rows': [
              for (final row in [['Item', 'Cost'], ['Tea', '4'], ['Bread', '7']])
                [for (final cell in row) {'text': cell, 'confidence': 0.99}],
            ],
          };
        },
      });
    });
    expect(plans, 1);
    final ws = HaleyDocumentWorkspace.instance;
    final reviewed = ws.chart!;
    expect(await ws.takeChartEmailSuggestion(reviewed), address);
    expect(await ws.takeChartEmailSuggestion(reviewed), isNull,
        reason: 'Only one prefill is available to the chart button.');
    expect(h.spoken, contains('No email was drafted'));
    expect(h.trace.where((m) => m == 'haley/document.reviewOriginal' ||
        m == 'haley/document.exportFile' || m.contains('.send')), isEmpty);
    expect(TaskExecutor.instance.historyEntries.where((e) =>
        e.goal.contains(address) || e.logs.any((line) => line.contains(address))), isEmpty);
  });

  test('compound recipient extraction accepts one literal owner address only', () {
    expect(HaleyDocumentTools.photoChartRecipient(
        'scan this receipt and graph it and email it to sample at example dot invalid'),
        'sample@example.invalid');
    expect(HaleyDocumentTools.photoChartRecipient(
        'scan this receipt and graph it then email it to Sample Person'), isNull);
    expect(HaleyDocumentTools.photoChartRecipient(
        'scan this receipt and graph it then email it to a@example.com, b@example.com'), isNull);
    expect(HaleyDocumentTools.photoChartRecipient('email the chart to a@example.com'), isNull);
  });
}