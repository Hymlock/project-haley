import 'package:flutter_test/flutter_test.dart';
import 'package:private_agent/services/haley_headless_turn.dart';
import 'package:private_agent/services/settings_service.dart';

import 'support/haley_both_ways.dart';
import 'support/haley_register_chat_fixture.dart';

void main() {
  final binding = TestWidgetsFlutterBinding.ensureInitialized();

  test('plain chat reaches the offline model, not an action', () async {
    final h = await HaleyBothWays.start(binding, standIn: false);
    await SettingsService.instance.setOnlineAllowed(false);
    const said = plainQuestion;
    const reply = plainAnswer;
    final chat = <String>[];
    seedPlainChat(h, chat);
    await h.screen(said);
    expect(h.spoken, reply);
    expect(chat, hasLength(1));
    expect(chat.single.toString(), contains(said));

    chat.clear();
    await h.card(said);
    // The native wake session calls the full-answer handler after a plain
    // turn falls through. Invoke that same Dart handler in the host fixture.
    expect(h.result['handled'], isNot(true));
    expect(await HaleyHeadlessTurn.answerInPlace(said), reply);
    expect(chat, hasLength(1));
    expect(chat.single.toString(), contains(said));
  });
}
