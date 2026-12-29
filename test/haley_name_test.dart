// What a person can read never calls her by the name of the project she grew from (owner, Dec 13:
// a "JARVIS Tone" label built from an internal name). Only the licence credit may say it.
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:private_agent/services/personality_service.dart';

void main() {
  test('no label, title or message says the old name', () {
    final shown = RegExp(
        r'''(?:Text\(|TextSpan\(text:|(?:title|label|subtitle|tooltip|hintText|labelText|helperText|description|spoken|content|about|detail):)\s*(?:const )?(?:Text\()?\s*['"][^'"\n]*(?:jarvis|arc reactor|stark\b)''',
        caseSensitive: false);
    final rawName = RegExp(r'archetype\.name\.to');
    final bad = [
      for (final f in Directory('lib').listSync(recursive: true).whereType<File>())
        if (f.path.endsWith('.dart'))
          for (final m in [...shown.allMatches(f.readAsStringSync()), ...rawName.allMatches(f.readAsStringSync())]) '${f.path}: ${m[0]}',
    ];
    expect(bad, isEmpty);
    for (final f in Directory('android/app/src/main/res').listSync(recursive: true).whereType<File>()) {
      if (f.path.endsWith('.xml')) expect(RegExp(r'>[^<]*jarvis', caseSensitive: false).hasMatch(f.readAsStringSync().replaceAll(RegExp(r'<!--[\s\S]*?-->'), '')), isFalse, reason: f.path);
    }
    expect(PersonalityService.instance.archetypeLabel, 'Haley');
  });
}
