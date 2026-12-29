import 'package:flutter_test/flutter_test.dart';
import 'package:private_agent/services/haley_account_route.dart';
import 'package:private_agent/services/haley_accounts.dart';
import 'package:private_agent/services/haley_google_media.dart';
import 'package:private_agent/services/haley_permission_offer.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'support/haley_both_ways.dart';

final class _FakeLists extends HaleyGoogleMedia {
  var calls = 0;
  Future<void> Function()? whileReading;
  List<YouTubeList> playlists = [];
  @override
  Future<({List<YouTubeList> items, String? error})> youtube({
    required bool subscriptions,
    int limit = 25,
  }) async {
    calls++;
    await whileReading?.call();
    return (items: playlists, error: null);
  }
}

void main() {
  final binding = TestWidgetsFlutterBinding.ensureInitialized();
  for (final wake in [false, true]) {
    for (final (online, accounts) in [
      (false, true),
      (true, false),
      (true, true),
    ]) {
      final enabled = online && accounts;
      test(
        'YouTube switch and exact selection (wake=$wake online=$online accounts=$accounts)',
        () async {
          final h = await HaleyBothWays.start(binding, standIn: false);
          final prefs = await SharedPreferences.getInstance();
          await prefs.setBool(HaleyAccounts.onlineKey, online);
          await prefs.setBool(HaleyAccounts.keyOn, accounts);
          final fake = _FakeLists();
          final opens = <Uri>[];
          final old = HaleyAccountRoute.instance;
          HaleyAccountRoute.instance = HaleyAccountRoute(
            google: fake,
            open: (uri) async {
              opens.add(uri);
              return true;
            },
          );
          addTearDown(() {
            HaleyAccountRoute.instance.clearContext();
            HaleyAccountRoute.instance = old;
          });
          Future<void> ask(String words) async {
            if (wake) {
              await h.card(words);
            } else {
              await h.screen(words);
            }
          }

          String heard() => h.spoken.isEmpty ? h.spokenLocally : h.spoken;
          if (!enabled) {
            for (final words in [
              'my youtube playlists',
              'play my practice mix playlist on youtube',
            ]) {
              await ask(words);
              expect(fake.calls, 0);
              expect(heard(), contains(HaleyPermissionOffer.question));
              expect(h.result['launch'], isNull);
              expect(opens, isEmpty);
            }
            return;
          }
          fake.playlists = [
            (id: 'PL_Synthetic_A', title: 'Practice Mix'),
            (id: 'PL_Synthetic_B', title: 'Practice Mix'),
          ];
          await ask('play my practice mix playlist on youtube');
          expect(heard().toLowerCase(), contains('left playback unchanged'));
          expect(heard().toLowerCase(), contains('choose the playlist in youtube'));
          expect(h.result['launch'], isNull);
          expect(opens, isEmpty);
          fake.playlists = [(id: 'PL_Synthetic_B', title: 'Practice Mix')];
          await ask('play my practice mix playlist on youtube');
          final exact = HaleyGoogleMedia.playlistLink('PL_Synthetic_B');
          if (wake) {
            expect(h.result['launch'], exact.toString());
          } else {
            expect(opens, [exact]);
          }
          expect(fake.calls, 2);
          fake.whileReading = () async {
            await prefs.setBool(HaleyAccounts.keyOn, false);
          };
          final openedBefore = opens.length;
          await ask('play my practice mix playlist on youtube');
          expect(h.result['launch'], isNull);
          expect(opens, hasLength(openedBefore));
          expect(fake.calls, 3);
        },
      );
    }
  }
}
