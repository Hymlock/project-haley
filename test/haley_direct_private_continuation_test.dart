import 'dart:async';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:private_agent/services/haley_continuation.dart';
import 'package:private_agent/services/haley_live_camera.dart';

import 'support/haley_both_ways.dart';

class _NoCamera implements LiveCameraEngine {
  @override
  Future<Map<String, Object?>> call(String method, [Map<String, Object?> args = const {}]) async =>
      {'ok': false, 'status': 'CLOSED'};
}

class _VisibleCamera implements LiveCameraEngine {
  @override
  Future<Map<String, Object?>> call(String method, [Map<String, Object?> args = const {}]) async => {
    'ok': true,
    'previewRevision': 12,
    if (method == 'frame') 'image': Uint8List.fromList([1, 2, 3]),
  };
}

void main() {
  final binding = TestWidgetsFlutterBinding.ensureInitialized();

  test('a delayed private preview does not erase a newer public topic', () async {
    final h = await HaleyBothWays.start(binding, standIn: false);
    final started = Completer<void>(), answer = Completer<String>();
    haleyLiveCameraForTest = HaleyLiveCamera(engine: _VisibleCamera(), vision: (_, _) {
      started.complete();
      return answer.future;
    });
    addTearDown(() => haleyLiveCameraForTest = null);
    final request = h.screen('describe what you see', before: () async {
      await HaleyOpenTurn.write(request: 'Earlier synthetic request', reply: 'Old reply?',
          by: HaleyOpenTurn.card);
    });
    await started.future.timeout(const Duration(seconds: 2));
    final whileWaiting = await HaleyOpenTurn.read();
    final later = DateTime.now().add(const Duration(milliseconds: 10));
    await HaleyOpenTurn.write(request: 'Newer synthetic request', reply: 'Keep this request.',
        by: HaleyOpenTurn.card, asked: later);
    answer.complete('Private fixture result');
    await request;
    expect(whileWaiting, isNull);
    expect((await HaleyOpenTurn.read())?.request, 'Newer synthetic request');
  });

  for (final words in [
    'what macros do I have',
    'what workflows do I have',
    'how big is this file?',
    'how fast am I going?',
    "what's my IP address",
    'describe what you see',
  ]) {
    test('a direct private read ends the earlier shared follow-up: $words', () async {
      final h = await HaleyBothWays.start(binding, standIn: false);
      haleyLiveCameraForTest = HaleyLiveCamera(engine: _NoCamera());
      addTearDown(() => haleyLiveCameraForTest = null);
      await h.screen(words, before: () async {
        await HaleyOpenTurn.write(request: 'Synthetic earlier request',
            reply: 'Synthetic previous topic?', by: HaleyOpenTurn.card);
        expect((await HaleyOpenTurn.read())?.request, 'Synthetic earlier request');
      });
      expect(h.asked, isEmpty);
      expect(await HaleyOpenTurn.read(), isNull,
          reason: 'private words must not be stored and the old topic is no longer current');
      expect(await HaleyOpenTurn.lastReply(by: HaleyOpenTurn.card, own: 'Old local reply'), isEmpty);
    });
  }
}
