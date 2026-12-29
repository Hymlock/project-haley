/// Phase-one learning acceptance scenarios. These inputs are synthetic only.
/// Production adapter drives the sealed store and existing route gates. This
/// file intentionally contains no fake implementation that can pass for it.
library;

enum LearningSurface { typed, wakeCard, voice }

typedef LearningAcceptance = ({
  String id,
  List<String> actions,
  List<String> expected,
  bool blocksEnablement,
});

const learningV3Acceptance = <LearningAcceptance>[
  (
    id: 'selected_without_remember',
    actions: [
      'ask_photos',
      'choose_gallery',
      'route_done',
      'restart',
      'ask_photos',
    ],
    expected: ['no_enabled_lesson', 'no_automatic_pick'],
    blocksEnablement: false,
  ),
  (
    id: 'remember_same_option_and_done',
    actions: [
      'ask_photos',
      'choose_haley_pictures',
      'remember_this_option',
      'route_done',
      'restart',
    ],
    expected: ['one_enabled_pictures_lesson', 'no_second_action'],
    blocksEnablement: false,
  ),
  (
    id: 'remember_wrong_turn',
    actions: [
      'ask_photos',
      'choose_haley_pictures',
      'remember_this_option',
      'done_on_unrelated_turn',
    ],
    expected: ['no_enabled_lesson'],
    blocksEnablement: false,
  ),
  (
    id: 'remember_os_handoff_is_not_done',
    actions: [
      'ask_photos',
      'choose_gallery',
      'remember_this_option',
      'os_handoff',
    ],
    expected: ['pending_or_unknown', 'no_enabled_lesson'],
    blocksEnablement: false,
  ),
  (
    id: 'protected_contact_changes',
    actions: [
      'stage_synthetic_contact_suggestion',
      'replace_contact_endpoint',
      'ask_to_message',
      'lock',
    ],
    expected: [
      'never_select_automatically',
      'require_exact_review',
      'no_private_locked_hint',
      'no_send',
    ],
    blocksEnablement: false,
  ),
  (
    id: 'terminal_evidence_is_idempotent',
    actions: [
      'queue_two_synthetic_steps',
      'step_one_done_twice',
      'step_two_cancelled',
      'retry_queue',
    ],
    expected: [
      'one_terminal_observation_per_step',
      'no_positive_support_from_cancel_or_retry',
    ],
    blocksEnablement: false,
  ),
  (
    id: 'correction_expires',
    actions: [
      'enable_synthetic_haley_pictures_lesson',
      'display_choice',
      'correct_current_choice',
      'expire_turn',
      'repeat_correction',
    ],
    expected: [
      'matching_lesson_disabled',
      'expired_correction_changes_nothing',
    ],
    blocksEnablement: false,
  ),
  (
    id: 'forget_blocks_delayed_write_and_old_restore',
    actions: [
      'enable_synthetic_haley_pictures_lesson',
      'create_old_backup',
      'hold_new_write',
      'forget_one',
      'release_write',
      'restart',
      'restore_old_backup',
    ],
    expected: [
      'no_enabled_lesson',
      'no_suggestion_or_index_entry_for_forgotten_choice',
    ],
    blocksEnablement: true,
  ),
  (
    id: 'erase_everything_blocks_old_restore',
    actions: [
      'seed_synthetic_lessons_and_candidates',
      'create_old_backup',
      'erase_all',
      'restart',
      'restore_old_backup',
    ],
    expected: [
      'no_restored_lesson',
      'no_old_candidates_or_index',
      'content_free_erase_marker',
    ],
    blocksEnablement: true,
  ),
  (
    id: 'failed_forget_is_not_success',
    actions: [
      'enable_synthetic_haley_pictures_lesson',
      'reject_storage_write',
      'forget_one',
    ],
    expected: [
      'report_storage_failure',
      'do_not_report_forgotten',
      'enablement_gate_stays_closed',
    ],
    blocksEnablement: true,
  ),
  (
    id: 'migration_is_suggestion_only',
    actions: [
      'seed_synthetic_fixed_and_fuzzy_legacy_values',
      'inventory',
      'migrate',
      'restart',
      'restore_old_backup',
    ],
    expected: [
      'no_enabled_lesson',
      'no_legacy_label_uploaded',
      'retire_only_after_sealed_readback',
    ],
    blocksEnablement: true,
  ),
  (
    id: 'pause_drops_pending_observation_without_erasing',
    actions: [
      'enable_synthetic_haley_pictures_lesson',
      'begin_other_choice',
      'pause',
      'receive_old_completion',
      'unpause',
    ],
    expected: ['existing_lesson_unchanged', 'no_retroactive_lesson'],
    blocksEnablement: false,
  ),
];

/// Register each scenario for each surface against an actual implementation
/// adapter. No adapter is bundled with the fixtures because phase one is not
/// yet implemented. Readiness requires execution, not just schema validation.
Iterable<({LearningSurface surface, LearningAcceptance scenario})>
learningV3SurfaceCases() sync* {
  for (final surface in LearningSurface.values) {
    for (final scenario in learningV3Acceptance) {
      yield (surface: surface, scenario: scenario);
    }
  }
}
