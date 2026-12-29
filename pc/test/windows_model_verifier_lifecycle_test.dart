import 'dart:async';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:haley_pc/pipe_local_text_backend.dart';
import 'package:haley_pc/windows_text_preview_launcher.dart';

class _Verifier implements TextPipeProcess {
  final exited = Completer<int>();
  int stops = 0;

  @override
  Future<int> get exitCode => exited.future;

  @override
  Stream<List<int>> get stdout => const Stream.empty();

  @override
  Stream<List<int>> get stderr => const Stream.empty();

  @override
  Future<void> sendAndClose(Uint8List body) async => expect(body, isEmpty);

  @override
  void stop() => stops++;
}

void main() {
  testWidgets('timed-out verifier does not release until its child exits', (
    tester,
  ) async {
    final child = _Verifier();
    bool? accepted;
    final result = settleWindowsModelVerifier(
      child,
      timeout: const Duration(seconds: 1),
    ).then((value) => accepted = value);
    await tester.pump(const Duration(seconds: 1));
    expect(child.stops, 1);
    expect(accepted, isNull);
    // Even if a late exit reports success, a timed-out job is not accepted.
    child.exited.complete(0);
    await tester.pump();
    expect(await result, isFalse);
    expect(child.stops, 1);
  });

  test('a silent verifier that exits successfully is accepted', () async {
    final child = _Verifier()..exited.complete(0);
    expect(await settleWindowsModelVerifier(child), isTrue);
    expect(child.stops, 0);
  });
}
