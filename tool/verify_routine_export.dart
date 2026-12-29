// Host verifier: generated image -> approved folder under the routine
// contracts. Fake SAF provider only. Run: dart run tool/verify_routine_export.dart
import 'dart:io';

import 'package:private_agent/services/routine_dispatch.dart';
import 'package:private_agent/services/routine_memory.dart';

var _passed = 0;
void check(bool ok, String what) {
  if (!ok) throw StateError('FAILED: $what');
  _passed++;
  stdout.writeln('ok  $what');
}

final class FakeSaf implements RoutineActuator {
  final held = <String>{'covers'}; // persisted tree-URI grants
  var latest = {'id': 'img7', 'format': 'png', 'sha': 'a' * 64};
  var lie = <String, Object?>{};
  final written = <String>[];

  @override
  Future<Set<String>> androidGrants() async =>
      {'media.generated.read', for (final g in held) 'folder:$g'};

  @override
  Future<StepEffect> perform(RoutineStep s) async {
    final folder = s.params['folderGrant'] as String;
    if (!held.contains(folder)) return const StepEffect(ok: false);
    final fmt = s.params['format'] as String;
    final same = fmt == latest['format'];
    final name = 'doc${written.length + 1}';
    written.add('$folder/$name.$fmt');
    return StepEffect(ok: true, receipt: 'content://tree/$folder/$name', observed: {
      'folderGrant': folder,
      'format': fmt,
      'documentUri': 'content://tree/$folder/$name',
      'bytesWritten': 1234,
      'sha256': same ? latest['sha'] : 'b' * 64,
      'sourceId': latest['id'],
      'sourceFormat': latest['format'],
      'sourceSha256': latest['sha'],
      'reencodeVerified': !same,
      'overwrote': false,
      ...lie,
    });
  }
}

Future<void> main() async {
  final dir = Directory.systemTemp.createTempSync('haley-export-');
  final saf = FakeSaf();
  final consents = RoutineConsents.open('${dir.path}/c.json')
    ..set('media.generated.read', true)
    ..set('folder:covers', true);
  final mem = RoutineMemory.open('${dir.path}/r.json');
  final conv = RoutineConversation(mem, consents, saf, () => 0);
  Future<String> runCovers() async {
    await conv.handle('run save cover');
    return conv.answer('yes', ConfirmationSource.dedicatedConfirmTurn);
  }

  try {
    mem.teach(
      name: 'save cover',
      phrases: ['save the latest generated image to covers'],
      observed: const [
        ObservedStep('export_generated_image',
            {'selector': 'latest', 'folderGrant': 'covers', 'format': 'png'},
            succeeded: true),
      ],
      grantedNow: await saf.androidGrants(),
      ownerApproved: true,
    );
    final rb = await conv.handle('run save cover');
    check(rb!.contains('latest generated image as png to folder covers'),
        'read-back names artifact, format and folder');
    check(await conv.answer('yes', ConfirmationSource.dedicatedConfirmTurn) == 'Done.' &&
        saf.written.single == 'covers/doc1.png', 'identical-bytes export accepted with receipt');

    saf.lie = {'sha256': 'c' * 64};
    check((await runCovers()).contains('did not report the expected result'),
        'byte hash differing from the artifact is a failure');
    saf.lie = {'overwrote': true};
    check((await runCovers()).contains('did not report'), 'overwriting an existing file is a failure');
    saf.lie = {'documentUri': '/sdcard/Haley/x.png'};
    check((await runCovers()).contains('did not report'), 'raw path instead of a SAF document is a failure');
    saf.lie = {'folderGrant': 'wallpapers'};
    check((await runCovers()).contains('did not report'), 'write to another folder is a failure');
    saf.lie = {};

    mem.correct(mem.routines.single.id,
        steps: [RoutineStep('export_generated_image',
            {'selector': 'latest', 'folderGrant': 'covers', 'format': 'jpg'})],
        note: 'jpg');
    check((await runCovers()) == 'Done.', 'corrected jpg export needs a verified re-encode');
    saf.lie = {'reencodeVerified': false};
    check((await runCovers()).contains('did not report'), 'unverified re-encode is a failure');
    saf.lie = {};

    saf.held.remove('covers'); // owner removed the folder grant in Android
    check((await conv.handle('run save cover'))!.contains('permission that is off'),
        'revoked Android folder grant blocks before read-back');
    saf.held.add('covers');
    consents.set('folder:covers', false);
    check((await conv.handle('run save cover'))!.contains('permission that is off'),
        'revoked Haley folder consent blocks too');

    stdout.writeln('\nAll $_passed export checks passed.');
  } finally {
    dir.deleteSync(recursive: true);
  }
}
