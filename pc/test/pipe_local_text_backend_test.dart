import 'dart:async';
import 'dart:convert';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:haley_pc/local_text_session.dart';
import 'package:haley_pc/pipe_local_text_backend.dart';

final class _Child implements TextPipeProcess {
  final _out = StreamController<List<int>>();
  final _err = StreamController<List<int>>();
  final exit = Completer<int>();
  final sent = Completer<Uint8List>();
  int stops = 0;

  @override
  Stream<List<int>> get stdout => _out.stream;
  @override
  Stream<List<int>> get stderr => _err.stream;
  @override
  Future<int> get exitCode => exit.future;
  @override
  Future<void> sendAndClose(Uint8List body) async {
    sent.complete(Uint8List.fromList(body));
  }

  @override
  void stop() => stops++;

  void finish(List<int> body, int code) {
    _out.add(body);
    _err.add(utf8.encode('synthetic diagnostics to discard'));
    unawaited(_out.close());
    unawaited(_err.close());
    exit.complete(code);
  }
}

void main() {
  test(
    'one child receives UTF-8 stdin; stdout is decoded after clean exit',
    () async {
      final child = _Child();
      final session = LocalTextSession(PipeLocalTextBackend(() async => child));
      final pending = session.ask('synthetic café');
      expect(utf8.decode(await child.sent.future), 'synthetic café');
      child.finish(utf8.encode('réponse'), 0);
      expect(await pending, (
        status: LocalTextStatus.answered,
        text: 'réponse',
      ));
    },
  );

  test('nonzero exit and malformed stdout never surface a reply', () async {
    for (final item in [
      (utf8.encode('bogus success'), 1),
      (<int>[0xff], 0),
    ]) {
      final child = _Child();
      final session = LocalTextSession(PipeLocalTextBackend(() async => child));
      final pending = session.ask('fixture');
      await child.sent.future;
      child.finish(item.$1, item.$2);
      expect(await pending, (status: LocalTextStatus.unavailable, text: null));
    }
  });

  test('stdout exceeding the response cap stops the child once', () async {
    final child = _Child();
    final session = LocalTextSession(PipeLocalTextBackend(() async => child));
    final pending = session.ask('fixture');
    await child.sent.future;
    child.finish(List.filled(LocalTextSession.maxReplyBytes + 1, 65), 0);
    expect((await pending).status, LocalTextStatus.unavailable);
    expect(child.stops, 1);
  });

  test('Stop during file verification never starts a child', () async {
    final preflight = Completer<ProcessLaunch>();
    late bool Function() isCancelled;
    final child = _Child();
    var starts = 0;
    final session = LocalTextSession(
      PipeLocalTextBackend.afterVerification((callback) {
        isCancelled = callback;
        return preflight.future;
      }),
    );
    final request = session.ask('cancel synthetic speech during verification');
    expect(isCancelled(), isFalse);
    session.cancel();
    expect(isCancelled(), isTrue);
    expect((await request).status, LocalTextStatus.cancelled);
    expect(
      (await session.ask('wait for previous checks')).status,
      LocalTextStatus.busy,
    );
    preflight.complete(() async {
      starts++;
      return child;
    });
    await session.whenIdle;
    expect(starts, 0);
    expect(child.sent.isCompleted, isFalse);
    child.finish(const [], 0);
  });

  test(
    'cancellation during an in-progress spawn sends no bytes and waits for exit',
    () async {
      final spawn = Completer<TextPipeProcess>();
      final child = _Child();
      final session = LocalTextSession(
        PipeLocalTextBackend(() => spawn.future),
      );
      final pending = session.ask('discard during spawn');
      await Future<void>.delayed(Duration.zero);
      session.cancel();
      expect((await pending).status, LocalTextStatus.cancelled);
      spawn.complete(child);
      await Future<void>.delayed(Duration.zero);
      expect(child.sent.isCompleted, isFalse);
      expect(child.stops, 1);
      expect(
        (await session.ask('no overlapping job')).status,
        LocalTextStatus.busy,
      );
      child.finish(utf8.encode('stale'), 0);
      await Future<void>.delayed(Duration.zero);
    },
  );
}
