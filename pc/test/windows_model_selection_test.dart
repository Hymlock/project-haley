import 'dart:async';

import 'package:flutter_test/flutter_test.dart';
import 'package:haley_pc/windows_model_selection.dart';

void main() {
  const good = r'C:\Models\good.gguf';
  const bad = r'C:\Models\bad.gguf';
  test('empty startup and picker cancel never verify or save', () async {
    final setup = WindowsModelSelection(
      read: () async => null,
      persist: (_) async => fail('must not write'),
      verify: (_) async => fail('must not verify'),
    );
    expect(await setup.restore(), WindowsModelSelectionResult.noSelection);
    expect(await setup.choose(null), WindowsModelSelectionResult.noSelection);
    expect(setup.verifiedPath, isNull);
  });

  test(
    'rejected replacement leaves last confirmed path and disk untouched',
    () async {
      String? saved;
      final setup = WindowsModelSelection(
        read: () async => saved,
        persist: (path) async => saved = path,
        verify: (path) async => path == good,
      );
      expect(await setup.choose(good), WindowsModelSelectionResult.ready);
      expect(await setup.choose(bad), WindowsModelSelectionResult.rejected);
      expect(await setup.choose(null), WindowsModelSelectionResult.noSelection);
      expect(setup.verifiedPath, good);
      expect(saved, good);
    },
  );

  test('restore rechecks a saved file, but does not rewrite it', () async {
    var filePresent = true;
    final setup = WindowsModelSelection(
      read: () async => good,
      persist: (_) async => fail('restore is read-only'),
      verify: (_) async => filePresent,
    );
    expect(await setup.restore(), WindowsModelSelectionResult.ready);
    filePresent = false;
    expect(await setup.restore(), WindowsModelSelectionResult.rejected);
    expect(setup.verifiedPath, isNull);
  });

  test(
    'one verification at a time, and failed save is not a model switch',
    () async {
      final verified = Completer<bool>();
      final setup = WindowsModelSelection(
        read: () async => good,
        persist: (_) async => throw const FormatException('save failed'),
        verify: (path) async => path == good ? true : verified.future,
      );
      expect(await setup.restore(), WindowsModelSelectionResult.ready);
      final request = setup.choose(bad);
      expect(await setup.restore(), WindowsModelSelectionResult.busy);
      expect(await setup.choose(good), WindowsModelSelectionResult.busy);
      verified.complete(true);
      expect(await request, WindowsModelSelectionResult.notSaved);
      expect(setup.verifiedPath, good);
    },
  );
}
