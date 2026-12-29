import 'dart:convert';

import 'package:haley_core/link_merge.dart';

void main() {
  final newPhrase = 'same words ' * 38 + 'unique ending';
  final oldPhrase = 'the ' + 'older ' * 25 + 'fixed';
  final old = {digest(['p', 'the']), digest(['v', canonical(oldPhrase)])};
  final modern = erasureMarks('project', newPhrase);
  final cases = [
    (name: 'new exact near end', marks: modern,
      row: 'noise ' * 4400 + newPhrase, expected: true),
    (name: 'legacy repeated nonmatch', marks: old,
      row: 'the typical notes ' * 1400, expected: false),
    (name: 'legacy varied nonmatch', marks: old,
      row: [for (var i = 0; i < 1500; i++) 'the synthetic note$i'].join(' '), expected: false),
    (name: 'legacy exact near end', marks: old,
      row: 'quiet ' * 4400 + oldPhrase, expected: true),
  ];
  for (final c in cases) {
    final samples = <int>[];
    for (var n = 0; n < 10; n++) {
      final timer = Stopwatch()..start();
      final found = mentionsErased(c.marks, c.row);
      timer.stop();
      if (found != c.expected) throw StateError(c.name);
      if (n >= 2) samples.add(timer.elapsedMicroseconds);
    }
    samples.sort();
    print(jsonEncode({
      'case': c.name,
      'chars': c.row.length,
      'p50_ms': samples[samples.length ~/ 2] / 1000,
      'p95_ms': samples.last / 1000,
      'samples': samples.length,
    }));
  }
}
