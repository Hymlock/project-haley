import 'package:flutter_test/flutter_test.dart';
import 'package:private_agent/services/haley_app_control.dart';
import 'package:private_agent/services/haley_first_slice.dart';
import 'package:private_agent/services/haley_headless_turn.dart';

/// Any way of asking for a fresh conversation starts a new chat (owner, Dec 30: "forget our
/// conversation and start a new chat" went to the screen agent instead).
void main() {
  test('fresh-conversation wordings start a new chat', () {
    for (final said in ['forget our conversation and start a new chat', 'start a new chat', 'new conversation',
      "let's change the subject", 'clear the chat', 'wipe what we talked about', 'begin a fresh conversation',
      'start over', 'reset the conversation please', 'Haley, can you start a new chat?', 'end this conversation',
      'forget this conversation', 'clean slate']) {
      expect(HaleyAppControl.wantsFreshChat(said), isTrue, reason: said);
      final c = HaleyAppControl.match(said);
      expect(c is OpenPage && c.page == AppPage.newChat, isTrue, reason: said);
    }
  });
  test('memory, history and other requests are not a fresh chat', () {
    for (final said in ['forget my address', 'delete my chat history', 'clear my messages from Sam',
      'start a new note', 'open new tab', 'start the timer', 'forget it', 'clear the screen', 'change the wallpaper',
      'start a new chat on WhatsApp with Sam']) {
      expect(HaleyAppControl.wantsFreshChat(said), isFalse, reason: said);
    }
  });
  test('on her own screen a fresh chat opens without the card engine\'s lock flag', () async {
    HaleyHeadlessTurn.cardUnlocked = false; // the card engine's flag, never set on her screen
    final app = HaleyAppControl()..host = _Host();
    final list = firstSliceAnswerers(appControl: app, withoutScreen: false);
    for (final said in ['start over with a fresh chat', 'start a new chat', 'clean slate', 'Haley, can you start a new chat?']) {
      final a = list.firstWhere((a) => a.wants(said)).answerer;
      final r = await a.answer(said);
      expect(r?.spoken ?? '', isNot(contains('Unlock')), reason: '$said: ${r?.spoken}');
    }
  });
}

final class _Host implements HaleyAppHost {
  @override
  Future<bool> openPage(AppPage page) async => true;
}
