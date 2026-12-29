import 'dart:io';
import 'dart:typed_data';
import 'package:private_agent/services/haley_library.dart';

Future<void> main(List<String> args) async {
  final root = await Directory.systemTemp.createTemp('haley_scan_');
  try {
    final lib = HaleyLibrary(storageRoot: root);
    const kind = LibraryKind.documents;
    final folder = await lib.folder(kind).create(recursive: true);
    final data = Uint8List(4 * 1024 * 1024 + 1);
    for (var i = 0; i < 24; i++) {
      data.last = i;
      await File('${folder.path}/$i.bin').writeAsBytes(data);
    }
    final last = await File('${folder.path}/copy.bin').writeAsBytes(data);
    await last.setLastModified(DateTime.now().add(const Duration(minutes: 1)));
    final before = ProcessInfo.currentRss;
    final result = await lib.cleanupSuggestions();
    if (result.single.items.single.name != 'copy.bin') {
      throw StateError('Wrong duplicate');
    }
    stdout.writeln(
      'PASS 24 distinct, one exact duplicate; RSS delta ${ProcessInfo.currentRss - before}',
    );
  } finally {
    await root.delete(recursive: true);
  }
}
