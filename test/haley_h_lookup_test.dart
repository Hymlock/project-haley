import 'package:flutter_test/flutter_test.dart';
import 'package:private_agent/services/ai_service.dart';
import 'package:private_agent/services/haley_look_up.dart';
import 'package:private_agent/services/settings_service.dart';
import 'package:shared_preferences/shared_preferences.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  setUp(() async {
    SharedPreferences.setMockInitialValues({});
    await SettingsService.instance.reloadFlags();
    await SettingsService.instance.setOnlineAllowed(true);
  });
  tearDown(() => SettingsService.instance.setOnlineAllowed(false));
  test(
    'commute binds one real destination without calling news or web',
    () async {
      final bound = HaleyLookUp.commuteRequest(
        'traffic to the airport tonight',
      )!;
      expect(bound.type, JarvisIntentType.commute);
      expect(bound.toolArg, 'airport');
      expect(HaleyLookUp.commuteRequest('tell me about traffic laws'), isNull);
      final seen = <String?>[];
      final answer = await HaleyLookUp.answer(
        bound,
        'traffic to the airport tonight',
        readCommute: (where) async {
          seen.add(where);
          return 'Synthetic drive time';
        },
        readNews: (_) async {
          fail('Not a news request');
        },
        search: (_) async {
          fail('Not a generic web search');
        },
      );
      expect(answer, 'Synthetic drive time');
      expect(seen, ['airport']);
    },
  );

  test(
    'the quick screen route preserves the online switch and explicit request boundary',
    () {
      for (final words in ['latest sports news', 'look up red barns']) {
        expect(HaleyLookUp.screenShortcut(words, onlineAllowed: false), isNull);
      }
      for (final words in [
        'what is a quasar',
        'tell me about owls',
        'how do I use my camera',
      ]) {
        expect(HaleyLookUp.screenShortcut(words, onlineAllowed: true), isNull);
      }
      final search = HaleyLookUp.screenShortcut(
        'search the web for red barns',
        onlineAllowed: true,
      );
      expect(search?.type, JarvisIntentType.webSearch);
      expect(search?.toolArg, 'red barns');
    },
  );

  test(
    'headline shortcut and intent dispatch use the same single news provider',
    () async {
      final intent = HaleyLookUp.screenShortcut(
        'latest sports news',
        onlineAllowed: true,
      )!;
      expect(intent.type, JarvisIntentType.news);
      final calls = <String>[];
      expect(
        await HaleyLookUp.answer(
          intent,
          'latest sports news',
          readNews: (topic) async {
            calls.add('news:$topic');
            return 'Synthetic headlines';
          },
          search: (_) async {
            fail('News should not make a second search');
          },
          onEvidence: () => calls.add('evidence'),
          respond: (evidence) async {
            calls.add('reply:$evidence');
            return 'One summary';
          },
        ),
        'One summary',
      );
      expect(calls, ['news:sports', 'evidence', 'reply:Synthetic headlines']);
    },
  );

  test('explicit web search sends the parsed topic only once', () async {
    final calls = <String>[];
    final intent = HaleyLookUp.screenShortcut(
      'look up red barns',
      onlineAllowed: true,
    )!;
    expect(
      await HaleyLookUp.answer(
        intent,
        'look up red barns',
        readNews: (_) async {
          fail('Web search should not fetch news');
        },
        search: (topic) async {
          calls.add(topic);
          return 'Synthetic web result';
        },
        respond: (evidence) async => evidence,
      ),
      'Synthetic web result',
    );
    expect(calls, ['red barns']);
  });
}
