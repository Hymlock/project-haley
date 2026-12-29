import 'package:flutter_test/flutter_test.dart';
import 'package:private_agent/pipeline_studio/studio_session.dart';
import 'package:private_agent/pipeline_studio/studio_voice.dart';
import 'package:shared_preferences/shared_preferences.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  test('spoken catalog labels add the exact input node on the Studio screen',
      () async {
    SharedPreferences.setMockInitialValues({});
    final studio = StudioSession(historyDir: () async => null)
      ..screenOpen = true;
    addTearDown(studio.dispose);
    await studio.load();
    final voice = StudioVoice(studio);
    for (final (phrase, type) in [
      ('add a pick a file step', 'in.file'),
      ('add a scan a page step', 'in.scan'),
      ('add a document step', 'in.document'),
    ]) {
      final before = studio.ordered.map((n) => n.id).toSet();
      final reply = await voice.handle(phrase);
      final added = studio.ordered.where((n) => !before.contains(n.id)).toList();
      expect(added, hasLength(1), reason: reply);
      expect(added.single.type, type);
    }
    expect(studio.running, isFalse);
  });
}
