import 'package:flutter_test/flutter_test.dart';
import 'package:private_agent/services/haley_internet_offer.dart';
import 'package:private_agent/services/haley_questions.dart';
import 'package:private_agent/services/settings_service.dart';
import 'support/haley_both_ways.dart';

void main() {
  final binding = TestWidgetsFlutterBinding.ensureInitialized();
  for (final card in [false, true]) {
    test(
      '${card ? 'wake card' : 'screen'} accepts online approval only for the waiting request',
      () async {
        final h = await HaleyBothWays.start(binding, standIn: false);
        final settings = SettingsService.instance;
        await settings.init();
        var checks = 0;
        HaleyInternetOffer.reachabilityForTest = () async {
          checks++;
          return true;
        };
        addTearDown(() {
          HaleyInternetOffer.reachabilityForTest = null;
          HaleyQuestions.instance.clear();
        });
        const said = 'go online for that';
        Future<void> ask({void Function()? before}) async {
          if (card) {
            await h.card(said, before: before);
          } else {
            await h.screen(said, before: before);
          }
        }

        await ask();
        expect(settings.onlineAllowed, isFalse);
        expect(checks, 0);
        await ask(
          before: () => HaleyInternetOffer.instance.offer('what time is it'),
        );
        expect(settings.onlineAllowed, isTrue);
        expect(checks, 1);
        expect(h.spoken, contains('Online features are on'));
        expect(HaleyInternetOffer.instance.pending, isNull);
        await ask();
        expect(checks, 1);
      },
    );
  }
}
