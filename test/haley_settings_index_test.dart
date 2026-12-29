import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:private_agent/screens/settings/haley_settings_index.dart';
import 'package:private_agent/services/haley_app_control.dart';

void main() {
  test('every indexed setting has a spoken lookup without making a change', () {
    for (final row in haleySettings) {
      final command = HaleyAppControl.match('Find setting ${row.title}');
      expect(command, isA<OpenPage>(), reason: row.title);
      final lookup = command! as OpenPage;
      expect(lookup.page, AppPage.settings);
      expect(lookup.setting?.toLowerCase(), row.title.toLowerCase());
      expect(findHaleySettings(row.title), contains(row), reason: row.title);
      final sameTitle = haleySettings.where((s) => s.title == row.title).length;
      expect(exactHaleySetting(row.title), sameTitle == 1 ? row : null);
    }
    expect(HaleyAppControl.match('Turn on setting notification digest'), isNull);
    expect(exactHaleySetting('notifications'), isNull);
  });

  test('search reaches every switch and permission Haley has', () {
    final known = haleySettings.map((s) => s.title).toSet();
    final missing = <String>[];
    final words = r'''(?:const )?(?:Text\(\s*)?(?:'((?:[^'\\$]|\\.)*)'|"([^"$]*)")''';
    final switches = RegExp(r'(?:SwitchListTile|GlassSliderRow)\((?:(?!SwitchListTile|GlassSliderRow)[\s\S]){0,220}?(?:title|label):\s*' + words);
    final rows = RegExp(r'''(?:HaleySwitchRow|_RouteSwitch)\((?:\s*id: '[^']*',\s*title:)?\s*''' + words);
    // Their switches are about one thing on that page, not settings to look for.
    const own = ['haley_connections_section', 'haley_ai_providers', 'haley_service_sheet', 'haley_connector_sheet', 'haley_model_guide', 'haley_sensors_screen', 'haley_rows', 'haley_move_screen'];
    for (final f in [...Directory('lib/screens').listSync(recursive: true), ...Directory('lib/widgets').listSync()].whereType<File>()) {
      if (own.any(f.path.contains)) continue;
      final s = f.readAsStringSync();
      for (final m in [...switches.allMatches(s), ...rows.allMatches(s)]) {
        final title = (m[1] ?? m[2] ?? '').replaceAll(r"\'", "'");
        if (title.isNotEmpty && !known.contains(title)) missing.add('${f.uri.pathSegments.last}: $title');
      }
    }
    final permissions = File('lib/services/permission_manager_service.dart');
    for (final m in RegExp(r"title: '([^']+)'").allMatches(permissions.readAsStringSync())) {
      if (!known.contains(m[1])) missing.add('permission: ${m[1]}');
    }
    expect(missing, isEmpty);
    expect(findHaleySettings('wake').first.title, 'Wake phrase');
    expect(findHaleySettings('bubble').first.title, 'Floating Haley bubble');
    expect(findHaleySettings('dark theme').map((s) => s.title), contains('Light or dark'));
    expect(findHaleySettings('gmail').first.title, 'Connected accounts');
  });

  testWidgets('a setting found far down its page comes into view', (t) async {
    await t.pumpWidget(MaterialApp(
      home: HaleySettingInView(
        title: 'Line 70',
        child: Scaffold(body: ListView.builder(itemCount: 100, itemBuilder: (_, i) => SizedBox(height: 60, child: Text('Line $i.')))),
      ),
    ));
    await t.pumpAndSettle();
    expect(t.getTopLeft(find.text('Line 70.')).dy, inInclusiveRange(0, 300));
  });
}
