import 'dart:async';
import 'dart:convert';
import 'dart:math';

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:http/http.dart' as http;

import '../models/task_history_entry.dart';
import 'haley_file_drop.dart';
import 'settings_service.dart';

/// Remote control through a Telegram bot.
///
/// Long-polls `getUpdates` in the background while enabled. Incoming text
/// messages from authorized chats are executed as agent tasks; status
/// updates and screenshots are sent back to the chat.
///
/// Who may ask: the chats the owner listed, and the one chat paired with a one-time code that Haley
/// shows on the phone. A bot's name can be found by anyone, so writing to it first proves nothing.
class TelegramService extends ChangeNotifier {
  TelegramService._();
  static final TelegramService instance = TelegramService._();

  http.Client _client = http.Client();
  @visibleForTesting
  set clientForTest(http.Client c) => _client = c;

  bool _running = false;

  /// Which loop is the current one: after a restart the old one ends instead of asking beside it.
  int _loop = 0;
  int _consecutiveErrors = 0;

  bool get isRunning => _running;

  /// Invoked for each incoming command text from an authorized chat.
  void Function(String chatId, String text)? onCommand;

  String get _token => SettingsService.instance.telegramToken;
  String get _api => 'https://api.telegram.org/bot$_token';

  // ------------------------------------------------------------------
  // Pairing
  // ------------------------------------------------------------------

  String? _code;
  DateTime _codeUntil = DateTime(0);
  int _wrong = 0;

  /// The code on the phone's screen now; null when none is out, it was used, or it ran out.
  String? get pairingCode => _code != null && DateTime.now().isBefore(_codeUntil) ? _code : null;

  /// A new six-digit code, good once and for ten minutes.
  String startPairing({Duration good = const Duration(minutes: 10)}) {
    _code = '${100000 + Random.secure().nextInt(900000)}';
    _codeUntil = DateTime.now().add(good);
    _wrong = 0;
    notifyListeners();
    return _code!;
  }

  void endPairing() {
    _code = null;
    notifyListeners();
  }

  /// The words of a chat that may not ask anything yet. Only the code pairs it.
  Future<void> _stranger(String chatId, String text, {required bool alone}) async {
    final code = pairingCode;
    if (code == null) return; // not a word to anyone: the owner is not pairing
    final said = text.replaceFirst(RegExp(r'^/start(?:@\w+)?'), '').replaceAll(RegExp(r'[\s-]'), '');
    if (said.isEmpty) {
      await sendMessage(chatId, 'Send me the six-digit code Haley shows on your phone.');
      return;
    }
    if (said != code) {
      // Five guesses in a million, from all chats together, and the code is gone.
      if (++_wrong >= 5) endPairing();
      await sendMessage(chatId, pairingCode == null ? 'That code is no longer good. Get a new one on your phone.' : 'That is not the code on your phone.');
      return;
    }
    if (!alone) {
      await sendMessage(chatId, 'Send me the code in a private chat. In a group, everyone in it could use your phone.');
      return;
    }
    _code = null;
    final settings = SettingsService.instance;
    await settings.setTelegramOwnerChatId(chatId);
    await settings.setTelegramOwnerChecked();
    notifyListeners();
    await sendMessage(chatId, 'This chat is paired with Haley. Send me any task, like "Open YouTube and search for lofi music".\n\n'
        'Commands: /status /screenshot /cancel');
  }

  // ------------------------------------------------------------------
  // Lifecycle
  // ------------------------------------------------------------------

  static const _away = MethodChannel('haley/away');
  Timer? _watch;

  /// Her screen's engine and the card's never ask Telegram side by side: it refuses both. Her
  /// screen's does while there is one, else the card's (HaleyAway.java).
  bool _mine = true;

  /// Keeps listening in step with the switches: Online off and on again, here or from the wake card
  /// (another engine, so the saved switches are read again now and then).
  void watch() {
    if (_watch != null) return;
    SettingsService.instance.addListener(match);
    _away.setMethodCallHandler((call) async {
      if (call.method == 'look') await look();
      if (call.method == 'stopReceiving') await HaleyFileDrop.stop(); // from the notice
    });
    _watch = Timer.periodic(const Duration(seconds: 30), (_) => look());
    unawaited(look());
  }

  @visibleForTesting
  Future<void> look() async {
    final s = SettingsService.instance;
    await s.reread();
    if (s.telegramEnabled && _token.isEmpty) await s.refresh(); // connected on her screen since
    try {
      _mine = await _away.invokeMethod<bool>('mayPoll') ?? true;
    } on MissingPluginException {
      _mine = true; // no phone side here
    } on PlatformException {
      _mine = false;
    }
    match();
  }

  /// Nothing can be tapped behind the lock screen.
  Future<bool> unlocked() async {
    try {
      return await _away.invokeMethod<bool>('unlocked') ?? true;
    } on Object {
      return true;
    }
  }

  @visibleForTesting
  void match() {
    final s = SettingsService.instance;
    final want = _mine && s.telegramEnabled && s.onlineAllowed && _token.isNotEmpty;
    if (want == _running) return;
    want ? unawaited(start()) : stop();
  }

  Future<void> start() async {
    if (_running) return;
    if (_token.isEmpty) return;
    // Telegram is online: nothing is sent or polled while Online features are off (UI audit, Dec 8).
    if (!SettingsService.instance.onlineAllowed || !_mine) return;
    _running = true;
    _consecutiveErrors = 0;
    notifyListeners();
    unawaited(_pollLoop(++_loop));
  }

  void stop() {
    _running = false;
    notifyListeners();
  }

  Future<void> restart() async {
    stop();
    await Future.delayed(const Duration(milliseconds: 500));
    await start();
  }

  Future<void> _pollLoop(int me) async {
    while (_running && me == _loop) {
      if (!SettingsService.instance.onlineAllowed) {
        stop();
        return;
      }
      try {
        final offset = SettingsService.instance.telegramUpdateOffset;
        final uri = Uri.parse(
            '$_api/getUpdates?timeout=25&offset=${offset == 0 ? -1 : offset}');
        final res = await _client
            .get(uri)
            .timeout(const Duration(seconds: 35));
        if (res.statusCode != 200) {
          throw Exception('HTTP ${res.statusCode}');
        }
        if (!_running || me != _loop) return; // asked again by the new loop
        _consecutiveErrors = 0;
        final decoded = jsonDecode(utf8.decode(res.bodyBytes));
        final updates = decoded['result'];
        if (updates is List) {
          for (final update in updates) {
            if (!_running || me != _loop) return;
            await handleUpdate(update, live: () => _running && me == _loop);
          }
        }
      } catch (_) {
        if (!_running) break;
        _consecutiveErrors++;
        final backoff = (_consecutiveErrors.clamp(1, 6)) * 5;
        await Future.delayed(Duration(seconds: backoff));
      }
    }
  }

  @visibleForTesting
  Future<void> handleUpdate(dynamic update, {bool Function()? live}) async {
    if (update is! Map) return;
    final updateId = update['update_id'];
    if (updateId is int) {
      await SettingsService.instance.setTelegramUpdateOffset(updateId + 1);
    }
    if (live != null && !live()) return; // turned off or started anew meanwhile

    final message = update['message'];
    if (message is! Map) return;
    final chat = message['chat'];
    final chatId = chat is Map ? '${chat['id']}' : null;
    final text = message['text'];
    if (chatId == null || text is! String || text.trim().isEmpty) return;

    if (!_may(chatId)) {
      await _stranger(chatId, text.trim(), alone: chat is Map && chat['type'] == 'private');
      return;
    }

    _asked[chatId] = _line;
    onCommand?.call(chatId, text.trim());
  }

  /// A chat from before codes keeps working as it did, and its owner is asked once in Haley.
  bool _may(String chatId) {
    final settings = SettingsService.instance;
    final allowed = settings.telegramAllowedChats;
    return allowed.contains(chatId) || chatId == settings.telegramOwnerChatId && (allowed.isEmpty || settings.telegramOwnerChecked);
  }

  (String, int) get _line => (_token, SettingsService.instance.telegramPairing);
  final Map<String, (String, int)> _asked = {};

  /// Whether what [chatId] asked for may still be reported to it: it may ask now, by the same bot,
  /// and nobody was paired, unpaired or listed since.
  bool mayReport(String chatId) => _may(chatId) && _asked[chatId] == _line;

  // ------------------------------------------------------------------
  // Sending
  // ------------------------------------------------------------------

  Future<bool> sendMessage(String chatId, String text) async {
    if (_token.isEmpty || !SettingsService.instance.onlineAllowed) return false;
    try {
      final res = await _client.post(
        Uri.parse('$_api/sendMessage'),
        headers: {'Content-Type': 'application/json'},
        body: jsonEncode({
          'chat_id': chatId,
          // Telegram hard limit is 4096 chars.
          'text': text.length > 4000 ? '${text.substring(0, 4000)}…' : text,
        }),
      );
      return res.statusCode == 200;
    } catch (_) {
      return false;
    }
  }

  /// Sends a PNG screenshot (base64) as a photo message.
  Future<bool> sendScreenshot(String chatId, String base64Png,
      {String? caption}) async {
    return sendPhoto(chatId, base64Png, caption: caption ?? 'Haley screenshot');
  }

  /// Sends a photo (base64 string or byte array) to Telegram with custom caption.
  Future<bool> sendPhoto(String chatId, dynamic photoData, {String? caption}) async {
    if (_token.isEmpty || !SettingsService.instance.onlineAllowed) return false;
    try {
      final List<int> bytes = photoData is String
          ? base64Decode(photoData)
          : (photoData as List<int>);
      if (bytes.isEmpty) return false;
      final request = http.MultipartRequest(
          'POST', Uri.parse('$_api/sendPhoto'))
        ..fields['chat_id'] = chatId
        ..fields['caption'] = caption ?? '📸 Haley Photo Telemetry'
        ..files.add(http.MultipartFile.fromBytes(
            'photo', bytes,
            filename: 'snapshot.jpg'));
      final streamed = await _client.send(request);
      return streamed.statusCode == 200;
    } catch (_) {
      return false;
    }
  }

  /// Convenience formatter for task-finished push messages.
  String formatTaskResult(TaskHistoryEntry entry) {
    final icon = switch (entry.status) {
      TaskStatus.success => '✅',
      TaskStatus.cancelled => '⏹️',
      TaskStatus.waitingForOwner => '⏸',
      TaskStatus.failed => '❌',
    };
    final duration = entry.duration;
    final seconds = duration == null ? '' : ' in ${duration.inSeconds}s';
    return '$icon ${entry.goal}\n'
        'Status: ${entry.status.label} • ${entry.steps} step(s)$seconds';
  }
}
