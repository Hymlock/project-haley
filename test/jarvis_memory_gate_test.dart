import 'package:flutter_test/flutter_test.dart';
import 'package:private_agent/services/jarvis_memory_gate.dart';
import 'package:private_agent/services/owner_memory.dart';
import 'package:private_agent/services/tracked_speech.dart';

class FakeSpeech implements TrackedSpeechPort {
  FakeSpeech({this.provesCompletion = true, this.end = SpeechEnd.completed});
  @override
  final bool provesCompletion;
  SpeechEnd end;
  final spoken = <String>[];
  @override
  Future<SpeechResult> speak(String text) async {
    spoken.add(text);
    return SpeechResult('u${spoken.length}', end);
  }

  @override
  void cancel() {}
}

void main() {
  late FakeMemoryBackend backend;
  late OwnerMemory memory;
  setUp(() async {
    backend = FakeMemoryBackend();
    memory = await OwnerMemory.openBackend(backend);
  });

  test('typed round trip: read-back shown, fresh yes saves encrypted-store entry, voice read answers', () async {
    final gate = JarvisMemoryGate(memory);
    final r = await gate.intercept('remember my car is blue', JarvisTurnOrigin.ownerTyped);
    expect(r!.text, 'Remember that your car is blue? Say yes to save it.');
    expect(backend.payload, isNull);
    gate.readBackShown(r.readBackId!);
    expect((await gate.intercept('yes', JarvisTurnOrigin.ownerTyped))!.text, 'Saved.');
    expect(backend.version, 1);
    expect((await gate.intercept('what is my car', JarvisTurnOrigin.ownerVoice))!.text, contains('blue'));
  });

  test('a reviewed Forget cannot erase a replacement fact with the same numeric version', () async {
    const typed = MemorySource.ownerTyped;
    Future<void> seed(OwnerMemory store, String value) async {
      expect(await store.commitChanges(source: typed, upserts: [
        (subject: 'car', value: value, kind: MemoryKind.fact, source: 'said'),
      ]), isNull);
    }
    await seed(memory, 'blue');
    final gate = JarvisMemoryGate(memory);
    final review = await gate.intercept('forget my car', JarvisTurnOrigin.ownerTyped);
    expect(review!.text, contains('blue'));
    gate.readBackShown(review.readBackId!);
    final replacement = FakeMemoryBackend();
    final other = await OwnerMemory.openBackend(replacement);
    await seed(other, 'gold');
    expect(replacement.version, backend.version);
    expect(other.live.single.version, memory.live.single.version);
    backend.payload = replacement.payload;
    expect((await gate.intercept('yes', JarvisTurnOrigin.ownerTyped))!.text,
        contains('nothing changed'));
    expect((await OwnerMemory.openBackend(backend)).live.single.value, 'gold');
  });

  test('a damaged memory is reset by asking, after a yes, and the other engine sees it without a restart', () async {
    backend.payload = 'not a memory';
    memory = await OwnerMemory.openBackend(backend);
    final card = await OwnerMemory.openBackend(backend);
    expect([memory.broken, card.broken], [true, true]);
    final gate = JarvisMemoryGate(memory, speaksLater: true);
    expect((await gate.intercept('remember my car is blue', JarvisTurnOrigin.ownerTyped))!.text, contains('reset my memory'));
    expect((await gate.intercept('reset my memory', JarvisTurnOrigin.external))!.text, isNot(contains('yes')));
    var r = await gate.intercept('Reset your memory.', JarvisTurnOrigin.ownerVoice);
    expect(r!.text, endsWith('Say yes to reset it.'));
    gate.readBackSpoken(r.readBackId!);
    expect((await gate.intercept('no', JarvisTurnOrigin.ownerVoice))!.text, contains('left it'));
    expect(backend.payload, 'not a memory');
    r = await gate.intercept('reset my memory', JarvisTurnOrigin.ownerVoice);
    gate.readBackSpoken(r!.readBackId!);
    expect((await gate.intercept('yes', JarvisTurnOrigin.ownerVoice))!.text, 'Memory reset.');
    expect(await card.refresh(), isTrue);
    r = await gate.intercept('remember my car is blue', JarvisTurnOrigin.ownerTyped);
    gate.readBackShown(r!.readBackId!);
    expect((await gate.intercept('yes', JarvisTurnOrigin.ownerTyped))!.text, 'Saved.');
    expect((await gate.intercept('reset my memory', JarvisTurnOrigin.ownerTyped))!.text, contains('nothing to reset'));
    expect(memory.live.length, 1);
  });

  test('a yes before the read-back was shown, or from another route, changes nothing', () async {
    final gate = JarvisMemoryGate(memory);
    await gate.intercept('remember my car is blue', JarvisTurnOrigin.ownerTyped);
    expect((await gate.intercept('yes', JarvisTurnOrigin.ownerTyped))!.text, JarvisMemoryGate.notFinished);
    final r = await gate.intercept('remember my car is blue', JarvisTurnOrigin.ownerTyped);
    gate.readBackShown(r!.readBackId!);
    expect((await gate.intercept('yes', JarvisTurnOrigin.ownerVoice))!.text, JarvisMemoryGate.notFinished);
    expect(backend.payload, isNull);
  });

  test('voice writes need proven playback; with it the spoken read-back arms', () async {
    final plain = JarvisMemoryGate(memory, speech: FakeSpeech(provesCompletion: false));
    expect((await plain.intercept('remember my car is blue', JarvisTurnOrigin.ownerVoice))!.text,
        JarvisMemoryGate.voiceWriteNeedsScreen);
    final cut = FakeSpeech(end: SpeechEnd.cancelled);
    final g1 = JarvisMemoryGate(memory, speech: cut);
    expect((await g1.intercept('remember my car is blue', JarvisTurnOrigin.ownerVoice))!.text, JarvisMemoryGate.notFinished);
    final speech = FakeSpeech();
    final gate = JarvisMemoryGate(memory, speech: speech);
    final r = await gate.intercept('remember my car is blue', JarvisTurnOrigin.ownerVoice);
    expect(r!.alreadySpoken, isTrue);
    expect((await gate.intercept('yes', JarvisTurnOrigin.ownerVoice))!.text, 'Saved.');
    expect(backend.version, 1);
  });

  test('app text, proactive goals and free-form remember never write; plain chat passes through', () async {
    final gate = JarvisMemoryGate(memory);
    expect((await gate.intercept('remember my pin is 1234', JarvisTurnOrigin.proactive))!.text, contains('only remember'));
    expect((await gate.intercept('what is my car', JarvisTurnOrigin.external))!.text, contains('only answer'));
    expect((await gate.intercept('remember that the meeting moved', JarvisTurnOrigin.ownerVoice))!.text,
        JarvisMemoryGate.noSubject);
    expect(await gate.intercept('open youtube', JarvisTurnOrigin.ownerVoice), isNull);
    final r = await gate.intercept('remember my car is blue', JarvisTurnOrigin.ownerTyped);
    gate.readBackShown(r!.readBackId!);
    expect(await gate.intercept('yes', JarvisTurnOrigin.proactive), isNull); // can not confirm
    expect(gate.armed, isTrue);
    expect(backend.payload, isNull);
  });

  test('old auto-saved statements become suggestions only; keep + confirm stores them', () async {
    final gate = JarvisMemoryGate(memory);
    expect(await gate.intercept('my favorite color is green', JarvisTurnOrigin.ownerVoice), isNull);
    expect(gate.offerLegacyFacts(['Remember that my dog is Rex', 'buy milk']), 1);
    expect(backend.payload, isNull);
    final r = await gate.intercept('keep my dog', JarvisTurnOrigin.ownerTyped);
    expect(r!.text, contains('Rex'));
    gate.readBackShown(r.readBackId!);
    expect((await gate.intercept('yes', JarvisTurnOrigin.ownerTyped))!.text, 'Saved.');
    expect(memory.suggestions.map((s) => s.subject), ['favorite color']);
  });
}
