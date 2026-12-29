import 'package:flutter_test/flutter_test.dart';
import 'package:private_agent/models/task_step.dart';
import 'package:private_agent/services/task_executor.dart';

TaskStep step(String action, Map<String, dynamic> params) =>
    TaskStep(action: action, params: params, reasoning: '', isComplete: false);

void main() {
  test('the same failed action stops and asks on the second failure', () {
    final f = RepeatedFailure();
    expect(f.record(step('doc_open', {'name': 'a.xlsx'}), 'No file named a.xlsx.'), isNull);
    final stop = f.record(step('doc_open', {'name': 'a.xlsx'}), 'No file named a.xlsx.');
    expect(stop, contains('twice'));
    expect(stop, contains('No file named a.xlsx.'));
  });

  test('a different target is a different attempt', () {
    final f = RepeatedFailure();
    expect(f.record(step('doc_open', {'name': 'a.xlsx'}), null), isNull);
    expect(f.record(step('doc_open', {'name': 'b.xlsx'}), null), isNull);
    expect(f.record(step('doc_open', {'name': 'b.xlsx'}), null), contains('doc open'));
  });
}
