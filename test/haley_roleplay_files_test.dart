import 'package:flutter_test/flutter_test.dart';
import 'package:private_agent/services/haley_file_actions.dart';

// Role-play wording: files asked for the way people say them.
void main() {
  test('file searches said loosely become file searches', () {
    final a = FileRequest.parse('Find the invoice I just downloaded')!;
    expect((a.op, a.query), ('search', 'invoice'));
    final b = FileRequest.parse('Where did that PDF go?')!;
    expect((b.op, b.extension, b.sort), ('search', 'pdf', 'recent'));
    final c = FileRequest.parse('Can you find a file with the words blue heron inside it?')
        ?? FileRequest.parse('find a file with the words blue heron inside it')!;
    expect((c.op, c.query, c.contents), ('search', 'blue heron', true));
    final d = FileRequest.parse('Look in my Documents folder for anything with garden in the name')!;
    expect((d.op, d.query), ('search', 'garden'));
    final e = FileRequest.parse("Open last month's budget sheet")!;
    expect((e.op, e.query, e.extension), ('search', 'budget', 'xlsx'));
    expect(FileRequest.parse('open a new document'), isNull);
    expect(FileRequest.parse('find a restaurant with outdoor seating'), isNull);
  });
}
