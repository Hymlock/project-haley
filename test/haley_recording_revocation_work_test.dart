import 'dart:async';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:private_agent/services/haley_media_studio.dart';
import 'package:private_agent/services/haley_recording_notes.dart';
import 'package:shared_preferences/shared_preferences.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  test('revoking recording notes stops additional model work before the next section', () async {
    SharedPreferences.setMockInitialValues({HaleyRecordingNotes.keyOn: true});
    final dir = await Directory.systemTemp.createTemp('haley-recording-revoke-fixture');
    addTearDown(() => dir.delete(recursive: true));
    final original = File('${dir.path}/synthetic.m4a');
    await original.writeAsBytes([3, 4, 5]);
    final started = Completer<void>();
    final first = Completer<String>();
    var modelCalls = 0;
    const response = 'SUMMARY: Fictional discussion.\nTODO: none';
    final notes = HaleyRecordingNotes(
      recordings: () async => [StudioItem(path: original.path, title: 'Synthetic',
        origin: 'recording', created: DateTime(2026, 12, 16))],
      transcribe: (_) async => (ok: true,
        text: List.filled(330, 'A fictional owner read a completely synthetic sentence. ').join()),
      chat: (_) {
        modelCalls++;
        if (modelCalls != 1) return Future.value(response);
        started.complete();
        return first.future;
      },
    );
    final work = notes.answer('turn the recording into notes');
    await started.future.timeout(const Duration(seconds: 3));
    await (await SharedPreferences.getInstance()).setBool(HaleyRecordingNotes.keyOn, false);
    first.complete(response);
    expect((await work)?.spoken, 'Recording notes are off.');
    expect(modelCalls, 1, reason: 'private output being hidden is not the same as stopping model work');
    expect(await File('${original.path}.notes.md').exists(), isFalse);
  });
}