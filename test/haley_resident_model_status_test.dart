import 'package:flutter_test/flutter_test.dart';
import 'support/haley_both_ways.dart';

void main() {
  final binding = TestWidgetsFlutterBinding.ensureInitialized();
  test('both surfaces distinguish the verified resident model from the next file choice', () async {
    final h = await HaleyBothWays.start(binding, standIn: false);
    String? resident = 'nemotron';
    h.answers['haley/app_control.models'] = (_) => {'chat': 'gemma', 'preferred': 'auto', 'residentChat': resident};
    for (final run in [h.screen, h.card]) {
      await run('Which model are you using?');
      expect(h.spoken, contains('Loaded offline chat model: Nemotron.'));
      expect(h.spoken, contains('Next offline chat candidate: Gemma.'));
      expect(h.trace, isNot(contains('com.local.haley/embedded_chat.chatFull')));
    }
    resident = null;
    await h.card('Which model are you using?');
    expect(h.spoken, contains('do not have a verified offline chat model loaded'));
    expect(h.spoken, isNot(contains('Loaded offline chat model: Gemma')));
  });
}
