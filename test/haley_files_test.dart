import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:private_agent/services/haley_file_actions.dart';
import 'package:private_agent/services/haley_files.dart';
import 'package:private_agent/services/haley_picture_board.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  test(
    'uses the same library paths and distinguishes the library from Downloads',
    () {
      expect(FileRequest.parse('show my downloads')?.path, 'Download');
      expect(
        FileRequest.parse('how much space are my songs using')?.path,
        'Documents/Haley/Music',
      );
      final zip = FileRequest.parse('zip my Code folder')!;
      expect(
        [zip.op, zip.path, zip.to],
        ['zip', 'Documents/Haley/Code', 'Documents/Haley/Code.zip'],
      );
      expect(FileRequest.parse('find the PDF about taxes')?.extension, 'pdf');
      expect(FileRequest.parse('make a picture'), isNull);
    },
  );
  test(
    'planner cannot supply its own confirmation; mutation waits for owner',
    () async {
      final api = HaleyFiles();
      var calls = 0;
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .setMockMethodCallHandler(api.channel, (call) async {
            calls++;
            expect(call.method, 'rename');
            expect(call.arguments['to'], 'Download/b');
            return 'Download/b';
          });
      final request = FileRequest.planner({
        'op': 'rename',
        'path': 'Download/a',
        'to': 'Download/b',
        'confirmed': true,
      });
      final actions = HaleyFileActions(api);
      final steps = await actions.prepare(request);
      await expectLater(
        api.execute('rename', request.path, to: request.to),
        throwsStateError,
      );
      expect(calls, 0);
      await actions.confirmed(steps);
      expect(calls, 1);
    },
  );
  test(
    'latest batch uses real dates and avoids existing destination names',
    () async {
      final api = HaleyFiles();
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .setMockMethodCallHandler(api.channel, (MethodCall c) async {
            final dir = c.arguments['path'];
            return [
              for (final i in dir == 'Documents' ? [2] : [1, 3, 2, 4])
                {
                  'path': '$dir/p$i.jpg',
                  'name': 'p$i.jpg',
                  'modified': i,
                  'size': i,
                  'directory': false,
                },
            ];
          });
      final steps = await HaleyFileActions(api).prepare(
        FileRequest.parse('move the last three pictures to Documents')!,
      );
      expect(steps.map((s) => s.to), ['Documents/p3.jpg', 'Documents/p4.jpg']);
    },
  );
  test(
    'Files card can dock and reopen without a second card or an image editing surface',
    () {
      final board = HaleyPictureBoard(
        recent: (_) async => [],
        keep: (_, _) async => false,
      );
      board.showFiles('Download');
      board.minimize(board.front!);
      expect(board.front!.minimized, true);
      board.showFiles('DCIM');
      expect(board.cards.value.length, 1);
      expect(board.front!.minimized, false);
      expect(board.surface, isNull);
      expect(board.front!.filesPath, 'DCIM');
    },
  );
}
