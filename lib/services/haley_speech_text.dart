import 'package:markdown/markdown.dart' as md;

/// For generated speech only. Leave display, history, and exact confirmations intact.
String haleySpeechText(String reply) {
  final source = reply.replaceAll('\r\n', '\n').replaceAll('\r', '\n');
  final nodes = md.Document(
    encodeHtml: false,
    extensionSet: md.ExtensionSet.gitHubFlavored,
  ).parseLines(source.split('\n'));
  final out = StringBuffer();

  void pause() {
    final s = out.toString();
    if (s.trim().isEmpty || s.endsWith('\n')) return;
    if (!RegExp(r'[.!?:;]$').hasMatch(s.trimRight())) out.write('.');
    out.writeln();
  }

  void visit(md.Node node) {
    if (node is md.Text) {
      out.write(
        node.text
            .replaceAll(
              RegExp(r'</?[A-Za-z][A-Za-z0-9-]*(?:\s+[^<>]*)?\s*/?>'),
              '',
            )
            .replaceAll('&amp;', ' and ')
            .replaceAll('&nbsp;', ' '),
      );
      return;
    }
    if (node is! md.Element) return;
    switch (node.tag) {
      case 'pre':
        pause();
        out.writeln('There is a code example on screen.');
        return;
      case 'table':
        pause();
        out.writeln('There is a table on screen.');
        return;
      case 'a':
        final caption = node.textContent.trim();
        if (caption.isEmpty ||
            RegExp(
              r'^(https?://|www\.|[^@\s]+@[^@\s]+\.)',
              caseSensitive: false,
            ).hasMatch(caption)) {
          out.write('a link');
          return;
        }
        break;
      case 'img':
        final caption = node.attributes['alt']?.trim() ?? '';
        out.write(caption.isEmpty ? 'an image' : caption);
        return;
      case 'input':
        return;
      case 'hr' || 'br':
        pause();
        return;
    }
    for (final child in node.children ?? const <md.Node>[]) {
      visit(child);
    }
    if (const {
      'p',
      'li',
      'blockquote',
      'h1',
      'h2',
      'h3',
      'h4',
      'h5',
      'h6',
    }.contains(node.tag)) {
      pause();
    }
  }

  for (final node in nodes) {
    visit(node);
  }
  const operators = {
    '*': 'times',
    '×': 'times',
    '÷': 'divided by',
    '=': 'equals',
  };
  return haleySayable(out
      .toString()
      .replaceAllMapped(
        RegExp(r'(?<=\d)\s*([*×÷=])\s*(?=\d)'),
        (m) => [' ', operators[m[1]]!, ' '].join(),
      )
      .replaceAllMapped(RegExp(r'(\d)\s*%'), (m) => [m[1], ' percent'].join())
      .replaceAll(RegExp(r'\s+'), ' ')
      .trim());
}

/// Shapes model output for spoken playback without altering the displayed reply.
/// The longest reply the voice takes (HaleyVisibleVoice.LONGEST).
const _longest = 20000;

String haleyGeneratedVoiceReply(String reply) {
  // Bound markup parsing and speech separately. Trimming after parsing avoids
  // speaking raw Markdown when the playback limit falls inside a code block.
  final spoken = haleySpeechText(_limitVoiceText(reply, _longest));
  if (spoken.isEmpty) return 'I do not have a spoken answer for that.';
  return _limitVoiceText(spoken, _longest).trimRight();
}

String _limitVoiceText(String text, int maxUnits) {
  if (text.length <= maxUnits) return text;
  final last = text.codeUnitAt(maxUnits - 1);
  final splitsSurrogate = last >= 0xD800 && last <= 0xDBFF;
  return text.substring(0, splitsSurrogate ? maxUnits - 1 : maxUnits);
}

/// The last step before any voice: what a person would say out loud, nothing else.
///
/// Rules follow the usual text-to-speech normalisers (the Kokoro/misaki and NeMo
/// text-processing rule sets): emoji and pictographs are dropped by their Unicode
/// property, quote marks and brackets are not read, and symbols that carry meaning
/// are said as words. Display text is never changed; this is for speech only.
/// Kept in step with HaleySpeechClean.java, which applies the same rules to the
/// native voices (wake panel, Kokoro, bundled voice).
String haleySayable(String text) {
  var t = text;
  // Emoji, pictographs and their joiners, variation selectors, skin tones, flags, keycaps, tags.
  t = t.replaceAll(
      RegExp(r'[\p{Extended_Pictographic}\u{1F1E6}-\u{1F1FF}\u{1F3FB}-\u{1F3FF}\u{E0020}-\u{E007F}\u200D\uFE0E\uFE0F\u20E3]',
          unicode: true),
      ' ');
  // Text emoticons.
  t = t.replaceAll(RegExp(r'(?:^|(?<=\s))[:;=8][-^o]?[)(DPpOo3/\\|\]\[*]+(?=\s|$|[.,!?])'), ' ');
  // Links nobody wants spelled out.
  t = t.replaceAll(RegExp(r'\b(?:https?://|www\.)\S+', caseSensitive: false), 'a link');
  // Symbols with meaning, said as words.
  t = t
      .replaceAllMapped(RegExp(r'(\d)\s*%'), (m) => '${m[1]} percent')
      .replaceAllMapped(RegExp(r'([$€£¥])\s?(\d[\d,]*(?:\.\d+)?)'),
          (m) => '${m[2]} ${_money(m[1]!, m[2]!)}')
      .replaceAllMapped(RegExp(r'(\d)\s*°\s*([CF])\b'), (m) => '${m[1]} degrees ${m[2] == 'C' ? 'Celsius' : 'Fahrenheit'}')
      .replaceAll('°', ' degrees')
      .replaceAllMapped(RegExp(r'#\s?(\d)'), (m) => 'number ${m[1]}')
      .replaceAllMapped(RegExp(r'(?<=\d)\s*\+\s*(?=\d)'), (m) => ' plus ')
      .replaceAllMapped(RegExp(r'(?<=\d)\s*=\s*(?=\d)'), (m) => ' equals ')
      .replaceAllMapped(RegExp(r'(?<=\d)\s*[×x]\s*(?=\d)'), (m) => ' times ')
      .replaceAllMapped(RegExp(r'(?<=\d)\s*÷\s*(?=\d)'), (m) => ' divided by ')
      .replaceAllMapped(RegExp(r'(?<=\d)\s*-\s*(?=\d+\s*(?:am|pm|percent|minutes?|hours?|days?|years?)\b)'), (m) => ' to ')
      .replaceAllMapped(RegExp(r'(?:^|(?<=\s))~\s*(?=\d)'), (m) => 'about ')
      .replaceAll(RegExp(r'\s*(?:->|=>|→|⟶)\s*'), ' to ')
      .replaceAll('&', ' and ')
      .replaceAllMapped(RegExp(r'(\w)@(\w)'), (m) => '${m[1]} at ${m[2]}')
      .replaceAll('@', ' at ')
      .replaceAllMapped(RegExp(r'([A-Za-z])/([A-Za-z])'), (m) => '${m[1]} ${m[2]}')
      .replaceAll('…', '.')
      .replaceAll(RegExp(r'\.{2,}'), '.')
      .replaceAll(RegExp(r'\s*[—–]\s*'), ', ');
  // Curly apostrophes inside words stay as apostrophes ("don’t"); every other quote mark goes.
  t = t
      .replaceAllMapped(RegExp(r"(?<=\p{L})[’‘`´](?=\p{L})", unicode: true), (m) => "'")
      .replaceAll(RegExp(r'["“”„‟«»‹›]'), '')
      .replaceAll(RegExp(r"(?:^|(?<=[\s(\[]))['‘’`]|['‘’`](?=[\s.,!?;:)\]]|$)"), '');
  // Brackets and leftover marks are not read.
  t = t.replaceAll(RegExp(r'[()\[\]{}<>|\\^*_~`]'), ' ');
  return t
      .replaceAll(RegExp(r'\s+'), ' ')
      .replaceAllMapped(RegExp(r'\s+([.,!?;:])'), (m) => m[1]!)
      .replaceAllMapped(RegExp(r'([.,!?;:])(?:\s*[.,;:])+'), (m) => m[1]!)
      .replaceAll(RegExp(r'^[\s.,;:!?]+'), '')
      .trim();
}

String _money(String sign, String amount) {
  final one = amount == '1' || amount == '1.00';
  return switch (sign) {
    r'$' => one ? 'dollar' : 'dollars',
    '€' => one ? 'euro' : 'euros',
    '£' => one ? 'pound' : 'pounds',
    _ => 'yen',
  };
}
