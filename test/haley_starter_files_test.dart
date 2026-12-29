import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:private_agent/services/haley_skill_book.dart';
import 'package:private_agent/services/haley_starter_files.dart';
import 'package:shared_preferences/shared_preferences.dart';

void main() {
  late Directory tmp;
  setUp(() {
    tmp = Directory.systemTemp.createTempSync('starter');
    SharedPreferences.setMockInitialValues({});
  });
  tearDown(() => tmp.deleteSync(recursive: true));

  const files = [
    StarterFile('SOUL.md', 'who', '# SOUL.md\nHaley'),
    StarterFile('USER.md', 'how', '# USER.md\nShort answers'),
    StarterFile('AGENT.md', 'work', '# AGENT.md\nProtocols'),
  ];

  test('export shares the three files, then removes the temporary copies', () async {
    final seen = <String, String>{};
    final s = HaleyStarterFiles(
      temp: () async => tmp,
      files: () => files,
      share: (paths) async {
        for (final p in paths) {
          seen[p.split(Platform.pathSeparator).last.split('/').last] = File(p).readAsStringSync();
        }
        return true;
      },
    );
    expect(await s.export(), contains('Shared'));
    expect(seen.keys, ['SOUL.md', 'USER.md', 'AGENT.md']);
    expect(seen['USER.md'], '# USER.md\nShort answers\n');
    expect(tmp.listSync(), isEmpty, reason: 'no copies stay on disk');
  });

  test('a cancelled share says so and still leaves nothing behind', () async {
    final s = HaleyStarterFiles(temp: () async => tmp, files: () => files, share: (_) async => false);
    expect(await s.export(), 'Nothing was shared.');
    expect(tmp.listSync(), isEmpty);
  });

  test('the introduction shows once', () async {
    final s = HaleyStarterFiles(files: () => files);
    expect(await s.introPending(), isTrue);
    await s.introSeen();
    expect(await s.introPending(), isFalse);
  });

  test('the skill book finds starter files', () {
    expect(HaleySkillBook.match('show my starter files')?.id, 'memory.starter_files');
  });
}
