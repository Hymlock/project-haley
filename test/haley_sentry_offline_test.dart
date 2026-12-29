// Sentry, from the movement to the deleted photo, with Online off (owner, Dec 13).
import 'dart:async';

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:private_agent/services/haley_experience.dart';
import 'package:private_agent/services/haley_document_tools.dart';
import 'package:private_agent/services/haley_output_history.dart';
import 'package:private_agent/services/haley_photo_search.dart';
import 'package:private_agent/services/haley_photo_trash.dart';
import 'package:private_agent/services/sentry_service.dart';
import 'package:private_agent/services/settings_service.dart';
import 'package:shared_preferences/shared_preferences.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  final messenger = TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
  const port = MethodChannel('com.privateagent/accessibility');
  final sentry = SentryService.instance;
  late List<String> said;
  late List<Uint8List?> sent;

  setUp(() {
    SharedPreferences.setMockInitialValues({});
    said = [];
    sent = [];
    sentry
      ..cameraAllowed = (() async => true)
      ..say = ((w) async => said.add(w))
      ..send = ((chat, photo, caption) async => sent.add(photo));
  });

  Future<void> moves({required bool kept}) => sentry.handleNativeCall(
      MethodCall('onSentryMovementDetected', {'at': 1, 'jpeg': kept ? Uint8List.fromList([1]) : null, 'kept': kept}));

  test('armed offline it warns, says where the photo is, and sends nothing', () async {
    final asked = <String>[];
    var native = false;
    messenger.setMockMethodCallHandler(port, (c) async {
      asked.add(c.method);
      if (c.method == 'startSentryMode') native = true;
      if (c.method == 'stopSentryMode') native = false;
      return c.method == 'isSentryArmed' ? native : true;
    });
    addTearDown(() => messenger.setMockMethodCallHandler(port, null));
    expect(SettingsService.instance.onlineAllowed, isFalse);
    expect(await sentry.armSentry(), isTrue);
    expect(said.single, isNot(contains('Camera permission')));
    await moves(kept: true);
    expect(said.last, contains('Movement detected'));
    expect(sentry.lastPhoto, contains("Haley's pictures"));
    expect(sent, isEmpty);
    expect(await sentry.disarmSentry(), isTrue);
    expect(asked, ['startSentryMode', 'stopSentryMode']);
    // Her screen closed and opened again while Android's side went on watching.
    native = true;
    await sentry.sync();
    expect(sentry.isArmed, isTrue);
    native = false;
    await sentry.sync();
    expect(sentry.isArmed, isFalse);
  });

  test('without the camera it still arms, and says so', () async {
    messenger.setMockMethodCallHandler(port, (c) async => true);
    addTearDown(() => messenger.setMockMethodCallHandler(port, null));
    sentry.cameraAllowed = () async => false;
    expect(await sentry.armSentry(), isTrue);
    expect(said.single, contains('Camera permission'));
    await moves(kept: false);
    expect(sentry.lastPhoto, 'No photo was taken.');
    await sentry.disarmSentry();
  });

  test('its photos are shown and deleted by voice, and nothing else is', () async {
    final history = HaleyOutputHistory();
    var items = [
      {'id': 'p3', 'version': 'v', 'label': 'Sentry photo Dec 13, 2.05.10 PM', 'createdAt': 3},
      {'id': 'cat', 'version': 'v', 'label': 'a white cat', 'createdAt': 2},
      {'id': 'p1', 'version': 'v', 'label': 'Sentry photo Dec 12, 9.00.00 AM', 'createdAt': 1},
    ];
    history.catalogCall = (channel, method, args) async {
      if (method == 'list') return items;
      if (method == 'preview') return Uint8List.fromList([1, 2]);
      items = [for (final i in items) if (i['id'] != args['id']) i];
      return true;
    };
    final shown = <String>[];
    HaleyPhotoSearch.showOnTable = (p) async => shown.addAll([for (final x in p) x.label]);
    addTearDown(() => HaleyPhotoSearch.showOnTable = null);
    final locked = await runZoned(() => history.sentryAnswer('show me the sentry photos'), zoneValues: {HaleyExperience.lockedZoneKey: true});
    expect(locked!.spoken, contains('Unlock'));
    expect(shown, isEmpty);
    for (final words in ['Show me the Sentry photos.', 'what did sentry see', 'open the sentry mode pictures']) {
      shown.clear();
      await history.sentryAnswer(words);
      expect(shown, hasLength(2), reason: words);
    }
    shown.clear();
    await history.sentryAnswer('show the last sentry photo');
    expect(shown, ['Sentry photo Dec 13, 2.05.10 PM']);

    expect((await history.sentryAnswer('delete all the sentry photos'))!.spoken, contains('these 2 Sentry photos'));
    expect(items, hasLength(3), reason: 'nothing goes before a yes');
    final yes = await HaleyDocumentTools.instance.ownerReply('yes');
    expect(yes!.spoken, 'Deleted all 2.');
    expect([for (final i in items) i['id']], ['cat']);
    expect((await history.sentryAnswer('show the sentry photos'))!.spoken, 'Sentry has not kept any photos.');
  });

  test('arming words and other photos are left to their own answers', () {
    for (final t in ['arm sentry mode', 'sentry mode', 'what is sentry mode', 'show my photos', 'delete my last photo']) {
      expect(HaleyOutputHistory.wantsSentry(t), isFalse, reason: t);
    }
    expect(HaleyPhotoTrash.instance.wants('delete the sentry photos'), isFalse);
    expect(SentryWords.askOf('show the sentry photos'), isNull);
  });
}
