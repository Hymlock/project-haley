import 'package:flutter_test/flutter_test.dart';
import 'package:private_agent/services/ai_service.dart';
import 'package:private_agent/services/haley_standard_commands.dart';
import 'package:private_agent/services/multi_task_service.dart';

/// Owner, Dec 6: "I can also say multitask this, right?"
void main() {
  test('the brain dump answers to its spoken names', () {
    final m = MultiTaskDecouplerService.instance;
    for (final t in [
      'brain dump: call Jack at 4, text Sarah I am late',
      'multitask: add milk to my list and turn on the flashlight',
      'multitask this, remind me about the dentist and note the wifi code',
      'Haley, multi-task this: buy eggs, call mom',
      'do all of these: buy eggs, call mom',
      'I have a few things: buy eggs, call mom',
      'a couple of things, buy eggs and call mom',
    ]) {
      expect(m.isMultiTaskDump(t), isTrue, reason: t);
      expect(JarvisIntent.fallback(t).type, JarvisIntentType.multiTaskDump, reason: t);
    }
    for (final t in [
      'multitasking is bad for focus',
      'a few things about Paris',
      'some things never change',
      'decouple the trailer',
      'what is multitask',
    ]) {
      expect(m.isMultiTaskDump(t), isFalse, reason: t);
    }
  });

  test('brain dump sums are worked out on the phone, and nothing unknown is called done', () {
    expect(HaleyStandardCommands.calculate('25% of 140'), '35.');
    expect(HaleyStandardCommands.calculate('12 times 4'), '48.');
    expect(HaleyStandardCommands.calculate('5 miles to km'), contains('8.047'));
    expect(HaleyStandardCommands.calculate('the meaning of life'), isNull);

    DecoupledTask t(String status, String said) =>
        DecoupledTask(type: 'x', description: said, params: const {}, executionStatus: status, resultSummary: said);
    expect(MultiTaskDecouplerService.summarize([t('success', 'Added milk'), t('failed', 'I have no tool for "book a flight", so it was not done')]),
        '1 of 2 done. 1: Added milk. 2: I have no tool for "book a flight", so it was not done.');
    expect(MultiTaskDecouplerService.summarize([]), contains('nothing was done'));
  });
}
