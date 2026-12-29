// Writing tools switch: off by default, turns the text-menu entry on through haley/writing_tools.
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:private_agent/screens/settings/haley_writing_tools_tile.dart';

void main() {
  testWidgets('switch reads the real state and turns writing tools on', (tester) async {
    const ch = MethodChannel('test/writing_tools');
    var on = false;
    final calls = <String>[];
    tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(ch, (c) async {
      calls.add(c.method);
      if (c.method == 'set') on = (c.arguments as Map)['on'] == true;
      return on;
    });
    await tester.pumpWidget(const MaterialApp(home: Scaffold(body: HaleyWritingToolsTile(channel: ch))));
    await tester.pumpAndSettle();
    expect(tester.widget<SwitchListTile>(find.byType(SwitchListTile)).value, isFalse);
    await tester.tap(find.byType(Switch));
    await tester.pumpAndSettle();
    expect(calls, ['get', 'set']);
    expect(tester.widget<SwitchListTile>(find.byType(SwitchListTile)).value, isTrue);
  });

  testWidgets('without the channel the switch is disabled and honest', (tester) async {
    await tester.pumpWidget(const MaterialApp(home: Scaffold(body: HaleyWritingToolsTile(channel: MethodChannel('test/none')))));
    await tester.pumpAndSettle();
    expect(find.text('Not available in this build.'), findsOneWidget);
    expect(tester.widget<SwitchListTile>(find.byType(SwitchListTile)).onChanged, isNull);
  });
}
