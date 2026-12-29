import 'dart:async';

import 'package:flutter_test/flutter_test.dart';
import 'package:private_agent/services/haley_model_manager.dart';

void main() {
  const gb = 1024 * 1024 * 1024;
  var free = 6 * gb;
  HaleyModelManager mgr() => HaleyModelManager(memory: () async => MemoryInfo(availableBytes: free, lowMemory: false));

  test('one big model at a time; a voice job goes ahead of queued background jobs', () async {
    free = 6 * gb;
    final m = mgr();
    final order = <String>[];
    final gate = Completer<void>();
    final first = m.run(ModelKind.image, () async {
      order.add('image');
      await gate.future;
    });
    await Future<void>.delayed(Duration.zero);
    final bg = m.run(ModelKind.audio, () async => order.add('audio'));
    final voice = m.run(ModelKind.chat, () async => order.add('chat'), voice: true);
    await Future<void>.delayed(Duration.zero);
    expect(m.running, ModelKind.image);
    gate.complete();
    await Future.wait([first, bg, voice]);
    expect(order, ['image', 'chat', 'audio']);
  });

  test('no newcomer slips in during a hand-off', () async {
    free = 6 * gb;
    final m = mgr();
    var live = 0, peak = 0;
    Future<void> job() async {
      peak = ++live > peak ? live : peak;
      await Future<void>.delayed(const Duration(milliseconds: 1));
      live--;
    }
    final a = m.run(ModelKind.chat, job);
    final b = m.run(ModelKind.vision, job);
    await a;
    final c = m.run(ModelKind.audio, job);
    await Future.wait([b, c]);
    expect(peak, 1);
    expect(m.running, isNull);
  });

  test('low RAM refuses with a clear message and frees the slot', () async {
    free = 1 * gb;
    final m = mgr();
    await expectLater(m.run(ModelKind.chat, () async => 'x'), throwsA(isA<ModelBusy>().having((e) => e.message, 'm', contains('MB free'))));
    free = 6 * gb;
    expect(await m.run(ModelKind.vision, () async => 'ok'), 'ok');
  });
}
