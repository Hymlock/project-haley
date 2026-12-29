import 'dart:async';

import 'package:flutter_test/flutter_test.dart';
import 'package:private_agent/services/haley_account_route.dart';
import 'package:private_agent/services/haley_first_slice.dart';
import 'package:private_agent/services/haley_intercepts.dart';

class _Account extends HaleyAccountRoute {
  final entered = Completer<void>();
  final reply = Completer<HaleyTurnResult?>();
  final attempts = <(String, bool)>[];
  var cleared = 0;
  @override
  Future<HaleyTurnResult?> answer(String said, {bool withoutScreen = false}) {
    attempts.add((said, withoutScreen));
    entered.complete();
    return reply.future;
  }

  @override
  void clearContext() => cleared++;
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  final previous = HaleyAccountRoute.instance;
  late _Account account;
  setUp(() => HaleyAccountRoute.instance = account = _Account());
  tearDown(() => HaleyAccountRoute.instance = previous);

  for (final card in [false, true]) {
    test('account result preserves the exact private response for card=$card', () async {
      final result = answerSharedAccount('synthetic status', withoutScreen: card);
      await account.entered.future;
      account.reply.complete(const HaleyTurnResult('Still connected', result: {
        'privateRead': true, 'launch': 'synthetic-handoff', 'words': 'synthetic task',
      }));
      expect((await result)?.result?['launch'], 'synthetic-handoff');
      expect(account.attempts, [('synthetic status', card)]);
      expect(account.cleared, 0);
    });

    test('ended account result has no private words or handoff for card=$card', () async {
      var active = true;
      final result = answerSharedAccount('synthetic status', withoutScreen: card, active: () => active);
      await account.entered.future;
      active = false;
      account.reply.complete(const HaleyTurnResult('Synthetic private contents',
          result: {'privateRead': true, 'launch': 'synthetic-handoff'}));
      final outcome = await result;
      expect(outcome?.spoken, 'That account request ended.');
      expect(outcome?.result, {'privateRead': true});
      expect(account.attempts, [('synthetic status', card)]);
      expect(account.cleared, 1);
    });
  }

  test('inactive turn never starts account operation', () async {
    final result = await answerSharedAccount('synthetic status', withoutScreen: true, active: () => false);
    expect(result?.result, {'privateRead': true});
    expect(account.attempts, isEmpty);
  });
}
