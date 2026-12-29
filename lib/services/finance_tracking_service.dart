import 'dart:convert';
import 'package:http/http.dart' as http;

class CryptoQuote {
  final String name;
  final String symbol;
  final double priceUsd;
  final double change24h;

  const CryptoQuote({
    required this.name,
    required this.symbol,
    required this.priceUsd,
    required this.change24h,
  });
}

/// Real-time cryptocurrency and financial market tracker.
class FinanceTrackingService {
  FinanceTrackingService({http.Client? client})
    : _client = client ?? http.Client();
  static final FinanceTrackingService instance = FinanceTrackingService();

  final http.Client _client;

  /// Fetches live cryptocurrency quotes via public CoinGecko API.
  Future<List<CryptoQuote>> getTopCryptoQuotes() async {
    final url = Uri.parse(
      'https://api.coingecko.com/api/v3/simple/price?ids=bitcoin,ethereum,solana,binancecoin,ripple,dogecoin&vs_currencies=usd&include_24hr_change=true',
    );
    try {
      final resp = await _client.get(url).timeout(const Duration(seconds: 6));
      if (resp.statusCode == 200) {
        final data = jsonDecode(resp.body) as Map<String, dynamic>;
        final list = <CryptoQuote>[];

        void addIfPresent(String id, String name, String sym) {
          if (data.containsKey(id)) {
            final entry = data[id] as Map<String, dynamic>;
            final price = entry['usd'];
            final change = entry['usd_24h_change'];
            if (price is! num ||
                !price.isFinite ||
                price <= 0 ||
                change is! num ||
                !change.isFinite) {
              return;
            }
            list.add(
              CryptoQuote(
                name: name,
                symbol: sym,
                priceUsd: price.toDouble(),
                change24h: change.toDouble(),
              ),
            );
          }
        }

        addIfPresent('bitcoin', 'Bitcoin', 'BTC');
        addIfPresent('ethereum', 'Ethereum', 'ETH');
        addIfPresent('solana', 'Solana', 'SOL');
        addIfPresent('binancecoin', 'BNB', 'BNB');
        addIfPresent('ripple', 'XRP', 'XRP');
        addIfPresent('dogecoin', 'Dogecoin', 'DOGE');

        return list;
      }
    } catch (_) {}
    return [];
  }

  static const _symbols = <String, List<String>>{
    'BTC': ['bitcoin', 'btc'],
    'ETH': ['ethereum', 'eth'],
    'SOL': ['solana', 'sol'],
    'BNB': ['binance coin', 'bnb'],
    'XRP': ['ripple', 'xrp'],
    'DOGE': ['dogecoin', 'doge'],
  };

  /// Jarvis currently supports prices for selected assets, not market caps.
  /// Resolve the metric before fetching or speaking a number.
  Future<String> getQuoteForQuery(String query) async {
    final lower = query.toLowerCase().trim();
    if (RegExp(
      r'\b(?:market[- ]cap(?:italization)?|cap(?:italization)?|fdv|fully diluted(?: valuation)?|(?:circulating|total|max) supply)\b',
    ).hasMatch(lower)) {
      return 'This price tracker cannot verify market capitalization, valuation, or supply.';
    }

    final matches = _symbols.entries.where(
      (entry) => entry.value.any(
        (alias) => RegExp('\\b${RegExp.escape(alias)}\\b').hasMatch(lower),
      ),
    );
    if (matches.length != 1) {
      return matches.isEmpty
          ? 'This price tracker does not have a quote for the requested asset.'
          : 'Which coin should I check?';
    }
    final exactSymbol = matches.single.key;
    final quotes = await getTopCryptoQuotes();
    for (final quote in quotes) {
      if (quote.symbol != exactSymbol) continue;
      final price = quote.priceUsd;
      final change = quote.change24h;
      final precision = price >= 1 ? 2 : 4;
      final direction = change < 0 ? 'down' : 'up';
      return '${quote.name} (${quote.symbol}) is trading at \$${price.toStringAsFixed(precision)} USD, '
          '$direction ${change.abs().toStringAsFixed(2)}% in the last 24 hours.';
    }
    return 'A current price for $exactSymbol is unavailable.';
  }
}
