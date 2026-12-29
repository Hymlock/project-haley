import 'dart:convert';
import 'dart:math';

import 'package:crypto/crypto.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'haley_secrets.dart';

// "Forgetting is a memory too" (owner, Dec 6). Every forget is kept as its own record, with
// nothing readable in it: two keyed fingerprints of what was forgotten. When Haley's other
// device is paired later, a copy it made on its own is found by fingerprint and removed
// there too. The key lives in the phone's protected storage; without it the fingerprints
// say nothing, and a short fact cannot be confirmed by guessing.

class HaleyForgotten {
  const HaleyForgotten._();

  static const _store = 'haley_forgotten_v1';
  static const _keyName = 'forget_key';
  static const maxRecords = 5000;

  /// Version of the rule below; a record made under another rule is not compared.
  static const rule = 1;

  /// The one spelling of a memory that both devices compute: lower case, letters and digits
  /// only, single spaces. Pure Dart, the same on every platform.
  static String canonical(String text) => text
      .toLowerCase()
      .replaceAll(RegExp(r"[’'`]"), '')
      .replaceAll(RegExp(r'[^\p{L}\p{N}]+', unicode: true), ' ')
      .trim();

  static const _small = {
    'the', 'a', 'an', 'my', 'is', 'are', 'was', 'of', 'to', 'in', 'on', 'at', 'and', 'or', 'for', 'that', 'this', 'it',
    'i', 'me', 'your', 'you', 'with', 'as', 'be', 'by',
  };

  /// The same fact reworded or reordered: its meaningful words, sorted, once each.
  static String wordSet(String text) {
    final words = canonical(text).split(' ').where((w) => w.isNotEmpty && !_small.contains(w)).toSet().toList()..sort();
    return words.join(' ');
  }

  static String _mac(List<int> key, String text) => Hmac(sha256, key).convert(utf8.encode(text)).toString();

  /// The two fingerprints of one memory under [key].
  static ({String whole, String words}) prints(List<int> key, String subject, String value) =>
      (whole: _mac(key, 'w$rule:${canonical('$subject $value')}'), words: _mac(key, 's$rule:${wordSet('$subject $value')}'));

  /// This device's key, made on first use. Null when protected storage is not available;
  /// then nothing is recorded (a fingerprint without a secret key would be guessable).
  static Future<List<int>?> key() async {
    final have = await HaleySecrets.get(_keyName);
    if (have != null && have.isNotEmpty) {
      try {
        return base64Decode(have);
      } on FormatException {
        return null;
      }
    }
    final r = Random.secure();
    final made = [for (var i = 0; i < 32; i++) r.nextInt(256)];
    return await HaleySecrets.put(_keyName, base64Encode(made)) ? made : null;
  }

  /// Records that this memory was forgotten. Never keeps the words.
  static Future<bool> note(String subject, String value, {List<int>? withKey, DateTime? at}) async {
    if (canonical('$subject $value').isEmpty) return false;
    List<int>? k = withKey;
    if (k == null) {
      try {
        k = await key();
      } on Object {
        k = null; // no protected storage here
      }
    }
    if (k == null) return false;
    final p = prints(k, subject, value);
    try {
      final prefs = await SharedPreferences.getInstance();
      await prefs.reload();
      final list = prefs.getStringList(_store) ?? <String>[];
      if (list.any((e) => e.contains(p.whole))) return true;
      list.add(jsonEncode({'rule': rule, 'at': (at ?? DateTime.now()).millisecondsSinceEpoch, 'whole': p.whole, 'words': p.words}));
      await prefs.setStringList(_store, list);
      return true;
    } on Object {
      return false;
    }
  }

  static Future<List<Map<String, Object?>>> records() async {
    try {
      final prefs = await SharedPreferences.getInstance();
      await prefs.reload();
      return [for (final e in prefs.getStringList(_store) ?? const <String>[]) (jsonDecode(e) as Map).cast<String, Object?>()];
    } on Object {
      return const [];
    }
  }

  /// True when a memory matches something forgotten under [key] (this device's records, or
  /// the other device's records checked with the key it handed over at pairing).
  static bool wasForgotten(List<int> key, Iterable<Map<String, Object?>> records, String subject, String value) {
    final p = prints(key, subject, value);
    return records.any((r) => r['rule'] == rule && (r['whole'] == p.whole || (wordSet('$subject $value').isNotEmpty && r['words'] == p.words)));
  }
}
