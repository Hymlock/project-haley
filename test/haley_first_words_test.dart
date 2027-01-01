import 'dart:io';
import 'package:flutter_test/flutter_test.dart';

// First words sooner and never a silent wait (RedMagic, Dec 31: 97 s cold, 15.5 s warm).
void main() {
  final dir = 'android/app/src/main/java/com/local/haley/agent/';
  String read(String f) => File('$dir$f').readAsStringSync();
  test('the first stretch leaves two cores free while her own process is busy', () {
    final engine = read('HaleyEngine.java');
    expect(engine, contains('return Math.max(2, Math.min(threads, cores - 2));'));
    final chat = read('LocalChat.java');
    expect(chat, contains('else if (compact == null && inFull && !opportunistic) threads = HaleyEngine.beforeSpeaking(context, threads);'));
    expect(chat, contains('} finally { speaking = false; inFull = false; }'));
  });
  test('the first stretch is long enough that saying it covers writing the next', () {
    final long = read('HaleyLongAnswer.java');
    final m = RegExp(r'FIRST = (\d+), LEAST_NEXT = (\d+)').firstMatch(long)!;
    final first = int.parse(m.group(1)!), next = int.parse(m.group(2)!);
    // Measured on the RedMagic, Dec 31: 40 tokens gave a 59-character first part (about 3 s said)
    // while the next stretch took 16 s to write; 72 tokens left no gap. Never shorter than 72, nor
    // than the shortest next stretch.
    expect(first, greaterThanOrEqualTo(72), reason: 'no silence after the first part (15 s at 40 tokens)');
    expect(first, greaterThanOrEqualTo(next));
    expect(long, contains('Math.max(LEAST_NEXT, Math.min(NEXT, expected))'));
  });
  test('a ready line after three silent seconds, and its end changes nothing while she answers', () {
    final card = read('HaleyAssistantSessionService.java');
    expect(card, contains('READY_LINE_MS = 3000'));
    expect(card, contains('if (session != generation || answering != job || telling || job.wasStopped()) return;'));
    expect(card, contains('if (readySpeech != null && readySpeech.equals(value)) {'));
    final at = card.indexOf('if (readySpeech != null && readySpeech.equals(value)) {');
    expect(card.substring(at, at + 300), contains('if (answering != null || "speechCancelled".equals(kind)) return;'));
  });
  test('no words at all after 45 s: she stops and says so plainly', () {
    final card = read('HaleyAssistantSessionService.java');
    expect(card, contains('NO_WORDS_MS = 45_000'));
    final at = card.indexOf('panelLog("no words in time: stopped");');
    expect(at, greaterThan(0));
    final around = card.substring(at - 200, at + 200);
    expect(around, contains('telling || job.wasStopped()) return;'));
    expect(around, contains('job.replaced = true;'));
    expect(around, contains('say(job, session, said, NO_WORDS);'));
  });
  test('the 45 s limit covers only a chat answer with no words, and a load gets longer', () {
    final card = read('HaleyAssistantSessionService.java');
    expect('say(job, session, said, NO_WORDS);'.allMatches(card).length, 1, reason: 'one place only');
    final limit = card.indexOf('final long noWordsMs');
    final answerStart = card.lastIndexOf('panelLog("answer start front="', limit);
    expect(answerStart, greaterThan(0), reason: 'counted from the chat answer start, after her screen and memory');
    expect(limit - answerStart, lessThan(1200));
    expect(card, contains('(LocalChat.chatResident ? NO_WORDS_MS : NO_WORDS_LOADING_MS) + 20_000'));
    expect(card, contains('if (!HaleyLongAnswer.shortOnes(app)) main.postDelayed(() -> {'), reason: 'never a short answer said whole at its end');
    expect(card, contains('|| job.wasStopped()) break;'), reason: 'a stopped answer is not tried again');
    expect(card, contains('if (answering != null || "speechCancelled".equals(kind)) return;'));
    expect(card, contains('NO_WORDS_LOADING_MS = 120_000'));
  });
}
