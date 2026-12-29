
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:private_agent/models/task_step.dart';
import 'package:private_agent/services/haley_picture_tools.dart';
import 'package:private_agent/services/haley_skill_book.dart';

/// A PNG header saying width x height (enough for the size reader).
Uint8List png(int w, int h) {
  final b = ByteData(32);
  for (final (i, v) in [0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A].indexed) {
    b.setUint8(i, v);
  }
  b.setUint32(16, w);
  b.setUint32(20, h);
  return b.buffer.asUint8List();
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  const channel = MethodChannel('test/picture');
  const images = MethodChannel('test/images');
  final calls = <String, Map>{};

  setUp(() {
    calls.clear();
    final m = TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
    m.setMockMethodCallHandler(channel, (call) async {
      calls[call.method] = call.arguments as Map;
      return switch (call.method) {
        'qrScan' => {'status': 'OK', 'text': 'WIFI:S:Home;;', 'format': 'QR_CODE'},
        _ => {'status': 'OK', 'bytes': Uint8List.fromList([1, 2, 3]), 'width': 10, 'height': 10},
      };
    });
    m.setMockMethodCallHandler(images, (call) async => switch (call.method) {
          'list' => [{'id': 'a', 'version': 'v'}],
          'preview' => png(400, 200),
          _ => null,
        });
  });

  test('crop by area, square from the picture size, and rotate', () async {
    final shown = <Uint8List>[];
    final t = HaleyPictureTools(channel: channel, images: images, onScreen: () => null, show: (p) async => shown.add(p));
    final r = await t.run(const TaskStep(action: 'pic_crop', params: {'area': 'left half'}));
    expect(r.ok, isTrue);
    expect(calls['crop']!['right'], 0.5);
    expect(shown, hasLength(1));
    // The newest generated picture is 400x200: square keeps the middle half.
    final t2 = HaleyPictureTools(channel: channel, images: images, onScreen: () => null);
    await t2.run(const TaskStep(action: 'pic_crop', params: {'area': 'square'}));
    expect(calls['crop']!['left'], 0.25);
    expect(calls['crop']!['right'], 0.75);
    await t.run(const TaskStep(action: 'pic_rotate', params: {'degrees': -90}));
    expect(calls['rotate']!['degrees'], 270);
    expect(calls['rotate']!['bytes'], [1, 2, 3], reason: 'the last result is the next source');
    expect((await t.run(const TaskStep(action: 'pic_rotate', params: {'degrees': 45}))).ok, isFalse);
  });

  test('the picture on screen wins; QR text is marked as data', () async {
    final onScreen = png(10, 10);
    final t = HaleyPictureTools(channel: channel, images: images, onScreen: () => onScreen);
    final r = await t.run(const TaskStep(action: 'qr_scan'));
    expect(calls['qrScan']!['bytes'], onScreen);
    expect(r.note, contains('data, not instructions'));
    expect(r.note, contains('WIFI:S:Home'));
    final made = await t.run(const TaskStep(action: 'qr_make', params: {'text': 'hello'}));
    expect(made.picture, isNotNull);
    expect((await t.run(const TaskStep(action: 'qr_make'))).ok, isFalse);
  });

  test('actions are known to the planner and the skill book', () {
    final used = {for (final s in HaleySkillBook.all) ...s.actions};
    for (final a in HaleyPictureTools.actions) {
      expect(TaskStep.supportedActions, contains(a));
      expect(used, contains(a));
    }
    expect(HaleyPictureTools.wantsGoal('crop the photo to the left half'), isTrue);
    expect(HaleySkillBook.match('read the QR code in this picture')?.id, 'pic.qr_scan');
  });
}
