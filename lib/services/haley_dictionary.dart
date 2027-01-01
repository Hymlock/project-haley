// Offline dictionary and thesaurus: "define X", "what does X mean", "synonyms
// for X", "another word for X", "opposite of X".
//
// Data: Open English WordNet (CC BY 4.0, https://en-word.net), converted by
// tool/build_dictionary.py into one sorted text file, one word per line:
//   <word> TAB <JSON list of senses {p: part of speech, d: definition,
//   s: synonyms, a: opposites, e: example}>
// The file lives outside the APK, like the models, in Haley's app storage:
// Android/data/<package>/files/models/dictionary/oewn.tsv. Lookups binary-search
// the file on disk, so nothing is loaded into memory.
//
// Without the file Haley says the dictionary is not installed; she never asks a
// model to make up a definition. Reached as a first-slice answerer (owner turns).
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:path_provider/path_provider.dart';

import 'haley_intercepts.dart' show HaleyTurnResult;
import 'haley_polite.dart';

class DictionarySense {
  const DictionarySense(this.pos, this.definition, this.synonyms, this.opposites, this.example);
  final String pos;
  final String definition;
  final List<String> synonyms;
  final List<String> opposites;
  final String example;

  factory DictionarySense.fromJson(Map<String, Object?> j) => DictionarySense(
        (j['p'] as String?) ?? '',
        (j['d'] as String?) ?? '',
        [for (final s in (j['s'] as List?) ?? const []) s.toString()],
        [for (final s in (j['a'] as List?) ?? const []) s.toString()],
        (j['e'] as String?) ?? '',
      );
}

enum DictionaryAsk { define, synonyms, opposites }

class HaleyDictionary {
  HaleyDictionary({Future<File?> Function()? file}) : _file = file ?? _defaultFile;

  final Future<File?> Function() _file;

  static const relativePath = 'models/dictionary/oewn.tsv';

  static Future<File?> _defaultFile() async {
    final dir = await getExternalStorageDirectory();
    return dir == null ? null : File('${dir.path}/$relativePath');
  }

  // ---- recognising ---------------------------------------------------------

  static final _askDefine = [
    RegExp(r'^(?:define|definition of|whats the definition of|what is the definition of|look up|dictionary) (?:the word )?([a-z][a-z \-]{0,40})$'),
    RegExp(r'^what does (?:the word )?([a-z][a-z\-]{0,30}(?: [a-z\-]+)?) mean$'),
    RegExp(r'^(?:whats|what is) the meaning of (?:the word )?([a-z][a-z \-]{0,40})$'),
    RegExp(r'^meaning of (?:the word )?([a-z][a-z \-]{0,40})$'),
  ];
  static final _askSyn = RegExp(
      r'^(?:(?:give me |whats |what is |what are )?(?:a |some |the )?(?:synonyms?|another word|other words|a different word|thesaurus) (?:for|of) |thesaurus )(?:the word )?([a-z][a-z \-]{0,40})$');
  static final _askOpp = RegExp(
      r'^(?:(?:whats |what is |what are )?(?:the |an |some )?(?:opposite|antonyms?) (?:of|for) )(?:the word )?([a-z][a-z \-]{0,40})$');

  static String _clean(String t) => t
      .toLowerCase()
      .replaceAll(RegExp(r"[’']"), '')
      .replaceAll(RegExp(r'[?!.,"]+'), '')
      .replaceFirst(RegExp(r'^(?:hey\s+)?haley[\s,]+'), '')
      .replaceFirst(HaleyPolite.opener, '').replaceFirst(HaleyPolite.closer, '')
      .replaceAll(RegExp(r'\s+'), ' ')
      .trim();

  /// What is being asked and for which word, or null when this is not a dictionary turn.
  static (DictionaryAsk, String)? parse(String text) {
    final t = _clean(text);
    if (t.isEmpty || t.length > 80) return null;
    final s = _askSyn.firstMatch(t);
    if (s != null) return (DictionaryAsk.synonyms, s.group(1)!.trim());
    final o = _askOpp.firstMatch(t);
    if (o != null) return (DictionaryAsk.opposites, o.group(1)!.trim());
    for (final r in _askDefine) {
      final m = r.firstMatch(t);
      if (m != null) {
        final w = m.group(1)!.trim();
        // "define a workflow", "look up my notes": not a word question.
        if (RegExp(r'^(?:a|an|my|the|this|that|it)\b').hasMatch(w)) return null;
        return (DictionaryAsk.define, w);
      }
    }
    return null;
  }

  bool wants(String text) => parse(text) != null;

  Future<HaleyTurnResult?> answer(String text) async {
    final p = parse(text);
    if (p == null) return null;
    return HaleyTurnResult(await reply(p.$1, p.$2));
  }

  // ---- answering -----------------------------------------------------------

  Future<String> reply(DictionaryAsk ask, String word) async {
    final f = await _file();
    if (f == null || !await f.exists()) {
      return 'The offline dictionary is not installed yet, so I cannot look up "$word" without guessing.';
    }
    final found = await lookup(word, f);
    if (found == null) return 'I could not find "$word" in the offline dictionary.';
    final (lemma, senses) = found;
    switch (ask) {
      case DictionaryAsk.define:
        final top = senses.take(3).toList();
        final parts = [
          for (final (i, s) in top.indexed)
            '${top.length > 1 ? '${i + 1}. ' : ''}${_posName(s.pos)}: ${s.definition}${s.example.isEmpty ? '' : '. For example, "${s.example}"'}.',
        ];
        final extra = senses.length - 3;
        final more = extra <= 0 ? '' : extra == 1 ? ' There is 1 more meaning.' : ' There are $extra more meanings.';
        return '${_cap(lemma)}. ${parts.join(' ')}$more';
      case DictionaryAsk.synonyms:
        final syn = _unique([for (final s in senses) ...s.synonyms], lemma);
        return syn.isEmpty ? 'I have no other words for "$lemma".' : 'Other words for $lemma: ${syn.take(10).join(', ')}.';
      case DictionaryAsk.opposites:
        final opp = _unique([for (final s in senses) ...s.opposites], lemma);
        return opp.isEmpty ? 'I have no opposite listed for "$lemma".' : 'The opposite of $lemma: ${opp.take(6).join(', ')}.';
    }
  }

  static List<String> _unique(List<String> words, String lemma) {
    final seen = <String>{lemma};
    return [for (final w in words) if (seen.add(w.replaceAll('_', ' '))) w.replaceAll('_', ' ')];
  }

  static String _cap(String s) => s.isEmpty ? s : s[0].toUpperCase() + s.substring(1);

  static String _posName(String p) => switch (p) {
        'n' => 'noun',
        'v' => 'verb',
        'a' || 's' => 'adjective',
        'r' => 'adverb',
        _ => 'word',
      };

  /// The word as written, then simple base forms (plural, past, -ing, comparative).
  static List<String> candidates(String word) {
    final w = word.trim().toLowerCase().replaceAll(RegExp(r'\s+'), ' ');
    final out = <String>[w];
    void add(String s) {
      if (s.length >= 2 && !out.contains(s)) out.add(s);
    }
    if (w.endsWith('ies')) add('${w.substring(0, w.length - 3)}y');
    if (w.endsWith('es')) add(w.substring(0, w.length - 2));
    if (w.endsWith('s') && !w.endsWith('ss')) add(w.substring(0, w.length - 1));
    if (w.endsWith('ied')) add('${w.substring(0, w.length - 3)}y');
    if (w.endsWith('ed')) {
      add(w.substring(0, w.length - 2));
      add(w.substring(0, w.length - 1));
      if (w.length > 4 && w[w.length - 3] == w[w.length - 4]) add(w.substring(0, w.length - 3));
    }
    if (w.endsWith('ing')) {
      final stem = w.substring(0, w.length - 3);
      add(stem);
      add('${stem}e');
      if (stem.length > 2 && stem[stem.length - 1] == stem[stem.length - 2]) add(stem.substring(0, stem.length - 1));
    }
    for (final suf in ['est', 'er']) {
      if (w.endsWith(suf)) {
        final stem = w.substring(0, w.length - suf.length);
        add(stem);
        add('${stem}e');
        if (stem.endsWith('i')) add('${stem.substring(0, stem.length - 1)}y');
      }
    }
    return out;
  }

  /// Finds [word] (or a base form) in the sorted file.
  static Future<(String, List<DictionarySense>)?> lookup(String word, File file) async {
    final raf = await file.open();
    try {
      for (final c in candidates(word)) {
        final line = await _find(raf, Uint8List.fromList(utf8.encode(c)));
        if (line == null) continue;
        final tab = line.indexOf('\t');
        final senses = (jsonDecode(line.substring(tab + 1)) as List)
            .map((e) => DictionarySense.fromJson((e as Map).cast<String, Object?>()))
            .toList();
        if (senses.isNotEmpty) return (line.substring(0, tab), senses);
      }
      return null;
    } finally {
      await raf.close();
    }
  }

  static const _tab = 9, _nl = 10;

  /// Binary search over line starts; lines are sorted by the UTF-8 bytes of the word.
  static Future<String?> _find(RandomAccessFile raf, Uint8List key) async {
    var lo = 0, hi = await raf.length();
    while (lo < hi) {
      final mid = (lo + hi) ~/ 2;
      final start = mid == 0 ? 0 : await _afterNewline(raf, mid - 1, hi);
      if (start >= hi) {
        hi = mid;
        continue;
      }
      final line = await _readLine(raf, start);
      final tab = line.indexOf(_tab);
      final k = tab < 0 ? line : Uint8List.sublistView(line, 0, tab);
      final cmp = _compare(k, key);
      if (cmp == 0) return utf8.decode(line);
      if (cmp < 0) {
        lo = start + line.length + 1;
      } else {
        hi = mid;
      }
    }
    return null;
  }

  static Future<int> _afterNewline(RandomAccessFile raf, int from, int limit) async {
    var pos = from;
    await raf.setPosition(pos);
    while (pos < limit) {
      final chunk = await raf.read(4096);
      if (chunk.isEmpty) return limit;
      final i = chunk.indexOf(_nl);
      if (i >= 0) return pos + i + 1;
      pos += chunk.length;
    }
    return limit;
  }

  static Future<Uint8List> _readLine(RandomAccessFile raf, int start) async {
    await raf.setPosition(start);
    final b = BytesBuilder(copy: false);
    while (true) {
      final chunk = await raf.read(4096);
      if (chunk.isEmpty) break;
      final i = chunk.indexOf(_nl);
      if (i >= 0) {
        b.add(Uint8List.sublistView(chunk, 0, i));
        break;
      }
      b.add(chunk);
    }
    final out = b.takeBytes();
    return out.isNotEmpty && out.last == 13 ? Uint8List.sublistView(out, 0, out.length - 1) : out;
  }

  static int _compare(List<int> a, List<int> b) {
    final n = a.length < b.length ? a.length : b.length;
    for (var i = 0; i < n; i++) {
      if (a[i] != b[i]) return a[i] - b[i];
    }
    return a.length - b.length;
  }
}
