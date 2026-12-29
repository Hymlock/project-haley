// What the owner meant when the recogniser heard it a little wrong: "opened the
// camra", "set a timmer", "whats the whether", "halo open spotify", "take a
// pitcher". Voice turns only (typed text is taken as written). Conservative: it
// fixes the command words at the front of a request, never the words that follow
// "remember", "note", "text ... saying" or a search, so a saved value or a message
// stays exactly as said. The same mishearings as the wake panel's own matcher
// (HaleyAssistantSessionService), plus a small edit-distance check against the
// command vocabulary.
final class HaleyHeard {
  const HaleyHeard._();

  /// Her name as the recogniser may write it, at the start, with or without "hey".
  static final _name = RegExp(
      r"^(?:(?:hey|hay|hi|ok|okay|a) )?(?:haley|hailey|hayley|haylee|hailee|halley|hallie|halle|hali|halo|holly|hey lee|hay lee)\b(?!['’]s\b)[ ,]*(?:(?:haley|hailey|hayley)\b(?!['’]s\b)[ ,]*)?",
      caseSensitive: false);

  /// Fillers before a request.
  static final _filler = RegExp(r'^(?:(?:um+|uh+|er+|erm|so|well|okay|ok|alright|hey) )+', caseSensitive: false);

  /// A command verb heard in the past tense at the start: "opened youtube".
  static const _past = {
    'opened': 'open', 'opens': 'open', 'oben': 'open', 'closed': 'close', 'closes': 'close',
    'called': 'call', 'texted': 'text', 'played': 'play', 'turned': 'turn', 'recorded': 'record',
    'started': 'start', 'stopped': 'stop', 'stops': 'stop', 'stopt': 'stop', 'remembered': 'remember',
    'organized': 'organize', 'organizes': 'organize', 'organised': 'organize', 'docked': 'dock', 'docks': 'dock',
    'translated': 'translate', 'scanned': 'scan', 'searched': 'search', 'showed': 'show', 'reed': 'read',
  };

  /// Whole-word mishearings of command words.
  static const _words = {
    'camra': 'camera', 'camara': 'camera', 'cammera': 'camera', 'kamera': 'camera',
    'timmer': 'timer', 'timor': 'timer', 'pitcher': 'picture', 'pitchers': 'pictures', 'pitchure': 'picture',
    'flashlite': 'flashlight', 'alarum': 'alarm', 'screen-shot': 'screenshot',
    'youtub': 'youtube', 'spotfy': 'spotify', 'whatsap': 'whatsapp',
  };

  static final _phrases = <RegExp, String>{
    RegExp(r'\bthe whether\b'): 'the weather',
    // "My phone's pictures", "my phones gallery": the phone's own, as "my phone pictures" (owner, Dec 13).
    RegExp(r"\b(?:phone['’]s|phones) (?=(?:photos?|pictures?|pics|gallery|camera|files?|folders?|downloads|music|songs|videos?)\b)"): 'phone ',
    RegExp(r'\b(?:my |the )?phone (?:file folders?|files? folders?|files|folders)$'): 'my files',
    RegExp(r'^(?:an|in|urn|earn|torn|ten|tern|churn) on (?=(?:the |my )?(?:bluetooth|wi-?fi|flashlight|torch|hotspot|airplane mode|do not disturb)\b)'): 'turn on ',
    RegExp(r'^(?:an|in|urn|earn|torn|ten|tern|churn) off (?=(?:the |my )?(?:bluetooth|wi-?fi|flashlight|torch|hotspot|airplane mode|do not disturb)\b)'): 'turn off ',
    RegExp(r'\bflash ?lite\b'): 'flashlight',
    RegExp(r'\bflash light\b'): 'flashlight',
    RegExp(r'\byou tube\b'): 'youtube',
    RegExp(r'\bscreen shot\b'): 'screenshot',
    RegExp(r'\bsum music\b'): 'some music',
    RegExp(r'\bturn of the\b'): 'turn off the',
    RegExp(r'\b(?:good by|good bye|goodby|good buy|good bi|bye bye)\b'): 'goodbye',
    RegExp(r'^(?:up in|oh pen|o pen|hope in|up and) (?=(?:the|my|a|this|that)\b)'): 'open ',
    // "Exit full screen" run together; the whole request, so "exit the screen share" is not touched.
    RegExp(r'^(?:exit(?:able|ed|ing|s|ful|full)?|exit of|exit a|exit the|exits the) ?screen$'): 'exit full screen',
    RegExp(r'^take picture\b'): 'take a picture',
    RegExp(r'^close camera\b'): 'close the camera',
  };

  /// Requests whose words after the verb are the owner's own content.
  static final _content = RegExp(r'^(?:remember|note|write|type|text|message|send|search|google|translate|say|spell|define|look up)\b');

  /// Command words a near miss may be corrected to (length 5 or more).
  static const _vocabulary = [
    'camera', 'picture', 'pictures', 'photo', 'video', 'timer', 'alarm', 'weather', 'settings', 'spotify', 'youtube',
    'flashlight', 'music', 'messages', 'screenshot', 'calendar', 'reminder', 'document', 'recording', 'gallery',
    'battery', 'bluetooth', 'volume', 'brightness', 'notifications', 'translate', 'record', 'whatsapp', 'contacts',
  ];


  // The command words may be normalized, but the address is data. In
  // particular a path, query, percent escape or fragment can be case-sensitive.
  static final _literalWeb = RegExp(
    r'^(?:(?:um+|uh+|so|okay|ok)[,\s]+)*'
    r'(?:(?:(?:hey|hi|ok|okay)\s+)?(?:haley|hailey|hayley)[,\s]+)?'
    r'(?:(?:please|can you|could you|would you)\s+)?'
    r'(?:(?:open|launch)\s+(?:(?:my|the)\s+)?(?:chrome|firefox|edge|browser|web browser|internet)(?:\s+(?:browser|app))?\s+and\s+)?'
    r'(?:open|go to|visit|load|pull up|show me)\s+(?:(?:the\s+)?(?:website|site|web ?page|page)\s+)?'
    r'((?:https?://)?(?:[a-z0-9-]+\.)+(?:com|org|net|edu|gov|io|co|uk|ca|de|fr|app|dev|tv|me|info|us|ai)(?:[/?#][^\s<>"\\]*)?)'
    r'(?:\s*,?\s+please[.!?]*)?$',
    caseSensitive: false,
  );

  /// An explicit address for Android, not a search or permission to fetch.
  static String? literalWebAddress(String words) {
    final t = words.trim();
    if (t.length > 2048) return null;
    return _literalWeb.firstMatch(t)?.group(1);
  }

  /// Typed words are kept as typed, but for the phone's own things by their other names.
  static String typed(String said) {
    final t = said.trim();
    if (literalWebAddress(t) != null || _content.hasMatch(t.toLowerCase())) return t;
    return t
        .replaceAll(RegExp(r"\b(?:phone['’]s|phones) (?=(?:photos?|pictures?|pics|gallery|camera|files?|folders?|downloads|music|songs|videos?)\b)", caseSensitive: false), 'phone ')
        .replaceFirst(RegExp(r'\b(?:my |the )?phone (?:file folders?|files? folders?|files|folders)[.!?]*$', caseSensitive: false), 'my files');
  }

  static String normalize(String said) {
    var t = said.trim();
    if (t.isEmpty || literalWebAddress(t) != null) return t;
    final lower = t.toLowerCase().replaceAll('’', "'");
    var w = lower.replaceFirst(_name, '').replaceFirst(_filler, '').replaceFirst(RegExp(r'^please '), '').replaceFirst(RegExp(r'[ ,]+please[.!]?$'), '').trim();
    if (w.isEmpty) return t;
    w = unstutter(w);
    final first = w.split(' ').first;
    final verb = _past[first];
    if (verb != null) w = '$verb${w.substring(first.length)}';
    // Only the front of a content request is touched; all of a command is.
    final words = w.split(' ');
    final fixUpTo = _content.hasMatch(w) ? 1 : words.length;
    for (var i = 0; i < words.length && i < fixUpTo; i++) {
      words[i] = _words[words[i]] ?? _near(words[i]) ?? words[i];
    }
    w = words.join(' ');
    if (!_content.hasMatch(w)) {
      for (final e in _phrases.entries) {
        w = w.replaceAll(e.key, e.value);
      }
    }
    // Nothing changed but case: keep the owner's own text.
    return w == lower.trim() ? t : w;
  }

  static const _starters = 'open|launch|close|turn|show|read|send|take|find|tell|search|go|put|what|what is|whats|how|where|when|who|can you|could you|i want|i need|set|make|play|call|text|start|stop|create|add|delete|remove|message';

  /// A request begun twice, as people do while they think: "open my open my Google Drive",
  /// "what is the what is the weather", "turn on turn on the light". Only at its front, so a name
  /// or a message that repeats a word stays as said.
  static String unstutter(String said) {
    var w = said;
    for (var before = ''; before != w;) {
      before = w;
      w = w
          // The same two to four words again.
          .replaceFirstMapped(RegExp(r'^((?:(?!(?:zero|one|two|three|four|five|six|seven|eight|nine|oh|\d+)\b)\S+ ){2,4}?)\1+(?=\S)'), (m) => m[1]!)
          // One request word again, with or without a filler between.
          .replaceFirst(RegExp('^($_starters) (?:(?:um|uh|er) )*(?=\\1 \\S)'), '')
          // "open my, open the gallery". Not for "play the play list" or "call the call center".
          .replaceFirst(RegExp(r'^(open|launch|close|send|find|bring up|pull up) (?:(?:um|uh|er|my|the|a) )+(?=\1 \S)'), '');
    }
    return w;
  }

  static String? _near(String word) {
    if (word.length < 5 || _vocabulary.contains(word) || word.endsWith('ing') || word.endsWith('ed')) return null;
    // A plural or a singular of a command word is not a mishearing.
    if (_vocabulary.contains('${word}s') || (word.endsWith('s') && _vocabulary.contains(word.substring(0, word.length - 1)))) return null;
    for (final v in _vocabulary) {
      if ((v.length - word.length).abs() > 1 || v[0] != word[0]) continue;
      // Another last letter makes another word ("times", "timer"): not a mishearing.
      if (v.length == word.length && v.substring(0, v.length - 1) == word.substring(0, word.length - 1)) continue;
      if (distance(word, v) == 1) return v;
    }
    return null;
  }

  /// Edit distance between two short words.
  static int distance(String a, String b) {
    final row = List<int>.generate(b.length + 1, (j) => j);
    for (var i = 1; i <= a.length; i++) {
      var corner = row[0];
      row[0] = i;
      for (var j = 1; j <= b.length; j++) {
        final keep = row[j];
        row[j] = [row[j] + 1, row[j - 1] + 1, corner + (a[i - 1] == b[j - 1] ? 0 : 1)].reduce((x, y) => x < y ? x : y);
        corner = keep;
      }
    }
    return row[b.length];
  }
}
