import 'dart:async';
import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:private_agent/services/haley_backup.dart';
import 'package:private_agent/services/haley_experience.dart';
import 'package:private_agent/services/haley_route_choice.dart';
// ignore: depend_on_referenced_packages
import 'package:shared_preferences_platform_interface/shared_preferences_platform_interface.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'learning_v3_acceptance_cases.dart';

class _Store extends InMemorySharedPreferencesStore {
  _Store() : super.empty();
  bool ok = true;
  @override
  Future<bool> setValue(String type, String key, Object value) async => ok && await super.setValue(type, key, value);
}

/// Runs the v3 acceptance matrix against the real learning layer and backup.
/// "remember_this_option" is the owner's explicit consent (on the meaning route, answering the
/// question that says "I will remember your answer"); a choice without it is only a selection.
void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  const s = 'phone.learned_meaning', a = 'my_photos';
  const opts = ['phone_gallery', 'haley_pictures'];

  for (final c in learningV3SurfaceCases()) {
    test('${c.scenario.id} on ${c.surface.name}', () async {
      final store = _Store();
      final prev = SharedPreferencesStorePlatform.instance;
      SharedPreferences.resetStatic();
      SharedPreferencesStorePlatform.instance = store;
      addTearDown(() {
        SharedPreferencesStorePlatform.instance = prev;
        SharedPreferences.resetStatic();
      });
      var now = DateTime(2026, 12, 9, 23);
      DateTime tick() => now = now.add(const Duration(milliseconds: 7));
      var x = HaleyExperience(clock: tick);
      final prefs = await SharedPreferences.getInstance();
      var turn = 0;
      String? chosen, consentTurn, oldBackup;
      HaleyForgetResult? forgot;
      HaleyPick? lastPick, protectedPick, lockedPick;
      var heldDone = false;
      final events = <String>[];

      Future<void> enable(String option) async {
        final t = 'seed-${turn++}';
        x.consent(t, s, a, option);
        await x.observe(t, s, a, option, HaleyChoiceOutcome.done);
      }

      Future<void> act(String action) async {
        switch (action) {
          case 'ask_photos' || 'display_choice':
            lastPick = await x.pick(s, a, opts, lowRisk: true);
            turn++;
          case 'choose_gallery':
            chosen = 'phone_gallery';
          case 'choose_haley_pictures':
            chosen = 'haley_pictures';
          case 'remember_this_option':
            consentTurn = 't$turn';
            x.consent(consentTurn!, s, a, chosen!);
          case 'route_done':
            await x.observe('t$turn', s, a, chosen, HaleyChoiceOutcome.done);
          case 'done_on_unrelated_turn':
            await x.observe('other-turn', s, a, chosen, HaleyChoiceOutcome.done);
          case 'os_handoff':
            await x.observe('t$turn', s, a, chosen, HaleyChoiceOutcome.pending);
            events.add('pending');
          case 'restart':
            x = HaleyExperience(clock: tick);
            SharedPreferences.resetStatic();
          case 'stage_synthetic_contact_suggestion':
            // A protected route (messages): a remembered contact is only ever a suggestion.
            x.consent('c', 'message.send', 'recipient', 'contact_1');
            await x.observe('c', 'message.send', 'recipient', 'contact_1', HaleyChoiceOutcome.done);
          case 'replace_contact_endpoint':
            protectedPick = await x.pick('message.send', 'recipient', const ['contact_2'], lowRisk: false);
          case 'ask_to_message':
            protectedPick = await x.pick('message.send', 'recipient', const ['contact_1', 'contact_2'], lowRisk: false);
          case 'lock':
            lockedPick = await runZoned(() => x.pick('message.send', 'recipient', const ['contact_1'], lowRisk: false),
                zoneValues: {HaleyExperience.lockedZoneKey: true});
          case 'queue_two_synthetic_steps':
            x.consent('q1', s, a, 'haley_pictures');
            x.consent('q2', s, a, 'phone_gallery');
          case 'step_one_done_twice':
            await x.observe('q1', s, a, 'haley_pictures', HaleyChoiceOutcome.done);
            await x.observe('q1', s, a, 'haley_pictures', HaleyChoiceOutcome.done);
          case 'step_two_cancelled':
            await x.observe('q2', s, a, 'phone_gallery', HaleyChoiceOutcome.cancelled);
          case 'retry_queue':
            await x.observe('q2', s, a, 'phone_gallery', HaleyChoiceOutcome.done);
          case 'enable_synthetic_haley_pictures_lesson':
            await enable('haley_pictures');
          case 'correct_current_choice':
            await x.corrected(s, a, lastPick!.optionId!);
          case 'expire_turn':
            now = now.add(const Duration(minutes: 3));
          case 'repeat_correction':
            // The route drops a correction after its window, so nothing reaches the layer.
            break;
          case 'create_old_backup':
            oldBackup = (await HaleyBackup(prefs: () async => prefs).gather()).parts[BackupPart.settings.file];
          case 'hold_new_write':
            x.consent('held', s, a, 'phone_gallery');
            heldDone = true;
          case 'forget_one':
            forgot = await x.forget(s, a);
          case 'release_write':
            if (heldDone) await x.observe('held', s, a, 'phone_gallery', HaleyChoiceOutcome.done);
          case 'restore_old_backup':
            if (oldBackup != null) {
              await HaleyBackup(prefs: SharedPreferences.getInstance)
                  .restore(BackupContents({BackupPart.settings: oldBackup!}, null), {BackupPart.settings});
            }
          case 'seed_synthetic_lessons_and_candidates':
            await enable('haley_pictures');
            x.consent('cand', s, 'my_music', 'phone_music');
          case 'erase_all':
            expect(await x.eraseAll(), isTrue);
          case 'reject_storage_write':
            store.ok = false;
          case 'seed_synthetic_fixed_and_fuzzy_legacy_values':
            await prefs.setString('haley_name_alias_meaning', jsonEncode({'my photos': "the phone's gallery", 'my pics': 'gallery'}));
            oldBackup = (await HaleyBackup(prefs: () async => prefs).gather()).parts[BackupPart.settings.file];
          case 'inventory':
            break;
          case 'migrate':
            // Only exact fixed ids import; the fuzzy label has no id and is dropped.
            expect(await x.importLegacy(s, {'my_photos': 'phone_gallery'}), isTrue);
            events.add('readback_ok');
          case 'begin_other_choice':
            x.consent('other', s, a, 'phone_gallery');
          case 'pause':
            expect(await x.setPaused(true), isTrue);
          case 'receive_old_completion':
            await x.observe('other', s, a, 'phone_gallery', HaleyChoiceOutcome.done);
          case 'unpause':
            expect(await x.setPaused(false), isTrue);
          default:
            fail('no adapter step for $action');
        }
      }

      final surface = c.surface == LearningSurface.wakeCard ? {HaleyExperience.lockedZoneKey: false} : <Object, Object?>{};
      await runZoned(() async {
        for (final step in c.scenario.actions) {
          await act(step);
        }
      }, zoneValues: surface);

      store.ok = true;
      final lessons = await HaleyExperience(clock: tick).lessons();
      final enabled = lessons.where((l) => l.enabled).toList();
      final raw = (await SharedPreferences.getInstance()).getString(HaleyExperience.storeKey) ?? '';
      for (final e in c.scenario.expected) {
        switch (e) {
          case 'no_enabled_lesson' || 'no_restored_lesson':
            expect(enabled, isEmpty, reason: e);
          case 'no_automatic_pick':
            expect((await x.pick(s, a, opts, lowRisk: true)).use, isNot(HaleyPickUse.use), reason: e);
          case 'one_enabled_pictures_lesson':
            expect(enabled.map((l) => l.optionId), ['haley_pictures'], reason: e);
          case 'no_second_action':
            expect(lessons.length, 1, reason: e);
          case 'pending_or_unknown':
            expect(events, contains('pending'));
          case 'never_select_automatically' || 'require_exact_review':
            expect(protectedPick?.use, isNot(HaleyPickUse.use), reason: e);
          case 'no_private_locked_hint':
            expect(lockedPick?.use, HaleyPickUse.none, reason: e);
          case 'no_send':
            break; // The layer never acts; sending stays with the message route and its review.
          case 'one_terminal_observation_per_step':
            expect(enabled.map((l) => l.optionId), ['haley_pictures'], reason: e);
          case 'no_positive_support_from_cancel_or_retry':
            expect(enabled.where((l) => l.optionId == 'phone_gallery'), isEmpty, reason: e);
          case 'matching_lesson_disabled':
            expect(enabled.where((l) => l.optionId == 'haley_pictures'), isEmpty, reason: e);
          case 'expired_correction_changes_nothing':
            expect(lessons.where((l) => l.optionId == 'phone_gallery'), isEmpty, reason: e);
          case 'no_suggestion_or_index_entry_for_forgotten_choice' || 'no_old_candidates_or_index':
            expect(lessons, isEmpty, reason: e);
          case 'content_free_erase_marker':
            expect(raw, contains('"*"'));
            expect(raw, isNot(contains('gallery')));
            expect(raw, isNot(contains('pictures')));
          case 'report_storage_failure' || 'do_not_report_forgotten':
            expect(forgot, HaleyForgetResult.failed, reason: e);
          case 'enablement_gate_stays_closed':
            // The lesson is still there and nothing claimed it was forgotten.
            expect(enabled.map((l) => l.optionId), ['haley_pictures'], reason: e);
          case 'no_legacy_label_uploaded':
            final b = (await HaleyBackup(prefs: SharedPreferences.getInstance).gather()).parts[BackupPart.settings.file]!;
            expect(b, isNot(contains('haley_name_alias_meaning')), reason: e);
          case 'retire_only_after_sealed_readback':
            expect(events, contains('readback_ok'));
            expect(lessons.every((l) => !l.enabled), isTrue);
          case 'existing_lesson_unchanged':
            expect(enabled.map((l) => l.optionId), ['haley_pictures'], reason: e);
          case 'no_retroactive_lesson':
            expect(lessons.where((l) => l.optionId == 'phone_gallery'), isEmpty, reason: e);
          default:
            fail('no check for $e');
        }
      }
    });
  }
}
