import 'dart:async';

import 'haley_ask.dart';
import 'haley_headless_turn.dart';
import 'haley_questions.dart';
import 'haley_undo.dart';
import 'jarvis_memory_gate.dart' show JarvisTurnOrigin;
import 'jarvis_service.dart';
import 'screen_automation_service.dart';
import 'settings_service.dart';
import 'task_executor.dart';
import 'telegram_service.dart';

/// What the paired Telegram chat may ask, the same with her screen open and closed. [card]: in the
/// wake card's engine, which answers while there is no screen of hers.
void wireTelegram({bool card = false}) {
  final telegram = TelegramService.instance, executor = TaskExecutor.instance, settings = SettingsService.instance;

  telegram.onCommand = (chatId, text) async {
    final lower = text.toLowerCase();
    if (lower == '/status') {
      final running = executor.isBusy
          ? 'Running "${executor.currentGoal}" (step ${executor.step})'
          : 'Idle';
      final serviceOn =
          await ScreenAutomationService.instance.isServiceEnabled();
      await telegram.sendMessage(chatId,
          '📱 $running\nAccessibility service: ${serviceOn ? 'ON ✅' : 'OFF ❌'}');
      return;
    }
    if (lower == '/screenshot') {
      final shot =
          await ScreenAutomationService.instance.takeScreenshotBase64();
      if (shot == null) {
        await telegram.sendMessage(chatId, '⚠️ Screenshot failed.');
      } else if (telegram.mayReport(chatId)) {
        await telegram.sendScreenshot(chatId, shot);
      }
      return;
    }
    if (lower == '/cancel' || lower == '/stop') {
      if (executor.isBusy) {
        executor.cancel();
        await telegram.sendMessage(chatId, '⏹️ Cancelling current task…');
      } else {
        await telegram.sendMessage(chatId, 'Nothing is running.');
      }
      return;
    }
    if (executor.isBusy) {
      await telegram.sendMessage(
          chatId, '⏳ Busy with another task. Send /cancel to stop it.');
      return;
    }
    if (!await telegram.unlocked()) {
      // The same few things as by voice on the lock screen: media, volume, Wi-Fi and Bluetooth.
      final done = await HaleyAsk(text, surface: AskSurface.telegram, source: AskSource.ownerRemote)
          .take(() => HaleyUndo.asOne(() => HaleyHeadlessTurn().lockedControls(text)));
      if (done != null) {
        await telegram.sendMessage(chatId, '${done['spoken'] ?? 'Done.'}');
        return;
      }
      await telegram.sendMessage(chatId, 'Not started: your phone is locked. Unlock it and send that again.');
      return;
    }
    if (card) {
      // The same planner, its result told to the chat. A question waiting on the phone stays the owner's.
      if (HaleyQuestions.instance.current != null || HaleyQuestions.choices.isNotEmpty) {
        await telegram.sendMessage(chatId, 'Not started: Haley is waiting for an answer on the phone.');
        return;
      }
      await telegram.sendMessage(chatId, '🚀 Starting task: $text');
      unawaited(HaleyAsk(text, surface: AskSurface.telegram, source: AskSource.ownerRemote)
          .take(() => executor.executeTask(text, telegramChatId: chatId, quiet: true)));
      return;
    }
    // One path (step G): Telegram goes through the one request at the planner stage,
    // named remote. It can never answer a waiting yes or no, and Telegram keeps its
    // pairing and its own gate in TelegramService; telegramChatId keeps the report back.
    // Truthful acknowledgement (audit, finding 7): "Starting" is said only
    // when the request was accepted; a refusal is reported, never a false start.
    var refused = false;
    final started = JarvisService.instance.processCommand(text,
        surface: AskSurface.telegram,
        source: AskSource.ownerRemote,
        origin: JarvisTurnOrigin.external,
        stage: AskStage.planner,
        telegramChatId: chatId, onRefused: (reason) {
      refused = true;
      unawaited(telegram.sendMessage(chatId, 'Not started: $reason'));
    });
    if (!refused) await telegram.sendMessage(chatId, '🚀 Starting task: $text');
    unawaited(started);
  };

  // Push the final result (and the screen, where the owner wants it) back to the originating chat.
  executor.onTaskFinished = (chatId, entry) async {
    // Unpaired, paired anew or given another bot while it worked: nothing more goes to that chat.
    if (!telegram.mayReport(chatId)) return;
    await telegram.sendMessage(chatId, telegram.formatTaskResult(entry));
    if (settings.telegramScreenAfter == false || !telegram.mayReport(chatId)) return;
    final shot = await ScreenAutomationService.instance.takeScreenshotBase64();
    if (shot != null && telegram.mayReport(chatId)) {
      await telegram.sendScreenshot(chatId, shot,
          caption: 'Final screen state');
    }
  };

  telegram.watch();
}
