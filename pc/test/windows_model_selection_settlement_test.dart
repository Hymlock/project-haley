import 'dart:async';

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:haley_pc/windows_model_selection.dart';

void main() {
  for (final saveSucceeds in [true, false]) {
    test('in-flight model save settles exactly once ($saveSucceeds)', () async {
      final entered = Completer<void>();
      final release = Completer<void>();
      var alive = true;
      var saved = 'existing.gguf';
      final calls = <String>[];
      final selection = WindowsModelSelection(
        read: () async => saved,
        verify: (_) async => true,
        persist: (path) async {
          calls.add(path);
          entered.complete();
          await release.future;
          if (!saveSucceeds) throw PlatformException(code: 'model_not_saved');
          saved = path;
        },
      );
      expect(await selection.restore(), WindowsModelSelectionResult.ready);
      final pending = selection.choose(
        'replacement.gguf',
        canUseSelection: () => alive,
      );
      await entered.future;
      alive = false;
      expect(
        await selection.choose('other.gguf'),
        WindowsModelSelectionResult.busy,
      );
      expect(await selection.restore(), WindowsModelSelectionResult.busy);
      expect(selection.verifiedPath, 'existing.gguf');
      release.complete();
      expect(
        await pending,
        saveSucceeds
            ? WindowsModelSelectionResult.ready
            : WindowsModelSelectionResult.notSaved,
      );
      final expected = saveSucceeds ? 'replacement.gguf' : 'existing.gguf';
      expect(saved, expected);
      expect(selection.verifiedPath, expected);
      expect(calls, ['replacement.gguf']);
      expect(await selection.restore(), WindowsModelSelectionResult.ready);
      expect(selection.verifiedPath, expected);
    });
  }
}
