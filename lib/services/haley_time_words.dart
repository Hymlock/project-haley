// Reads a time, a day or a length of time out of ordinary speech, for timers, alarms and
// reminders (owner, Dec 12: "include military time and any other oddities"). It looks for the
// time itself anywhere in the sentence, takes it out, and leaves the other words to the caller,
// so no sentence shape is required. Packages were looked at first: chrono_dart, the Dart port of
// chrono, reads written dates but claims no spoken numbers, military time, "quarter past" or
// repeating days.

/// A clock time as said. [marked] when morning or afternoon is certain (am, pm, noon, 24 hour).
class SaidTime {
  const SaidTime(this.hour, this.minute, {this.marked = false});
  final int hour, minute;
  final bool marked;

  /// Minutes added or taken away ("30 minutes before 8"). Crossing noon of an unsure time keeps it unsure.
  SaidTime plus(int minutes) {
    if (marked) {
      final at = (hour * 60 + minute + minutes) % 1440;
      return SaidTime(at ~/ 60, at % 60, marked: true);
    }
    final at = ((hour % 12) * 60 + minute + minutes) % 720;
    return SaidTime(at ~/ 60 == 0 ? 12 : at ~/ 60, at % 60);
  }

  SaidTime as(String half) => marked ? this : SaidTime(hour % 12 + (half == 'pm' ? 12 : 0), minute, marked: true);
}

/// What was found in a sentence: times, a day or repeating days, and the [rest] of the words with
/// a '§' where each was.
class SaidWhen {
  SaidWhen(this.times, this.days, this.date, this.part, this.cannot, this.rest);
  final List<SaidTime> times;

  /// Android's numbers, Sunday 1 to Saturday 7, for a repeating alarm.
  final List<int> days;
  final DateTime? date;

  /// morning, afternoon, evening or night.
  final String? part;

  /// A repeat no clock has ("every other Saturday").
  final bool cannot;
  final String rest;
}

abstract final class HaleyTimeWords {
  static const _ones = {
    'zero': 0, 'one': 1, 'two': 2, 'three': 3, 'four': 4, 'five': 5, 'six': 6, 'seven': 7, 'eight': 8, 'nine': 9, 'ten': 10,
    'eleven': 11, 'twelve': 12, 'thirteen': 13, 'fourteen': 14, 'fifteen': 15, 'sixteen': 16, 'seventeen': 17,
    'eighteen': 18, 'nineteen': 19,
  };
  static const _tens = {'twenty': 20, 'thirty': 30, 'forty': 40, 'fourty': 40, 'fifty': 50, 'sixty': 60, 'seventy': 70, 'eighty': 80, 'ninety': 90};
  static const _nth = {
    'first': 1, 'third': 3, 'fourth': 4, 'fifth': 5, 'sixth': 6, 'seventh': 7, 'eighth': 8, 'ninth': 9, 'tenth': 10,
    'eleventh': 11, 'twelfth': 12, 'thirteenth': 13, 'fourteenth': 14, 'fifteenth': 15, 'sixteenth': 16,
    'seventeenth': 17, 'eighteenth': 18, 'nineteenth': 19, 'twentieth': 20, 'thirtieth': 30,
  };
  static const _unit = r'(hours?|hrs?|minutes?|mins?|seconds?|secs?)\b';
  static const _dayNames = ['sunday', 'monday', 'tuesday', 'wednesday', 'thursday', 'friday', 'saturday'];
  static const _months = ['january', 'february', 'march', 'april', 'may', 'june', 'july', 'august', 'september', 'october', 'november', 'december'];

  static String _squeeze(String s) => s.replaceAll(RegExp(r'\s+'), ' ').trim();

  /// Lower case, numbers as digits, and the recogniser's usual slips put right.
  static String plain(String said) {
    var t = said.toLowerCase()
        .replaceAll(RegExp(r"[’']"), '')
        .replaceAll('½', ' half ')
        .replaceAllMapped(RegExp(r'\b(\d+) 1/2\b'), (m) => '${m[1]} and half')
        .replaceAll(RegExp(r'\b1/2\b'), 'half')
        .replaceAllMapped(RegExp(r'(\d),(\d{3})\b'), (m) => '${m[1]}${m[2]}')
        .replaceAllMapped(RegExp(r'\b(\d{1,2}) ?: ?(\d{2})\b'), (m) => '${m[1]}:${m[2]}')
        // 7.30 is a time, 2.5 and 2.25 hours are lengths.
        .replaceAllMapped(RegExp(r'\b(\d{1,2})\.([0-5]\d)\b(?! ?(?:h|min|sec))'), (m) => '${m[1]}:${m[2]}')
        .replaceAllMapped(RegExp(r'(^|[ \d])([ap])\.? ?m\b\.?'), (m) => '${m[1]} ${m[2]}m')
        .replaceAll(RegExp(r'\bo ?clock\b'), ' ')
        .replaceAll(RegExp(r'[-–,;?!"]|\.(?!\d)'), ' ')
        .replaceAll(RegExp(r'\b(?:1|one) time\b'), 'just once')
        .replaceAllMapped(RegExp(r'\b(\d+)(minute|min|hour|hr|second|sec)'), (m) => '${m[1]} ${m[2]}');
    final w = _squeeze(t).split(' '), out = <String>[];
    for (var i = 0; i < w.length; i++) {
      final next = i + 1 < w.length ? w[i + 1] : '';
      final tens = _tens[w[i]];
      if (tens != null && (_ones[next] ?? 0) >= 1 && _ones[next]! <= 9) {
        out.add('${tens + _ones[next]!}');
        i++;
      } else if (tens != null && next == 'second' && i + 2 == w.length && i > 0 && w[i - 1] == 'the') {
        out.add('${tens + 2}th');
        i++;
      } else if (tens != null && (_nth[next] ?? 99) <= 9) {
        out.add('${tens + _nth[next]!}th');
        i++;
      } else if (tens != null || _ones.containsKey(w[i])) {
        out.add('${tens ?? _ones[w[i]]}');
      } else if (_nth.containsKey(w[i])) {
        out.add('${_nth[w[i]]}th');
      } else if (w[i] == 'second' && i > 0 && (w[i - 1] == 'the' || _months.contains(w[i - 1]))) {
        out.add('2th');
      } else {
        out.add(const {'tues': 'tuesday', 'weds': 'wednesday', 'thurs': 'thursday', 'til': 'till', 'tomorrows': 'tomorrow', 'tonights': 'tonight'}[w[i]] ?? w[i]);
      }
    }
    t = out.join(' ');
    // "One more alarm", "two alarms for 7 and 8": a count, not a time.
    t = t.replaceAllMapped(RegExp(r'(^|\b(?!a |my |the |an )\w+ )1 (?=more |new |another |alarms?\b|timers?\b)'), (m) => '${m[1]}a ')
        .replaceAll(RegExp(r'\b[2-6] (?=(?:new |more )?(?:alarms|timers)\b)'), '')
        .replaceAll(RegExp(r'\bthis 1\b'), 'this');
    // A number written as the word it sounds like, only where nothing else makes sense.
    const sound = {'for': '4', 'to': '2', 'too': '2', 'ate': '8', 'won': '1', 'fore': '4'};
    return t
        .replaceAllMapped(RegExp('\\b(for|a|4) (for|to|too|ate|won|fore) (?=$_unit)'), (m) => '${m[1]} ${sound[m[2]]} ')
        .replaceAllMapped(RegExp(r'\b(at|for) (for|to|too|ate|won|fore)(?= (?:am|pm)\b| \d\d\b(?! (?:h|m|s))|$)'), (m) => '${m[1]} ${sound[m[2]]}')
        .replaceAllMapped(RegExp(r'\b(alarms?|timers?|up|clock) 4 (?=(?:\d:|\d{1,2}:\d\d|\d\b|\d{3,4}\b|\d{1,2} (?:am|pm)\b|noon|midnight|half|quarter|tomorrow|every))(?!\d\d am|\d\d pm)'), (m) => '${m[1]} for ');
  }

  // ---- a length of time ----------------------------------------------------

  static const _part = r'(?:(\d+(?:\.\d+)?)(?: and (?:a )?(half|quarter))?|(half)(?: an?)?|(?:an? |1 )?(quarter)(?: of)?(?: an?)?|(3 quarters)(?: of)?(?: an?)?|(an?)|(?:a )?(couple|few)(?: of)?|(?:(\d|a) )?hundred(?:(?: and)? (\d{1,2}))?) ?' + _unit + r'(?: and (?:a )?(half|quarter)\b(?! ?(?:h|m|s)))?';
  static final _one = RegExp(r'(?<![\w.:])(?!\d{3,4} ?h)' + _part);
  static final _more = RegExp('^(?: and)? (?:$_part)');
  static final _bare = RegExp(r'^(?: and)? (\d{1,2})\b(?!:| ?(?:am|pm|h|m|s|before|after|past|to)\b)');

  static double _secs(RegExpMatch m) {
    const share = {'half': .5, 'quarter': .25};
    final n = m[1] != null ? double.parse(m[1]!) + (share[m[2]] ?? 0)
        : m[3] != null ? .5
        : m[4] != null ? .25
        : m[5] != null ? .75
        : m[6] != null ? 1.0
        : m[7] != null ? (m[7] == 'few' ? 3.0 : 2.0)
        : (int.tryParse(m[8] ?? '') ?? 1) * 100.0 + int.parse(m[9] ?? '0');
    return (n + (share[m[11]] ?? 0)) * _size(m[10]!);
  }

  static int _size(String unit) => unit.startsWith('h') ? 3600 : unit.startsWith('m') ? 60 : 1;

  /// The first length of time in [t] (already [plain]): "an hour and a half", "1 hour 20".
  static ({int secs, int start, int end})? length(String t) {
    final m = _one.firstMatch(t);
    if (m == null) return null;
    var total = _secs(m), end = m.end, size = _size(m[10]!);
    while (size > 1) {
      final next = _more.firstMatch(t.substring(end));
      if (next != null && _size(next[10]!) < size) {
        total += _secs(next);
        size = _size(next[10]!);
        end += next.end;
        continue;
      }
      // "One hour thirty", "two minutes thirty".
      final bare = next == null ? _bare.firstMatch(t.substring(end)) : null;
      if (bare != null) {
        total += int.parse(bare[1]!) * size / 60;
        end += bare.end;
      }
      break;
    }
    return total.round() > 0 ? (secs: total.round(), start: m.start, end: end) : null;
  }

  // ---- a time of day -------------------------------------------------------

  static const _not = r'(?!\d|:\d| ?(?:hours?|hrs?|minutes?|mins?|seconds?|secs?|percent|%|days?|weeks?|months?|years?|times|th|st|nd|rd)\b)';
  static const _h = r'(\d{1,2}|noon|midday|midnight)';
  static const _half = r'(?: ?(am|pm))?';
  static const _hours = r'(?: ?(?:hours?|hrs?))?';
  static const _oh = r'(?:0|oh|o)';

  /// Every way of saying one time, the more particular first.
  static final List<(RegExp, SaidTime? Function(RegExpMatch))> _ways = [
    (RegExp(r'\b(?:a )?(?:(quarter|half|\d{1,2}) (past|after|to|2|till|until|before|of)|(half)) ' + _h + r'(?::00)?\b' + _not + _half), (m) {
      final by = switch (m[1] ?? 'half') { 'quarter' => 15, 'half' => 30, final n => int.parse(n) };
      if (by > 59 || by == 0) return null;
      final base = _at(m[4]!, 0, m[5]);
      return base?.plus(m[1] == null || m[2] == 'past' || m[2] == 'after' ? by : -by);
    }),
    // "Oh six hundred", "eighteen hundred hours".
    (RegExp(r'\b(?:' + _oh + r' ?)?(\d{1,2}) hundred\b' + _hours + r'(?: (?:am|pm))?'), (m) => _day(int.parse(m[1]!), 0)),
    // "Oh dark thirty", "zero zero thirty".
    (RegExp(r'\b' + _oh + r' (?:' + _oh + r'|dark) ?(\d\d)\b' + _hours), (m) => _day(0, int.parse(m[1]!))),
    // "Oh six thirty", "zero seven oh five".
    (RegExp(r'\b' + _oh + r' (\d)[: ](?:(\d\d)|' + _oh + r' ?(\d))\b' + _hours + _half),
        (m) => _at(m[1]!, int.parse(m[2] ?? m[3]!), m[4] ?? 'am')),
    // "1830 hours", "18:30 hours", "600 hours".
    (RegExp(r'\b(\d{1,2}):?(\d\d) ?(?:hours?|hrs?)\b'), (m) => _day(int.parse(m[1]!), int.parse(m[2]!))),
    (RegExp(r'\b(\d{1,2})(?:[: ](\d\d)| ' + _oh + r' ?(\d))\b' + _not + _half),
        (m) => _at(m[1]!, int.parse(m[2] ?? m[3]!), m[4] ?? (m[1]!.length == 2 && m[1]!.startsWith('0') ? 'am' : null))),
    // "0630", "730", "1145 pm".
    (RegExp(r'\b(\d{1,2})(\d\d)\b' + _not + _half),
        (m) => _at(m[1]!, int.parse(m[2]!), m[3] ?? (m[1]!.length == 2 && m[1]!.startsWith('0') ? 'am' : null))),
    (RegExp(r'\b12 (noon|midnight)\b'), (m) => _at(m[1]!, 0, null)),
    (RegExp(r'\b(noon|midday|midnight)\b'), (m) => _at(m[1]!, 0, null)),
    (RegExp(r'\b(\d{1,2}) ?(am|pm)\b'), (m) => _at(m[1]!, 0, m[2])),
  ];
  static final _surely = RegExp(r':|am\b|pm\b|noon|mid|quarter|half|hours?\b|hrs?\b');
  static final _led = RegExp(r'\b(?:at|for|by|around|about|until|till|before|after) $');
  static final _bareHour = RegExp(r'\b(?:' + _oh + r' )?(\d{1,2})\b' + _not);
  static final _ledHour = RegExp(r'(?<=\b(?:at|for|by|around|about|until|till|to|before|after) )(?:' + _oh + r' )?(\d{1,2})\b' + _not);

  static SaidTime? _day(int h, int m) => h > 24 || m > 59 ? null : SaidTime(h % 24, m, marked: true);

  static SaidTime? _at(String said, int minute, String? half) {
    if (minute > 59) return null;
    if (said == 'noon' || said == 'midday') return SaidTime(12, minute, marked: true);
    if (said == 'midnight') return SaidTime(0, minute, marked: true);
    final h = int.parse(said);
    if (h > 24) return null;
    if (h == 0 || h > 12) return SaidTime(h % 24, minute, marked: true);
    return half == null ? SaidTime(h, minute) : SaidTime(h, minute).as(half);
  }

  /// The best time in [t]; [loose] also takes a bare number ("alarm 7").
  static ({SaidTime time, int start, int end})? time(String t, {bool loose = true}) {
    // "30 minutes before 8", "an hour after noon".
    final by = length(t);
    if (by != null) {
      final turn = RegExp(r'^ (before|prior to|ahead of|after|past|to|till|until|of) ').firstMatch(t.substring(by.end));
      if (turn != null) {
        final from = by.end + turn.end;
        final base = time(t.substring(from));
        if (base != null && base.start == 0) {
          final back = !const ['after', 'past'].contains(turn[1]);
          return (time: base.time.plus((back ? -1 : 1) * (by.secs / 60).round()), start: by.start, end: from + base.end);
        }
      }
    }
    for (final (way, read) in _ways) {
      for (final m in way.allMatches(t)) {
        final at = read(m);
        // Among other words ("pay 1200 dollars at 5") plain digits need to be said as a time.
        if (!loose && !_surely.hasMatch(m[0]!) && !_led.hasMatch(t.substring(0, m.start))) continue;
        if (at != null) return (time: at, start: m.start, end: m.end);
      }
    }
    for (final m in (loose ? _bareHour : _ledHour).allMatches(t)) {
      final at = _at(m[1]!, 0, null);
      if (at != null) return (time: at, start: m.start, end: m.end);
    }
    return null;
  }

  // ---- days ----------------------------------------------------------------

  static const _dn = r'(?:sunday|monday|tuesday|wednesday|thursday|friday|saturday)';
  static const _list = '$_dn' r's?(?:(?: and| through| thru| to| till| until| or)? (?:on )?' '$_dn' r's?)*';
  static const _partWord = r'(morning|afternoon|evening|night)';
  static final _cannot = RegExp(r'\bevery (?:other|2th|3th|4th|\d+)\b|\balternat|\bbi ?weekly\b|\b(?:every|each|once a|twice a) (?:month|week|year|hour)\b|\bof (?:every|each) month\b|\bthis weekend\b|\bmonthly\b|\bhourly\b|\bweek after\b');

  static List<int> _daysIn(String words) {
    final found = RegExp('($_dn)s?|through|thru|\\bto\\b|till|until').allMatches(words).toList();
    final days = <int>{};
    var span = false;
    int? last;
    for (final m in found) {
      if (m[1] == null) {
        span = true;
        continue;
      }
      final d = _dayNames.indexOf(m[1]!) + 1;
      if (span && last != null) {
        for (var x = last; x != d; x = x % 7 + 1) {
          days.add(x);
        }
      }
      days.add(d);
      last = d;
      span = false;
    }
    return days.toList()..sort();
  }

  /// Times and days in [said]. [loose]: a bare number or day counts wherever it stands; otherwise
  /// only where it is said as a time ("remind me at 5 to buy 2 eggs for friday dinner").
  static SaidWhen read(String said, DateTime now, {bool loose = true}) {
    var t = plain(said);
    final cannot = _cannot.hasMatch(t);
    final today = DateTime(now.year, now.month, now.day);
    DateTime ahead(int n) => DateTime(now.year, now.month, now.day + n);
    var days = <int>[];
    DateTime? date;
    String? part;
    RegExpMatch? take(RegExp r) {
      final m = r.firstMatch(t);
      if (m != null) t = _squeeze(t.replaceRange(m.start, m.end, ' § '));
      return m;
    }

    // "At noon, not midnight": the time not wanted goes first.
    final not = RegExp(r'\b(?:and )?not (?:at |for |on )?').firstMatch(t);
    if (not != null && not.start > 0) {
      final no = time(t.substring(not.end));
      if (no != null && no.start == 0) t = _squeeze(t.replaceRange(not.start, not.end + no.end, ' '));
    }
    // "Except Friday", before the days it is taken from.
    var out = const <int>[];
    final except = take(RegExp('\\b(?:except|but not|excluding|other than|besides)(?: for)?(?: on)? ($_list|(?:the )?weekends?)'));
    if (except != null) out = except[1]!.contains('weekend') ? const [1, 7] : _daysIn(except[1]!);

    RegExpMatch? m;
    if ((m = take(RegExp(r'\b(?:(?:on |for )?(?:every |each |all |the )?(?:week ?days?|work ?days?|school ?days?|week ?nights?)|(?:during |through )?the (?:work )?week|every work ?day)\b(?: ' '$_partWord' r's?\b)?'))) != null) {
      days = [2, 3, 4, 5, 6];
      part = m![1] ?? (m[0]!.contains('night') ? 'night' : null);
    } else if ((m = take(RegExp(r'\b(?:on |for )?(?:every |each )?school ?nights?\b'))) != null) {
      days = [1, 2, 3, 4, 5];
      part = 'night';
    } else if ((m = take(RegExp(r'\b(?:on |for )?(?:every |each |the |all )?weekends?\b(?: ' '$_partWord' r's?\b)?'))) != null) {
      days = [1, 7];
      part = m![1];
    } else if ((m = take(RegExp(r'\b(?:(?:every|each) ?(?:single )?(?:day\b|' '$_partWord' r')|daily|nightly|7 days a week)(?: at night)?\b'))) != null) {
      days = [1, 2, 3, 4, 5, 6, 7];
      part = m![1] ?? (m[0]!.contains('night') ? 'night' : null);
    } else if ((m = take(RegExp(r'\b(?:the )?day after tomorrow\b(?: ' '$_partWord' r'\b)?'))) != null) {
      date = ahead(2);
      part = m![1];
    } else if ((m = take(RegExp('\\b(?:(1|a|2) )?weeks? from (today|tomorrow|$_dn)\\b'))) != null) {
      final n = m![1] == '2' ? 14 : 7;
      date = switch (m[2]) {
        'today' => ahead(n),
        'tomorrow' => ahead(n + 1),
        final d => ahead(n + (_dayNames.indexOf(d!) - now.weekday % 7) % 7),
      };
    } else if ((m = take(RegExp(r'\b(?:in )?(\d{1,3}|a|a couple(?: of)?) days?(?: from (?:now|today))?\b'))) != null) {
      date = ahead(int.tryParse(m![1]!) ?? (m[1] == 'a' ? 1 : 2));
    } else if ((m = take(RegExp(r'\b(?:on |for )?(?:' '($_dn) ' r')?(?:the )?(?:(' '${_months.join('|')}' r') (?:the )?(\d{1,2})(?:st|nd|rd|th)?|(\d{1,2})(?:st|nd|rd|th)? of (' '${_months.join('|')}' r'))\b(?!:| ?(?:am|pm)\b)(?: (20\d\d)\b)?'))) != null) {
      final month = _months.indexOf(m![2] ?? m[5]!) + 1, d = int.parse(m[3] ?? m[4]!);
      var y = int.tryParse(m[6] ?? '') ?? now.year;
      if (m[6] == null && DateTime(y, month, d).isBefore(today)) y++;
      final on = DateTime(y, month, d);
      if (on.month == month) date = on;
    } else if ((m = take(RegExp(r'\b(?:on |for )?(?:' '$_dn ' r')?the (\d{1,2})(?:st|nd|rd|th)\b(?: of (?:the|this|next) month\b)?'))) != null) {
      final d = int.parse(m![1]!);
      var on = DateTime(now.year, now.month, d);
      if (m[0]!.contains('next month') || on.isBefore(today)) on = DateTime(now.year, now.month + 1, d);
      if (on.day == d) date = on;
    } else {
      final lead = r'(?:on |for )?(?:(every|each|next|this|coming|this coming) )?';
      final free = RegExp('\\b$lead($_list)\\b(?: $_partWord(s)?\\b)?');
      final held = RegExp('(?:\\b(?:on |(?=(?:every|each|next|this|coming) ))$lead|^$lead)($_list)\\b(?: $_partWord(s)?\\b)?|\\b($_dn)\\b(?= at\\b|\$)');
      final day = take(loose ? free : held);
      if (day != null) {
        final String? how = loose ? day[1] : day[1] ?? day[2];
        final words = (loose ? day[2] : day[3] ?? day[6])!;
        part = loose ? day[3] : day[4];
        final named = _daysIn(words);
        if (how == 'every' || how == 'each' || (loose ? day[4] : day[5]) != null || named.length > 1 || RegExp('$_dn' r's\b').hasMatch(words)) {
          days = named;
        } else {
          var n = (named.single - 1 - now.weekday % 7) % 7;
          // "Next Tuesday" is the one in next week (weeks start on Monday).
          if (how == 'next') {
            final monday = 8 - now.weekday;
            n = monday + (named.single + 5) % 7;
          }
          date = ahead(n);
        }
      } else if ((m = take(RegExp(r'\b(?:for |on )?tomorrow\b(?: ' '$_partWord' r'\b)?'))) != null) {
        date = ahead(1);
        part = m![1];
      } else if (take(RegExp(r'\b(?:for )?(?:later )?(?:tonight|tonite)\b')) != null) {
        part = 'night';
      } else if (take(RegExp(r'\b(?:for )?(?:later |earlier )?today\b')) != null) {
        date = today;
      }
    }
    if (out.isNotEmpty) days = [for (final d in days) if (!out.contains(d)) d];
    if ((m = take(RegExp(r'\b(?:in the |this |at |early in the |late at |of the )' '$_partWord' r'\b'))) != null) {
      part ??= m![1];
    }
    final times = <SaidTime>[];
    final at = <int>[];
    String? half;
    while (times.length < 6) {
      final f = time(t, loose: loose);
      if (f == null) break;
      at.add(f.start);
      times.add(f.time);
      if (RegExp(r'[ap]m$').hasMatch(t.substring(f.start, f.end))) half = t.substring(f.end - 2, f.end);
      t = t.replaceRange(f.start, f.end, '§'.padRight(f.end - f.start, '\u0001'));
      if (!loose) break;
    }
    // "7 and 8 am": the am is for both.
    final order = [for (var i = 0; i < times.length; i++) i]..sort((a, b) => at[a].compareTo(at[b]));
    return SaidWhen([for (final i in order) times.length > 1 && half != null ? times[i].as(half) : times[i]],
        days, date, part, cannot, _squeeze(t.replaceAll('\u0001', '')));
  }

  /// An hour said without am or pm, put on the right side of noon. [ahead]: for a time today or the
  /// next time round, whichever half comes next; otherwise alarms are for the morning from 4 to
  /// 11 and for the afternoon from 12 to 3, and [daytime] (reminders) keeps to 7 AM to 11 PM.
  static ({int hour, int minute}) settle(SaidTime t, SaidWhen w, DateTime now, {bool daytime = false, bool waking = false}) {
    if (t.marked) return (hour: t.hour, minute: t.minute);
    final h = t.hour % 12, am = (hour: h, minute: t.minute), pm = (hour: h + 12, minute: t.minute);
    switch (w.part) {
      case 'morning': return am;
      case 'afternoon': return pm;
      case 'evening': return h == 0 ? am : pm;
      case 'night': return h < 5 ? am : pm;
    }
    int until(({int hour, int minute}) x) => (x.hour * 60 + x.minute - now.hour * 60 - now.minute - 1) % 1440 + 1;
    final next = until(am) < until(pm) ? am : pm;
    final today = DateTime(now.year, now.month, now.day);
    if (w.days.isEmpty && (w.date == null || w.date == today)) {
      if (daytime) {
        bool up(({int hour, int minute}) x) => x.hour >= 7 && x.hour < 23;
        return up(next) || until(next) <= 120 ? next : (next == am ? pm : am);
      }
      if (w.date == today) return am.hour * 60 + am.minute > now.hour * 60 + now.minute ? am : pm;
      if (!waking && until(next) <= 120) return next;
      if (h >= 1 && h <= 3) return next;
    }
    if (daytime) return h >= 7 ? am : pm;
    return h >= 4 ? am : pm;
  }
}
