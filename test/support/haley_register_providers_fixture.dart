import 'package:flutter_test/flutter_test.dart';
import 'package:private_agent/services/haley_account_route.dart';

import 'haley_both_ways.dart';

const sampleProviderSetup = 'open settings and connect a provider';

final class RegisterProviderSetup {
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
        expect(h.result['words'], sampleProviderSetup);
        expect(opened, isEmpty);
      } else {
        expect(opened, [HaleyAccountRoute.providerSetupRow]);
        expect(
          h.spoken,
          isEmpty,
          reason: 'accounts stay out of the public transcript',
        );
        expect(h.spokenLocally, contains('Model selection'));
      }
      return 'provider-settings-handoff';
    } finally {
      HaleyAccountRoute.showService = _show;
      HaleyAccountRoute.instance.clearContext();
    }
  }
}
