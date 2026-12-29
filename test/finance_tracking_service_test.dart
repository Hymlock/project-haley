import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';

import '../lib/services/finance_tracking_service.dart';

void main() {
  late FinanceTrackingService service;
  late int requests;
  late String data;

  setUp(() {
    requests = 0;
    data =
        '{"bitcoin":{"usd":12345,"usd_24h_change":-2.5},'
        '"ethereum":{"usd":400,"usd_24h_change":1.5}}';
    service = FinanceTrackingService(
      client: MockClient((_) async {
        requests++;
        return http.Response(data, 200);
      }),
    );
  });

  test('spoken Marscoin cap never falls back to Bitcoin or a price', () async {
    final reply = await service.getQuoteForQuery(
      'Haley, can you check on the current cap of the Marscoin crypto currency?',
    );
    expect(reply, contains('cannot verify market capitalization'));
    expect(reply, isNot(contains('Bitcoin')));
    expect(requests, 0);
  });

  test(
    'known asset cap, FDV and circulating supply do not fetch prices',
    () async {
      for (final q in [
        'Bitcoin market cap',
        'BTC FDV',
        'BTC circulating supply',
      ]) {
        expect(await service.getQuoteForQuery(q), contains('cannot verify'));
      }
      expect(requests, 0);
    },
  );

  test('unsupported and partial symbols do not trigger a fallback', () async {
    for (final q in ['How much is Marscoin?', 'What does this method cost?']) {
      expect(await service.getQuoteForQuery(q), contains('requested asset'));
    }
    expect(requests, 0);
  });

  test(
    'two assets are ambiguous; a genuine price keeps the known route',
    () async {
      expect(
        await service.getQuoteForQuery('BTC or ETH price'),
        contains('Which coin'),
      );
      expect(requests, 0);
      expect(
        await service.getQuoteForQuery('BTC price'),
        contains('down 2.50%'),
      );
      expect(requests, 1);
    },
  );

  test('a missing price is not zero or another asset', () async {
    data =
        '{"bitcoin":{"usd":12345,"usd_24h_change":-2.5},"ethereum":{"usd_24h_change":1}}';
    expect(
      await service.getQuoteForQuery('ETH price'),
      'A current price for ETH is unavailable.',
    );
    expect(requests, 1);
  });
}
