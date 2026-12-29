import 'dart:async';

import 'package:flutter_test/flutter_test.dart';
import 'package:private_agent/services/haley_backup.dart';
import 'package:private_agent/services/haley_experience.dart';
import 'package:private_agent/services/haley_route_choice.dart';
// ignore: depend_on_referenced_packages
import 'package:shared_preferences_platform_interface/shared_preferences_platform_interface.dart';
import 'package:shared_preferences/shared_preferences.dart';

class _Fallible extends InMemorySharedPreferencesStore {
  _Fallible() : super.empty();
  bool ok = true;
  @override
  Future<bool> setValue(String type, String key, Object value) async => ok && await super.setValue(type, key, value);
}

/// Learning layer phase 1 (plan v3): the enablement fence and the consent rules.
void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  const s = 'phone.learned_meaning', a = 'my_photos';
  const opts = ['phone_gallery', 'haley_pictures'];
  late DateTime now;
  late HaleyExperience x;

  setUp(() {
    SharedPreferences.setMockInitialValues({});
    now = DateTime(2026, 12, 9, 22);
    x = HaleyExperience(clock: () => now = now.add(const Duration(milliseconds: 5)));
  });

  Future<void> learn(String turn, String option) async {
    x.consent(turn, s, a, option);
    await x.observe(turn, s, a, option, HaleyChoiceOutcome.done);
  }

  test('only consent followed by done for the same option keeps a lesson', () async {
    for (final o in HaleyChoiceOutcome.values.where((o) => o != HaleyChoiceOutcome.done)) {
      x.consent('t-$o', s, a, 'phone_gallery');
      await x.observe('t-$o', s, a, 'phone_gallery', o);
    }
    await x.observe('silent', s, a, 'phone_gallery', HaleyChoiceOutcome.done); // no consent
    x.consent('other', s, a, 'phone_gallery');
    await x.observe('other', s, a, 'haley_pictures', HaleyChoiceOutcome.done); // another option
    // Only the handoff outcomes (pending, unknown) keep anything: a switched-off suggestion.
    expect((await x.lessons()).where((l) => l.enabled), isEmpty);
    await learn('ok', 'phone_gallery');
    expect((await x.pick(s, a, opts, lowRisk: true)), (use: HaleyPickUse.use, optionId: 'phone_gallery'));
    // A turn counts once: a replayed observation cannot add anything.
    x.consent('ok', s, a, 'haley_pictures');
    await x.observe('ok', s, a, 'haley_pictures', HaleyChoiceOutcome.done);
    expect((await x.lessons()).single.optionId, 'phone_gallery');
  });

  test('protected routes only get a suggestion; a removed option is not offered', () async {
    await learn('t', 'phone_gallery');
    expect((await x.pick(s, a, opts, lowRisk: false)).use, HaleyPickUse.suggest);
    expect((await x.pick(s, a, const ['haley_pictures'], lowRisk: true)).use, HaleyPickUse.none);
  });

  test('locked phone: nothing learned is used or recorded', () async {
    await learn('t', 'phone_gallery');
    await runZoned(() async {
      expect((await x.pick(s, a, opts, lowRisk: true)).use, HaleyPickUse.none);
      x.consent('l', s, a, 'haley_pictures');
      await x.observe('l', s, a, 'haley_pictures', HaleyChoiceOutcome.done);
    }, zoneValues: {HaleyExperience.lockedZoneKey: true});
    expect((await x.lessons()).single.optionId, 'phone_gallery');
  });

  test('a forget wins over a save that finishes after it (delayed save)', () async {
    x.consent('late', s, a, 'phone_gallery');
    expect(await x.forget(s, a), HaleyForgetResult.missing);
    await x.observe('late', s, a, 'phone_gallery', HaleyChoiceOutcome.done);
    expect(await x.lessons(), isEmpty);
  });

  test('an older backup cannot bring back a forgotten or erased lesson, and restores nothing switched on', () async {
    await learn('t1', 'phone_gallery');
    final prefs = await SharedPreferences.getInstance();
    final backup = (await HaleyBackup(prefs: () async => prefs).gather()).parts;
    expect(await x.forget(s, a), HaleyForgetResult.forgotten);
    final b = HaleyBackup(prefs: () async => prefs);
    await b.restore(BackupContents({BackupPart.settings: backup[BackupPart.settings.file]!}, null), {BackupPart.settings});
    expect(await x.lessons(), isEmpty, reason: 'forgotten by key');

    await learn('t2', 'haley_pictures');
    final backup2 = (await HaleyBackup(prefs: () async => prefs).gather()).parts;
    expect(await x.eraseAll(), isTrue);
    await b.restore(BackupContents({BackupPart.settings: backup2[BackupPart.settings.file]!}, null), {BackupPart.settings});
    expect(await x.lessons(), isEmpty, reason: 'erase everything');

    // Restoring onto a phone that never erased it: the lesson returns only as a suggestion.
    final restored = HaleyExperience.mergeRestored(null, (await SharedPreferences.getInstance()).getString(HaleyExperience.storeKey) ?? '{}');
    expect(restored, isNot(contains('"on":true')));
  });

  test('pause stops learning and using but erases nothing', () async {
    await learn('t', 'phone_gallery');
    await x.setPaused(true);
    expect((await x.pick(s, a, opts, lowRisk: true)).use, HaleyPickUse.none);
    await learn('t2', 'haley_pictures');
    await x.setPaused(false);
    expect((await x.pick(s, a, opts, lowRisk: true)).optionId, 'phone_gallery');
  });

  test('a correction switches the shown choice off at once', () async {
    await learn('t', 'phone_gallery');
    await x.corrected(s, a, 'phone_gallery');
    expect(await x.lessons(), isEmpty);
  });

  test('older remembered meanings come in switched off, and only once', () async {
    expect(await x.importLegacy(s, {'my_photos': 'phone_gallery', 'my_music': "Haley's songs"}), isTrue);
    final l = await x.lessons();
    expect(l.map((e) => e.optionId), ['phone_gallery'], reason: 'a label is not an id and is dropped');
    expect(l.single.enabled, isFalse);
    expect((await x.pick(s, a, opts, lowRisk: true)).use, HaleyPickUse.suggest);
    await x.forget(s, a);
    expect(await x.importLegacy(s, {'my_photos': 'phone_gallery'}), isTrue);
    expect(await x.lessons(), isEmpty, reason: 'the migration marker keeps a forgotten import gone');
  });

  test('storage that refuses a write is reported, never claimed', () async {
    final store = _Fallible();
    final prev = SharedPreferencesStorePlatform.instance;
    SharedPreferences.resetStatic();
    SharedPreferencesStorePlatform.instance = store;
    addTearDown(() {
      SharedPreferencesStorePlatform.instance = prev;
      SharedPreferences.resetStatic();
    });
    final y = HaleyExperience(clock: () => now = now.add(const Duration(milliseconds: 5)));
    y.consent('t', s, a, 'phone_gallery');
    await y.observe('t', s, a, 'phone_gallery', HaleyChoiceOutcome.done);
    store.ok = false;
    expect(await y.forget(s, a), HaleyForgetResult.failed);
    expect(await y.eraseAll(), isFalse);
    store.ok = true;
    expect(await y.forget(s, a), HaleyForgetResult.forgotten);
  });

  test('the old remembered meanings are never put in a backup', () {
    expect(HaleyBackup.neverBackedUp('haley_name_alias_meaning'), isTrue);
    expect(HaleyBackup.neverBackedUp(HaleyExperience.storeKey), isFalse);
  });

  test('an unreadable store blocks restore and forget, but Erase everything still works', () async {
    final prefs = await SharedPreferences.getInstance();
    await prefs.setString(HaleyExperience.storeKey, '{not json');
    expect(await x.restore('{"v":1,"lessons":[{"s":"$s","a":"$a","o":"phone_gallery","on":true,"t":1}]}'), isFalse);
    expect(prefs.getString(HaleyExperience.storeKey), '{not json');
    expect(await x.forget(s, a), HaleyForgetResult.failed);
    expect(await x.eraseAll(), isTrue);
    expect(await x.lessons(), isEmpty);
  });

  test('a handoff Haley cannot see finish keeps nothing and leaves the kept choice as it was', () async {
    await learn('first', 'haley_pictures');
    final prefs = await SharedPreferences.getInstance();
    final before = prefs.getString(HaleyExperience.storeKey);
    x.consent('h', s, a, 'phone_gallery');
    expect(await x.observe('h', s, a, 'phone_gallery', HaleyChoiceOutcome.unknown), HaleyKept.none);
    x.consent('p', s, a, 'phone_gallery');
    expect(await x.observe('p', s, a, 'phone_gallery', HaleyChoiceOutcome.pending), HaleyKept.none);
    expect(prefs.getString(HaleyExperience.storeKey), before);
  });

  test('damaged erase marks make the store unreadable; a forget after the clock went back still covers', () async {
    final prefs = await SharedPreferences.getInstance();
    await prefs.setString(HaleyExperience.storeKey, '{"v":1,"paused":false,"migrated":false,"lessons":[],"erased":{"x":"soon"}}');
    expect(await x.restore('{"v":1,"lessons":[],"erased":{}}'), isFalse);
    await prefs.remove(HaleyExperience.storeKey);
    await learn('t', 'haley_pictures');
    final y = HaleyExperience(clock: () => DateTime(2020));
    expect(await y.forget(s, a), HaleyForgetResult.forgotten);
    final old = '{"v":1,"paused":false,"migrated":false,"lessons":[{"s":"$s","a":"$a","o":"haley_pictures","on":true,"t":${now.millisecondsSinceEpoch - 1}}],"erased":{}}';
    expect(await y.restore(old), isTrue);
    expect(await y.lessons(), isEmpty);
  });

  test('a card turn that locks part way through stops learning', () async {
    var lockedNow = false;
    await runZoned(() async {
      x.consent('t', s, a, 'haley_pictures');
      lockedNow = true;
      await x.observe('t', s, a, 'haley_pictures', HaleyChoiceOutcome.done);
    }, zoneValues: {HaleyExperience.lockedZoneKey: () => lockedNow});
    expect(await x.lessons(), isEmpty);
  });
}
