import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:private_agent/services/haley_dictionary.dart';
import 'package:private_agent/services/haley_skill_book.dart';

void main() {
  late Directory dir;
  late File file;

  setUpAll(() {
    dir = Directory.systemTemp.createTempSync('haley_dict');
    file = File('${dir.path}/oewn.tsv');
    // Real entries in the format tool/build_dictionary.py writes, among thousands of
    // filler words so the on-disk binary search has to work for its answer.
    final rows = <String, Object>{
      'happy': [
        {'p': 'a', 'd': 'enjoying or showing joy', 's': ['glad', 'felicitous'], 'a': ['unhappy'], 'e': 'a happy smile'},
      ],
      'run': [
        {'p': 'v', 'd': 'move fast by using your legs', 's': ['scarper', 'turn_tail']},
        {'p': 'n', 'd': 'a score in baseball'},
        {'p': 'v', 'd': 'be in charge of', 's': ['operate']},
        {'p': 'n', 'd': 'a race run on foot'},
      ],
      'city': [
        {'p': 'n', 'd': 'a large and densely populated urban area', 's': ['metropolis']},
      ],
      'ice cream': [
        {'p': 'n', 'd': 'frozen dessert'},
      ],
      for (var i = 0; i < 3000; i++) 'filler${i.toString().padLeft(4, '0')}': [{'p': 'n', 'd': 'x' * (i % 300)}],
    };
    final keys = rows.keys.toList()..sort((a, b) => _cmp(utf8.encode(a), utf8.encode(b)));
    file.writeAsStringSync(keys.map((k) => '$k\t${jsonEncode(rows[k])}\n').join());
  });

  tearDownAll(() => dir.deleteSync(recursive: true));

  HaleyDictionary dict() => HaleyDictionary(file: () async => file);

  test('recognises dictionary questions and leaves the rest alone', () {
    expect(HaleyDictionary.parse('Hey Haley, define serendipity'), (DictionaryAsk.define, 'serendipity'));
    expect(HaleyDictionary.parse('what does ubiquitous mean?'), (DictionaryAsk.define, 'ubiquitous'));
    expect(HaleyDictionary.parse("what's the meaning of ice cream"), (DictionaryAsk.define, 'ice cream'));
    expect(HaleyDictionary.parse('another word for happy'), (DictionaryAsk.synonyms, 'happy'));
    expect(HaleyDictionary.parse('synonyms for happy'), (DictionaryAsk.synonyms, 'happy'));
    expect(HaleyDictionary.parse('what is the opposite of happy'), (DictionaryAsk.opposites, 'happy'));
    for (final t in ['define a workflow', 'look up my notes', 'what does the pdf say', 'tell me about black holes', 'what time is it']) {
      expect(HaleyDictionary.parse(t), isNull, reason: t);
    }
  });

  test('finds words and base forms in the sorted file', () async {
    expect((await HaleyDictionary.lookup('happy', file))?.$1, 'happy');
    expect((await HaleyDictionary.lookup('running', file))?.$1, 'run');
    expect((await HaleyDictionary.lookup('cities', file))?.$1, 'city');
    expect((await HaleyDictionary.lookup('filler2999', file))?.$1, 'filler2999');
    expect((await HaleyDictionary.lookup('filler0000', file))?.$1, 'filler0000');
    expect(await HaleyDictionary.lookup('zzzz', file), isNull);
    expect(await HaleyDictionary.lookup('aaaa', file), isNull);
  });

  test('answers definitions, synonyms and opposites from the file only', () async {
    final d = dict();
    expect((await d.answer('define happy'))!.spoken, 'Happy. adjective: enjoying or showing joy. For example, "a happy smile".');
    final run = (await d.answer('what does run mean'))!.spoken;
    expect(run, startsWith('Run. 1. verb: move fast'));
    expect(run, endsWith('There is 1 more meaning.'));
    expect((await d.answer('another word for happy'))!.spoken, 'Other words for happy: glad, felicitous.');
    expect((await d.answer('synonyms for run'))!.spoken, 'Other words for run: scarper, turn tail, operate.');
    expect((await d.answer('opposite of happy'))!.spoken, 'The opposite of happy: unhappy.');
    expect((await d.answer('opposite of city'))!.spoken, contains('no opposite'));
    expect((await d.answer('define qwertyuiop'))!.spoken, contains('could not find'));
  });

  test('says so plainly when the dictionary file is not installed', () async {
    final d = HaleyDictionary(file: () async => File('${dir.path}/missing.tsv'));
    expect((await d.answer('define happy'))!.spoken, contains('not installed'));
  });

  test('has a skill book entry', () {
    for (final p in ['define happy', 'what does ubiquitous mean', 'another word for happy', 'opposite of happy']) {
      expect(HaleySkillBook.match(p)?.id, 'talk.dictionary', reason: p);
    }
  });
}

int _cmp(List<int> a, List<int> b) {
  for (var i = 0; i < a.length && i < b.length; i++) {
    if (a[i] != b[i]) return a[i] - b[i];
  }
  return a.length - b.length;
}
