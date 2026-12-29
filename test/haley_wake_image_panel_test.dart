import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:private_agent/services/wake_image_tool.dart';
import 'package:private_agent/widgets/haley_wake_image_panel.dart';

void main() {
  testWidgets('generated preview and numbered list are visible and dismissible', (
    tester,
  ) async {
    final tool = WakeImageTool();
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: Stack(
            fit: StackFit.expand,
            children: [
              const Center(child: Text('Assistant')),
              HaleyWakeImagePanel(tool: tool),
            ],
          ),
        ),
      ),
    );
    expect(find.byType(Image), findsNothing);
    tool.presentation.value = WakeImagePresentation(
      bytes: base64Decode(
        'iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAYAAAAfFcSJAAAACklEQVR4nGMAAQAABQABDQottAAAAABJRU5ErkJggg==',
      ),
    );
    await tester.pump();
    expect(find.byType(Image), findsOneWidget);
    expect(find.text('Generated image'), findsOneWidget);
    await tester.tap(find.byTooltip('Close image preview'));
    await tester.pump();
    expect(find.byType(Image), findsNothing);
    tool.presentation.value = const WakeImagePresentation(
      labels: ['White cat'],
    );
    await tester.pump();
    expect(find.text('1. White cat'), findsOneWidget);
    tool.clear();
    await tester.pump();
    expect(find.text('1. White cat'), findsNothing);
    expect(tester.takeException(), isNull);
  });
}
