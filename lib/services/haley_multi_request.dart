// Several requests in one breath: "set a timer for ten minutes, turn on the
// flashlight and then tell me the weather". Split offline into an ordered step
// list; JarvisService runs each step as its own turn, in order, with the same
// origin as the whole, so every step gets its normal route (fast commands,
// Haley's intercepts, and the planner for anything nothing else owns).
// Splitting never adds permission: a step can do only what it could do alone.
//
// Conservative on purpose: plain "and" splits only between two commands
// ("turn on the torch and play music"), never inside one ("text mum and dad",
// "salt and pepper"), and never after a verb that takes free text (text,
// note, remind, translate, search ...), where only "and then", "then", ";"
// or a new sentence splits. "Open <app> and <do something>" stays one goal
// for the planner. Explicit "brain dump" requests use the same queue.

import 'haley_heard.dart';
import 'haley_standard_commands.dart';
import 'haley_volume.dart';
import 'owner_memory.dart';

final class HaleyMultiRequest {
  const HaleyMultiRequest._();

  static const maxSteps = 6;

  static const privateMemoryStep = 'Private memory request';
  static const privateMemoryNote =
      'Memory requests need a private reply. Ask for this step on its own.';

  /// Standalone memory questions and changes have their own private replies.
  /// A multi-step queue is saved as task history before any work runs.
  static bool isPrivateMemoryStep(String words) =>
      OwnerMemory.commandOf(words) != MemoryCommand.none ||
      OwnerMemory.commandOf(HaleyHeard.normalize(words)) != MemoryCommand.none;

  /// Words that start a command. Plain "and" splits only before one of these.
  static const _verbs = <String>{
    'turn', 'switch', 'set', 'open', 'launch', 'close', 'play', 'pause', 'resume', 'skip', 'stop', 'start',
    'call', 'ring', 'text', 'message', 'email', 'send', 'remind', 'add', 'take', 'show', 'read', 'tell', 'give',
    'whats', 'what', 'how', 'when', 'where', 'who', 'check', 'mute', 'unmute', 'lock', 'navigate', 'create', 'make',
    'write', 'note', 'translate', 'search', 'find', 'look', 'increase', 'decrease', 'raise', 'lower', 'put',
    'schedule', 'book', 'cancel', 'delete', 'remove', 'save', 'share', 'copy', 'summarize', 'summarise', 'scan',
    'record', 'snooze', 'dismiss', 'enable', 'disable', 'toggle', 'go', 'get', 'list', 'clear', 'remember',
    'flip', 'roll', 'convert', 'calculate', 'spell', 'define', 'generate', 'draw', 'run', 'answer', 'hang',
  };

  /// Verbs whose object is free text: plain "and" after them is part of the text.
  static final _freeText = RegExp(
      r'^(?:text|message|email|send|write|note|remember|remind|translate|search|look up|find|tell \w+ that|say|define|spell|add|draw|generate|paint|compose|make (?:me )?(?:a |an |another |\w+ )?(?:picture|image|photo|drawing|song|sound|tune|poem|story)s?|create (?:me )?(?:a |an |another |\w+ )?(?:picture|image|photo|drawing|song|sound|tune|note)s?)\b');

  /// Verbs that make something from a description: "a cat and a dog" is one picture, but a new
  /// command after "and" ("... and make a picture of a boat", "... and what is 9 times 9") is
  /// the next request.
  static final _makes = RegExp(
      r'^(?:draw|generate|paint|compose|(?:make|create)(?: me)? (?:a |an |another |one |some |\w+ )?(?:picture|image|photo|drawing|song|sound|tune|poem|story)s?)\b');
  static final _newCommand = RegExp(
      r'^(?:(?:make|create|generate|draw|paint|compose) (?:a|an|another|one|two|three|four|five|six|seven|eight|nine|ten|eleven|twelve|some|me|\d{1,2})\b'
      r'|what is|whats|what time|what day|how much|how many|how long|how far|when is|where is|who is'
      r'|turn (?:on|off|up|down)|switch (?:on|off)|set (?:a|an|the|my)|tell me|show (?:me|my)|remind me|take a|play (?:some|my|the)|open (?:the|my))\b');

  static const _numbers = {'two': 2, 'three': 3, 'four': 4, 'five': 5, 'six': 6, 'seven': 7, 'eight': 8, 'nine': 9, 'ten': 10, 'eleven': 11, 'twelve': 12};
  static final _several = RegExp(
      r'^((?:please )?(?:make|create|generate|draw|paint)(?: me)?) (two|three|four|five|six|seven|eight|nine|ten|eleven|twelve|\d{1,2}) (?:different |separate |new )?(pictures|images|photos|drawings|songs|sounds) (.+)$',
      caseSensitive: false);

  static final _oneOfEach = RegExp(
      r'^((?:please )?(?:make|create|generate|draw|paint)(?: me)?) (?:some |a few |the )?(pictures|images|photos|drawings|songs|sounds) (of|about|with|for) (.+)$',
      caseSensitive: false);
  static final _andAnother = RegExp(
      r'^((?:please )?(?:make|create|generate|draw|paint)(?: me)?) ((?:a|an) (?:picture|image|photo|drawing|song|sound)) (of|about|with|for) (.+?),? and (?:another|another one|one|a second one) (of|about|with|for) (.+)$',
      caseSensitive: false);

  /// "Make six pictures of a cow" is six jobs, each its own row in the queue.
  static List<String> _each(String step) {
    // "Make pictures of a red barn and a blue boat": the plural asks for one of each subject.
    final list = _oneOfEach.firstMatch(step.trim());
    if (list != null) {
      final kind = list[2]!.toLowerCase();
      final one = kind.substring(0, kind.length - 1);
      final article = RegExp('^[aeiou]').hasMatch(one) ? 'an' : 'a';
      final subjects = [
        for (final s in list[4]!.split(RegExp(r'\s*,\s*(?:and\s+)?|\s+and\s+', caseSensitive: false)))
          if (s.trim().isNotEmpty) s.trim(),
      ];
      if (subjects.length >= 2 && subjects.length <= 12) {
        return [for (final s in subjects) '${list[1]} $article $one ${list[3]} $s'];
      }
    }
    // "Make a picture of a red barn and another of a blue boat".
    final more = _andAnother.firstMatch(step.trim());
    if (more != null) {
      return ['${more[1]} ${more[2]} ${more[3]} ${more[4]}', '${more[1]} ${more[2]} ${more[5]} ${more[6]}'];
    }
    final m = _several.firstMatch(step.trim());
    if (m == null) return [step];
    final n = _numbers[m[2]!.toLowerCase()] ?? int.tryParse(m[2]!) ?? 1;
    if (n < 2 || n > 12) return [step];
    final kind = m[3]!.toLowerCase();
    final one = kind.substring(0, kind.length - 1);
    final article = RegExp('^[aeiou]').hasMatch(one) ? 'an' : 'a';
    return [for (var i = 0; i < n; i++) '${m[1]} $article $one ${m[4]}'];
  }

  static final _openApp = RegExp(r'^(?:open|launch|go to|start) (?!a timer|the timer|a stopwatch)\S');

  // Explicit list introductions use the normal ordered queue, not the old
  // parallel execution helper. An ordinary "a few things about Paris" is
  // not a list: the conversational introductions require punctuation.
  static final _brainDump = RegExp(
    r'^(?:(?:hey |ok |okay )?(?:haley|jarvis)[, ]+)?(?:please |can you |could you )?'
    r'(?:(?:brain ?dump|process this dump|decouple|multi[- ]?task)'
    r'(?: (?:this|these|that|all of this|for me|mode))?\b(?:\s*[:,.]\s*|\s+)'
    r'|(?:do (?:all (?:of )?)?(?:these|this stuff|the following)(?: things| for me)?)\s*[:,]\s*'
    r'|(?:i (?:have|got|need) )?(?:a few|several|a bunch of|a couple of) things'
    r'(?: for you| to do| i need)?\s*[:,]\s*)',
    caseSensitive: false,
  );

  /// A request for help structuring tasks, without any tasks to run yet.
  static bool helpOnly(String said) => RegExp(
    r'^(?:please )?(?:brain ?dump|multi[- ]?task|do (?:a few|several|multiple) things(?: in one go| at once)?|i (?:have|have got|need to do) (?:a few|several|a bunch of) things(?: to do)?)[.!?]*$',
    caseSensitive: false,
  ).hasMatch(said.trim());

  /// A named queue request, rather than an ordinary sentence about multitasking.
  static bool explicitList(String said) {
    final text = said.trim();
    final prefix = _brainDump.firstMatch(text);
    if (prefix == null || text.substring(prefix.end).trim().isEmpty) {
      return false;
    }
    final opener = text.substring(0, prefix.end);
    return RegExp(
      r'[:,.]\s*$|\b(?:brain ?dump|process this dump|multi[- ]?task (?:this|these|that|all of this|for me|mode))\s*$',
      caseSensitive: false,
    ).hasMatch(opener);
  }

  /// The steps, or null when this is one request.
  static List<String>? split(String raw) {
    // "Multitask this: ..." and "brain dump: ..." are the same queue; the words are dropped.
    final text = raw.trim().replaceFirst(_brainDump, '').trim();
    // A semicolon in an explicit address is not a new request.
    if (HaleyHeard.literalWebAddress(text) != null || text.length < 8 || text.length > 600) return null;
    // Quoted text is one piece: protect it from splitting.
    final quotes = <String>[];
    // "Set the volume to max and the brightness to half": the second setting has the same verb.
    final work = text
        .replaceFirstMapped(
            RegExp(r'^((?:(?:please|can you|could you) )?(set|turn|put|bring) (?:the |my )?(?:[a-z]+ )?(?:volume|brightness) (?:to |at |up|down|all the way).*?),? and ((?:the |my )?(?:[a-z]+ )?(?:volume|brightness) (?:to |at |up|down|all the way))',
                caseSensitive: false),
            (m) => '${m[1]} and ${m[2]!.toLowerCase()} ${m[3]}')
        .replaceFirst(RegExp(r'^(?:please|(?:can|could|would) you)[\s,]+', caseSensitive: false), '')
        // "seven a.m. alarm" is one request: a.m. and p.m. are not sentence ends.
        .replaceAllMapped(RegExp(r'\b([ap])\. ?m\.?(?=\s|$)', caseSensitive: false), (m) => '${m[1]}m')
        .replaceAllMapped(RegExp(r'"[^"]*"|“[^”]*”'), (m) {
      quotes.add(m[0]!);
      return '\u0000${quotes.length - 1}\u0000';
    });
    // Strong separators first.
    const sequence = r';|,?\s+and then\s+|,\s*then\s+|\s+then\s+(?=[a-z])|,?\s+and also\s+|,?\s+after that,?\s+|,?\s+also\s+(?=[a-z])';
    const sentence = r'\.\s+(?=[A-Za-z])';
    final strong = RegExp(r'\s*(?:' + sequence + '|' + sentence + r')\s*',
        caseSensitive: false);
    final pieces = <String>[];
    for (final part in work.split(strong)) {
      pieces.addAll(_splitWeak(part));
    }
    final steps = <String>[];
    for (var p in pieces) {
      p = p
          .replaceAllMapped(RegExp('\u0000(\\d+)\u0000'), (m) => quotes[int.parse(m[1]!)])
          .replaceFirst(RegExp(r'^(?:and|also|please|then|plus)\s+', caseSensitive: false), '')
          .replaceFirst(RegExp(r'[,.\s]+$'), '')
          .trim();
      if (p.isEmpty) continue;
      // "take a screenshot and read it to me": a step about "it" needs the step
      // before it, so the two stay one request.
      // "Play some music and turn it up": that "it" is the volume, a request of its own.
      if (steps.isNotEmpty && _refersBack.hasMatch(_norm(p)) && (HaleyVolume.parse(_norm(p)) == null || _makes.hasMatch(_norm(steps.last)))) {
        steps[steps.length - 1] = '${steps.last} and $p';
        continue;
      }
      // A station request depends on opening Pandora; scope it to Pandora
      // rather than falling through to a different installed media player.
      if (steps.isNotEmpty &&
          RegExp(r'^(?:open|launch) (?:the )?pandora(?: radio)?(?: app)?$').hasMatch(_norm(steps.last)) &&
          RegExp(r'^(?:play|put on) .+').hasMatch(_norm(p))) {
        steps.add(RegExp(r'\bon pandora(?: radio)?$').hasMatch(_norm(p)) ? p : '$p on Pandora');
        continue;
      }
      // "open youtube" + "search for cats" stays one planner goal.
      // "Open the clock app and show me the timer": a step that one of her own routes does by
      // itself is its own request, so each runs the way it runs alone (phone, Dec 30: the two
      // as one went to no route at all). Words those routes take whole stay whole.
      if (steps.isNotEmpty && _openApp.hasMatch(_norm(steps.last)) && !_standalone(_norm(p)) && !_doneAlone(steps.last, p)) {
        steps[steps.length - 1] = '${steps.last} and $p';
        continue;
      }
      steps.add(p);
    }
    // A period alone doesn't turn a remark plus a question into two jobs.
    // Explicit lists and intentional sequencing keep their usual behavior.
    if (RegExp(sentence).hasMatch(work) && !explicitList(raw) &&
        !RegExp(sequence, caseSensitive: false).hasMatch(work) &&
        steps.where((s) => _verbs.contains(_norm(s).split(RegExp(r'\s+')).first)).length < 2) {
      return null;
    }
    // "No, that's not right. That's like a humanoid goat. I want an actual goat." is one request
    // and what the owner has to say about it, not three jobs (phone, Dec 12: three red failures).
    final kept = <String>[];
    var before = '';
    for (final s in steps) {
      if (!_remark.hasMatch(_norm(s))) {
        kept.add('$before$s');
        before = '';
      } else if (kept.isEmpty) {
        before = '$before$s. ';
      } else {
        kept.last = '${kept.last}. $s';
      }
    }
    if (before.isNotEmpty) return null; // nothing but remarks
    steps
      ..clear()
      ..addAll(kept);
    // A counted request becomes one step per item.
    final counted = [for (final s in steps) ..._each(s)];
    steps
      ..clear()
      ..addAll(counted);
    if (steps.length < 2) return null;
    // "Open my camera and tell me what this is / take a picture and send it to Sam":
    // the live camera takes the whole sentence, so it is one request.
    if (_openCamera.hasMatch(_norm(steps.first))) return null;
    if (steps.any((s) => s.length < 3)) return null;
    // Nothing is dropped: a long list runs whole, and the queue card shows every step.
    return steps;
  }

  /// Something said about things, not something asked for.
  static final _remark = RegExp(
      r"^(?:no|nope|yes|yeah|yep|well|wrong|sorry|oops|not|but|because|actually|thats|that (?:is|was|looks|isnt|wasnt)|this (?:is|was|looks)|its|it (?:is|was|looks|isnt|wasnt|should|has to)|theres|there (?:is|are|was)|they(?:re| are)|hes|shes|he (?:is|was)|she (?:is|was)|you(?:re| are| were| did| didnt| got| made| keep)|im|ive|i (?:dont|didnt|am|was|have|think|thought|said|meant|like|love|hate|just))(?: |$)");

  static final _openCamera = RegExp(r"^(?:open|start|turn on|launch|bring up|use) (?:up )?(?:my |the |your |haleys )?(?:live )?(?:camera|cam)$");
  static final _refersBack = RegExp(r"^(?:\w+ ){0,2}(?:it|them|that one)(?: |$)|^tell me what (?:it|that) (?:says|is)|^what does it say");

  /// Plain ", and" / "and" / "," between two commands.
  static List<String> _splitWeak(String part) {
    final words = part.split(RegExp(r'\s+'));
    final out = <String>[];
    var current = <String>[];
    bool commandStart(List<String> ws) => ws.isNotEmpty && _verbs.contains(_norm(ws.first));
    for (var i = 0; i < words.length; i++) {
      final w = words[i];
      final lw = _norm(w);
      final next = words.skip(i + 1).toList();
      final afterAnd = lw == 'and' && current.isNotEmpty && commandStart(next);
      final afterComma = w.endsWith(',') && commandStart(next) && current.isNotEmpty;
      final soFar = _norm([...current, if (!afterAnd) w].join(' '));
      final canSplit = commandStart(current.isEmpty ? [w] : current) &&
          (!_freeText.hasMatch(soFar) || (_makes.hasMatch(soFar) && _newCommand.hasMatch(_norm(next.join(' ')))));
      if (afterAnd && canSplit) {
        out.add(current.join(' '));
        current = [];
        continue;
      }
      if (afterComma && canSplit) {
        current.add(w.substring(0, w.length - 1));
        out.add(current.join(' '));
        current = [];
        continue;
      }
      current.add(w);
    }
    if (current.isNotEmpty) out.add(current.join(' '));
    return out;
  }

  static final _commands = HaleyStandardCommands();

  /// [step] after [open] is one her own phone routes do as it is, and the two together are not.
  static bool _doneAlone(String open, String step) {
    try {
      // "Open Chrome and go to example.com": the page belongs in that browser.
      if (HaleyHeard.literalWebAddress(step) != null) return false;
      return _commands.wants(step) && !_commands.wants('$open and $step');
    } on Object {
      return false;
    }
  }

  /// "Open the clock app" then steps her own phone routes do alone ("show me the timer"): quick,
  /// in that order, one answer, never the queue card.
  static bool opensThenOwn(List<String> parts) =>
      parts.length >= 2 && _openApp.hasMatch(_norm(parts.first)) &&
      parts.skip(1).every((p) => _doneAlone(parts.first, p));

  /// A step that makes sense on its own even right after "open (app)".
  static bool _standalone(String s) => RegExp(
          r'^(?:turn|switch|set|mute|unmute|lock|call|remind|whats|what|how|when|tell me|take a|start a timer|set a timer|play music|volume|brightness)\b')
      .hasMatch(s);

  static String _norm(String s) => s.toLowerCase().replaceAll(RegExp(r"[’'?!,.]"), '').trim();

  /// Short words for the screen: "1. set a timer … 2. turn on the torch".
  static String describe(List<String> steps) =>
      [for (final (i, s) in steps.indexed) '${i + 1}. $s'].join('  ');
}
