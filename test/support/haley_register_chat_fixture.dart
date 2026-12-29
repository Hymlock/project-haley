import 'haley_both_ways.dart';

const plainQuestion = 'tell me about black holes';
const plainAnswer = 'Black holes have an event horizon.';

const codeWritingQuestion = 'write a Python script that renames files';
const codeWritingAnswer =
    'Here is a dry-run Python example: print(target_name)';

void seedPlainChat(
  HaleyBothWays h,
  List<String> calls, {
  String reply = plainAnswer,
}) {
  h.answers['com.local.haley/embedded_chat.chatFull'] = h.answers['com.local.haley/embedded_chat.chat'] = (raw) {
    final messages = (raw as List).cast<Map>();
    if (messages.first['content'].toString().contains(
      'You route requests for Haley',
    )) {
      return 'SKILL: chat';
    }
    calls.add(messages.last['content'].toString());
    return reply;
  };
}
