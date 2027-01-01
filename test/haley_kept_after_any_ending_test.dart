import 'dart:io';
import 'package:flutter_test/flutter_test.dart';

// However a call ends, Haley knows whether the engine still holds her chat model, so it rests and
// is let go like any other. A stopped call once left 6.4 GB unknown until the phone's guard killed it
// (RedMagic, Dec 31 1:17 PM).
void main() {
  final dir = 'android/app/src/main/java/com/local/haley/agent/';
  final chat = File('${dir}LocalChat.java').readAsStringSync();
  final host = File('${dir}HaleyModelHost.java').readAsStringSync();
  final card = File('${dir}HaleyAssistantSessionService.java').readAsStringSync();
  final engine = File('android/native-chat/chat.cpp').readAsStringSync();

  test('the engine says whether it still holds the model', () {
    expect(engine, contains('Java_com_local_haley_agent_LocalChat_chatHeldNative'));
    expect(engine, contains('plannerCache.lease == lease && plannerCache.model'));
  });
  test('a stopped answer (the owner\'s stop): the engine returns "Stopped" and the model stays known', () {
    expect(engine, contains('return reply(e, "Stopped", false);'));
    expect(chat, contains('chatResident = keptSince(since, ok || held());'));
    expect(chat, contains('if (chatResident) keepChatModelFor(CHAT_IDLE_MS);'));
  });
  test('a failed answer: the same path, and a failed short reply lets the model go at once', () {
    expect(chat, contains('if (!ok || !inHost && !onScreen()) { releaseChatModel(); return; }'));
  });
  test('a timed-out answer: the engine\'s own deadline also ends in that path', () {
    expect(engine, contains('if (job.expired() && !partial) return reply(e, "Stopped", false);'));
  });
  test('the no-words limit stops the job like the owner does, so it ends the same way', () {
    final at = card.indexOf('panelLog("no words in time: stopped");');
    expect(card.substring(at, at + 200), contains('job.stop();'));
  });
  test('after every call the rest is set, by what the engine holds', () {
    final fin = host.indexOf('running.remove(token);');
    expect(host.substring(fin, fin + 600), contains('LocalChat.afterHostCall();'));
    expect(chat, contains('if (inHost) restPages(); // whatever the call'));
    expect(chat, contains('if (freed <= 0) return; // nothing loaded'));
  });
  test('a stop seen in Java after a failed larger window keeps the flag true too, and the name stays', () {
    expect(chat, contains('chatResident = keptSince(since, held());'));
    expect(chat, contains('if (!ok && (model == null || !held())) {'));
  });
  test('no read-back before a call that frees or replaces the chat model', () {
    expect(host, contains('boolean replaces = "writing".equals(op) || "answer".equals(op) && in.getString("selected") != null;'));
  });
}
