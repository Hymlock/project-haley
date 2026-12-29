import 'package:shared_preferences/shared_preferences.dart';

import '../pipeline_studio/studio_session.dart';
import 'haley_pipeline_store.dart';

/// Reads saved workflow titles without opening the editor or running anything.
final class HaleySavedWorkflowInventory {
  static final _list = RegExp(
    r'^(?:(?:hey )?haley[ ,]+)?(?:please )?(?:(?:what|which) (?:saved )?(?:workflows|pipelines) do i have|what are my (?:saved )?(?:workflows|pipelines)|(?:list|show) (?:me )?(?:my |the )?(?:saved )?(?:workflows|pipelines))[?.! ]*$',
    caseSensitive: false,
  );

  static bool wants(String said) => _list.hasMatch(said.trim());

  static Future<String> answer({required bool Function() active}) async {
    const ended = 'That workflow list request ended. Ask again with the phone unlocked.';
    if (!active()) return 'Unlock your phone to list saved workflows.';
    try {
      final prefs = await SharedPreferences.getInstance();
      await prefs.reload();
      if (!active()) return ended;
      final studio = await StudioSession.savedNamesForInventory(prefs);
      if (!active()) return ended;
      final legacy = HaleyPipelineStore.savedNamesForInventory(prefs);
      if (studio == null || legacy == null) {
        return 'I could not read all of your saved workflows on this phone.';
      }
      final names = {...studio, ...legacy}.toList()
        ..sort((a, b) {
          final folded = a.toLowerCase().compareTo(b.toLowerCase());
          return folded == 0 ? a.compareTo(b) : folded;
        });
      if (names.isEmpty) return 'You have no saved Pipeline Studio workflows on this phone.';
      const limit = 12;
      final extra = names.length - limit;
      final shown = names.take(limit).join(', ');
      final more = extra > 0 ? ' There are $extra more in Pipeline Studio.' : '';
      return 'Your saved workflows: $shown.$more';
    } on Object {
      return active() ? 'I could not read your saved workflows on this phone.' : ended;
    }
  }
}
