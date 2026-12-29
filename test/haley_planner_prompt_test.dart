import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:private_agent/services/ai_service.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  test('existing planner sends bounded complete full and compact candidates', () async {
    const channel = MethodChannel('com.local.haley/embedded_chat');
    final messenger = TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
    messenger.setMockMethodCallHandler(channel, (call) async {
      if (call.method == 'beginPlanner') return 7;
      if (call.method == 'endPlanner') {
        expect(call.arguments, 7);
        return null;
      }
      expect(call.method, 'plan');
      final args = call.arguments as Map;
      final full = args['full'] as List;
      final compact = args['compact'] as List;
      expect(full.length, 2);
      expect(full.first, compact.first);
      expect((full.last as Map)['content'], contains('table row'));
      expect((compact.last as Map)['content'], isNot(contains('table row')));
      for (final option in [full, compact]) {
        final prompt = (option.last as Map)['content'];
        expect(prompt, contains('GOAL: Open the spreadsheet'));
        expect(prompt, contains('PREVIOUS RESULT:\nOpened workbook.xlsx'));
      }
      expect(args['timing'], false);
      expect(args['lease'], 7);
      expect(args['threads'], const int.fromEnvironment('HALEY_PLANNER_THREADS'));
      return {'reply': '{"action":"done","params":{}}', 'timing': {}};
    });
    try {
      final lease = await AiService.instance.beginOfflinePlanner();
      final reply = await AiService.instance.completeTools(
        lease: lease,
        goal: 'Open the spreadsheet',
        state: 'Workbook\ntable row',
        compactState: 'Workbook',
        tools: ['doc_open'],
        lastResult: 'Opened workbook.xlsx',
      );
      expect(reply, contains('done'));
      await AiService.instance.endOfflinePlanner(lease);
    } finally {
      messenger.setMockMethodCallHandler(channel, null);
    }
  });
}
