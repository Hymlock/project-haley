import '../models/task_history_entry.dart' show TaskStatus;
import 'ai_service.dart';
import 'haley_owner_check.dart';
import 'security_alert_service.dart';
import 'settings_service.dart';
import 'task_executor.dart';

/// A task done step by step in other apps, the same from her screen and from the wake card: what is
/// asked first, how it runs, and what is said at the end.
abstract final class HaleyScreenGoal {
  static const gone = 'The task was cancelled. What would you like me to do instead?';
  static const failed = 'I encountered an obstruction with that task on the screen. Would you like me to try again?';

  /// The owner's "ask before sensitive actions" switch: the question for [goal], and the approval that
  /// can settle it for good (never for money). Null when nothing needs asking. What has its own question
  /// (a text, a delete) never comes this way.
  static Future<({String words, String? always})?> question(String goal) async {
    if (!SettingsService.instance.confirmRiskyActions) return null;
    if (!SecurityAlertService.instance.evaluateActionRisk(goal).requiresConfirmation) return null;
    final money = HaleyOwnerCheck.aboutMoney(goal) || RegExp(r'\b(?:buy|purchase|order|pay|transfer)\b', caseSensitive: false).hasMatch(goal);
    return (words: 'You asked me to check before anything sensitive. Shall I do this: $goal?', always: money ? null : 'tasks.sensitive');
  }

  /// Injected in tests.
  static Future<String> Function(String goal, bool Function() active)? runForTest;
  static bool? canForTest;

  /// Whether the card can do it: her own planner has to be in front to think on this phone, which it is
  /// not while another app is worked, so this takes the online model.
  static bool get can => canForTest ?? AiService.instance.cloudModelAvailable;

  /// From the card, on the app under it. [active]: the card is still open on this request and the phone
  /// unlocked; closing the card or saying stop ends the task before its next step.
  static Future<String> run(String goal, {required bool Function() active}) async {
    if (runForTest != null) return runForTest!(goal, active);
    final does = TaskExecutor.instance;
    if (does.isBusy) return 'I am still working on the last task. Ask again when it is done.';
    if (!await does.screenControlOn()) return 'Turn on Haley Screen Control in Permissions, and I can do that in your apps.';
    final status = await does.executeTask(goal, foregroundTurnActive: active, quiet: true);
    return switch (status) {
      TaskStatus.success => does.ownerPrompt ?? 'Done.',
      TaskStatus.waitingForOwner => does.ownerPrompt ?? 'I need your input to continue.',
      TaskStatus.cancelled => 'I stopped that task.',
      _ => does.ownerPrompt ?? 'I could not finish that in the app. What I had already done there stays.',
    };
  }
}
