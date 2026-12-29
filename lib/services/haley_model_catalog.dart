import 'dart:async';
import 'dart:convert';

import 'package:http/http.dart' as http;

import 'settings_service.dart';

/// What a provider says it offers for the key that was entered: the model list from its
/// OpenAI-style `/models` address. This is also the cheapest honest check that a key works:
/// it costs nothing and sends no words of the owner's.
final class HaleyModelCatalog {
  const HaleyModelCatalog._();

  /// Injected in tests.
  static http.Client Function() clientForTest = http.Client.new;

  /// The model names, sorted, or [problem] in plain words. Never throws. [refused]: the service
  /// turned the key down. [proved]: the key itself was accepted. Some services list their models
  /// to anyone, which says nothing about a key, so a list is also asked for without it.
  static Future<({List<String> models, Map<String, double> prices, List<String> imageReaders, String? problem, bool refused, bool proved})> list({
    required String baseUrl,
    required String key,
    bool? online,
    bool visionOnly = false,
  }) async {
    if (!(online ?? SettingsService.instance.onlineAllowed)) {
      return (models: const <String>[], prices: const <String, double>{}, imageReaders: const <String>[], problem: 'Online features are off, so I did not connect.', refused: false, proved: false);
    }
    final base = baseUrl.trim().replaceAll(RegExp(r'/+$'), '');
    final uri = Uri.tryParse('$base/models');
    if (base.isEmpty || uri == null || !uri.hasScheme || uri.host.isEmpty) {
      return (models: const <String>[], prices: const <String, double>{}, imageReaders: const <String>[], problem: 'That address is not complete.', refused: false, proved: false);
    }
    final client = clientForTest();
    try {
      final headers = {
        if (key.trim().isNotEmpty) 'Authorization': 'Bearer ${key.trim()}',
        'Accept': 'application/json',
      };
      final res = await (visionOnly
          ? client.send(http.Request('GET', uri)
              ..headers.addAll(headers)
              ..followRedirects = false).then(http.Response.fromStream)
          : client.get(uri, headers: headers)).timeout(const Duration(seconds: 15));
      // Google answers a wrong key with 400 and says so in words.
      if (res.statusCode == 401 || res.statusCode == 403 || (res.statusCode == 400 && res.body.toLowerCase().contains('api key'))) {
        return (models: const <String>[], prices: const <String, double>{}, imageReaders: const <String>[], problem: 'That key was not accepted.', refused: true, proved: false);
      }
      if (res.statusCode == 429) {
        return (models: const <String>[], prices: const <String, double>{}, imageReaders: const <String>[], problem: 'The provider says this key is out of credit or over its limit.', refused: false, proved: false);
      }
      if (res.statusCode != 200) {
        return (models: const <String>[], prices: const <String, double>{}, imageReaders: const <String>[], problem: 'The provider answered with an error (${res.statusCode}).', refused: false, proved: false);
      }
      final body = jsonDecode(utf8.decode(res.bodyBytes));
      final data = body is Map ? body['data'] : body;
      final ids = <String>{
        if (data is List)
          for (final m in data)
            if (m is Map && m['id'] is String && (m['id'] as String).isNotEmpty) m['id'] as String,
      }.toList()
        ..sort();
      // Some services say what each model costs: words in plus words out.
      double? cost(Object? m) {
        if (m is! Map || m['pricing'] is! Map) return null;
        final p = m['pricing'] as Map;
        final a = double.tryParse('${p['prompt']}'), b = double.tryParse('${p['completion']}');
        return a == null || b == null || a <= 0 ? null : a + b;
      }
      final prices = <String, double>{
        if (data is List)
          for (final m in data)
            if (cost(m) case final c?) '${(m as Map)['id']}': c,
      };
      // The provider must explicitly advertise image input AND text output.
      // An ID, support for generating images, or generic chat readiness is not
      // evidence that the model can describe an image.
      final imageReaders = <String>{
        if (data is List)
          for (final m in data)
            if (m is Map && m['id'] is String && ids.contains(m['id']))
              if (m['architecture'] case final Map architecture)
                if (architecture['input_modalities'] case final List input)
                  if (architecture['output_modalities'] case final List output)
                    if (input.contains('image') && output.contains('text')) m['id'] as String,
      }.toList()
        ..sort();
      if (ids.isEmpty) return (models: ids, prices: prices, imageReaders: imageReaders, problem: 'Connected, but the provider listed no models.', refused: false, proved: false);
      var proved = key.trim().isEmpty;
      if (!proved && !visionOnly) {
        try {
          final open = await client.get(uri, headers: {'Accept': 'application/json'}).timeout(const Duration(seconds: 10));
          proved = open.statusCode == 401 || open.statusCode == 403 || open.statusCode == 400;
        } on Object {
          // not known: the first real answer will tell
        }
      }
      return (models: ids, prices: prices, imageReaders: imageReaders, problem: null, refused: false, proved: proved);
    } on TimeoutException {
      return (models: const <String>[], prices: const <String, double>{}, imageReaders: const <String>[], problem: 'The provider did not answer in time.', refused: false, proved: false);
    } on FormatException {
      return (models: const <String>[], prices: const <String, double>{}, imageReaders: const <String>[], problem: 'The provider sent something I could not read.', refused: false, proved: false);
    } on Object {
      return (models: const <String>[], prices: const <String, double>{}, imageReaders: const <String>[], problem: 'I could not reach the provider.', refused: false, proved: false);
    } finally {
      client.close();
    }
  }
}
