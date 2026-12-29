// There is one Haley (owner, Dec 12: "make sure it is not possible for multiple copies of Haley to
// open at the same time"). One activity shows in the open apps, Android keeps one of it, and every
// way to it goes through HaleyScreen.
import 'dart:io';
import 'package:flutter_test/flutter_test.dart';

void main() {
  final manifest = File('android/app/src/main/AndroidManifest.xml').readAsStringSync();
  final tags = [for (final m in RegExp(r'<activity\s[^>]*>').allMatches(manifest)) m[0]!];
  String? of(String tag, String name) => RegExp('android:$name="([^"]*)"').firstMatch(tag)?[1];

  test('Android keeps one of her screen, and only that one shows in the open apps', () {
    final seen = [for (final t in tags) if (of(t, 'excludeFromRecents') != 'true') t];
    expect(seen.map((t) => of(t, 'name')), ['.MainActivity']);
    expect(of(seen.single, 'launchMode'), 'singleTask');
    for (final t in tags) {
      if (t == seen.single) continue;
      expect(of(t, 'autoRemoveFromRecents'), 'true', reason: of(t, 'name'));
      expect(of(t, 'taskAffinity'), isNotEmpty, reason: '${of(t, 'name')}: an empty one could hold her screen in its hidden task');
    }
  });

  test('every way to her screen goes through HaleyScreen', () {
    final hers = RegExp(r'getLaunchIntentForPackage\((?:\w+(?:\(\))?\.)*(?:getPackageName\(\)|packageName)\)|MainActivity(?:::class|\.class)');
    final wrong = <String>[];
    for (final f in Directory('android/app/src').listSync(recursive: true).whereType<File>()) {
      if (!f.path.endsWith('.java') && !f.path.endsWith('.kt')) continue;
      final name = f.uri.pathSegments.last;
      // The move restarts the whole app, which clears her task first.
      if (const {'HaleyScreen.java', 'HaleyMove.kt', 'MainActivity.kt'}.contains(name) || f.path.contains('Test')) continue;
      for (final line in f.readAsLinesSync()) {
        if (hers.hasMatch(line) && !line.contains('activityInfo.packageName')) wrong.add('$name: ${line.trim()}');
      }
    }
    expect(wrong, isEmpty);
    final panel = File('android/app/src/main/java/com/local/haley/agent/HaleyAssistantSessionService.java').readAsStringSync();
    final main = File('android/app/src/main/kotlin/com/privateagent/private_agent/MainActivity.kt').readAsStringSync();
    expect(main, contains('HaleyScreen.only(this)'));
    expect(panel, contains('@Override public void startAssistantActivity(Intent intent)'));
    expect(panel, contains('if (HaleyScreen.is(getContext(), intent)) getContext().startActivity(HaleyScreen.one(intent));'));
  });
}
