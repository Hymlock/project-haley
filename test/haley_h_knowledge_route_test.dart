import 'dart:async';

import 'package:flutter_test/flutter_test.dart';
import 'package:private_agent/services/haley_knowledge_route.dart';

void main() {
  test('owner data, device readings and dedicated tools keep their routes', () {
    for (final words in [
      'what is on my calendar tomorrow',
      "what's my address",
      'what time is it',
      "what's the battery level",
      'what is on my screen',
      'start a timer',
    ]) {
      expect(
        HaleyKnowledgeRoute.wants(words, hasTool: false),
        false,
        reason: words,
      );
    }
    expect(
      HaleyKnowledgeRoute.wants("what's the weather", hasTool: true),
      false,
    );
    expect(
      HaleyKnowledgeRoute.wants('explain photosynthesis', hasTool: false),
      true,
    );
    expect(
      HaleyKnowledgeRoute.topicFor('Explain photosynthesis?'),
      'photosynthesis',
    );
  });

  test(
    'offline answers use chat once, never search or claim an action',
    () async {
      final trace = <String>[];
      final reader = HaleyKnowledgeRoute.answerer(
        hasTool: false,
        onlineAllowed: () => false,
        acknowledge: (_) async {
          trace.add('ack');
        },
        search: (_) async {
          fail('Offline should not search');
        },
        beforeReply: (_) async {
          trace.add('recall');
        },
        fromTool: (_, _) async {
          fail('Offline should not use web results');
        },
        fromChat: (_) async {
          trace.add('chat');
          return 'Confirmed, I sent the message.';
        },
      );
      final reply = await reader.answer('Explain photosynthesis');
      expect(trace, ['ack', 'recall', 'chat']);
      expect(reply, isNotNull);
      expect(reply!.spoken, isNot(contains('I sent the message')));
    },
  );

  test(
    'a public lookup overlaps only the acknowledgment, then uses the selected result',
    () async {
      final acknowledged = Completer<void>();
      final produced = Completer<void>();
      final trace = <String>[];
      final reader = HaleyKnowledgeRoute.answerer(
        hasTool: false,
        onlineAllowed: () => true,
        acknowledge: (_) {
          trace.add('ack');
          return acknowledged.future;
        },
        search: (topic) async {
          trace.add('search:$topic');
          return 'Synthetic source';
        },
        beforeReply: (_) async {
          trace.add('recall');
        },
        fromTool: (_, source) async {
          trace.add('tool:$source');
          produced.complete();
          return 'One synthetic answer';
        },
        fromChat: (_) async {
          fail('Search results should not start a second answer');
        },
      );
      var delivered = false;
      final result = reader.answer('Explain photosynthesis?').then((answer) {
        delivered = true;
        return answer;
      });
      await produced.future;
      expect(trace, [
        'ack',
        'search:photosynthesis',
        'recall',
        'tool:Synthetic source',
      ]);
      expect(delivered, false);
      acknowledged.complete();
      expect((await result)?.spoken, 'One synthetic answer');
      trace.clear();
      expect(await reader.answer("what's my address"), isNull);
      expect(trace, isEmpty);
    },
  );
}
