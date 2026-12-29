import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:private_agent/services/haley_file_actions.dart';
import 'package:private_agent/services/haley_files.dart';
import 'package:shared_preferences/shared_preferences.dart';

/// B25 step 3: every Files change ends in one typed outcome, the same for voice and touch.
class _Files extends HaleyFiles {
  _Files(this.fail) : super(channel: const MethodChannel('test/file-outcome'));
  final Object? Function(String path) fail;
  final done = <String>[];
  @override
  Future<Object?> execute(String op, String path, {String? to, String? query, String? extension,
      bool contents = false, bool includeNames = false, bool confirmed = false, bool choose = false}) async {
    final f = fail(path);
    if (f != null) throw f;
    done.add(path);
    return op == 'trash' ? 'ticket-$path' : null;
  }
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  setUp(() => SharedPreferences.setMockInitialValues({}));
  final steps = <FileAction>[
    (op: 'copy', path: 'Download/a.txt', to: 'Notes/a.txt'),
    (op: 'copy', path: 'Download/b.txt', to: 'Notes/b.txt'),
  ];

  test('done names every step', () async {
    final out = await HaleyFileActions(_Files((_) => null)).run(steps);
    expect(out.kind, FileOutcomeKind.done);
    expect((out.count, out.total), (2, 2));
  });

  test('a refusal after one step is partly done, with the count', () async {
    final out = await HaleyFileActions(_Files((p) => p.endsWith('b.txt') ? PlatformException(code: 'x', message: 'No room.') : null)).run(steps);
    expect(out.kind, FileOutcomeKind.partly);
    expect(out.count, 1);
    expect(out.spoken, '1 of 2 completed. No room.');
  });

  test('locked or no access is denied, and nothing was done', () async {
    final out = await HaleyFileActions(_Files((_) => PlatformException(code: 'LOCKED', message: 'Unlock to use Files.'))).run(steps);
    expect(out.kind, FileOutcomeKind.denied);
    expect(out.count, 0);
  });

  test('no answer from Android for a started step is uncertain, never failed', () async {
    final out = await HaleyFileActions(_Files((p) => p.endsWith('b.txt') ? StateError('channel gone') : null)).run(steps);
    expect(out.kind, FileOutcomeKind.uncertain);
    expect(out.spoken, contains('could not tell whether b.txt changed'));
  });

  test('confirmed still throws for anything but done', () async {
    final a = HaleyFileActions(_Files((_) => PlatformException(code: 'x', message: 'No room.')));
    expect(() => a.confirmed(steps), throwsStateError);
  });
}
