import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:private_agent/screens/haley_shared_files_screen.dart';
import 'package:private_agent/services/haley_shared_files.dart';

void main() {
  testWidgets(
    'inbox removal waits for approval, with bulk limited to reviewed copies',
    (tester) async {
      const channel = MethodChannel('test/shared_file_removal');
      final bus =
          TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
      Map<String, Object> item(String id, String name) => {
        'id': id,
        'name': name,
        'mime': 'application/pdf',
        'size': 42,
        'at': 1,
      };
      final originals = [
        item('aaaaaaaaaaaa', 'sample.pdf'),
        item('bbbbbbbbbbbb', 'other.pdf'),
      ];
      final seen = <String>[];
      bus.setMockMethodCallHandler(channel, (call) async {
        if (call.method == 'list') return originals;
        if (call.method != 'remove') return null;
        final id = (call.arguments as Map)['id'] as String;
        seen.add(id);
        if (id == 'bbbbbbbbbbbb') return false;
        originals.removeWhere((file) => file['id'] == id);
        return true;
      });
      addTearDown(() => bus.setMockMethodCallHandler(channel, null));
      await tester.pumpWidget(
        MaterialApp(
          home: HaleySharedFilesScreen(
            files: HaleySharedFiles(channel: channel),
          ),
        ),
      );
      await tester.pumpAndSettle();
      await tester.tap(find.byTooltip('Remove sample.pdf'));
      await tester.pumpAndSettle();
      expect(seen, isEmpty);
      expect(find.text('Remove sample.pdf?'), findsOneWidget);
      await tester.tap(find.text('Cancel'));
      await tester.pumpAndSettle();
      expect(seen, isEmpty);

      await tester.tap(find.byTooltip('Remove all'));
      await tester.pumpAndSettle();
      expect(find.text('Remove 2 shared files?'), findsOneWidget);
      originals.add(item('cccccccccccc', 'arrived-later.pdf'));
      await tester.tap(find.widgetWithText(FilledButton, 'Remove'));
      await tester.pumpAndSettle();
      expect(seen, unorderedEquals(['aaaaaaaaaaaa', 'bbbbbbbbbbbb']));
      expect(find.text('Haley removed 1 of 2 shared copies.'), findsOneWidget);
      expect(find.text('arrived-later.pdf'), findsOneWidget);
    },
  );

  testWidgets('same-name copies are removed by ID, not by display name', (
    tester,
  ) async {
    const channel = MethodChannel('test/shared_file_duplicate_names');
    final bus =
        TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
    final providerOriginals = {
      'aaaaaaaaaaaa': 'first body',
      'bbbbbbbbbbbb': 'second body',
    };
    final inboxCopies = Map.of(providerOriginals);
    bus.setMockMethodCallHandler(channel, (call) async {
      if (call.method == 'list') {
        return [
          for (final id in inboxCopies.keys)
            {
              'id': id,
              'name': 'same.pdf',
              'mime': 'application/pdf',
              'size': 42,
              'at': id == 'aaaaaaaaaaaa' ? 2 : 1,
            },
        ];
      }
      if (call.method == 'remove') {
        return inboxCopies.remove((call.arguments as Map)['id']) != null;
      }
      return null;
    });
    addTearDown(() => bus.setMockMethodCallHandler(channel, null));
    await tester.pumpWidget(
      MaterialApp(
        home: HaleySharedFilesScreen(files: HaleySharedFiles(channel: channel)),
      ),
    );
    await tester.pumpAndSettle();
    expect(find.text('same.pdf'), findsNWidgets(2));
    await tester.tap(find.byTooltip('Remove same.pdf').first);
    await tester.pumpAndSettle();
    await tester.tap(find.widgetWithText(FilledButton, 'Remove'));
    await tester.pumpAndSettle();
    expect(find.text('same.pdf'), findsOneWidget);
    expect(inboxCopies, {'bbbbbbbbbbbb': 'second body'});
    expect(providerOriginals, {
      'aaaaaaaaaaaa': 'first body',
      'bbbbbbbbbbbb': 'second body',
    });
  });

  testWidgets('Shared media opens by the selected inbox ID, not the name', (
    tester,
  ) async {
    const channel = MethodChannel('test/shared_media_open');
    final bus =
        TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
    final paths = <String>[];
    bus.setMockMethodCallHandler(channel, (call) async {
      if (call.method == 'list') {
        return [
          {'id': 'aaaaaaaaaaaa', 'name': 'same.mp4', 'mime': 'video/mp4'},
          {'id': 'bbbbbbbbbbbb', 'name': 'same.mp4', 'mime': 'video/mp4'},
          {'id': 'cccccccccccc', 'name': 'photo.jpg', 'mime': 'image/jpeg'},
        ];
      }
      expect(call.method, 'mediaPath');
      paths.add(call.arguments['id'] as String);
      return null; // Expired/deleted copy; no playback may start.
    });
    addTearDown(() => bus.setMockMethodCallHandler(channel, null));
    await tester.pumpWidget(
      MaterialApp(
        home: HaleySharedFilesScreen(files: HaleySharedFiles(channel: channel)),
      ),
    );
    await tester.pumpAndSettle();
    final buttons = find.byTooltip('Open same.mp4 in Studio');
    expect(buttons, findsNWidgets(2));
    expect(find.byTooltip('Open photo.jpg in Studio'), findsNothing);
    await tester.tap(buttons.last);
    await tester.pumpAndSettle();
    expect(paths, ['bbbbbbbbbbbb']);
    expect(
      find.text('Haley could not open this audio or video in Studio.'),
      findsOneWidget,
    );
  });
}
