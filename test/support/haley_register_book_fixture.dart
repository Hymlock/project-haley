import 'package:flutter_test/flutter_test.dart';
import 'package:private_agent/services/haley_read_aloud.dart';

import 'haley_both_ways.dart';

const sampleBookRequest = 'read the book Dune';
const sampleBookReply = 'Opening Dune to read aloud.';

Future<void> seedBookReader(HaleyBothWays h, List<Object?> read) async {
  read.clear();
  h.answers.addAll({
    'haley/reader.status': (_) => {'active': false},
    'haley/reader.books': (_) => const ['Dune'],
    'haley/reader.handle': (said) {
      read.add(said);
      return said == sampleBookRequest ? sampleBookReply : null;
    },
  });
  await HaleyReadAloud.instance.refresh();
}

void verifyBookReader(HaleyBothWays h, List<Object?> read, String side) {
  expect(read, [sampleBookRequest], reason: side);
  expect(h.spoken, sampleBookReply, reason: side);
  expect(h.asked, isEmpty, reason: 'No model reads or guesses book content.');
}
