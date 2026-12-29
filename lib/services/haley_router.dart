import 'haley_calendar.dart';
import 'haley_experience.dart';
import 'haley_intercepts.dart' show HaleyTurnResult;
import 'haley_name_match.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'ai_service.dart';
import 'finance_tracking_service.dart';
import 'notes_knowledge_service.dart';
import 'routine_automation_service.dart';
import 'sports_service.dart';
import 'todo_service.dart';
import 'haley_undo.dart';

/// Routes that are the same wherever the request was made.
///
/// Haley's screen (JarvisService) and the card outside it (HaleyHeadlessTurn) both call
/// [answer]. It holds no screen, voice or phase state: it takes what the request means and
/// the words, does the work through the same services, and returns what to say. Speaking,
/// phases and cards stay with the caller.
///
/// Routes move here from JarvisService one group at a time, each with a test that the screen
/// and the card give the same answer. A route that needs a window does not belong here.
final class HaleyRouter {
  const HaleyRouter._();
  static ({String id, String encoded, DateTime until})? _voiceNoteUndo;

  static void endNoteUndo() => _voiceNoteUndo = null;

  static Future<String> _undoVoiceNote() async {
    final undo = _voiceNoteUndo;
    _voiceNoteUndo = null;
    if (undo == null || !DateTime.now().isBefore(undo.until)) {
      return 'There is no recent voice-created note to take back. Open Notes to select a saved note. Nothing changed.';
    }
    final removed = await NotesKnowledgeService.instance.undoExactVoiceNote(undo.id, undo.encoded);
    return removed
        ? 'I took back the note I just added.'
        : 'I could not confirm that the note was taken back. Check it in Notes.';
  }

  /// The kinds [answer] handles.
  static const types = {
    JarvisIntentType.routine,
    JarvisIntentType.finance,
    JarvisIntentType.sports,
    JarvisIntentType.todo,
    JarvisIntentType.notes,
    JarvisIntentType.calendar,
  };

  /// Of those, the ones with nothing to answer from while Online is off: she says so and offers it.
  static const needsInternet = {JarvisIntentType.finance, JarvisIntentType.sports};

  static const personalListTypes = {JarvisIntentType.todo, JarvisIntentType.notes};

  /// Keep the same operation and privacy on screen and card. Queue steps may write their
  /// own notes/lists but never expose a list's contents as a step result.
  static Future<HaleyTurnResult?> answerPersonalList(JarvisIntent intent, String said, {
    required bool direct,
    required bool locked,
    required bool queued,
  }) async {
    if (!personalListTypes.contains(intent.type)) return null;
    if (locked) return const HaleyTurnResult('Unlock your phone to use your notes or to-do list.',
        result: {'privateRead': true});
    final reply = await answer(intent, said, allowNoteUndo: direct && !queued,
        allowPrivateListRead: !queued, shortPersonalAck: queued);
    return reply == null ? null : HaleyTurnResult(reply, result: {'privateRead': true});
  }

  /// The kinds the card may answer: all of them.
  static const withoutScreen = types;

  /// The status line the screen shows while the answer is being worked out.
  static String? working(JarvisIntent intent, String said) => switch (intent.type) {
        JarvisIntentType.routine => _morning(intent, said) ? 'COMPUTING // MORNING BRIEFING'
            : RoutineAutomationService.startsEveningRoutine(said) ? 'COMPUTING // EVENING ROUTINE' : null,
        JarvisIntentType.finance => 'COMPUTING // FINANCIAL TELEMETRY',
        JarvisIntentType.sports => 'COMPUTING // SPORTS FIXTURES',
        _ => null,
      };

  static bool _morning(JarvisIntent intent, String said) =>
      (intent.toolArg ?? '').toLowerCase() == 'morning' || said.toLowerCase().contains('morning');

  /// The owner's lists are kept by two engines (the screen's and the card's). Each reads
  /// them again from storage before a turn, so neither answers from a stale copy or writes
  /// over what the other added.
  static Future<void> refreshStores() async {
    try {
      await (await SharedPreferences.getInstance()).reload();
      await TodoService.instance.refresh();
      await NotesKnowledgeService.instance.refresh();
    } on Object {
      // storage not reachable (a test, or very early in start-up): the copies in memory stand
    }
  }

  static List<({int start, int end})> _notePhrase(String text, String phrase) {
    if (phrase.isEmpty) return const [];
    final pattern = RegExp(r'(^|[^A-Za-z0-9_])(' + RegExp.escape(phrase) + r')(?=$|[^A-Za-z0-9_])',
        caseSensitive: false);
    return [
      for (final match in pattern.allMatches(text))
        (start: match.start + match.group(1)!.length, end: match.end),
    ];
  }

  static String? _newTaskWords(String said) {
    final text = said.trim().replaceFirst(RegExp(r'^(?:please |can you |could you )+', caseSensitive: false), '');
    const list = r'(?:my |the )?(?:to[ -]?do(?: list)?|task list|shopping list|grocery list|list)';
    final suffix = RegExp(r'^(?:add|put)\s+(.+?)\s+(?:to|on)\s+' + list + r'[.!?]*$', caseSensitive: false).firstMatch(text);
    if (suffix != null) return suffix[1]!.trim();
    final prefix = RegExp(r'^(?:add\s+(?:a\s+)?task|add\s+to\s+' + list + r')(?=\s|:|$)(?:\s*:\s*|\s+)?(.*)$',
        caseSensitive: false).firstMatch(text);
    if (prefix != null) return prefix[1]!.trim();
    return null;
  }

  static final _listToClear = RegExp(
      r'^(?:please |can you |could you |haley,? )*(?:clear|empty|wipe|erase|delete|remove)(?: out)?(?: (?:everything|all|all the items|all the things)(?: (?:from|off|on|of|in))*)? (?:my |the )?(?:whole |entire )?(to[ -]?do list|task list|shopping list|grocery list)(?: please)?[.!?]*$',
      caseSensitive: false);

  static final _toDo = RegExp(r'\b(?:have|need|got|supposed) to (?:do|get done)\b|\bto do (?:today|tomorrow|this)\b', caseSensitive: false);

  /// The calendar for a day, and with "what do I have to do today" the to-do list too.
  static Future<String> day(String said, {bool askPermission = true}) async {
    final calendar = await HaleyCalendar.instance.answer(said, askPermission: askPermission);
    if (!_toDo.hasMatch(said)) return calendar;
    await TodoService.instance.refresh();
    return TodoService.instance.open(null).isEmpty ? calendar : '$calendar ${TodoService.instance.getPendingTasksSpoken()}';
  }

  /// "Remove buy dog food from my to-do list", "take milk off my shopping list".
  static String? _taskToRemove(String said) {
    final text = said.trim().replaceFirst(RegExp(r'^(?:please |can you |could you |haley,? )+', caseSensitive: false), '');
    final m = RegExp(
            r'^(?:(?:remove|delete|erase|drop|clear)\s+(.+?)\s+(?:from|off(?:\s+of)?)|take\s+(.+?)\s+(?:off(?:\s+of)?|out\s+of|from))\s+(?:my |the )?(?:to[ -]?dos?(?: list)?|tasks?(?: list)?|shopping list|grocery list|list)(?: please)?[.!?]*$',
            caseSensitive: false)
        .firstMatch(text);
    return (m?[1] ?? m?[2])?.trim();
  }

  /// What to say for [intent], or null when it is not one of [types].
  static Future<String?> answer(JarvisIntent intent, String said, {
    bool allowNoteUndo = true,
    bool allowPrivateListRead = true,
    bool shortPersonalAck = false,
  }) async {
    final oldUndo = _voiceNoteUndo;
    endNoteUndo(); // only the next directly routed note turn may take it back
    final lower = said.toLowerCase();
    switch (intent.type) {
      case JarvisIntentType.routine:
        if (!_morning(intent, said)) {
          if (!RoutineAutomationService.startsEveningRoutine(said)) return RoutineAutomationService.eveningInfo(said);
          if (!allowPrivateListRead) return 'Ask to start the evening routine on its own, outside the queue.';
          if (HaleyExperience.locked) return RoutineAutomationService.unlockEvening;
          return RoutineAutomationService.instance.executeEveningRoutine(stillActive: () => !HaleyExperience.locked);
        }
        if (!allowPrivateListRead) return 'Ask for your morning briefing on its own, outside the queue.';
        if (HaleyExperience.locked) return RoutineAutomationService.unlockMorning;
        return RoutineAutomationService.instance.executeMorningRoutine(
          adjustRoom: RoutineAutomationService.startsMorningRoutine(said),
          stillActive: () => !HaleyExperience.locked,
        );
      case JarvisIntentType.finance:
        return FinanceTrackingService.instance.getQuoteForQuery(said);
      case JarvisIntentType.sports:
        return SportsService.instance.getSportsUpdate(said);
      case JarvisIntentType.todo:
        final task = _newTaskWords(said);
        if (task != null) {
          if (task.isEmpty) return 'What task should I add? Nothing was added yet.';
          // A shopping list takes several things at once, each its own line, and nothing twice
          // (owner's phone, Dec 10: "milk and eggs" went on as one item, and again on a second ask).
          final listed = RegExp(r'\b(shopping|grocery) list\b', caseSensitive: false).firstMatch(said);
          if (listed != null) {
            final have = {for (final i in TodoService.instance.open('shopping')) i.title.toLowerCase().trim()};
            final things = [
              for (final p in task.split(RegExp(r'\s*(?:,|;|\band\b|&)\s*', caseSensitive: false)))
                if (p.trim().isNotEmpty) p.trim(),
            ];
            final fresh = <String>[];
            for (final thing in things) {
              if (!have.add(thing.toLowerCase())) continue;
              final one = await TodoService.instance.addTask(thing, list: 'shopping');
              if (!await TodoService.instance.verifyTask(one)) return shortPersonalAck
                  ? 'I could not confirm that a list item was saved.' : 'I could not confirm that $thing was saved.';
              fresh.add(thing);
            }
            final name = '${listed[1]!.toLowerCase()} list';
            if (shortPersonalAck) return fresh.isEmpty ? 'Those entries are already on the list.' : 'List updated.';
            if (fresh.isEmpty) return things.length == 1 ? '${things.single} is already on your $name.' : 'Those are already on your $name.';
            final said2 = fresh.length == 1 ? fresh.single : '${fresh.sublist(0, fresh.length - 1).join(', ')} and ${fresh.last}';
            return 'Added $said2 to your $name.';
          }
          final added = await TodoService.instance.addTask(task);
          if (!await TodoService.instance.verifyTask(added)) return 'I could not confirm that the task was saved.';
          return shortPersonalAck ? 'Task added.' : 'I have added "$task" to your to-do agenda. Anything else?';
        }
        final clear = _listToClear.firstMatch(said.trim());
        if (clear != null) {
          if (!allowPrivateListRead) return 'Ask me that separately while the phone is unlocked. Nothing changed.';
          final shop = RegExp(r'^(?:shopping|grocery)', caseSensitive: false).hasMatch(clear[1]!);
          return TodoService.instance.clearList(shop ? 'shopping' : null, shop ? '${clear[1]!.split(' ').first.toLowerCase()} list' : 'to-do list');
        }
        final gone = _taskToRemove(said);
        if (gone != null) {
          if (!allowPrivateListRead) return 'Ask me that separately while the phone is unlocked. Nothing changed.';
          return TodoService.instance.removeNamed(gone);
        }
        final done = RegExp(r'^(?:please\s+)?mark\s+(.+?)\s+(?:as\s+)?(?:done|complete|finished)[.!?]*$',
            caseSensitive: false).firstMatch(said.trim());
        if (done != null) {
          if (!allowNoteUndo) return 'Ask me to mark that task done on its own. Nothing changed.';
          return TodoService.instance.completeNamed(done[1]!.trim());
        }
        if (!allowPrivateListRead) return 'I cannot show private to-do details in this route. Ask separately while unlocked.';
        // Asked about by its own name, the list is called that, not "tasks on your agenda".
        final which = RegExp(r'\b(shopping|grocery) list\b', caseSensitive: false).firstMatch(said);
        if (which != null) {
          final on = [for (final i in TodoService.instance.open('shopping')) i.title];
          final name = '${which[1]!.toLowerCase()} list';
          if (on.isEmpty) {
            // Things added before the two lists were kept apart are all on the to-do list.
            final tasks = [for (final i in TodoService.instance.open(null)) i.title];
            return 'Your $name is empty.${tasks.isEmpty ? '' : ' Your to-do list has ${tasks.join(', ')}.'}';
          }
          return 'Your $name has ${on.length == 1 ? '1 thing' : '${on.length} things'}: ${on.join(', ')}.';
        }
        return TodoService.instance.getPendingTasksSpoken();
      case JarvisIntentType.notes:
        final adding = noteToAdd(said);
        if (adding != null) {
          var note = adding;
          if (note.isEmpty) return 'What should the note say?';
          final now = DateTime.now();
          final saved = await NotesKnowledgeService.instance.addNote(title: 'Voice Note ${now.month}/${now.day}', content: note);
          if (allowNoteUndo) _voiceNoteUndo = (id: saved.id,
              encoded: NotesKnowledgeService.encodeUndoSnapshot(saved),
              until: DateTime.now().add(const Duration(minutes: 2)));
          final exactly = NotesKnowledgeService.encodeUndoSnapshot(saved);
          HaleyUndo.instance.did(() async => await NotesKnowledgeService.instance.undoExactVoiceNote(saved.id, exactly)
              ? const Undone.done('I took back that note.')
              : const Undone.gone('That note has changed since, so I left it.'));
          return shortPersonalAck ? 'Note saved.' : 'Note saved in your personal knowledge base: "$note".';
        }
        // Said loosely (role-play, Dec 9): a new note by name, the newest note, today's notes,
        // and "the note about X" searched for X alone.
        final named = RegExp(r"^(?:please\s+)?(?:start|create|make|open|begin)\s+(?:a\s+)?new\s+note\s+(?:called|named|titled)\s+(.+?)[.!?]*$", caseSensitive: false).firstMatch(said.trim());
        if (named != null) {
          final title = named[1]!.trim();
          await NotesKnowledgeService.instance.addNote(title: title, content: '');
          return shortPersonalAck ? 'Note started.' :
              'I started a note called "$title". To fill it, say for example "add sunscreen to $title".';
        }
        final checklist = RegExp(r"^(?:please\s+)?(?:make|create|start)\s+(?:me\s+)?(?:a\s+)?(?:new\s+)?check ?list(?:\s+(?:called|named)\s+(.+?))?\s+(?:with|of|for)\s+(.+?)[.!?]*$", caseSensitive: false).firstMatch(said.trim());
        if (checklist != null) {
          final items = checklist[2]!.split(RegExp(r",\s*(?:and\s+)?|\s+and\s+")).map((e) => e.trim()).where((e) => e.isNotEmpty).toList();
          final title = checklist[1]?.trim() ?? 'Checklist';
          await NotesKnowledgeService.instance.addNote(title: title, content: items.map((e) => '☐ $e').join('\n'));
          return shortPersonalAck ? 'Checklist saved.' :
              'I made a checklist called "$title" with ${items.length} item${items.length == 1 ? '' : 's'}: ${items.join(', ')}.';
        }
        final tick = RegExp(r"^(?:please\s+)?(?:check|tick|cross)\s+off\s+(.+?)\s+(?:on|from|in)\s+(?:that|the|my|this)\s+(?:(.+?)\s+)?(?:list|check ?list|note)[.!?]*$", caseSensitive: false).firstMatch(said.trim());
        if (tick != null) {
          final item = tick[1]!.trim().toLowerCase();
          final name = tick[2]?.trim().toLowerCase();
          final candidates = NotesKnowledgeService.instance.notes
              .where((n) => n.content.contains('☐') && (name == null || n.title.toLowerCase().contains(name))).toList();
          final exactLists = candidates.where((n) => n.title.toLowerCase() == name).toList();
          final hits = [
            for (final note in exactLists.isNotEmpty ? exactLists : candidates)
              for (final (index, line) in note.content.split('\n').indexed)
                if (line.startsWith('☐') && _notePhrase(line.substring(1).trim(), item).isNotEmpty)
                  (note: note, index: index, exact: line.substring(1).trim().toLowerCase() == item),
          ];
          final exactItems = hits.where((entry) => entry.exact).toList();
          final matches = exactItems.isNotEmpty ? exactItems : hits;
          if (matches.length > 1 && shortPersonalAck) return 'More than one unchecked item matches that. Ask for it on its own. Nothing changed.';
          if (matches.isEmpty) return 'I could not find "$item" unchecked on a checklist. Nothing changed.';
          Future<String> checkOff(int which) async {
          final match = matches[which];
          // As the list is now: it may have changed while she waited for the answer.
          final wanted = match.note.content.split('\n')[match.index];
          final now = NotesKnowledgeService.instance.notes.where((n) => n.id == match.note.id).firstOrNull;
          final lines = (now?.content ?? '').split('\n');
          final at = match.index < lines.length && lines[match.index] == wanted ? match.index : lines.indexOf(wanted);
          if (at < 0) return 'I could not find that on the list any more. Nothing changed.';
          lines[at] = lines[at].replaceFirst('☐', '☑');
          await NotesKnowledgeService.instance.updateNote(match.note.id, content: lines.join('\n'));
          final left = lines.where((line) => line.startsWith('☐')).length;
          return shortPersonalAck ? 'Checklist updated.' :
              'Checked off ${lines[at].substring(1).trim()} on "${match.note.title}". $left left.';
          }
          if (matches.length == 1) return checkOff(0);
          final labels = HaleyNameMatch.unique([for (final m in matches) '${m.note.content.split('\n')[m.index].substring(1).trim()} on ${m.note.title}']);
          return HaleyNameMatch.instance.choose('checklist_item', item, labels, (pick) => checkOff(labels.indexOf(pick)));
        }
        final adds = RegExp(r"^(?:please\s+)?(?:add|put)\s+(.+?)\s+(?:to|on|in|into)\s+(?:my\s+|the\s+)?(.+?)(?:\s+(?:note|list))?[.!?]*$", caseSensitive: false).firstMatch(said.trim());
        if (adds != null && RegExp(r"\b(?:note|list)\b", caseSensitive: false).hasMatch(said) ||
            adds != null && NotesKnowledgeService.instance.notes.any((n) => n.title.toLowerCase() == adds[2]!.toLowerCase())) {
          final item = adds[1]!.trim();
          final name = adds[2]!.trim();
          final key = name.toLowerCase();
          final matches = NotesKnowledgeService.instance.notes.where((n) => n.title.toLowerCase().contains(key)).toList();
          Future<String> addTo(NoteEntry chosen) async {
            // As the note is now: it may have changed while she waited for the answer.
            final n = NotesKnowledgeService.instance.notes.where((x) => x.id == chosen.id).firstOrNull;
            if (n == null) return 'I could not find that note any more. Nothing changed.';
            await NotesKnowledgeService.instance.updateNote(n.id, content: n.content.trim().isEmpty ? item : '${n.content.trim()}\n$item');
            return shortPersonalAck ? 'Note updated.' : 'Added "$item" to "${n.title}".';
          }
          if (matches.length > 1) {
            final exact = matches.where((n) => n.title.toLowerCase() == key).toList();
            if (exact.length != 1) return shortPersonalAck ? 'I could not choose a note. More than one matches. Ask separately to choose. Nothing changed.' : await () {
              final notes = [...exact.isNotEmpty ? exact : matches]..sort((a, b) => a.id.compareTo(b.id)); // always numbered the same
              final labels = HaleyNameMatch.unique([for (final n in notes) n.title]);
              return HaleyNameMatch.instance.choose('note', name, labels, (pick) => addTo(notes[labels.indexOf(pick)]));
            }();
            matches..clear()..add(exact.first);
          }
          if (matches.isEmpty) {
            await NotesKnowledgeService.instance.addNote(title: name, content: item);
            return shortPersonalAck ? 'Note started.' : 'I had no note called "$name", so I started one with "$item" in it.';
          }
          return addTo(matches.first);
        }
        if (RegExp(r"^(?:no,?\s+)?(?:don'?t|do not)\s+(?:save|keep)\s+(?:that|this|the)\s+note\b|^(?:delete|scrap|undo|remove)\s+(?:that|this|the last)\s+note\b", caseSensitive: false).hasMatch(said.trim())) {
          if (!allowNoteUndo) {
            return 'Ask to take back a voice note on its own. Nothing changed.';
          }
          _voiceNoteUndo = oldUndo;
          return _undoVoiceNote();
        }
        if (!allowPrivateListRead) return 'I cannot show private note details in this route. Ask separately while unlocked.';
        final byDate = NotesKnowledgeService.instance.notes.toList()..sort((a, b) => b.updatedAt.compareTo(a.updatedAt));
        if (RegExp(r"\b(?:last|latest|newest|most recent)\s+note\b", caseSensitive: false).hasMatch(said)) {
          if (byDate.isEmpty) return 'You have no notes yet.';
          final n = byDate.first;
          if (RegExp(r"^(?:please |can you |could you )*(?:delete|erase|remove|scrap|get rid of|throw away)\b", caseSensitive: false).hasMatch(said.trim())) {
            if (!allowNoteUndo) return 'Ask me to delete a note on its own. Nothing changed.';
            await NotesKnowledgeService.instance.deleteNote(n.id);
            return 'Deleted your last note, "${n.title}"${n.content.isEmpty ? '' : ': ${n.content}'}. Say undo to bring it back.';
          }
          return 'Your last note, "${n.title}": ${n.content.isEmpty ? 'it is empty' : n.content}';
        }
        if (RegExp(r"\b(?:notes?\s+(?:from|for)\s+today|today'?s\s+notes?)\b", caseSensitive: false).hasMatch(said)) {
          final now = DateTime.now();
          final today = byDate.where((n) => n.updatedAt.year == now.year && n.updatedAt.month == now.month && n.updatedAt.day == now.day).toList();
          if (today.isEmpty) return 'You have no notes from today.';
          return 'You have ${today.length} note${today.length == 1 ? '' : 's'} from today: ${today.take(5).map((n) => n.content.isEmpty ? n.title : n.content).join('. Next: ')}';
        }
        // The newest note, changed by voice: kept back, corrected, or read out.
        final newest = byDate.isEmpty ? null : byDate.first;
        final fix = RegExp(r"^(?:please\s+)?(?:correct|change|fix|edit|update)\s+(?:the|that|my last|my)\s+note\s+(?:to say|so it says)\s+(.+?)\s+instead of\s+(.+?)[.!?]*$", caseSensitive: false).firstMatch(said.trim());
        if (fix != null) {
          if (newest == null) return 'You have no notes yet.';
          final to = fix[1]!.trim();
          var from = fix[2]!.trim();
          // Prefer "2 PM" over a lone "2" when the replacement says "3 PM".
          final unit = RegExp(r'^\d+(?::\d{2})?\s+([ap]\.?m\.?)$', caseSensitive: false).firstMatch(to)?.group(1);
          if (unit != null && RegExp(r'^\d+(?::\d{2})?$').hasMatch(from)) {
            final expanded = '$from $unit';
            if (_notePhrase(newest.content, expanded).isNotEmpty) from = expanded;
          }
          final hits = _notePhrase(newest.content, from);
          if (hits.length != 1) {
            return hits.isEmpty
                ? 'Your last note does not say "$from". Nothing changed.'
                : 'Your last note says "$from" ${hits.length} times, so I left it as it is. Nothing changed.';
          }
          final match = hits.single;
          await NotesKnowledgeService.instance.updateNote(newest.id,
              content: newest.content.replaceRange(match.start, match.end, to));
          return 'Changed "$from" to "$to" in "${newest.title}".';
        }
        if (RegExp(r"^(?:please\s+)?(?:read|say)\s+(?:me\s+)?(?:the|that|my last)\s+note\b", caseSensitive: false).hasMatch(said.trim())) {
          if (newest == null) return 'You have no notes yet.';
          return newest.content.isEmpty ? '"${newest.title}" is empty.' : newest.content;
        }
        final aboutNote = RegExp(r"\bnotes?\s+(?:about|on|regarding|mentioning|for)\s+(?:the\s+|my\s+)?(.+?)[?.!]*$", caseSensitive: false).firstMatch(said.trim());
        if (aboutNote != null) return NotesKnowledgeService.instance.searchNotesSpoken(aboutNote[1]!.trim());
        // "Read my notes" lists them; anything else searches for the words after the request.
        final about = said
            .replaceFirst(RegExp(r"^.*?\b(?:search my notes|in my notes|what did i note|my notes|notes)\b\s*(?:for|about|on|say about)?\s*", caseSensitive: false), '')
            .replaceAll(RegExp(r'[?.!]+$'), '')
            .trim();
        if (about.isEmpty) {
          final all = NotesKnowledgeService.instance.notes.toList()..sort((a, b) => b.updatedAt.compareTo(a.updatedAt));
          if (all.isEmpty) return 'You have no notes yet.';
          final shown = all.take(5).map((n) => n.content).join('. Next: ');
          return 'You have ${all.length} note${all.length == 1 ? '' : 's'}. ${all.length > 5 ? 'The newest five: ' : ''}$shown';
        }
        // Nothing was taken off the front: the words are a request this route does not know,
        // not a search.
        if (about.toLowerCase() == said.replaceAll(RegExp(r'[?.!]+$'), '').trim().toLowerCase()) {
          return 'I am not sure what to do with your notes there. Say "read my notes", "the note about" and a word in it, or "add" something "to" a note.';
        }
        return NotesKnowledgeService.instance.searchNotesSpoken(about);
      case JarvisIntentType.calendar:
        return RegExp(r'\b(?:remind|reminder|add|create|cancel|delete|move|reschedule)\b|\bschedule (?:a|an|me)\b').hasMatch(lower)
            ? HaleyCalendar.unclear
            : await day(said);
      default:
        return null;
    }
  }
}

/// The words to save when the owner asks for a note in any of the usual ways ("take a note
/// that...", "add a note: ...", "make a note of...", "note down...", "note that..."), '' when
/// they gave none, or null when this is not a request to save a note.
String? noteToAdd(String said) {
  // "This is a note for Claude: ..." went to the list of notes (owner's phone, Dec 14).
  final to = RegExp(
          r"^(?:please\s+)?(?:(?:this|here)(?:\s+is|.s)\s+(?:a\s+)?|(?:take|make|leave|write|save|add)\s+(?:a\s+)?|a\s+)?(?:new\s+)?(?:note|message to keep)\s+(for|to)\s+(?!self\b|the\b|a\b|say\b|that\b)((?:my\s+)?[\p{L}][\p{L}'\u2019-]*)\s*[:,.]?\s+(?!about\b)(\S.*)$",
          caseSensitive: false, unicode: true)
      .firstMatch(said.trim());
  // "A note to buy milk" is for nobody: after "to" it has to be a name or "my ...".
  if (to != null && to[3]!.split(RegExp(r'\s+')).length >= 3 && (to[1]!.toLowerCase() == 'for' || RegExp(r'^(?:my |\p{Lu})', unicode: true).hasMatch(to[2]!))) return 'For ${to[2]}: ${to[3]!.replaceAll(RegExp(r'[.]+$'), '').trim()}';
  final m = RegExp(
    r"^(?:please\s+)?(?:(?:take|add|make|write|save|create|jot)\s+(?:down\s+)?(?:a|another|me a)\s+(?:new\s+)?note|note\s+down|jot\s+down|write\s+(?:this|that|it)\s+down(?=\s*[:,])|note(?=\s+(?:that|to self)\b|\s*:))"
    r"(?:\s+(?:that|of|saying|to say|to self))?\s*[:,]?\s*(.*)$",
    caseSensitive: false,
  ).firstMatch(said.trim());
  return m?.group(1)?.replaceAll(RegExp(r'[.]+$'), '').trim();
}
