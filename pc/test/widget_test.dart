import 'dart:io';
import 'package:haley_pc/link_settings.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:haley_pc/main.dart';

void main() {
  testWidgets('Windows shell uses Haley identity and reports its limits', (
    tester,
  ) async {
    await tester.pumpWidget(const HaleyApp());

    expect(find.text('Haley'), findsOneWidget);
    expect(find.text('Haley on Windows'), findsOneWidget);
    expect(find.text('Development preview'), findsOneWidget);
    expect(find.text('Local text model unavailable.'), findsOneWidget);
    if (Platform.isWindows) expect(find.byType(LinkSettings), findsOneWidget);
  });
}
