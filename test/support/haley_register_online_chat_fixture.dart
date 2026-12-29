import 'package:flutter_test/flutter_test.dart';
import 'package:private_agent/services/ai_service.dart';
import 'package:private_agent/services/haley_headless_turn.dart';
import 'package:private_agent/services/haley_first_slice.dart';
import 'package:private_agent/services/settings_service.dart';

import 'haley_both_ways.dart';
import 'haley_register_chat_fixture.dart';

/// Real chat entry points; the owner's selected online model is simulated.
/// The skill-book description names an operating mode, not a provider switch command.
Future<String> verifyOnlineConversation(
  HaleyBothWays h, {
  required bool wake,
}) async {
  final ai = AiService.instance;
  final settings = SettingsService.instance;
  await settings.init();
  await settings.refresh();
  final oldPermission = settings.onlineAllowed;
  final oldChat = ai.chatModelForTest;
  final oldRouter = ai.routeModelForTest;
  final oldProvider = ai.onlineForTest;
  final oldAnswers = Map.of(h.answers);
  final oldStandIn = answererForTest;
  final local = <String>[];
  final remote = <List<Map<String, dynamic>>>[];
  var refuse = false;
  const question = 'I could use a little encouragement today';
  const onlineReply = 'One small step is enough for today.';
  const localReply = 'Try to make room for one small step.';
  try {
    await settings.setOnlineAllowed(true);
    ai.chatModelForTest = () async => 'online';
    ai.routeModelForTest = () async => 'nemotron';
    ai.onlineForTest = (messages) async {
      remote.add([for (final message in messages) Map<String, dynamic>.from(message)]);
      if (refuse) throw const AiException('Synthetic refusal');
      return onlineReply;
    };
    answererForTest = null;
    h.installHandlers();
    seedPlainChat(h, local, reply: localReply);
    Future<String?> ask() async {
      if (wake) {
        await h.card(question);
        if (h.result['handled'] == true) return h.spoken;
        return HaleyHeadlessTurn.answerInPlace(question);
      }
      await h.screen(question);
      return h.spoken;
    }

    expect(await ask(), onlineReply);
    expect(remote, hasLength(1));
    expect(remote.single.map((m) => m['role']), ['system', 'user']);
    expect(remote.single.last['content'], contains(question));
    expect(ai.lastChatBy, 'online');
    expect(local, isEmpty);
    refuse = true;
    expect(await ask(), localReply);
    expect(remote, hasLength(2));
    expect(ai.lastChatBy, 'phone');
    expect(local, [contains(question)]);
    // Turning off Online keeps the selected model setting but must send
    // nothing more. Both real entry points can still answer on device.
    await settings.setOnlineAllowed(false);
    refuse = false;
    expect(await ask(), localReply);
    expect(remote, hasLength(2));
    expect(ai.lastChatBy, 'phone');
    expect(local, [contains(question), contains(question)]);
    return 'configured-online-chat';
  } finally {
    answererForTest = oldStandIn;
    h.installHandlers();
    ai.chatModelForTest = oldChat;
    ai.routeModelForTest = oldRouter;
    ai.onlineForTest = oldProvider;
    await settings.setOnlineAllowed(oldPermission);
    h.answers
      ..clear()
      ..addAll(oldAnswers);
  }
}
