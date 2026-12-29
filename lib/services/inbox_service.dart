import 'dart:async';

import 'haley_chat_reply.dart';
import 'haley_message_route.dart';
import 'package:flutter/services.dart';


/// A single SMS message from the device inbox.
class SmsMessage {
  final String id;
  final String sender;
  final String body;
  final DateTime date;
  final bool isRead;

  const SmsMessage({
    required this.id,
    required this.sender,
    required this.body,
    required this.date,
    this.isRead = false,
  });

  factory SmsMessage.fromMap(Map<dynamic, dynamic> map) {
    final rawDate = map['date'] ?? map['timestamp'];
    DateTime parsedDate;
    if (rawDate is int) {
      parsedDate = DateTime.fromMillisecondsSinceEpoch(rawDate);
    } else if (rawDate is num) {
      parsedDate = DateTime.fromMillisecondsSinceEpoch(rawDate.toInt());
    } else {
      parsedDate = DateTime.now();
    }

    return SmsMessage(
      id: map['id']?.toString() ?? '',
      sender: map['sender']?.toString() ?? (map['title']?.toString() ?? 'Unknown'),
      body: map['body']?.toString() ?? (map['text']?.toString() ?? ''),
      date: parsedDate,
      isRead: map['isRead'] == true,
    );
  }
}

/// A captured email message or email notification from Gmail/Outlook/etc.
class EmailMessage {
  final String id;
  final String package;
  final String senderOrTitle;
  final String bodyOrSnippet;
  final String subText;
  final DateTime timestamp;

  const EmailMessage({
    required this.id,
    required this.package,
    required this.senderOrTitle,
    required this.bodyOrSnippet,
    this.subText = '',
    required this.timestamp,
  });

  factory EmailMessage.fromMap(Map<dynamic, dynamic> map) {
    final rawTime = map['timestamp'];
    DateTime parsedTime;
    if (rawTime is int) {
      parsedTime = DateTime.fromMillisecondsSinceEpoch(rawTime);
    } else if (rawTime is num) {
      parsedTime = DateTime.fromMillisecondsSinceEpoch(rawTime.toInt());
    } else {
      parsedTime = DateTime.now();
    }

    return EmailMessage(
      id: map['id']?.toString() ?? '',
      package: map['package']?.toString() ?? '',
      senderOrTitle: map['title']?.toString() ?? 'Email',
      bodyOrSnippet: map['text']?.toString() ?? '',
      subText: map['subText']?.toString() ?? '',
      timestamp: parsedTime,
    );
  }
}

/// What was read for the owner: the words to say, and which message "that" is once they are said. Whoever
/// says them publishes [last] (HaleyHomeReads.say), so a read that came too late changes nothing.
class ReadOut {
  const ReadOut(this.spoken, {this.fromPhone = false, this.last = const []});
  final String spoken;

  /// Only the phone's own texts, which need no notification access.
  final bool fromPhone;
  final List<ReadMessage> last;
}

/// The owner's texts and email notifications, read out the same way on her own screen and on the wake
/// card. Nothing read here goes to a model.
class InboxService {
  InboxService._();
  static final InboxService instance = InboxService._();

  static const MethodChannel _channel = MethodChannel('com.privateagent/accessibility');
  static const MethodChannel _inbox = MethodChannel('haley/headless_inbox');

  /// [status] is ready, locked, needs_access or unavailable: a failure is never an empty inbox.
  Future<({String status, bool phone, List<Map<Object?, Object?>> rows})> _read(String method, int limit) async {
    try {
      final r = await _inbox.invokeMapMethod<String, Object?>(method, {'limit': limit});
      final rows = r?['rows'];
      if (r?['status'] == 'ready' && rows is List) {
        return (status: 'ready', phone: r?['source'] == 'inbox', rows: [for (final row in rows.take(limit)) if (row is Map) row]);
      }
      final status = r?['status'];
      return (status: status is String && status != 'ready' ? status : 'unavailable', phone: false, rows: const <Map<Object?, Object?>>[]);
    } on Object {
      return (status: 'unavailable', phone: false, rows: const <Map<Object?, Object?>>[]);
    }
  }

  static String _why(String status, String kind) => switch (status) {
        'locked' => 'Unlock your phone to check your ${kind}s.',
        'needs_access' => kind == 'message'
            ? 'I need to be allowed to read your texts for that. Turn on SMS or notification access for Haley in Permissions.'
            : 'Turn on Notification access for Haley in Permissions to check email notifications.',
        _ => 'I can’t read your ${kind}s right now. Check that Notification access is on for Haley in Permissions.',
      };

  static String _short(String text, [int most = 90]) {
    final t = text.replaceAll(RegExp(r'\s+'), ' ').trim();
    return t.length > most ? '${t.substring(0, most)}...' : t;
  }

  /// Recent texts read out, and chat-app messages
  /// (WhatsApp, Messenger, Discord ...) when the owner turned on "Chat apps". With
  /// [app] named ("read my Discord messages") only that app's.
  Future<ReadOut> messages({int limit = 5, String? app}) async {
    unawaited(HaleyChatReply.instance.learnNames());
    final chats = await HaleyChatReply.instance.recent(limit: limit, app: app);
    if (app != null && app != 'Messages') {
      if (chats.status != 'OK') return ReadOut(HaleyChatReply.why(chats.status));
      return _chats(chats.chats, app: app);
    }
    final read = await _read('recentMessages', limit);
    final hasChats = chats.status == 'OK' && chats.chats.isNotEmpty;
    if (read.rows.isEmpty) {
      if (hasChats) return _chats(chats.chats);
      if (read.status != 'ready') return ReadOut(_why(read.status, 'message'));
      return read.phone ? const ReadOut('You have no text messages.', fromPhone: true) : const ReadOut('I haven’t seen any recent message notifications.');
    }
    final messages = [for (final row in read.rows) SmsMessage.fromMap(row)];
    if (limit == 1) {
      final m = messages.first;
      return ReadOut('Your last text is from ${m.sender}: "${_short(m.body, 300)}"',
          fromPhone: read.phone, last: [(from: m.sender, words: m.body, chat: null)]);
    }

    final buffer = StringBuffer();
    buffer.writeln(messages.length == 1 ? 'You have one recent text message.' : 'You have ${messages.length} recent text messages.');
    for (int i = 0; i < messages.take(3).length; i++) {
      final m = messages[i];
      buffer.writeln('${i + 1}: From ${m.sender}: "${_short(m.body)}"');
    }
    // "Reply to that" answers the last one read out.
    final text = messages.take(3).last;
    final more = hasChats ? _chats(chats.chats) : null;
    if (more != null) buffer.writeln(more.spoken);
    return ReadOut(buffer.toString().trim(), fromPhone: read.phone && more == null,
        last: [(from: text.sender, words: text.body, chat: null), ...?more?.last]);
  }

  /// Chat-app messages read out, newest first; the newest becomes "reply to that".
  static ReadOut _chats(List<ChatMessage> chats, {String? app}) {
    if (chats.isEmpty) return ReadOut(app == null ? 'No chat messages in your notifications.' : 'No $app messages in your notifications.');
    final shown = chats.take(3).toList();
    final b = StringBuffer(chats.length == 1 ? 'One chat message.' : '${chats.length} chat messages.');
    for (final c in shown) {
      final preview = c.text.length > 90 ? '${c.text.substring(0, 90)}...' : c.text;
      b.write(' ${c.app}, from ${c.who}: "$preview"');
    }
    if (shown.first.canReply) b.write(' Say "reply saying" and your words to answer ${shown.first.who}.');
    return ReadOut(b.toString(), last: [(from: shown.first.who, words: shown.first.text, chat: shown.first)]);
  }

  /// The newest email notifications read out. No model ranks them: their text stays on the phone.
  Future<ReadOut> emails({int limit = 5}) async {
    final read = await _read('recent', limit);
    if (read.status != 'ready') return ReadOut(_why(read.status, 'email'));
    if (read.rows.isEmpty) return const ReadOut('I haven’t seen any recent email notifications. I can’t check the mailbox itself from here.');
    final emails = [for (final row in read.rows) EmailMessage.fromMap(row)];
    final b = StringBuffer(limit == 1 ? 'Your latest email notification.'
        : emails.length == 1 ? 'I’ve seen one recent email notification.' : 'I’ve seen ${emails.length} recent email notifications.');
    for (final m in emails.take(3)) {
      final body = _short(m.bodyOrSnippet);
      b.write(' From ${_short(m.senderOrTitle)}${body.isEmpty ? '.' : ': "$body"'}');
    }
    return ReadOut(b.toString());
  }

  /// False once the phone is locked: what was read before that is not given any more.
  Future<bool> unlocked() async {
    try {
      return await _inbox.invokeMethod<Object?>('unlocked') != false;
    } on MissingPluginException {
      return true; // no phone behind it, so nothing of the owner's was read
    } on Object {
      return false;
    }
  }

  /// Checks if Notification Listener Service is authorized.
  Future<bool> isNotificationListenerEnabled() async {
    try {
      final enabled = await _channel.invokeMethod<bool>('isNotificationListenerEnabled');
      return enabled ?? false;
    } catch (_) {
      return false;
    }
  }

  /// Opens the system Notification Listener Access page.
  Future<void> openNotificationListenerSettings() async {
    try {
      await _channel.invokeMethod<void>('openNotificationListenerSettings');
    } catch (_) {}
  }

  /// Opens overlay settings.
  Future<void> openOverlaySettings() async {
    try {
      await _channel.invokeMethod<void>('openOverlaySettings');
    } catch (_) {}
  }

  /// Opens battery optimization settings.
  Future<void> openBatteryOptimizationSettings() async {
    try {
      await _channel.invokeMethod<void>('openBatteryOptimizationSettings');
    } catch (_) {}
  }
}
