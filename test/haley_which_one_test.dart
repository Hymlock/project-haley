// Owner, Dec 12: "that choices thing, that should have been automatic for all choices."
// Every "which one?" goes through HaleyNameMatch (choose or ask): said, shown as buttons, taken,
// remembered. This reads the source, so a new place cannot write its own question unnoticed.
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';

void main() {
  /// What still words its own question: how many, and why that is not a choice the owner is left
  /// alone with. One more in the same file is found too.
  const own = {
    'haley_name_match.dart': (4, 'the shared question itself'),
    'haley_message_route.dart': (2, 'its choices are shown through HaleyMessageRoute.choices and remembered'),
    'haley_learned_meaning.dart': (3, 'asked through the shared question; the learning layer remembers'),
    'haley_folder_ops.dart': (1, 'several files: the answer names the path, which is remembered'),
    'learned_workflows.dart': (1, 'handed to the shared question by HaleyIntercepts'),
    'owner_memory.dart': (2, 'handed to the shared question by HaleyMemory.answerQuestion'),
    'haley_account_route.dart': (2, 'a service being connected for the first time: its own numbered list on screen'),
    'haley_card_talk.dart': (1, 'the cards themselves are on screen'),
    'haley_photo_trash.dart': (1, 'the photos themselves are on screen; what to delete is never remembered'),
    'haley_message_attachment.dart': (2, 'the pictures themselves are on screen'),
    'haley_audio_voice_adapter.dart': (1, 'answers from the numbered list just shown'),
    'haley_studio_panel.dart': (1, 'the heading over the studio card\'s own buttons'),
    'haley_file_actions.dart': (2, 'no name was said at all'),
    'haley_media_control.dart': (3, 'no question: Android did not identify an exact media session to act on, so playback stays unchanged'),
    'haley_document_workspace.dart': (2, 'two files with one name in one folder, told by the Android side'),
    'haley_document_result.dart': (1, 'a file that just changed under the request'),
    'routine_dispatch.dart': (1, 'not in use: only its ConfirmationSource is'),
    'ocr_chart_bridge.dart': (1, 'rows of the table on screen'),
    'haley_first_slice.dart': (1, 'a pattern that reads her replies, not a question'),
    'haley_headless_turn.dart': (1, 'a yes or no about the whole request'),
    'haley_follow_up_section.dart': (1, 'the name of the switch for her "Did you mean me?" question, not a question'),
    'haley_report_copies.dart': (1, 'two files whose names differ only by extension: the extension names it'),
  };

  test('no path asks "which one?" on its own', () {
    final asks = RegExp(r"""['"][^'"]*(?:[Ww]hich one(?! you)|[Dd]id you mean|[Dd]o you mean|[Mm]ore than one \w+ (?:matches|has|fits|is)|[Ww]hich (?:app|file|contact)\b[^.'"]*\?)""");
    final found = <String, List<String>>{};
    for (final f in Directory('lib').listSync(recursive: true).whereType<File>().where((f) => f.path.endsWith('.dart'))) {
      final name = f.uri.pathSegments.last;
      if (name == 'haley_skill_book.dart' || name == 'haley_shelf_catalog.dart') continue; // texts about the app
      for (final line in f.readAsLinesSync()) {
        if (line.trimLeft().startsWith('//') || !asks.hasMatch(line)) continue;
        (found[name] ??= []).add(line.trim());
      }
    }
    expect({for (final e in found.entries) if (e.value.length > (own[e.key]?.$1 ?? 0)) e.key: e.value}, isEmpty,
        reason: 'ask through HaleyNameMatch.choose, so it is said, shown and remembered');
  });
}
