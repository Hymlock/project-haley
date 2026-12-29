import 'dart:async';

import 'package:flutter_test/flutter_test.dart';
import 'package:haley_pc/local_text_session.dart';
import 'package:haley_pc/windows_text_preview_launcher.dart';

void main() {
  test(
    'cancel during actual chat launcher preflight starts no helper',
    () async {
      final inputs = Completer<(String, String)>();
      final session = LocalTextSession(
        checkedWindowsChatBackend(
          verify: () => inputs.future,
          launch: (_, _) async => fail('Cancelled preflight must never launch'),
        ),
      );
      final reply = session.ask('Fixture');
      session.cancel();
      expect((await reply).status, LocalTextStatus.cancelled);
      expect((await session.ask('Too early')).status, LocalTextStatus.busy);
      inputs.complete(('verified helper', 'verified model'));
      await session.whenIdle;
    },
  );
}
