import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:private_agent/services/settings_service.dart';
import 'package:private_agent/services/telegram_service.dart';
import 'package:shared_preferences/shared_preferences.dart';

/// Who may send Haley requests over Telegram (W1.7). Nothing here leaves the PC.
void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  final s = SettingsService.instance;
  // Made inside a test: it opens its web client when made.
  late TelegramService t;
  late List<String> sent, asked;

  Future<void> start([Map<String, Object> saved = const {}]) async {
    SharedPreferences.setMockInitialValues({'haley_online_allowed': true, 'telegram_token': 'fixture', ...saved});
    await s.init();
    await s.refresh();
    t = TelegramService.instance;
    sent = [];
    asked = [];
    t
      ..endPairing()
      ..onCommand = ((chat, text) => asked.add('$chat $text'))
      ..clientForTest = MockClient((r) async {
        final b = jsonDecode(r.body) as Map;
        sent.add('${b['chat_id']} ${b['text']}');
        return http.Response('{}', 200);
      });
  }

  Future<void> says(int chat, String text, {String type = 'private'}) =>
      t.handleUpdate({'update_id': 1, 'message': {'chat': {'id': chat, 'type': type}, 'text': text}});

  test('the first chat to write is nobody, and gets no answer', () async {
    await start();
    await says(7, '/start');
    await says(7, 'open the gallery');
    expect(s.telegramOwnerChatId, isEmpty);
    expect(asked, isEmpty);
    expect(sent, isEmpty);
  });

  test('the code on the phone pairs one private chat, once', () async {
    await start();
    final code = t.startPairing();
    await says(9, code, type: 'group');
    expect(s.telegramOwnerChatId, isEmpty);
    await says(7, '/start $code');
    expect((s.telegramOwnerChatId, s.telegramOwnerChecked, t.pairingCode), ('7', true, null));
    await says(8, code);
    expect(s.telegramOwnerChatId, '7');
    await says(7, 'open the gallery');
    await says(8, 'open the gallery');
    expect(asked, ['7 open the gallery']);
  });

  test('work asked for before unpairing, pairing anew or another bot is not reported to that chat', () async {
    await start();
    expect(t.mayReport('7'), isFalse, reason: 'it asked for nothing');
    await says(7, t.startPairing());
    await says(7, 'open the gallery');
    expect(t.mayReport('7'), isTrue);
    await s.setTelegramOwnerChatId('');
    expect(t.mayReport('7'), isFalse);
    await says(7, t.startPairing());
    expect(t.mayReport('7'), isFalse, reason: 'the same chat, but the work was asked for under the old pairing');
    await says(7, 'open the gallery');
    expect(t.mayReport('7'), isTrue);
  });

  test('a message still being taken in when Telegram is turned off does nothing', () async {
    await start({'telegram_owner_chat': '7', 'telegram_owner_checked': '7'});
    var on = true;
    final taking = t.handleUpdate({'update_id': 3, 'message': {'chat': {'id': 7, 'type': 'private'}, 'text': 'open the gallery'}}, live: () => on);
    on = false;
    await taking;
    expect(asked, isEmpty);
  });

  test('guessing ends the code, and so does time', () async {
    await start();
    final code = t.startPairing();
    for (var i = 0; i < 5; i++) {
      await says(8, 'guess $i');
    }
    await says(7, code);
    expect(s.telegramOwnerChatId, isEmpty);
    final late = t.startPairing(good: Duration.zero);
    await says(7, late);
    expect(s.telegramOwnerChatId, isEmpty);
  });

  test('listed chats and a chat paired before codes keep working; the old one waits for the owner to confirm it', () async {
    await start({'telegram_owner_chat': '5'});
    await says(5, 'one');
    expect(s.telegramOwnerChecked, isFalse);
    expect(s.telegramScreenAfter, isNull, reason: 'it goes on getting the picture');
    await start({'telegram_owner_chat': '5', 'telegram_allowed_chats': ['6']});
    await says(6, 'two');
    await says(5, 'not listed, as before');
    expect(asked, ['6 two']);
    await s.setTelegramOwnerChecked();
    await says(5, 'three');
    expect(asked, ['6 two', '5 three']);
  });
}
