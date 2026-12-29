import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:private_agent/services/haley_folder_ops.dart';

const _folder = MethodChannel('test/single-folder-review');
const _tree = 'content://fixture/tree/owner';
const _alternate = 'content://fixture/tree/other';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  final messenger =
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
  late String tree;
  late int generation;
  late bool writable;
  late String fileKey;
  late String destinationKey;
  late int writes;
  late List<MethodCall> changes;
  late int listings;

  setUp(() {
    tree = _tree;
    generation = 5;
    writable = true;
    fileKey = 'a' * 64;
    destinationKey = 'b' * 64;
    writes = 0;
    changes = [];
    listings = 0;
    messenger.setMockMethodCallHandler(_folder, (method) async {
      if (method.method == 'listTree') {
        listings++;
        return {
          'status': 'OK',
          'receiptTree': tree,
          'receiptGeneration': generation,
          'receiptWritable': writable,
          'total': 2,
          'more': false,
          'items': [
            {
              'path': 'Reviewed.txt',
              'directory': false,
              'size': 3,
              'writeKey': fileKey,
            },
            {
              'path': 'Target',
              'directory': true,
              'size': 0,
              'writeKey': destinationKey,
            },
          ],
        };
      }
      changes.add(method);
      final args = method.arguments as Map;
      if (method.method == 'applyBatchStep' &&
          (args['expectTree'] != tree ||
              args['expectGeneration'] != generation ||
              !writable ||
              (args['sourceDirectory'] == true ? destinationKey : fileKey) !=
                  args['sourceKey'] ||
              (args['toFolder'] == 'Target' &&
                  args['destKey'] != destinationKey))) {
        return {'status': 'FOLDER_CHANGED'};
      }
      writes++;
      return {'status': 'OK'};
    });
  });
  tearDown(() => messenger.setMockMethodCallHandler(_folder, null));

  test(
    'single-file rename does not ask for write approval on a read-only grant',
    () async {
      final ops = HaleyFolderOps(channel: _folder);
      writable = false;
      final review = await ops.prepareRename('Reviewed.txt', 'Renamed');
      expect(review.ok, isFalse);
      expect(review.waitForOwner, isFalse);
      expect(review.spoken, contains('Permissions'));
      expect(writes, 0);
    },
  );
  for (final change in ['tree', 'regrant', 'file']) {
    test(
      'single-file rename cannot follow a replaced $change after approval',
      () async {
        final ops = HaleyFolderOps(channel: _folder);
        final review = await ops.prepareRename('Reviewed.txt', 'Renamed');
        expect(review.waitForOwner, isTrue);
        if (change == 'tree') tree = _alternate;
        if (change == 'regrant') generation++;
        if (change == 'file') fileKey = 'c' * 64;
        final result = await ops.ownerReply(
          'yes',
          yes: (s) => s == 'yes',
          no: (s) => s == 'no',
        );
        expect(result!.ok, isFalse);
        expect(writes, 0);
      },
    );
  }

  for (final move in [false, true]) {
    test(
      'transfer preserves exact source and destination, move=$move',
      () async {
        final ops = HaleyFolderOps(channel: _folder);
        final review = await ops.prepareTransfer(
          'Reviewed.txt',
          'Target',
          move: move,
        );
        expect(review.waitForOwner, isTrue);
        expect(listings, 1);
        expect(changes, isEmpty);
        final result = await ops.ownerReply(
          'yes',
          yes: (s) => s == 'yes',
          no: (s) => s == 'no',
        );
        expect(result!.ok, isTrue);
        expect(writes, 1);
        expect(changes.single.method, 'applyBatchStep');
        expect(changes.single.arguments, {
          'path': 'Reviewed.txt',
          'toFolder': 'Target',
          'sourceKey': fileKey,
          'destKey': destinationKey,
          'expectTree': _tree,
          'expectGeneration': generation,
          'op': move ? 'movePath' : 'copyPath',
        });
      },
    );
    for (final change in ['destination', 'revoked']) {
      test(
        'transfer rejects a stale $change after approval, move=$move',
        () async {
          final ops = HaleyFolderOps(channel: _folder);
          expect(
            (await ops.prepareTransfer(
              'Reviewed.txt',
              'Target',
              move: move,
            )).waitForOwner,
            isTrue,
          );
          if (change == 'destination') destinationKey = 'd' * 64;
          if (change == 'revoked') writable = false;
          final result = await ops.ownerReply(
            'yes',
            yes: (s) => s == 'yes',
            no: (s) => s == 'no',
          );
          expect(result!.ok, isFalse);
          expect(writes, 0);
        },
      );
    }
  }
  test(
    'folder rename binds its directory identity; missing keys never stage',
    () async {
      final ops = HaleyFolderOps(channel: _folder);
      expect(
        (await ops.prepareRename('Target', 'Updated')).waitForOwner,
        isTrue,
      );
      expect(
        (await ops.ownerReply(
          'yes',
          yes: (s) => s == 'yes',
          no: (s) => false,
        ))!.ok,
        isTrue,
      );
      expect(changes.single.arguments, containsPair('sourceDirectory', true));
      expect(
        changes.single.arguments,
        containsPair('sourceKey', destinationKey),
      );
      fileKey = '';
      expect(
        (await ops.prepareRename('Reviewed.txt', 'Changed')).waitForOwner,
        isFalse,
      );
      expect(ops.hasPending, isFalse);
      expect(writes, 1);
    },
  );
}
