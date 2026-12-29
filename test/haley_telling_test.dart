import 'dart:async';

import 'package:flutter_test/flutter_test.dart';
import 'package:private_agent/services/haley_own_settings.dart';
import 'package:private_agent/services/haley_reply_claims.dart';
import 'package:private_agent/services/haley_telling.dart';

void main() {
  late List<String> said;
  late Completer<bool> over;
  var stopped = 0, cut = true;
  setUp(() {
    said = [];
    over = Completer<bool>();
    stopped = 0;
  });
  HaleyTellingVoice<bool> voice() => (
        open: (first) {
          said.add(first);
          return over.future;
        },
        more: (words, last) {
          if (words.isNotEmpty) said.add(words);
          if (last && !over.isCompleted) over.complete(true);
        },
        stopped: (_) => cut,
      );

  test('a story is said as it is written, every word once, to its end', () async {
    final r = await haleyTell<bool>(
      question: 'tell me a story',
      voice: voice(),
      stopWriting: () async => stopped++,
      write: (on) async {
        on('I opened the old gate. The dog was gone.');
        on('She called his name.');
        return 'I opened the old gate. The dog was gone.\n\nShe called his name. He came home at last.';
      },
    );
    expect(said, ['I opened the old gate. The dog was gone.', 'She called his name.', 'He came home at last.']);
    expect(r.end, isTrue);
    expect(r.text, endsWith('He came home at last.'));
    expect(stopped, 0);
  });

  test('a short answer is left to the usual voice; an interruption ends the writing', () async {
    final short = await haleyTell<bool>(question: 'q', voice: voice(), stopWriting: () async {}, write: (on) async => 'Paris.');
    expect((short.text, short.end), ('Paris.', null));
    final writing = Completer<String>();
    final r = haleyTell<bool>(
      question: 'q',
      voice: voice(),
      stopWriting: () async {
        stopped++;
        writing.completeError(StateError('stopped'));
      },
      write: (on) {
        on('Once there was a dog.');
        return writing.future;
      },
    );
    over.complete(false);
    expect((await r).text, 'Once there was a dog.');
    expect(stopped, 1);
  });

  test('a voice that cannot play leaves the whole answer written', () async {
    cut = false;
    over.complete(false);
    final r = await haleyTell<bool>(
      question: 'q',
      voice: voice(),
      stopWriting: () async => stopped++,
      write: (on) async {
        on('Once there was a dog.');
        await Future<void>.delayed(Duration.zero);
        return 'Once there was a dog. He came home.';
      },
    );
    expect((r.text, stopped), ('Once there was a dog. He came home.', 0));
    cut = true;
  });

  test('a claim at the start is never said, and a long story keeps its own doors', () async {
    final r = await haleyTell<bool>(
      question: 'turn on the light',
      voice: voice(),
      stopWriting: () async => stopped++,
      write: (on) async {
        on('I have turned on the flashlight for you.');
        throw StateError('stopped');
      },
    );
    expect((r.text, r.end, said.length), ('I could not do that. Nothing was changed.', null, 0));
    final story = '${'The road was long and the night was cold. ' * 16}Then I opened the door. The light was on.';
    expect(HaleyReplyClaims.filter(story), contains('Then I opened the door.'));
  });

  test('short answers by voice, and back', () {
    for (final (say, on) in [
      ('Turn on short answers', true), ('keep your answers short', true), ('give me short answers', true),
      ('Turn off short answers', false), ('give me full answers', false), ('stop summarizing your answers', false),
    ]) {
      final ask = HaleyOwnSettings.parse(say);
      expect((ask?.setting.id, ask?.value), ('haley_short_answers', on), reason: say);
    }
    expect(HaleyOwnSettings.parse('give me a short story'), isNull);
  });
}
