// Host checks: voice memory gate -> exact spoken read-back -> confirmed
// encrypted memory (backend contract), and the id-bound speech adapter.
// Synthetic data only. Run: dart run tool/verify_voice_memory_turns.dart
// ignore_for_file: avoid_print
import 'dart:async';
import 'dart:io';

import 'package:private_agent/services/owner_memory.dart';
import 'package:private_agent/services/tracked_speech.dart';
import 'package:private_agent/services/voice_memory_turns.dart';

var _passed = 0;
void check(bool ok, String what) {
  if (!ok) {
    stderr.writeln('FAILED: $what');
    exit(1);
  }
  _passed++;
  print('ok  $what');
}

/// Speech port the test drives: each speak() waits for the test to decide its end.
class ScriptedSpeech implements TrackedSpeechPort {
  ScriptedSpeech({this.provesCompletion = true});
  @override
  final bool provesCompletion;
  final said = <String>[];
  SpeechEnd autoEnd = SpeechEnd.completed; // used unless [hold] is set
  bool hold = false;
  Completer<SpeechResult>? pending;
  int cancels = 0;

  @override
  Future<SpeechResult> speak(String text) {
    said.add(text);
    if (!hold) return Future.value(SpeechResult('id${said.length}', autoEnd));
    final c = Completer<SpeechResult>();
    pending = c;
    return c.future;
  }

  void end(SpeechEnd e) {
    final c = pending;
    pending = null;
    c?.complete(SpeechResult('id${said.length}', e));
  }

  @override
  void cancel() {
    cancels++;
    end(SpeechEnd.cancelled);
  }
}

/// The screen's routing: the gate first, then the unchanged chat path.
class Screen {
  Screen(this.gate);
  final VoiceMemoryTurns gate;
  final chat = <String>[];
  bool chatBusy = false;

  Future<VoiceMemoryTurn> say(String text, {String? capture = 'clean'}) async {
    gate.noteCapture(capture);
    final r = await gate.handleTranscript(text, otherTurnBusy: chatBusy);
    if (r == VoiceMemoryTurn.notMemory) chat.add(text);
    return r;
  }
}

Future<(Screen, ScriptedSpeech)> session(MemoryBackend store, {bool proves = true, int Function()? clock}) async {
  final speech = ScriptedSpeech(provesCompletion: proves);
  final t = VoiceMemoryTurns(await OwnerMemory.openBackend(store, clock: clock), speech)
    ..updateAccess(visible: true, unlocked: true, audioAllowed: true);
  return (Screen(t), speech);
}

Future<void> main() async {
  // ---- Happy path, ordering, replay, chat untouched.
  final store = FakeMemoryBackend();
  var (s, sp) = await session(store);
  var t = s.gate;
  check(await s.say('tell me a joke') == VoiceMemoryTurn.notMemory && s.chat.single == 'tell me a joke' && sp.said.isEmpty,
      'ordinary speech passes to the existing chat path untouched');
  check(await s.say('make a picture of a lighthouse') == VoiceMemoryTurn.notMemory && s.chat.length == 2,
      'generated-image intents also pass through to chat routing');
  check(await s.say('remember my bike lock code word is otter') == VoiceMemoryTurn.readBackArmed
      && sp.said.last.startsWith('Remember that your bike lock code word is otter?') && store.payload == null,
      'teaching speaks one exact read-back and stores nothing yet');
  check(await s.say('yes') == VoiceMemoryTurn.memory && sp.said.last == 'Saved.' && store.version == 1,
      'a clean yes after the completed read-back saves');
  final v = store.version;
  check(await s.say('yes') == VoiceMemoryTurn.notMemory && store.version == v && s.chat.last == 'yes',
      'replayed yes: goes to chat as ordinary speech, no write');

  // Ordering: the owner answers while the read-back is still playing.
  sp.hold = true;
  final teaching = s.say('change my bike lock code word to heron');
  await Future<void>.delayed(Duration.zero);
  final chatDuring = s.chat.length;
  check(await s.say('yes') == VoiceMemoryTurn.ignored && s.chat.length == chatDuring,
      'a yes during read-back playback is dropped, not sent to chat');
  sp.end(SpeechEnd.completed);
  check(await teaching == VoiceMemoryTurn.readBackArmed, 'armed only once that playback completed');
  sp.hold = false;
  check(await s.say('yes') == VoiceMemoryTurn.memory && sp.said.last.startsWith('Changed'), 'then confirmed');

  // ---- Not delivered: failure, timeout, cancel, muted.
  for (final end in [SpeechEnd.failed, SpeechEnd.timedOut, SpeechEnd.cancelled, SpeechEnd.muted]) {
    sp.autoEnd = end;
    final r = await s.say('change my bike lock code word to wren');
    check(!t.armed && r == (end == SpeechEnd.muted ? VoiceMemoryTurn.muted : VoiceMemoryTurn.cancelled),
        'read-back ended ${end.name}: not armed');
    sp.autoEnd = SpeechEnd.completed;
    final before = store.version;
    check(await s.say('yes') == VoiceMemoryTurn.notMemory && store.version == before,
        'after ${end.name} a later yes is ordinary speech, not consent');
  }
  sp.hold = true;
  final barged = s.say('forget my bike lock code word');
  await Future<void>.delayed(Duration.zero);
  t.interrupt(); // barge-in / stop phrase
  check(await barged == VoiceMemoryTurn.cancelled && sp.cancels > 0 && !t.armed, 'barge-in during the read-back: not armed');
  sp.hold = false;
  await s.say('forget my bike lock code word');
  check(t.armed, 'armed');
  t.updateAccess(visible: true, unlocked: false, audioAllowed: true); // screen locked
  t.updateAccess(visible: true, unlocked: true, audioAllowed: true);
  check(!t.armed && await s.say('yes') == VoiceMemoryTurn.notMemory
      && (await (await OwnerMemory.openBackend(store)).query('bike lock code word')) is MemoryFound,
      'lock after delivery: the armed read-back dies, a later yes changes nothing');
  await s.say('forget my bike lock code word');
  t.updateAccess(visible: false, unlocked: true, audioAllowed: true); // app left the foreground / lost focus
  t.updateAccess(visible: true, unlocked: true, audioAllowed: true);
  check(!t.armed, 'lifecycle or focus loss kills it too');

  // ---- Uncertain capture.
  check(await s.say('remember my locker is 9', capture: 'overlap') == VoiceMemoryTurn.refused
      && sp.said.last == VoiceMemoryTurns.unclear && !t.armed, 'a command heard over our own reply can not write');
  check(await s.say('remember my locker is 9', capture: 'truncated') == VoiceMemoryTurn.refused, 'a capture cut at the cap can not write');
  check(await s.say('remember my locker is 9', capture: null) == VoiceMemoryTurn.refused,
      'no capture note (older native) counts as uncertain');
  await s.say('forget my bike lock code word');
  check(t.armed && await s.say('yes', capture: 'overlap') == VoiceMemoryTurn.refused && !t.armed
      && store.payload!.contains('heron'), 'an armed read-back answered by an uncertain capture is a no');
  check(await s.say('what is my bike lock code word', capture: 'overlap') == VoiceMemoryTurn.memory
      && sp.said.last == 'Your bike lock code word is heron.', 'reads still work on any capture');

  // ---- Busy: another (chat) turn in flight.
  s.chatBusy = true;
  check(await s.say('remember my locker is 9') == VoiceMemoryTurn.ignored && !t.armed && !store.payload!.contains('locker'),
      'a memory command while a chat turn is busy is dropped');
  s.chatBusy = false;
  await s.say('forget my bike lock code word');
  s.chatBusy = true;
  check(await s.say('yes') == VoiceMemoryTurn.ignored && !t.armed, 'busy while armed disarms');
  s.chatBusy = false;

  // Another pending turn: anything but a standalone yes is a no, and starts nothing new.
  await s.say('forget my bike lock code word');
  check(await s.say('remember my locker is 9') == VoiceMemoryTurn.memory
      && sp.said.last.contains('left it as it was') && !t.armed && store.payload!.contains('heron') && !store.payload!.contains('"locker"'),
      'a new command while armed counts as a no and does not open a second read-back');
  await s.say('forget my bike lock code word');
  check(await s.say('yes but no') == VoiceMemoryTurn.memory && sp.said.last.contains('left it as it was'),
      'compound yes is a no');
  final chatBefore = s.chat.length;
  await s.say('forget my bike lock code word');
  await s.say('what time is it');
  check(s.chat.length == chatBefore && !t.armed, 'while armed even ordinary speech is the answer (a no), never chat');

  // Timeout: armed, but the owner answers after the 60 s window.
  var now = 1000;
  final slowStore = FakeMemoryBackend();
  var (slow, slowSp) = await session(slowStore, clock: () => now);
  await slow.say('remember my plant is a fern');
  now += OwnerMemory.challengeMs + 1;
  check(await slow.say('yes') == VoiceMemoryTurn.memory && slowSp.said.last.contains('too long') && slowStore.payload == null,
      'read-back answered after the time limit: nothing saved');

  // ---- Route can not prove completion: fail closed.
  final quiet = FakeMemoryBackend();
  var (stock, stockSp) = await session(quiet, proves: false);
  check(await stock.say('remember my door code word is maple') == VoiceMemoryTurn.refused
      && stockSp.said.single == VoiceMemoryTurns.typedOnly && !stock.gate.armed,
      'no completion proof: voice write refused, typed path named');
  check(await stock.say('yes') == VoiceMemoryTurn.notMemory && quiet.payload == null, 'and a later yes saves nothing');
  check(await stock.say('what is my door code word') == VoiceMemoryTurn.memory, 'reads still work without arming');

  // ---- Restore / forget across a cold start.
  (s, sp) = await session(store);
  await s.say('what is my bike lock code word');
  check(sp.said.last == 'Your bike lock code word is heron.', 'cold start: confirmed value recalled');
  await s.say('forget my bike lock code word');
  await s.say('yes');
  (s, sp) = await session(store);
  await s.say('what is my bike lock code word');
  check(sp.said.last.contains('do not have'), 'cold start after forget: gone');
  await s.say('remember my bike lock code word is lark');
  final cold = await session(store);
  check(await cold.$1.say('yes') == VoiceMemoryTurn.notMemory && !store.payload!.contains('lark'),
      'a read-back from before a cold start can not be confirmed after it');

  // ---- NativeTrackedSpeech: exactly one end per utterance, id-bound.
  var nextId = 0;
  var nativeCancels = 0;
  late NativeTrackedSpeech n;
  n = NativeTrackedSpeech(
      start: (text) async => 'u${++nextId}',
      cancelNative: () => nativeCancels++,
      timeout: const Duration(milliseconds: 200));
  var f = n.speak('A');
  await Future<void>.delayed(Duration.zero);
  n.onEvent('spoken', '');
  n.onEvent('spoken', 'u999');
  n.onEvent('spoken', 'u1');
  n.onEvent('speechFailed', 'u1'); // a second end for the same id
  check((await f).completed, 'only the exact id completes; empty or foreign ids are ignored');
  f = n.speak('B');
  await Future<void>.delayed(Duration.zero);
  final g = n.speak('C'); // supersedes B
  await Future<void>.delayed(Duration.zero);
  n.onEvent('spoken', 'u2'); // late completion of B
  check((await f).end == SpeechEnd.cancelled, 'a superseded utterance ends cancelled');
  n.onEvent('spoken', 'u3');
  check((await g).completed, 'the live one completes');
  for (final (event, end) in [('speechMuted', SpeechEnd.muted), ('speechCancelled', SpeechEnd.cancelled), ('speechFailed', SpeechEnd.failed)]) {
    f = n.speak('M');
    await Future<void>.delayed(Duration.zero);
    n.onEvent(event, 'u$nextId');
    n.onEvent('spoken', 'u$nextId'); // a completion after the end must not flip it
    check((await f).end == end, '$event ends it ${end.name}, once');
  }
  f = n.speak('D');
  await Future<void>.delayed(Duration.zero);
  n.onEvent('barge', '');
  n.onEvent('spoken', 'u$nextId');
  check((await f).end == SpeechEnd.cancelled, 'barge-in wins over a later completion callback');
  f = n.speak('E');
  check((await f).end == SpeechEnd.timedOut && nativeCancels == 1, 'no event: times out and cancels native playback');
  for (final (event, end) in [('spoken', SpeechEnd.completed), ('speechMuted', SpeechEnd.muted)]) {
    final early = NativeTrackedSpeech(start: (t) async {
      await Future<void>.delayed(const Duration(milliseconds: 5));
      return 'x1';
    }, cancelNative: () {});
    f = early.speak('F');
    early.onEvent(event, 'x1'); // arrives before the method result
    early.onEvent('spoken', 'x1'); // and a duplicate: the first end wins
    check((await f).end == end, 'an early $event that beats the method result is still matched by id');
  }
  final refused = NativeTrackedSpeech(start: (_) async => null, cancelNative: () {});
  check((await refused.speak('G')).end == SpeechEnd.failed, 'native refusal is failure, not completion');
  f = n.speak('H');
  await Future<void>.delayed(Duration.zero);
  n.onEvent('stopped', 'Conversation ended.');
  check((await f).end == SpeechEnd.cancelled, 'session stop cancels');
  final old = NativeTrackedSpeech(start: (_) async => 'u-old', cancelNative: () {}, timeout: const Duration(milliseconds: 50));
  f = old.speak('I');
  await Future<void>.delayed(Duration.zero);
  old.onEvent('spoken', ''); // an older native build: id-less completion
  check((await f).end == SpeechEnd.timedOut, 'an id-less completion from older native never counts');

  print('\nAll $_passed voice memory checks passed.');
}
