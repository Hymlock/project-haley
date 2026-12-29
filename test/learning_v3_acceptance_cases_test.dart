import 'package:flutter_test/flutter_test.dart';

import 'learning_v3_acceptance_cases.dart';

void main() {
  test('Phase-one fixtures have unique identities, actions and assertions', () {
    final ids = <String>{};
    for (final fixture in learningV3Acceptance) {
      expect(ids.add(fixture.id), isTrue, reason: fixture.id);
      expect(fixture.actions, isNotEmpty, reason: fixture.id);
      expect(fixture.expected, isNotEmpty, reason: fixture.id);
    }
    expect(learningV3SurfaceCases().length, ids.length * 3);
    for (final surface in LearningSurface.values) {
      expect(
        learningV3SurfaceCases()
            .where((item) => item.surface == surface)
            .length,
        ids.length,
      );
    }
  });

  test('Forget, Erase, failure and migration fixtures gate enablement', () {
    expect(
      learningV3Acceptance
          .where((item) => item.blocksEnablement)
          .map((item) => item.id)
          .toSet(),
      {
        'forget_blocks_delayed_write_and_old_restore',
        'erase_everything_blocks_old_restore',
        'failed_forget_is_not_success',
        'migration_is_suggestion_only',
      },
    );
  });
}
