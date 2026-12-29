// Record live Flutter accessibility trees of six deterministic test surfaces.
// No user screenshots, device messages or real account information in fixtures.
import 'dart:ui' as ui;
import 'package:flutter/material.dart';
import 'package:flutter/semantics.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:private_agent/services/haley_screen_help.dart';

void main() {
  for (final page in [
    ('settings', ['Display', 'Bluetooth'], 'tap Bluetooth'),
    ('gallery', ['Albums', 'Pictures'], 'tap Albums'),
    ('thread', ['Reply', 'Send'], 'tap Reply'),
    ('browser', ['Search', 'Menu'], 'tap Search'),
    ('player', ['Play', 'Queue'], 'tap Play'),
    ('Haley', ['edge glow', 'Unknown'], 'turn off your edge glow'),
  ]) {
    testWidgets('record and describe ${page.$1}', (tester) async {
      final toggle = page.$1 == 'settings' || page.$1 == 'Haley';
      final grid = page.$1 == 'gallery';
      final list = page.$1 == 'thread' || grid;
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: Column(
              children: [
                for (final label in page.$2)
                  Semantics(
                    container: true,
                    label: label,
                    button: !toggle,
                    toggled: toggle ? true : null,
                    onTap: () {},
                    child: const SizedBox(height: 44, width: 120),
                  ),
                if (list)
                  Expanded(
                    child: GridView.count(
                      crossAxisCount: grid ? 3 : 1,
                      children: [
                        for (int i = 0; i < 9; i++)
                          Semantics(
                            container: true,
                            label: 'Private row $i',
                            button: true,
                            onTap: () {},
                            child: const SizedBox.expand(),
                          ),
                      ],
                    ),
                  ),
                Semantics(
                  container: true,
                  enabled: false,
                  button: true,
                  label: 'Disabled',
                  child: const SizedBox.square(dimension: 44),
                ),
              ],
            ),
          ),
        ),
      );
      final controls = <Map<String, String>>[];
      final flags = <String>{};
      void record(SemanticsNode n, bool row) {
        final data = n.getSemanticsData();
        final inList = row || data.flagsCollection.hasImplicitScrolling;
        if (data.hasAction(ui.SemanticsAction.scrollUp)) flags.add('down');
        if (data.hasAction(ui.SemanticsAction.tap) && data.label.isNotEmpty) {
          if (inList) {
            flags.add(grid ? 'photo' : 'item');
          } else {
            controls.add({
              'name': data.label,
              'role': data.flagsCollection.isToggled == ui.Tristate.isTrue
                  ? 'on'
                  : 'button',
            });
          }
        }
        n.visitChildren((child) {
          record(child, inList);
          return true;
        });
      }

      record(tester.getSemantics(find.byType(Scaffold)), false);
      final r = HaleyScreenHelp.describe({
        'status': 'ok',
        'controls': controls,
        'flags': flags.toList(),
        'own': page.$1 == 'Haley',
      });
      expect(r.spoken, contains(page.$3));
      expect(r.display, contains(page.$3));
      expect(r.display, isNot(contains('Private row')));
      expect(r.display, isNot(contains('Disabled')));
      if (list) expect(r.display, contains(grid ? 'first photo' : 'first one'));
    });
  }
}
