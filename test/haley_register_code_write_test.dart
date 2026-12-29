import 'package:flutter_test/flutter_test.dart';
import 'package:private_agent/services/haley_headless_turn.dart';
import 'package:private_agent/services/settings_service.dart';

import 'support/haley_both_ways.dart';
import 'support/haley_register_chat_fixture.dart';

void main() {
  final binding = TestWidgetsFlutterBinding.ensureInitialized();
  test('code writing is offline chat text, not a tool action', () async {
    final h = await HaleyBothWays.start(binding, standIn: false);
    await SettingsService.instance.setOnlineAllowed(false);
    final calls = <String>[];
    seedPlainChat(h, calls, reply: codeWritingAnswer);
    await h.screen(codeWritingQuestion);
    expect(h.spoken, codeWritingAnswer);
    expect(calls, [contains(codeWritingQuestion)]);
    expect(h.trace.where((call) => call.startsWith('haley/files.')), isEmpty);
    calls.clear();
    await h.card(codeWritingQuestion);
    expect(h.result['handled'], isNot(true));
    expect(
      await HaleyHeadlessTurn.answerInPlace(codeWritingQuestion),
      codeWritingAnswer,
    );
    expect(calls, [contains(codeWritingQuestion)]);
    expect(h.trace.where((call) => call.startsWith('haley/files.')), isEmpty);
  });
}
