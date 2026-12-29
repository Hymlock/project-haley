import 'dart:ui' as ui;
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:private_agent/widgets/haley_sphere.dart';
import 'package:private_agent/widgets/haley_symbol.dart';

void main() {
  test('power and motion limits take precedence', () {
    expect(sphereTier(8, true, false), SphereTier.still);
    expect(sphereTier(2, false, false), SphereTier.still);
    expect(sphereTier(8, false, true), SphereTier.light);
    expect(sphereTier(8, false, false), SphereTier.full);
  });

  testWidgets('still mark needs no ticker and scales cleanly', (t) async {
    final bands = ValueNotifier<List<double>>([0, 0, 0]);
    await t.pumpWidget(
      MediaQuery(
        data: const MediaQueryData(disableAnimations: true),
        child: Center(
          child: RepaintBoundary(
            key: const Key('still'),
            child: SizedBox.square(
              dimension: 240,
              child: HaleySphere(
                color: const Color(0xff85dcff),
                speed: 1,
                listening: false,
                speaking: false,
                bands: bands,
              ),
            ),
          ),
        ),
      ),
    );
    expect(find.byType(HaleySymbol), findsOneWidget);
    expect(t.hasRunningAnimations, isFalse);
    await expectLater(
      find.byKey(const Key('still')),
      matchesGoldenFile('goldens/haley_still.png'),
    );
  });

  testWidgets(
    'runtime effect loads, draws and releases across motion changes',
    (t) async {
      final program = await t.runAsync(
        () => ui.FragmentProgram.fromAsset('shaders/haley.frag'),
      );
      expect(program, isNotNull);
      final bands = ValueNotifier<List<double>>([0, 0, 0]);
      Widget stage(bool listening) => MediaQuery(
        data: const MediaQueryData(),
        child: Center(
          child: SizedBox.square(
            dimension: 300,
            child: HaleySphere(
              color: Color(listening ? 0xff00eaff : 0xff9285ff),
              speed: listening ? 3 : 1,
              listening: listening,
              speaking: false,
              bands: bands,
            ),
          ),
        ),
      );
      await t.pumpWidget(stage(false));
      await t.pumpWidget(stage(true));
      bands.value = [.1, .7, .2];
      for (int i = 0; i < 25; i++) {
        await t.pump(const Duration(milliseconds: 32));
      }
      await t.pumpWidget(const SizedBox());
      expect(t.hasRunningAnimations, isFalse);
    },
  );
}
