import 'haley_calendar.dart';
import 'haley_card_modes.dart';
import 'haley_experience.dart';
import 'haley_routine_words.dart';
import 'jarvis_tools_service.dart';
import 'todo_service.dart';
import 'settings_service.dart';

enum RoutineType { morning, evening }

/// Morning and evening autonomous routine engine.
class RoutineAutomationService {
  RoutineAutomationService._();
  static final RoutineAutomationService instance =
      RoutineAutomationService._();

  static final _startsMorning = RegExp(
      r'^(?:(?:hey )?haley[ ,]+|please )*(?:(?:start|run|begin|activate) (?:my |the )?morning routine|start my morning)(?: please)?[.!?]*$',
      caseSensitive: false);
  static bool startsMorningRoutine(String words) =>
      _startsMorning.hasMatch(words.trim().replaceAll(RegExp(r'\s+'), ' '));
  static const unlockMorning = 'Unlock your phone to hear your morning briefing.';
  static const unlockEvening = 'Unlock your phone to start the evening routine.';

  static bool startsEveningRoutine(String words) => HaleyRoutineWords.startsEvening(words);

  static String eveningInfo(String words) => HaleyRoutineWords.eveningGreeting(words)
      ? 'Good night. Rest well.'
      : 'The evening routine lowers media volume and brightness and turns off the flashlight. '
        'Say "start my evening routine" when you want those changes.';

  /// A briefing reads the phone. Only an explicitly started routine changes it.
  Future<String> executeMorningRoutine({
    String? userCity, bool adjustRoom = false, bool Function()? stillActive,
  }) async {
    bool active() => !HaleyExperience.locked && (stillActive?.call() ?? true);
    if (!active()) return unlockMorning;
    final room = adjustRoom
        ? await HaleyCardModes.room(volume: 0.60, brightness: 0.75, stillActive: active)
        : null;
    if (!active()) return unlockMorning;

    // 2. Telemetry: Date, Battery, Weather
    final dt = JarvisToolsService.instance.getCurrentDateTime();
    final battery = await JarvisToolsService.instance.getBatteryStatus();
    final battLevel = battery['level'] as int;

    String weatherText = '';
    if (active() && SettingsService.instance.onlineAllowed) {
      try {
        weatherText = await JarvisToolsService.instance
            .getWeather(userCity?.isNotEmpty == true ? userCity! : '');
      } catch (_) {}
    }
    if (!active()) return unlockMorning;

    // 3. Today's Calendar & Tasks
    // The owner's own phone calendar (owner, Dec 9: always the calendar set up on the phone).
    final calBriefing = await HaleyCalendar.instance.answer("what's on my calendar today", askPermission: false);
    if (!active()) return unlockMorning;
    await TodoService.instance.refresh();
    if (!active()) return unlockMorning;
    final todoBriefing = TodoService.instance.getPendingTasksSpoken();

    // 4. Compile articulate morning briefing
    final buffer = StringBuffer('Good morning. Welcome to a brand new day. ');
    buffer.write('It is currently $dt. ');
    if (battLevel >= 0) {
      buffer.write('Your device is at $battLevel% battery. ');
    }
    if (weatherText.isNotEmpty && !weatherText.contains('Unable to retrieve')) {
      buffer.write('Outside conditions: $weatherText. ');
    }
    buffer.write('$calBriefing ');
    buffer.write('$todoBriefing ');
    if (room != null) {
      if (room.changed.isNotEmpty) buffer.write('I set the ${room.changed.join(' and the ')}. ');
      if (room.uncertain.isNotEmpty) buffer.write('I could not confirm the ${room.uncertain.join(' or the ')}. ');
      if (room.refused.isNotEmpty) buffer.write('I could not change the ${room.refused.join(' or the ')}. ');
    }
    buffer.write('What would you like to do first?');

    return buffer.toString();
  }

  /// Runs the soothing Evening / Night Routine.
  Future<String> executeEveningRoutine({bool Function()? stillActive}) async {
    bool active() => !HaleyExperience.locked && (stillActive?.call() ?? true);
    if (!active()) return unlockEvening;
    const stopped = 'The evening routine stopped. No further changes were made.';
    final room = await HaleyCardModes.room(volume: 0.20, brightness: 0.15, stillActive: active);
    if (!active()) return stopped;
    final torch = await JarvisToolsService.instance.setTorch(false);
    if (!active()) return stopped;

    await TodoService.instance.refresh();
    if (!active()) return stopped;
    // The list knows completed tasks, not when each task was completed.
    final completedTodos = TodoService.instance.completedItems.length;

    final buffer = StringBuffer('Good evening. Commencing Night Protocol. ');
    if (room.changed.isNotEmpty) buffer.write('I set the ${room.changed.join(' and the ')}. ');
    if (room.uncertain.isNotEmpty) buffer.write('I could not confirm the ${room.uncertain.join(' or the ')}. ');
    if (room.changed.isEmpty && room.uncertain.isEmpty) {
      buffer.write('I could not change the volume or the brightness from here. ');
    }
    if (!torch) buffer.write('I could not confirm that the flashlight is off. ');
    if (completedTodos > 0) {
      buffer.write('Your list has $completedTodos completed ${completedTodos == 1 ? 'task' : 'tasks'}. ');
    }
    buffer.write('Rest well.');

    return buffer.toString();
  }
}

