import 'package:flutter_test/flutter_test.dart';
import 'package:private_agent/services/jarvis_service.dart';
import 'package:private_agent/models/task_history_entry.dart';

void main() {
  test('a failed goal that is not about the document does not blame the document', () {
    final said = JarvisService.goalReply(TaskStatus.failed, goal: 'play a rain sound');
    expect(said, isNot(contains('with the document')));
  });

  test('a failed document goal still says so', () {
    final said = JarvisService.goalReply(TaskStatus.failed, goal: 'change cell B3 in this spreadsheet');
    expect(said, contains('with the document'));
  });
}
