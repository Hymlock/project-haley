import 'package:flutter_test/flutter_test.dart';
import 'package:private_agent/services/haley_personality_growth.dart';
import 'package:private_agent/services/hermes_evolution_service.dart';
import 'package:private_agent/services/owner_memory.dart';
import 'package:shared_preferences/shared_preferences.dart';

/// Owner, Dec 6: "it's called self-evolve, not self-overwrite. How does this personality grow
/// if it's got nothing to grow from?" and "there must be some kind of consolidation feature".
void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  late FakeMemoryBackend store;
  late HaleyPersonalityGrowth g;
  var now = DateTime(2026, 12, 6, 19);

  setUp(() async {
    SharedPreferences.setMockInitialValues({});
    store = FakeMemoryBackend();
    now = DateTime(2026, 12, 6, 19);
    g = HaleyPersonalityGrowth.forTest(clock: () => now, openMemory: () => OwnerMemory.openBackend(store));
    await g.init();
  });

  test('learns nothing while the switches are off (they are on by default)', () async {
    expect(g.learnFromWhatYouTellMe && g.learnFromPatterns, isTrue);
    await g.setLearnFromWhatYouTellMe(false);
    await g.setLearnFromPatterns(false);
    await g.observe('shorter please');
    final p = await g.propose();
    expect(p.isEmpty, isTrue);
  });

  test('adds only after a yes, keeps the owner notes, and undo puts it back', () async {
    final h = HermesEvolutionService.forTest();
    await h.init();
    await h.updateUser('${h.userMd}\n- Owner edit: likes dry humour.');
    await g.setLearnFromWhatYouTellMe(true);
    await g.observe('Shorter please.');
    await g.observe('call me sam');
    final ask = await g.ask();
    expect(ask, contains('Keep replies short.'));
    expect(ask, contains('Call the owner "Sam".'));
    expect(ask, endsWith('Save this?'));
    expect(g.lines, isEmpty, reason: 'nothing saved before the yes');
    expect(await g.answer('yes'), startsWith('Saved'));
    expect(g.lines.map((l) => l.text), ['Keep replies short.', 'Call the owner "Sam".']);
    expect(h.userMd, contains('Owner edit: likes dry humour.'));

    // A newer line on the same subject replaces the older one (no contradictions piling up).
    await g.observe('give me more detail');
    final p = await g.propose();
    expect(p.added.single.text, 'Give fuller, more detailed replies.');
    expect(p.folded.single.text, 'Keep replies short.');
    await g.apply(p);
    expect(g.lines.map((l) => l.text), ['Call the owner "Sam".', 'Give fuller, more detailed replies.']);

    expect(await g.undo(), startsWith('Done'));
    expect(g.lines.map((l) => l.text), ['Keep replies short.', 'Call the owner "Sam".']);

    // Saved in the encrypted owner memory, so a fresh start (or another window) sees it.
    final again = HaleyPersonalityGrowth.forTest(openMemory: () => OwnerMemory.openBackend(store));
    await again.init();
    expect(again.lines.length, 2);
    expect(again.promptBlock(), contains('- Call the owner "Sam".'));
  });

  test('a no, or anything else, saves nothing', () async {
    await g.setLearnFromWhatYouTellMe(true);
    await g.observe('too long');
    await g.ask();
    expect(await g.answer('no'), 'Okay, nothing changed.');
    await g.ask();
    expect(await g.answer('what time is it'), isNull);
    expect(g.lines, isEmpty);
  });

  test('a queued answer cannot approve a newer personality proposal', () async {
    final noProposal = g.approvalAtSubmission;
    await g.observe('shorter please');
    await g.ask();
    final old = g.approvalAtSubmission;
    expect(old, isNotNull);
    await g.ask(); // replaces the old read-back with its own proposal
    final current = g.approvalAtSubmission;
    expect(identical(old, current), isFalse);
    expect(await g.answerSubmitted('yes', noProposal), isNull);
    expect(await g.answerSubmitted('yes', old), isNull);
    expect(g.lines, isEmpty);
    expect(await g.answerSubmitted('yes', current), startsWith('Saved'));
    expect(g.lines.single.text, 'Keep replies short.');
  });

  test('never keeps numbers or addresses, and facts are not personality', () async {
    expect(HaleyPersonalityGrowth.cueFrom('i prefer my pin 4821', now), isNull);
    expect(HaleyPersonalityGrowth.cueFrom('i want you to always email me at a@b.c', now), isNull);
    expect(HaleyPersonalityGrowth.cueFrom('remember my car is blue', now), isNull);
    expect(HaleyPersonalityGrowth.cueFrom("don't call me sir", now)!.text, 'Never call the owner "sir".');
    expect(HaleyPersonalityGrowth.cueFrom('i like it when you keep it brief', now)!.key, startsWith('pref:'));
  });

  test('everyday patterns come from counts only, after enough turns', () async {
    await g.setLearnFromPatterns(true);
    for (var i = 0; i < 25; i++) {
      await g.observe(i.isEven ? 'play some music' : 'set a timer');
    }
    final p = await g.propose();
    final texts = p.added.map((l) => l.text).toList();
    expect(texts, contains('The owner mostly speaks in short commands.'));
    expect(texts.any((t) => t.contains('music') && t.contains('timers')), isTrue);
    expect(texts, contains('The owner talks to me mostly in the evening.'));
    final prefs = await SharedPreferences.getInstance();
    expect(prefs.getString('growth_tally_v1'), isNot(contains('play some music')), reason: 'no words kept');
  });

  test('consolidation keeps the notes under budget and archives, never loses', () {
    final old = [
      for (var i = 0; i < 12; i++) LearnedLine('pref:$i', 'The owner said: "i prefer line number $i with some extra words".', now),
    ];
    final p = HaleyPersonalityGrowth.consolidate(old, [LearnedLine('length', 'Keep replies short.', now)]);
    final size = p.result.fold<int>(0, (n, l) => n + l.text.length + 3);
    expect(size, lessThanOrEqualTo(HaleyPersonalityGrowth.budgetChars));
    expect(p.result.last.text, 'Keep replies short.');
    expect(p.folded.length + p.result.length, 13);
    expect(p.readBack, contains('Nothing is lost'));
  });

  test('clear removes every learned line but leaves remembered facts', () async {
    final m = await OwnerMemory.openBackend(store);
    await m.handle('remember my car is blue', MemorySource.ownerTyped);
    await m.answer('yes', source: MemorySource.ownerTyped, dedicatedTurn: true, challenge: m.pendingChallenge);
    await g.setLearnFromWhatYouTellMe(true);
    await g.observe('be more casual');
    await g.ask();
    await g.answer('yes');
    expect(g.lines, isNotEmpty);
    expect(await g.clearAll(), isNull);
    expect(g.lines, isEmpty);
    expect(g.canUndo, isFalse);
    expect((await m.query('car')).spoken, contains('blue'));
  });

  test('voice phrases', () {
    for (final s in ['self evolve', 'evolve yourself', 'grow your personality notes', 'what have you learned about me']) {
      expect(HaleyPersonalityGrowth.isEvolvePhrase(s), isTrue, reason: s);
    }
    expect(HaleyPersonalityGrowth.isUndoPhrase('undo last evolve'), isTrue);
    expect(HaleyPersonalityGrowth.isEvolvePhrase('evolve the plot of my story'), isFalse);
  });

  test('version history: dated versions, go back two, undo yesterday, restore is undoable', () async {
    now = DateTime(2026, 12, 5, 9);
    await g.observe('shorter please');
    await g.ask();
    await g.answer('yes');
    now = DateTime(2026, 12, 6, 10);
    await g.observe('call me sam');
    await g.ask();
    await g.answer('yes');
    now = DateTime(2026, 12, 6, 11);
    await g.observe('be more casual');
    await g.ask();
    await g.answer('yes');
    expect(g.versions.length, 4, reason: 'start + three saves');
    expect(g.versions.first.change, startsWith('Added:'));
    expect(HaleyPersonalityGrowth.when(g.versions.first.at, now), 'today at 11:00 AM');
    expect(HaleyPersonalityGrowth.isVersionPhrase('go back two personality versions'), isTrue);
    expect(HaleyPersonalityGrowth.isVersionPhrase('go back two versions'), isFalse, reason: 'the code workspace');
    expect(await g.handleVersionVoice('show the personality version history'), contains('Newest first'));
    expect(await g.handleVersionVoice('go back two personality versions'), contains('yesterday at 9:00 AM'));
    expect(g.lines.map((l) => l.key), ['length']);
    expect(g.versions.length, 5, reason: 'going back is a new version');
    expect(await g.undo(), startsWith('Done'));
    expect(g.lines.length, 3);
    expect(await g.handleVersionVoice("undo yesterday's evolve"), contains('an earlier date'));
    expect(g.lines, isEmpty, reason: 'back to before the Dec 5 evolve');
    now = DateTime(2026, 12, 7, 8);
    expect(await g.handleVersionVoice("undo yesterday's evolve"), contains('December 5'));
    expect(g.lines.map((l) => l.key), ['length']);
  });

  test('forget means forget: old versions never bring it back', () async {
    final m = (await OwnerMemory.openBackend(store));
    await g.observe('call me sam');
    await g.ask();
    await g.answer('yes');
    await g.observe('shorter please');
    await g.ask();
    await g.answer('yes');
    expect(g.find((t) => t.toLowerCase().contains('sam')), isNotEmpty);
    await m.handle('remember my nickname is Sam', MemorySource.ownerTyped);
    await m.answer('yes', source: MemorySource.ownerTyped, dedicatedTurn: true, challenge: m.pendingChallenge);
    final ask = await m.handle('forget my nickname', MemorySource.ownerTyped);
    expect(ask, contains('also found it in'));
    expect(await m.answer('yes', source: MemorySource.ownerTyped, dedicatedTurn: true, challenge: m.pendingChallenge),
        'Forgotten.');
    await g.reload();
    expect(g.find((t) => t.toLowerCase().contains('sam')), isEmpty);
    for (var i = 1; i < g.versions.length; i++) {
      await g.restore(i);
      expect(g.lines.any((l) => l.text.toLowerCase().contains('sam')), isFalse);
      await g.undo();
    }
    expect(m.past.any((p) => p['value'] == 'Sam'), isFalse, reason: 'not kept as "no longer true"');
  });
}
