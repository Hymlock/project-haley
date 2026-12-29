import 'package:flutter_test/flutter_test.dart';
import 'package:private_agent/services/haley_account_route.dart';

import 'haley_both_ways.dart';

const sampleTelegramPair = 'pair Telegram';

final class RegisterTelegramFixture {
  final opened = <String>[];
  Future<void> Function(String)? _show;

  void seed() {
    opened.clear();
    _show = HaleyAccountRoute.showService;
    HaleyAccountRoute.showService = (row) async {
      opened.add(row);
    };
  }

  String verify(HaleyBothWays h, {required bool wake}) {
    try {
      if (wake) {
        expect(h.result['launch'], 'haley-app');
        expect(h.result['words'], sampleTelegramPair);
        expect(opened, isEmpty);
      } else {
        expect(opened, ['service:telegram']);
        expect(
          h.spoken,
          isEmpty,
          reason: 'account replies stay out of transcript',
        );
        expect(h.spokenLocally, contains('Connected accounts'));
      }
      expect(h.trace.where((event) => event.contains('telegram')), isEmpty);
      return 'telegram-setup-handoff';
    } finally {
      HaleyAccountRoute.showService = _show;
      HaleyAccountRoute.instance.clearContext();
    }
  }
}
