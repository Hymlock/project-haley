import 'dart:convert';
import 'conversation_dates.dart';
import 'package:crypto/crypto.dart';
import 'link_wire.dart';

const portable = {
  'personality_archetype',
  'personality_humor',
  'personality_formality',
  'personality_emotional_awareness',
  'haley_speech_variety_v1',
  'ui_theme_mode',
  'haley_look_mode_v1',
  'haley_output_retention_days_v1',
};
bool validSetting(String name, Object? value) => switch (name) {
  'personality_archetype' => const {
    'jarvis',
    'companion',
    'cyberpunk',
    'executive',
  }.contains(value),
  'personality_humor' => const {'none', 'subtle', 'high'}.contains(value),
  'personality_formality' => const {
    'casual',
    'balanced',
    'formal',
  }.contains(value),
  'ui_theme_mode' => const {'system', 'light', 'dark'}.contains(value),
  'haley_output_retention_days_v1' => const {0, 7, 30}.contains(value),
  'personality_emotional_awareness' ||
  'haley_speech_variety_v1' ||
  'haley_look_mode_v1' => value is bool,
  _ => false,
};
String digest(Object data) => sha256.convert(encode(data)).toString();
String canonical(String text) => text
    .toLowerCase()
    .replaceAll(RegExp("[’'\x60]"), '')
    .replaceAll(RegExp(r'[^\p{L}\p{N}]+', unicode: true), ' ')
    .trim();
String fact(String subject, String value) =>
    digest([canonical(subject), canonical(value)]);

/// One-way marks for an erased value, used to keep it out of journal text.
/// A multi-word value matches as a phrase; a one-word value only together with a
/// word of its subject, so "May" the sister does not erase "May" the month.
String _stem(String w) => w.length > 3 && w.endsWith('s') ? w.substring(0, w.length - 1) : w;
const _filler = {'my', 'the', 'a', 'an', 'of', 'is', 's', 'name', 'names'};
Set<String> erasureMarks(String subject, String value) {
  final v = canonical(value);
  if (v.isEmpty) return {};
  if (v.contains(' ')) {
    final words = v.split(' ');
    final marks = {digest(['v', v]), digest([words.length > 24 ? 'lp' : 'p', words.first])};
    // Keep the existing 64-hex wire shape. Index long candidates by a
    // 24-word prefix and masked word count. Only a full digest can erase.
    if (words.length > 24 && words.length <= 0xffff) {
      final key = digest(['long', words.take(24).join(' ')]);
      final count = words.length ^ int.parse(key.substring(60), radix: 16);
      marks.addAll([key, key.substring(0, 60) + count.toRadixString(16).padLeft(4, '0')]);
    }
    return marks;
  }
  final words = canonical(subject).split(' ').where((w) => w.isNotEmpty && !_filler.contains(w)).map(_stem).toSet();
  if (words.isEmpty) words.add('name');
  return {digest(['w', v]), for (final w in words) digest(['s', v, w])};
}

bool mentionsErased(Set<String> marks, Object text, {bool mayHaveLegacyLong = true}) {
  if (marks.isEmpty) return false;
  final words = canonical(text.toString()).split(' ').where((w) => w.isNotEmpty).toList();
  final set = words.map(_stem).toSet()..addAll(words);
  final starts = <String, (bool, bool)>{};
  // For old opaque erasures only, try the lengths a pre-v3 local fact could
  // have had. V2 stored at most 200 UTF-16 units; allow slack for Unicode
  // canonicalization. Do not limit how far into a conversation we look.
  const legacyChars = 400;
  final legacyCache = <String, bool>{};
  Map<String, List<int>>? tails;
  Set<int>? phrasePrefixes;
  bool fullPhraseMarked(String phrase) {
    phrasePrefixes ??= {
      for (final m in marks)
        if (m.length == 64)
          if (int.tryParse(m.substring(0, 6), radix: 16) case final int prefix)
          prefix,
    };
    // Canonical phrases contain only letters, numbers and single spaces. This
    // is exactly the existing JSON wire hash for ['v', phrase], with less work
    // allocating a generic JSON object for every possible historical length.
    final hash = sha256.convert(utf8.encode('["v","$phrase"]'));
    final b = hash.bytes;
    final key = (b[0] << 16) | (b[1] << 8) | b[2];
    // The 24-bit prefix is only a fast rejection. It never authorizes erasure.
    return phrasePrefixes!.contains(key) && marks.contains(hash.toString());
  }
  for (var i = 0; i < words.length; i++) {
    final (legacy, hinted) = starts.putIfAbsent(words[i], () => (
      marks.contains(digest(['p', words[i]])),
      marks.contains(digest(['lp', words[i]])),
    ));
    if (!legacy && !hinted) continue;
    if (legacy) {
      var end = i + 1;
      var chars = words[i].length;
      while (end < words.length) {
        final next = chars + 1 + words[end].length;
        // Maintain short exact matches even when one word alone is large.
        if (end - i >= 24 && (!mayHaveLegacyLong || next > legacyChars)) break;
        chars = next;
        end++;
      }
      if (end - i >= 2) {
        final window = words.sublist(i, end).join(' ');
        final cached = legacyCache[window];
        var hit = cached ?? false;
        if (cached == null) {
          final phrase = StringBuffer(words[i]);
          for (var k = i + 1; k < end; k++) {
            phrase..write(' ')..write(words[k]);
            if (fullPhraseMarked(phrase.toString())) {
              hit = true;
              break;
            }
          }
          if (legacyCache.length < 1024) legacyCache[window] = hit;
        }
        if (hit) return true;
      }
    }
    if (i + 24 >= words.length) continue;
    final key = digest(['long', words.sublist(i, i + 24).join(' ')]);
    if (!marks.contains(key)) continue;
    tails ??= <String, List<int>>{};
    if (tails.isEmpty) {
      for (final mark in marks) {
        if (mark.length != 64) continue;
        final tail = int.tryParse(mark.substring(60), radix: 16);
        if (tail != null) tails.putIfAbsent(mark.substring(0, 60), () => []).add(tail);
      }
    }
    final mask = int.parse(key.substring(60), radix: 16);
    for (final tail in tails[key.substring(0, 60)] ?? const <int>[]) {
      final size = tail ^ mask;
      if (size <= 24 || i + size > words.length) continue;
      if (fullPhraseMarked(words.sublist(i, i + size).join(' '))) return true;
    }
  }
  // Near-linear for the usual case: pairs are considered only for words which
  // are actually in an erased value's subject/value marks.
  for (final w in set) {
    if (!marks.contains(digest(['w', w]))) continue;
    for (final t in set) {
      if (t != w && marks.contains(digest(['s', w, t]))) return true;
    }
  }
  return false;
}

/// Immutable, content-addressed records. Repeated utterances on different
/// turns stay distinct. A deletion wins over an offline peer's old copy.
const journalKinds = {'episodes', 'summaries'};
Json journalRow(String kind, Map entry) {
  final at = entry['at'];
  require(at is int && at >= 0 && journalKinds.contains(kind));
  final Json value;
  if (kind == 'episodes') {
    require(entry['u'] is String && entry['h'] is String);
    value = {'at':at, 'u':entry['u'], 'h':entry['h'],
      if (entry['source'] == 'ownerVoice' || entry['source'] == 'ownerTyped') 'source':entry['source']};
  } else {
    require(entry['day'] is String && entry['n'] is int && entry['topics'] is String && entry['first'] is String);
    value = {'at':at,'day':entry['day'],'n':entry['n'],'topics':entry['topics'],'first':entry['first']};
  }
  return {'type':kind, 'id':kind + ':' + digest(value), 'at':at,
    'subject':kind, 'value':value};
}

/// Only exchanged inside encrypted sessions. Missing items never imply deletion.
class SyncReplica {
  final records = <String, Json>{};
  final dead = <String>{};
  final forgotten = <String>{};
  /// Hashes of erased values. Journal text containing one as whole words is
  /// dropped, including rows an offline peer sends later. No plaintext.
  final erased = <String>{};
  SyncReplica();
  SyncReplica.read(Json data) {
    merge(data);
  }
  Json get state => delta({});
  Json get inventory => {
    for (final e in records.entries) e.key: digest(e.value),
    for (final id in dead) 'd:$id': true,
    for (final id in forgotten) 'f:$id': true,
    for (final id in erased) 'e:$id': true,
  };
  Json delta(Json known) => {
    'v': 1,
    'records': [
      for (final e in records.entries)
        if (!known.containsKey(e.key) || known[e.key] != digest(e.value)) e.value,
    ],
    'dead': [
      for (final id in dead)
        if (known['d:$id'] != true) id,
    ],
    'forgotten': [
      for (final id in forgotten)
        if (known['f:$id'] != true) id,
    ],
    'erased': [
      for (final id in erased)
        if (known['e:$id'] != true) id,
    ],
  };
  /// A superseded or tidied ID: drop it and keep stale copies dead, but leave
  /// no erase mark and no journal sweep. Only explicit erasure uses [forget].
  void retire(String id) {
    records.remove(id);
    dead.add(id);
  }

  void forget(String id) {
    final old = records.remove(id);
    if (old != null && old['type'] == 'memory')
      forgotten.add(fact(old['subject'], old['value']));
    dead.add(id);
    if (old?['type'] == 'memory') {
      erased.addAll(erasureMarks(old!['subject'], old['value']));
      _sweep();
    }
  }

  void _sweep([Iterable<String>? only]) {
    if (erased.isEmpty) return;
    final rows = only == null ? records.values.toList() : [for (final id in only) if (records[id] != null) records[id]!];
    for (final row in rows) {
      if (!journalKinds.contains(row['type']) && row['type'] != 'history') continue;
      if (mentionsErased(erased, row['value'])) {
        dead.add(row['id']);
        records.remove(row['id']);
      }
    }
  }

  String? answer(String request, DateTime now) {
    final q = request.trim().toLowerCase();
    final span = ConversationDates.askedSpan(q, now.millisecondsSinceEpoch);
    if (span != null) {
      final rows = records.values.where((r) => journalKinds.contains(r['type']) &&
          r['at'] >= span.$1 && r['at'] < span.$2).toList()
          ..sort((a,b) => (b['at'] as int).compareTo(a['at']));
      if (rows.isEmpty) return 'I have no saved conversations for that date.';
      return rows.take(6).map((r) {
        final v = r['value'];
        return r['type'] == 'episodes' ? "You asked: ${v['u']}\nHaley: ${v['h']}" : "${v['day']}: ${v['topics']}";
      }).join('\n\n');
    }
    final ask = RegExp(r"^(?:what is|what's|who is|where is|when is|tell me) my (.+?)[?.!]*$").firstMatch(q);
    if (ask == null) return null;
    final subject = canonical(ask[1]!);
    for (final r in records.values) {
      if (r['type'] == 'memory' && canonical(r['subject']) == subject) {
        return "Your ${r['subject']} is ${r['value']}.";
      }
    }
    return null;
  }

  void collectJournal(Json state, Map<String, Object?> layers) {
    final rows = [
      for (final kind in journalKinds)
        for (final entry in (layers[kind] as List? ?? const [])) journalRow(kind, entry)
    ];
    // Absence can mean local eviction. Only the sealed store's explicit
    // tombstones merged by HaleyPcLink._collect may remove a peer's rows.
    merge({'v':1, 'records':rows, 'dead':[], 'forgotten':[]});
    state.remove('seenJournal');
  }

  Map<String, Object?> journalLayers(Map<String, Object?> layers, {int? episodeBudget}) {
    final result = Map<String, Object?>.of(layers);
    for (final kind in journalKinds) {
      final rows = records.values.where((r) => r['type'] == kind).toList()
        ..sort((a,b) {
          final time = (a['at'] as int).compareTo(b['at']);
          return time != 0 ? time : (a['id'] as String).compareTo(b['id']);
        });
      // Reuse exact local rows only. Never trust peer-supplied local evidence.
      // Two turns with identical content and timestamps share one wire ID.
      final local = <String, List<Map>>{};
      for (final item in (layers[kind] as List? ?? const []).whereType<Map>()) {
        final id = journalRow(kind, item)['id'] as String;
        (local[id] ??= []).add(item);
      }
      result[kind] = [
        for (final row in rows)
          if (local.containsKey(row['id'])) ...local[row['id']]! else row['value'],
      ];
    }
    if (episodeBudget != null) {
      final episodes = result['episodes'] as List;
      var bytes = 2;
      var first = episodes.length;
      while (first > 0) {
        bytes += utf8.encode(jsonEncode(episodes[first - 1])).length + 1;
        if (bytes > episodeBudget) break;
        first--;
      }
      result['episodes'] = episodes.sublist(first);
    }
    return result;
  }

  void put(Json row) => merge({
    'v': 1,
    'records': [row],
    'dead': [],
    'forgotten': [],
  });
  void merge(Json data) {
    require(data['v'] == 1);
    final incoming = (data['records'] as List).cast<Json>();
    final tombs = (data['dead'] as List).cast<String>().toSet();
    final denied = (data['forgotten'] as List).cast<String>().toSet();
    final wiped = ((data['erased'] as List?) ?? const []).cast<String>().toSet();
    require(wiped.every((s) => RegExp(r'^[a-f0-9]{64}$').hasMatch(s)));
    require(
      tombs.every((s) => s.length <= 160 && s.isNotEmpty) &&
          denied.every((s) => RegExp(r'^[a-f0-9]{64}$').hasMatch(s)),
    );
    final next = Map.of(records);
    final now = DateTime.now().millisecondsSinceEpoch;
    for (final r in incoming) {
      final type = r['type'],
          id = r['id'],
          at = r['at'],
          value = r['value'],
          subject = r['subject'];
      require(
        id is String &&
            id.isNotEmpty &&
            id.length <= 160 &&
            at is int &&
            at >= 0 &&
            at <= now + 600000,
      );
      require(
        r.keys.every(
          const {'type', 'id', 'at', 'subject', 'kind', 'value'}.contains,
        ),
      );
      switch (type) {
        case 'memory':
          require(
            subject is String &&
                subject.trim().isNotEmpty &&
                subject.length <= 256 &&
                value is String &&
                value.length <= 4096 &&
                const {'preference', 'fact'}.contains(r['kind']) &&
                !id.startsWith('setting:') &&
                !id.startsWith('history:') && !journalKinds.any((k) => id.startsWith(k + ':')),
          );
        case 'setting':
          require(
            portable.contains(subject) &&
                id == 'setting:$subject' &&
                validSetting(subject, value),
          );
        case 'episodes':
        case 'summaries':
          require(value is Map);
          final normalized = journalRow(type, value);
          require(id == normalized['id'] && at == normalized['at'] &&
              subject == normalized['subject'] && value.length == normalized['value'].length &&
              (value as Map).keys.every((k) => normalized['value'][k] == value[k]));
        case 'history':
          require(
            (subject == 'user' || subject == 'assistant') &&
                value is String &&
                value.length <= 32000 &&
                id == 'history:${digest([subject, value])}',
          );
        default:
          throw const FormatException('Unsupported record');
      }
      final old = next[id];
      if (old != null)
        require(old['type'] == type && old['subject'] == subject);
      if (old == null || _newer(r, old)) next[id] = Map.of(r);
    }
    dead.addAll(tombs);
    forgotten.addAll(denied);
    final newMarks = !erased.containsAll(wiped);
    erased.addAll(wiped);
    final winners = <String, Json>{};
    for (final r in next.values) {
      if (r['type'] != 'memory' || dead.contains(r['id'])) continue;
      if (forgotten.contains(fact(r['subject'], r['value']))) {
        dead.add(r['id']);
        continue;
      }
      final subject = canonical(r['subject']);
      final prior = winners[subject];
      if (prior == null || _newer(r, prior)) {
        if (prior != null) dead.add(prior['id']);
        winners[subject] = r;
      } else {
        dead.add(r['id']);
      }
    }
    records
      ..clear()
      ..addAll(next)
      ..removeWhere((id, _) => dead.contains(id));
    // Old rows were already checked against old marks; only new marks need a full pass.
    _sweep(newMarks ? null : [for (final r in incoming) r['id'] as String]);
  }

  bool _newer(Json a, Json b) {
    for (final field in ['at', 'id']) {
      final diff = (a[field] as Comparable).compareTo(b[field]);
      if (diff != 0) return diff > 0;
    }
    return digest(a).compareTo(digest(b)) > 0;
  }

  SyncReplica undo(Json snapshot) {
    final restored = SyncReplica.read(snapshot);
    restored.merge({
      'v': 1,
      'records': [],
      // Only explicit erasures carry over. `dead` also holds IDs the merge merely
      // superseded; carrying those would drop the very facts undo restores.
      'dead': [],
      'forgotten': forgotten.toList(),
      'erased': erased.toList(),
    });
    // What the merge brought in leaves every store, as a retirement (no erase mark).
    for (final id in records.keys) {
      if (!restored.records.containsKey(id)) restored.retire(id);
    }
    return restored;
  }
}
