// An answer said while it is still being written (owner, Dec 14: a story must be a whole story, and
// nobody waits a minute in silence for it). The first sentences start the reply, later ones are
// added to it, and an interruption ends the writing too.
import 'haley_reply_claims.dart';

/// One way of speaking that can be added to: the conversation after the wake word, or her screen.
typedef HaleyTellingVoice<T> = ({
  Future<T> Function(String first) open,
  void Function(String words, bool last) more,
  bool Function(T end) stopped,
});

/// [end] is null when nothing was said here: [text] is then a short or online answer to be spoken as
/// usual. Otherwise it is all said (or stopped) when this completes.
Future<({String text, T? end})> haleyTell<T extends Object>({
  required String question,
  required Future<String> Function(void Function(String words) onWords) write,
  required HaleyTellingVoice<T> voice,
  required Future<void> Function() stopWriting,
  void Function(String soFar)? show,
}) async {
  Future<T>? saying;
  var soFar = '', written = false;
  String? instead;
  void words(String w) {
    if (instead != null || w.trim().isEmpty) return;
    if (saying == null) {
      final opens = w.length > 240 ? w.substring(0, 240) : w;
      final honest = HaleyReplyClaims.filter(opens, question: question);
      if (honest != opens) {
        instead = honest;
        stopWriting();
        return;
      }
      soFar = w;
      saying = voice.open(w)
        ..then((end) {
          // Stopped by the owner: the rest is not written. A voice that could not play stops nothing.
          if (!written && voice.stopped(end)) stopWriting();
        }, onError: (Object _) {});
    } else {
      soFar = '$soFar $w';
      voice.more(w, false);
    }
    show?.call(soFar);
  }

  String text;
  try {
    text = await write(words);
  } on Object {
    written = true;
    if (instead case final line?) return (text: line, end: null);
    if (saying == null) rethrow;
    text = soFar;
  }
  written = true;
  if (instead case final line?) return (text: line, end: null);
  final said = saying;
  if (said == null) return (text: text, end: null);
  voice.more(unsaid(text, soFar), true);
  show?.call(text);
  return (text: text, end: await said);
}

/// What [text] has after the words of [soFar], whatever the spacing between them.
String unsaid(String text, String soFar) {
  final space = RegExp(r'\s');
  final length = soFar.replaceAll(space, '').length;
  var seen = 0, at = 0;
  while (at < text.length && seen < length) {
    if (!space.hasMatch(text[at])) seen++;
    at++;
  }
  return text.substring(at).trim();
}
