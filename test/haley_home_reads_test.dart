import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:private_agent/services/haley_files.dart';
import 'package:private_agent/services/haley_home_reads.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  const channel = MethodChannel('haley/headless_inbox');
  final messenger =
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;

  tearDown(() => messenger.setMockMethodCallHandler(channel, null));

  test(
    'email distinguishes missing permission, empty, and available alerts',
    () async {
      Map<String, Object> payload = {'status': 'needs_access'};
      messenger.setMockMethodCallHandler(channel, (call) async {
        if (call.method == 'unlocked') return true;
        expect(call.method, 'recent');
        return payload;
      });
      expect(
        await HaleyHomeReads.answer('Check my email.'),
        contains('Notification access'),
      );
      payload = {'status': 'locked'};
      expect(await HaleyHomeReads.answer('check my email'), contains('Unlock'));
      payload = {'status': 'ready', 'rows': const <Object>[]};
      expect(
        await HaleyHomeReads.answer('check my email'),
        contains('can’t check the mailbox'),
      );
      payload = {
        'status': 'ready',
        'rows': [{'title': 'Synthetic test notice', 'text': 'Synthetic body'}],
      };
      expect(
        await HaleyHomeReads.answer('check my email'),
        contains('Synthetic test notice'),
      );
      payload = {'status': 'unavailable'};
      expect(
        await HaleyHomeReads.answer('check my email'),
        contains('can’t read'),
      );
    },
  );

  test('texts are read out; a failure is never an empty inbox', () async {
    Map<String, Object> payload = {
      'status': 'ready', 'source': 'inbox',
      'rows': [
        {'sender': 'Sample One', 'body': 'Synthetic first', 'date': 2000},
        {'sender': 'Sample Two', 'body': 'Synthetic second', 'date': 1000},
      ],
    };
    messenger.setMockMethodCallHandler(channel, (call) async {
      if (call.method == 'unlocked') return true;
      expect(call.method, 'recentMessages');
      return payload;
    });
    expect(await HaleyHomeReads.answer('read my new messages'), allOf(contains('Synthetic first'), contains('Synthetic second')));
    expect(await HaleyHomeReads.answer('read my last text'), allOf(contains('Synthetic first'), isNot(contains('second'))));
    payload = {'status': 'needs_access'};
    expect(await HaleyHomeReads.answer('read my texts'), contains('Permissions'));
    payload = {'status': 'locked'};
    expect(await HaleyHomeReads.answer('any new messages'), contains('Unlock'));
    payload = {'status': 'ready', 'source': 'inbox', 'rows': const <Object>[]};
    expect(await HaleyHomeReads.answer('read my texts'), 'You have no text messages.');
    for (final other in ['read the message', 'text Bob', 'read my messages then play some music', 'show my chat history with Haley']) {
      expect(HaleyHomeReads.wantsMessages(other), isFalse, reason: other);
    }
  });

  test(
    'approved folder routes use existing native document and file listings',
    () async {
      final folder = HaleyFiles.instance.channel;
      final called = <String>[];
      var granted = true;
      messenger.setMockMethodCallHandler(folder, (call) async {
        called.add(call.method);
        if (!granted) throw PlatformException(code: 'FOLDER_REQUIRED');
        return {
          'items': [
            {
              'name': 'Synthetic.xlsx',
              'path': 'Synthetic.xlsx',
              'directory': false,
            },
          ],
        };
      });
      addTearDown(() => messenger.setMockMethodCallHandler(folder, null));
      expect(
        await HaleyHomeReads.answer('list my documents'),
        contains('Synthetic.xlsx'),
      );
      expect(
        await HaleyHomeReads.answer('what documents do I have?'),
        contains('Synthetic.xlsx'),
      );
      expect(
        await HaleyHomeReads.answer('what files do I have?'),
        contains('Synthetic.xlsx'),
      );
      expect(called, ['listSelectedFolder', 'listSelectedFolder', 'listTree']);
      granted = false;
      expect(
        await HaleyHomeReads.answer('list my documents'),
        contains('approved folder'),
      );
      expect(
        await HaleyHomeReads.answer('what files do I have'),
        contains('Permissions'),
      );
    },
  );

  test('an explicit approved-folder request never answers from shared storage', () async {
    final shared = <String>[];
    // One channel carries both: the approved folder (missing here) and shared storage.
    messenger.setMockMethodCallHandler(HaleyFiles.instance.channel, (call) async {
      if (const {'listSelectedFolder', 'listTree'}.contains(call.method)) throw PlatformException(code: 'FOLDER_REQUIRED');
      shared.add(call.method);
      return <Object?>[];
    });
    addTearDown(() => messenger.setMockMethodCallHandler(HaleyFiles.instance.channel, null));
    expect(await HaleyHomeReads.answer('list my documents in my approved folder'), contains('Permissions'));
    expect(shared, isEmpty);
    expect(await HaleyHomeReads.answer('what files do I have'), contains('Download has'));
    expect(shared, isNotEmpty, reason: 'a generic inventory may use the shared folders');
  });

  test('leaves write and mixed requests to the existing planner', () async {
    expect(await HaleyHomeReads.answer('draft an email'), isNull);
    expect(
      await HaleyHomeReads.answer('list my documents then write an email'),
      isNull,
    );
    expect(await HaleyHomeReads.answer('delete my files'), isNull);
  });
}
