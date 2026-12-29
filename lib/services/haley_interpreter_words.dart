import 'haley_translation.dart';

/// What the owner says to have Haley interpret between two people, and the languages named in it.
class HaleyInterpreterWords {
  const HaleyInterpreterWords._();

  static final _names = HaleyTranslation.languages.keys.join('|');
  static final _asks = RegExp(
      '^(?:haley,? )?(?:(?:can|could|would|will) you )?(?:please )?(?:i need (?:an? |the )?|'
      '(?:open|start|use|launch|turn on|be|bring up) (?:up )?(?:the |my |our |an? )?)'
      '(?:(?:live|conversation|two[- ]way|voice|$_names) )*'
      '(?:interpreter|polyglot(?: diplomat)?|(?:live|voice|conversation) (?:translator|translation))(?<rest>.*)\$');
  static final _acts = RegExp(
      '^(?:haley,? )?(?:(?:can|could|would|will) you )?(?:please )?(?:help me )?(?:interpret|translate)'
      '(?= (?:between|for (?:me|us)|(?:this|our|the|a|my) (?:conversation|talk)))(?<rest>.*)\$');
  static final _talks = RegExp(
      '^(?:haley,? )?(?:(?:can|could|would|will) you )?(?:please )?help me (?:talk|speak) (?:to|with)(?<rest> .*\\b(?:$_names)\\b.*)\$');
  static final _fill = RegExp('^(?: (?:for|me|us|between|with|and|a|an|this|that|our|the|conversation|talk|in|into|to|from|'
      'mode|talking|speaking|talks?|speaks?|who|only|my|friend|neighbou?r|person|man|woman|lady|guy|people|someone|somebody|'
      'waiter|driver|doctor|customer|two|both|please|now|$_names))*\$');

  /// The languages named, in order and by the interpreter's own names; null when this is no such request.
  static List<String>? ask(String said) {
    final t = said.toLowerCase().replaceAll(RegExp(r'[.?!,]+(?=\s|$)'), '').replaceAll(RegExp(r'\s+'), ' ').trim();
    final m = _asks.firstMatch(t) ?? _acts.firstMatch(t) ?? _talks.firstMatch(t);
    if (m == null || !_fill.hasMatch(m.namedGroup('rest')!)) return null;
    final out = <String>[];
    for (final n in RegExp('\\b(?:$_names)\\b').allMatches(t)) {
      final name = named(n[0]!);
      if (!out.contains(name)) out.add(name);
    }
    return out;
  }

  static String named(String word) {
    final w = switch (word.toLowerCase()) { 'mandarin' => 'chinese', 'tagalog' => 'filipino', final w => w };
    return w[0].toUpperCase() + w.substring(1);
  }

  /// Said to the interpreter itself to end it.
  static bool ends(String said) => RegExp(
          r"^(?:(?:ok|okay|thanks|thank you) )?(?:$_her )?(?:please )?(?:(?:stop|end|close|finish|quit|turn off|exit) (?:the |this |your )?(?:live )?"
          r"(?:interpret(?:er|ing)|translat(?:or|ing|ion)|conversation)|we(?:'re| are) (?:done|finished) (?:interpreting|translating))"
          r"(?: now| please| $_her)*$".replaceAll(r'$_her', _her))
      .hasMatch(_plain(said)) ||
      // With her name in it a plain "stop" is for her; without it, it may be for the other person.
      RegExp("^(?:ok |okay |thanks |thank you )?$_her (?:please )?(?:stop|stop listening|that's all|that is all|that'll be all|that will be all|we're done|we are done|goodbye|thank you|thanks|i'm done|end)(?: now| please| thanks| thank you)*\$")
          .hasMatch(_plain(said));

  static const _her = r'(?:hey )?(?:haley|hailey|hayley|halley|haleigh)';

  static String _plain(String said) =>
      said.toLowerCase().replaceAll('’', "'").replaceAll(RegExp(r'[.,!?]+'), ' ').replaceAll(RegExp(r'\s+'), ' ').trim();

  /// Said to her when she took the last turn for the wrong one of the two languages
  /// ("Haley, wrong language", "Haley, that was Spanish", "Haley, swap that"). Her name is needed:
  /// without it, it may be the other person's words to translate.
  static bool swaps(String said) => RegExp(
          '^$_her (?:please )?(?:(?:that was|that is|that\'s|it was) (?:the )?(?:wrong language|(?:in )?(?:$_names))|wrong language|'
          '(?:swap|switch|flip|redo) (?:that|it|the last one|the last turn)(?: around)?)(?: please| now)?\$')
      .hasMatch(_plain(said).replaceFirst(RegExp('^$_her '), 'haley '));

  /// The language a spoken swap names ("Haley, that was Spanish"), or null when it names none.
  static String? swapNames(String said) {
    if (!swaps(said)) return null;
    final m = RegExp('(?:that was|that is|that\'s|it was) (?:the )?(?:in )?($_names)\\b').firstMatch(_plain(said));
    return m == null ? null : named(m[1]!);
  }

  /// Other languages asked for in the middle of it ("Haley, switch to French"); null for anything else.
  static List<String>? change(String said) {
    final t = _plain(said).replaceFirst(RegExp('^$_her '), 'haley ');
    final m = RegExp('^haley (?:please )?(?:switch|change|go) (?:(?:the )?languages? )?to (?<one>$_names)(?: and (?<two>$_names))?(?: now| please)?\$').firstMatch(t);
    if (m != null) return [named(m.namedGroup('one')!), if (m.namedGroup('two') case final two?) named(two)];
    final asked = ask(t);
    return asked == null || asked.isEmpty ? null : asked;
  }
}
