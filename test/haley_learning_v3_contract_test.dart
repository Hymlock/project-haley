import 'dart:async';

import 'package:flutter_test/flutter_test.dart';
import 'package:private_agent/services/haley_experience.dart';
import 'package:private_agent/services/haley_intercepts.dart'
    show HaleyTurnResult;
import 'package:private_agent/services/haley_learned_meaning.dart';
import 'package:private_agent/services/haley_name_match.dart';
import 'package:private_agent/services/haley_route_choice.dart';
import 'package:shared_preferences/shared_preferences.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  late DateTime now;
  late HaleyExperience experience;
  late HaleyNameMatch names;
  late HaleyLearnedMeaning meaning;
  const skill = 'phone.learned_meaning', arg = 'my_photos';
  const gallery = 'phone_gallery', pictures = 'haley_pictures';

  setUp(() {
    SharedPreferences.setMockInitialValues({});
    now = DateTime.utc(2026, 12, 10);
    experience = HaleyExperience(clock: () => now);
    names = HaleyNameMatch(clock: () => now);
    meaning = HaleyLearnedMeaning(
      experience: experience,
      names: names,
      clock: () => now,
    );
  });

  // Owner, Dec 9 21:34 EST, replaced this case: answering the question is the Remember, kept
  // once Haley's own place answered (or an exact app start was confirmed).
  test("a plain answer is kept once the place reports it opened (owner rule, Dec 9)", () async {
    await meaning.answer(
      'open my photos',
      route: (_) async =>
          const HaleyTurnResult('Showing pictures.', result: {'ok': true, 'outcome': 'done'}),
    );
    await names.reply('second');
    expect((await experience.lessons()).where((l) => l.enabled), hasLength(1));
  });

  test('words alone, or a failure without ok:false, are not an opened place', () async {
    await meaning.answer('open my photos',
        route: (_) async => const HaleyTurnResult('I could not show them.', result: {'outcome': 'failed'}));
    await names.reply('second');
    expect(await experience.lessons(), isEmpty);
  });

  test('a phone that locks while the place opens keeps nothing, even if unlocked again', () async {
    var locked = false;
    final gate = Completer<void>();
    await runZoned(() async {
      await meaning.answer('open my photos', route: (_) async {
        locked = true; // the phone locked mid-turn
        await gate.future;
        return const HaleyTurnResult('Showing pictures.', result: {'ok': true});
      });
      final reply = names.reply('second');
      await Future<void>.delayed(Duration.zero);
      gate.complete();
      expect(await reply, isNot(contains('from now on')));
    }, zoneValues: {HaleyExperience.lockedZoneKey: () => locked});
    expect(await experience.lessons(), isEmpty);
  });

  test('paused: she asks without promising, and keeps nothing', () async {
    await experience.setPaused(true);
    final q = await meaning.answer('open my photos',
        route: (_) async => const HaleyTurnResult('Showing pictures.', result: {'ok': true}));
    expect(q!.spoken, isNot(contains('remember')));
    final r = await names.reply('second');
    expect(r, isNot(contains('could not save')));
    expect(await experience.lessons(), isEmpty);
  });

  test('an untyped answer is not verified route completion', () async {
    const handoff = HaleyTurnResult('I asked Android to open Gallery.');
    await meaning.answer('open my photos', route: (_) async => handoff);
    await names.reply('first');
    expect((await experience.lessons()).where((l) => l.enabled), isEmpty);
  });

  test('a locked request does not migrate or retire a legacy choice', () async {
    await names.remember('meaning', 'my photos', "the phone's gallery");
    await runZoned(
      () => meaning.answer('open my photos', route: (_) async => null),
      zoneValues: {HaleyExperience.lockedZoneKey: true},
    );
    expect(await experience.lessons(), isEmpty);
    expect(await names.taught('meaning', 'my photos'), "the phone's gallery");
  });

  test('cross-turn completion cannot consume consent', () async {
    experience.consent('original', skill, arg, pictures);
    await experience.observe(
      'unrelated',
      skill,
      arg,
      pictures,
      HaleyChoiceOutcome.done,
    );
    expect(await experience.lessons(), isEmpty);
  });

  test(
    'protected choice stays suggestion even with a seeded enabled record',
    () async {
      experience.consent('original', skill, arg, pictures);
      await experience.observe(
        'original',
        skill,
        arg,
        pictures,
        HaleyChoiceOutcome.done,
      );
      final picked = await experience.pick(skill, arg, [
        gallery,
        pictures,
      ], lowRisk: false);
      expect(picked.use, HaleyPickUse.suggest);
      final absent = await experience.pick(skill, arg, [
        gallery,
      ], lowRisk: false);
      expect(absent.use, HaleyPickUse.none);
    },
  );

  test(
    'delayed completion and old backup do not restore a forgotten choice',
    () async {
      experience.consent('initial', skill, arg, pictures);
      await experience.observe(
        'initial',
        skill,
        arg,
        pictures,
        HaleyChoiceOutcome.done,
      );
      final prefs = await SharedPreferences.getInstance();
      final backup = prefs.getString(HaleyExperience.storeKey)!;
      experience.consent('late', skill, arg, pictures);
      now = now.add(const Duration(seconds: 1));
      expect(await experience.forget(skill, arg), HaleyForgetResult.forgotten);
      await experience.observe(
        'late',
        skill,
        arg,
        pictures,
        HaleyChoiceOutcome.done,
      );
      await prefs.setString(
        HaleyExperience.storeKey,
        HaleyExperience.mergeRestored(
          prefs.getString(HaleyExperience.storeKey),
          backup,
        ),
      );
      final restarted = HaleyExperience(clock: () => now);
      expect(await restarted.lessons(), isEmpty);
    },
  );

  test(
    'Forget allows a new Clock choice without reviving the old one',
    () async {
      const clockSkill = 'test.clock';
      const action = 'alarm';
      const oldApp = 'clock_a', newApp = 'clock_b';
      experience.consent('initial-clock', clockSkill, action, oldApp);
      await experience.observe(
        'initial-clock',
        clockSkill,
        action,
        oldApp,
        HaleyChoiceOutcome.done,
      );
      final prefs = await SharedPreferences.getInstance();
      final oldBackup = prefs.getString(HaleyExperience.storeKey)!;

      experience.consent('late-clock', clockSkill, action, oldApp);
      now = now.add(const Duration(seconds: 1));
      expect(
        await experience.forget(clockSkill, action),
        HaleyForgetResult.forgotten,
      );
      now = now.add(const Duration(seconds: 1));
      experience.consent('new-clock', clockSkill, action, newApp);
      await experience.observe(
        'new-clock',
        clockSkill,
        action,
        newApp,
        HaleyChoiceOutcome.done,
      );
      await experience.observe(
        'late-clock',
        clockSkill,
        action,
        oldApp,
        HaleyChoiceOutcome.done,
      );
      await prefs.setString(
        HaleyExperience.storeKey,
        HaleyExperience.mergeRestored(
          prefs.getString(HaleyExperience.storeKey),
          oldBackup,
        ),
      );

      final restarted = HaleyExperience(clock: () => now);
      expect((await restarted.lessons()).map((l) => l.optionId), [newApp]);
      final pick = await restarted.pick(clockSkill, action, [
        oldApp,
        newApp,
      ], lowRisk: false);
      expect(pick.use, HaleyPickUse.suggest);
      expect(pick.optionId, newApp);
      final missing = await restarted.pick(clockSkill, action, [
        oldApp,
      ], lowRisk: false);
      expect(missing.use, HaleyPickUse.none);
    },
  );
}
