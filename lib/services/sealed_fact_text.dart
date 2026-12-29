import 'dart:convert';

import 'package:crypto/crypto.dart';

/// A value table inside the existing authenticated snapshot. There is no
/// second file, key, or commit. Recompute reachability on each write so an
/// erased value cannot remain as an orphan. Old short-only stores stay v2.
abstract final class SealedFactText {
  static const inlineLimit = 200;
  // Wire limit for a fact, shared by both paired programs (link_merge.dart).
  static const maxLength = 4096;

  static String _id(String text) => sha256.convert(utf8.encode(text)).toString();

  static String encode(Map<String, Object?> snapshot) {
    final texts = <String, String>{};
    final packed = _map(snapshot, (entry) {
      final value = entry['value'];
      if (value is! String || value.length <= inlineLimit) return entry;
      if (value.length > maxLength) throw const FormatException('oversize fact');
      final key = _id(value);
      texts[key] = value;
      return {
        for (final e in entry.entries)
          if (e.key == 'value') 'textRef': key else e.key: e.value,
      };
    });
    return jsonEncode({...packed, if (texts.isNotEmpty) 'schema': 3, if (texts.isNotEmpty) 'factText': texts});
  }

  static Map<String, dynamic> decode(String encoded) {
    final root = jsonDecode(encoded) as Map<String, dynamic>;
    if (root['schema'] != 3) return root;
    final texts = root['factText'] as Map<String, dynamic>;
    if (texts.isEmpty) throw const FormatException('missing fact table');
    for (final e in texts.entries) {
      final text = e.value;
      if (text is! String || text.length <= inlineLimit || text.length > maxLength || _id(text) != e.key) {
        throw const FormatException('invalid fact text');
      }
    }
    final used = <String>{};
    final result = _map(root, (entry) {
      if (!entry.containsKey('textRef')) return entry;
      final key = entry['textRef'];
      if (key is! String || !texts.containsKey(key) || entry.containsKey('value')) {
        throw const FormatException('invalid fact reference');
      }
      used.add(key);
      // Preserve the canonical field order used by the outbox delta digest.
      return {
        for (final e in entry.entries)
          if (e.key == 'textRef') 'value': texts[key] else e.key: e.value,
      };
    });
    if (used.length != texts.length) throw const FormatException('unreferenced fact text');
    return result
      ..remove('factText')
      ..['schema'] = 2;
  }

  // Traverse only known fact locations. Do not rewrite arbitrary message,
  // attachment, or plugin maps merely because they contain a "value" key.
  static Map<String, dynamic> _map(
    Map<String, dynamic> root,
    Map<String, dynamic> Function(Map<String, dynamic>) fact,
  ) {
    Object? row(Object? item) {
      if (item is! Map) return item;
      if (item['subject'] is String && item['kind'] is String) {
        return fact(item.cast<String, dynamic>());
      }
      if (item['entries'] is List) {
        return {
          ...item,
          'entries': [for (final e in item['entries'] as List) row(e)],
        };
      }
      return item;
    }

    Object? rows(Object? value) => value is List ? [for (final e in value) row(e)] : row(value);
    Object? delta(Object? item) {
      if (item is! Map) return item;
      if (item['t'] == 'fact') return {...item, 'e': row(item['e'])};
      if ((item['t'] == 'layer' || item['t'] == 'row') && (item['k'] == 'tidyUndo' || item['k'] == 'past')) {
        return {...item, 'v': rows(item['v'])};
      }
      return item;
    }

    final layers = root['layers'];
    final outbox = root['outbox'];
    return {
      ...root,
      'entries': rows(root['entries']),
      if (layers is Map)
        'layers': <String, dynamic>{
          ...layers.cast<String, dynamic>(),
          for (final k in ['past', 'tidyUndo'])
            if (layers.containsKey(k)) k: rows(layers[k]),
        },
      if (outbox is Map && outbox['p'] is List)
        'outbox': {
          ...outbox,
          'p': [
            for (final op in outbox['p'] as List)
              if (op is Map && op['d'] is List)
                {
                  ...op,
                  'd': [for (final d in op['d'] as List) delta(d)],
                }
              else
                op,
          ],
        },
    };
  }
}
