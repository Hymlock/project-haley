import 'dart:async';

import 'package:flutter_test/flutter_test.dart';
import 'package:private_agent/models/chat_message.dart';
import 'package:private_agent/services/task_executor.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  late TaskExecutor executor;

  setUp(() {
    executor = TaskExecutor.instance;
    executor.clearTranscript();
  });
  tearDown(() => executor.chatTokensForTest = null);

  List<String> generated() => executor.logs
      .where((m) => m.role == ChatRole.agent)
      .map((m) => m.text)
      .toList();

  test(
    'raw completion chunks are never shown before the last claim check',
    () async {
      final stream = StreamController<String>();
      executor.chatTokensForTest = (_) => stream.stream;
      final observed = <String>[];
      void observe() => observed.addAll(generated());
      executor.addListener(observe);
      addTearDown(() => executor.removeListener(observe));

      final request = executor.sendChatMessage('Open Spotify');
      stream.add("I've opened");
      await Future<void>.delayed(Duration.zero);
      expect(generated(), ['Preparing a reply…']);
      stream.add(' Spotify for you.');
      await stream.close();
      await request;

      expect(generated(), ['I could not do that. Nothing was changed.']);
      expect(observed.any((t) => t.contains("I've opened")), isFalse);
    },
  );

  test(
    'a broken stream leaves no partial reply or success claim behind',
    () async {
      executor.chatTokensForTest = (_) async* {
        yield "I've sent your message";
        throw StateError('synthetic stream error');
      };
      await executor.sendChatMessage('Send a message');
      expect(generated(), isEmpty);
      expect(executor.logs.last.text, 'The reply did not finish. Try again.');
      expect(executor.isChatBusy, isFalse);
    },
  );

  test('an ordinary completed answer still appears', () async {
    executor.chatTokensForTest = (_) =>
        Stream.fromIterable(['Paris is ', 'the capital of France.']);
    await executor.sendChatMessage('What is the capital of France?');
    expect(generated(), ['Paris is the capital of France.']);
  });
}
