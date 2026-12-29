import 'package:flutter_test/flutter_test.dart';
import 'package:private_agent/services/haley_run.dart';
import 'package:private_agent/services/personality_service.dart';
import 'package:shared_preferences/shared_preferences.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  final persona = PersonalityService.instance;

  test('successful local receipts have the saved manner but keep the counts', () async {
    SharedPreferences.setMockInitialValues({'personality_archetype': 'executive'});
    await persona.reload();
    final run = HaleyRun(1, 'synthetic task', ['first', 'second']);
    for (final s in run.steps) { s.state = RunState.done; }
    expect(run.completionSpoken, 'Complete: 2 steps.');
    expect(run.spokenStatus, 'Complete: 2 steps.');
    expect(run.count, 'All 2 done', reason: 'durable status does not change');
    await persona.setArchetype(PersonalityArchetype.companion);
    await persona.setFormality(FormalityLevel.casual);
    expect(run.completionSpoken, 'All set. I finished 2 steps.');
    run.steps.last.state = RunState.failed;
    expect(run.completionSpoken, 'Finished: 1 of 2 done, 1 failed.');
    expect(run.spokenStatus, '1 of 2 done, 1 failed.');
    // Each step's answer is said, not only how many there were (phone, Dec 12).
    run.steps.last.state = RunState.done;
    run.steps.first.note = '10.';
    run.steps.last.note = 'It is 11:45 AM.';
    expect(run.completionSpoken, '10.\nIt is 11:45 AM.');
    run.steps.last.note = 'word ' * 100;
    expect(run.completionSpoken, 'All set. I finished 2 steps.');
  });
}