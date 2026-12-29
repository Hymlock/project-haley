// What the owner said on the phone on Dec 13 and got the wrong answer to.
import 'package:flutter_test/flutter_test.dart';
import 'package:private_agent/services/haley_file_actions.dart';
import 'package:private_agent/services/haley_heard.dart';
import 'package:private_agent/services/haley_photo_search.dart';
import 'package:private_agent/services/haley_standard_commands.dart';

void main() {
  test('the phone\'s own things by any of their names', () {
    for (final said in ["pull up my phone's pictures", 'Pull up my phones pictures', "show my phone's photos"]) {
      for (final heard in [HaleyHeard.normalize(said), HaleyHeard.typed(said)]) {
        expect(HaleyPhotoSearch.instance.browses(heard), isTrue, reason: heard);
      }
    }
    for (final said in ["pull up my phone's file folder", "open my phone's files", 'bring up my files']) {
      expect(FileRequest.parse(HaleyHeard.normalize(said))?.op, 'browse', reason: said);
      expect(FileRequest.parse(HaleyHeard.typed(said))?.op, 'browse', reason: said);
    }
    // The Gallery app, not a page of photo cards.
    for (final said in ['pull up my gallery', "pull up my phone's gallery", 'open the gallery']) {
      expect(HaleyPhotoSearch.instance.browses(HaleyHeard.normalize(said)), isFalse, reason: said);
    }
    const mine = "Text Sam I lost my phone's pictures";
    expect(HaleyHeard.typed(mine), mine);
    expect(HaleyHeard.normalize(mine).toLowerCase(), contains("phone's pictures"));
  });

  test('a misheard first word still switches Bluetooth', () {
    expect(HaleyHeard.normalize('An on Bluetooth'), 'turn on bluetooth');
    expect(HaleyHeard.normalize('in off the wifi'), 'turn off the wifi');
    expect(HaleyHeard.normalize('in on time').toLowerCase(), 'in on time');
  });

  test('what can be said on this screen is answered at once', () {
    final std = HaleyStandardCommands();
    for (final said in ['what commands can I do on this screen', 'what can I say here', 'what can I do in this app']) {
      expect(std.wants(said), isTrue, reason: said);
    }
    expect(std.wants('what can I do about this noise'), isFalse);
  });
}
