import 'dart:io';
import 'package:private_agent/services/haley_library.dart';

Future<void> main() async {
  final root = await Directory.systemTemp.createTemp('haley_collision_');
  try {
    for (final bridge in [false, true]) {
      final lib = HaleyLibrary(
        storageRoot: root,
        clock: () => DateTime(2026),
        writeBytes: bridge
            ? (path, bytes) async {
                await Future<void>.delayed(const Duration(milliseconds: 10));
                final file = await File(
                  '${root.path}/$path',
                ).create(exclusive: true);
                await file.writeAsBytes(bytes);
              }
            : null,
      );
      final saved = await Future.wait([
        for (var i = 0; i < 8; i++)
          lib.save(
            LibraryKind.documents,
            [i],
            'bin',
            prompt: bridge ? 'remote' : 'local',
          ),
      ]);
      if (saved.map((e) => e.name).toSet().length != 8) {
        throw StateError('Colliding names');
      }
      for (var i = 0; i < 8; i++) {
        if ((await saved[i].file.readAsBytes()).single != i) {
          throw StateError('Overwritten');
        }
      }
      stdout.writeln('PASS eight simultaneous saves, bridge=$bridge');
    }
  } finally {
    await root.delete(recursive: true);
  }
}
