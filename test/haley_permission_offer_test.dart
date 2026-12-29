import 'package:flutter_test/flutter_test.dart';
import 'package:private_agent/services/haley_notes_check.dart';
import 'package:private_agent/services/haley_permission_offer.dart';

// #2371: a card reply that names a switch to turn on must offer it for
// messages (Connected accounts), email, and the bubble (Permissions screen).
void main() {
  test('messages, email and bubble off-replies all carry the offer', () {
    final o = HaleyPermissionOffer();
    for (final reply in [
      'Reading and answering chat apps is off. Turn on "Chat apps" in Connected accounts.',
      'Mail is off. Turn it on in Connected accounts.',
      'Allow Display over other apps in Haley’s Permissions screen to use the floating bubble.',
    ]) {
      final said = o.offer(reply);
      expect(said, contains(HaleyPermissionOffer.question), reason: reply);
      expect(o.answer('yes'), isTrue, reason: reply);
    }
  });

  test('a reply naming nothing to turn on ends a waiting offer', () {
    final o = HaleyPermissionOffer();
    o.offer('Turn on "Chat apps" in Connected accounts.');
    expect(o.offer('Battery is at 80 percent.'), 'Battery is at 80 percent.');
    expect(o.waiting, isFalse);
  });

  test('with notifications off, a promised one says it would not show, and offers the page', () {
    addTearDown(() => HaleyNotesCheck.off = false);
    final o = HaleyPermissionOffer();
    const set = 'Reminder set for 5 PM.';
    expect(o.offer(set), set);
    HaleyNotesCheck.off = true;
    for (final reply in [set, 'Okay, I will remind you at 5 PM to check the oven.', 'The alert is on.']) {
      final said = o.offer(reply);
      expect(said, allOf(contains('Notifications are off'), contains(HaleyPermissionOffer.question)), reason: reply);
      expect(o.answer('yes'), isTrue);
    }
    for (final reply in ['Timer set for 5 minutes.', 'Your timer was cancelled.', 'You have no reminders.', 'It is 5 PM.']) {
      expect(o.offer(reply), reply);
    }
  });
}
