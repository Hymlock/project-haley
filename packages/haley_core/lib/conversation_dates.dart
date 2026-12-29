abstract final class ConversationDates {
  static final _aboutTalk = RegExp(
      r"\b(?:talk(?:ed)?|discuss(?:ed)?|chat(?:ted)?|conversations?|said|say|told|tell you|ask(?:ed)?|we do|did we|did i)\b");
  static const _weekdays = ['monday', 'tuesday', 'wednesday', 'thursday', 'friday', 'saturday', 'sunday'];

  static (int, int) localDay(int at) {
    final date = DateTime.fromMillisecondsSinceEpoch(at);
    return (DateTime(date.year, date.month, date.day).millisecondsSinceEpoch,
        DateTime(date.year, date.month, date.day + 1).millisecondsSinceEpoch);
  }

  static bool coversLocalDay((int, int) span, int at) {
    final day = localDay(at);
    return span.$1 <= day.$1 && day.$2 <= span.$2;
  }

  static bool overlapsLocalDay((int, int) span, int at) {
    final day = localDay(at);
    return span.$1 < span.$2 && day.$1 < span.$2 && span.$1 < day.$2;
  }

  /// The span of time a question about past conversations names, as [start, end) in ms.
  static (int, int)? askedSpan(String q, int nowMs, {bool exactDate = false}) {
    final now = DateTime.fromMillisecondsSinceEpoch(nowMs);
    DateTime offset(int days) => DateTime(now.year, now.month, now.day - days);
    final today = offset(0);
    (int, int) dayOf(DateTime d) => (d.millisecondsSinceEpoch, DateTime(d.year, d.month, d.day + 1).millisecondsSinceEpoch);
    const months = ['january','february','march','april','may','june','july','august','september','october','november','december'];
    final month = months.map((m) => m.substring(0, 3) + '(?:' + m.substring(3) + ')?').join('|');
    final forward = RegExp('\\b($month)' r'\.?\s+(\d{1,2})(?:st|nd|rd|th)?\b(?:,?\s+(\d{4})\b)?').firstMatch(q);
    final reverse = RegExp(r'\b(\d{1,2})(?:st|nd|rd|th)?\s+(?:of\s+)?' '($month)' r'\b(?:,?\s+(\d{4})\b)?').firstMatch(q);
    final iso = RegExp(r'\b(\d{4})-(\d\d?)-(\d\d?)\b').firstMatch(q);
    final match = forward ?? reverse ?? iso;
    if (exactDate && (match == null || match[0] != q)) return null;
    if (match != null && (match[0] == q.replaceFirst(RegExp(r'[?.!]$'),'') || _aboutTalk.hasMatch(q) ||
        RegExp(r'\b(?:recall|remember|history|chats?|memories|happened|from)\b').hasMatch(q))) {
      final name = forward?[1] ?? reverse?[2];
      final m = name == null ? int.parse(match[2]!) : months.indexWhere((v) => v.startsWith(name)) + 1;
      final d = int.parse((forward?[2] ?? reverse?[1] ?? match[3])!);
      final year = forward?[3] ?? reverse?[3] ?? iso?[1];
      final y = year == null ? now.year : int.parse(year);
      var date = DateTime(y, m, d);
      if (year == null && date.isAfter(today)) date = DateTime(y - 1, m, d);
      if (date.day != d || date.month != m) return (0, 0);
      return dayOf(date);
    }
    if (!_aboutTalk.hasMatch(q)) return null;
    int localHour(int daysBack, int hour) =>
        DateTime(now.year, now.month, now.day - daysBack, hour).millisecondsSinceEpoch;
    (int, int) toNow(int start, int end) {
      final cap = nowMs + 1 < end ? nowMs + 1 : end;
      return (start, cap < start ? start : cap);
    }
    if (RegExp(r'\blast night\b').hasMatch(q)) return toNow(localHour(1, 18), localHour(0, 6));
    if (RegExp(r'\b(?:this|yesterday) morning\b').hasMatch(q)) {
      final day = q.contains('yesterday') ? 1 : 0;
      return toNow(localHour(day, 0), localHour(day, 12));
    }
    if (RegExp(r'\b(?:this|yesterday) afternoon\b').hasMatch(q)) {
      final day = q.contains('yesterday') ? 1 : 0;
      return toNow(localHour(day, 12), localHour(day, 18));
    }
    if (RegExp(r'\btonight\b').hasMatch(q)) return toNow(localHour(0, 18), localHour(0, 24));
    if (RegExp(r'\byesterday\b').hasMatch(q)) return dayOf(offset(1));
    if (RegExp(r'\btoday\b|\bearlier\b').hasMatch(q)) return dayOf(today);
    final ago = RegExp(r'\b(two|three|four|five|six|\d{1,4}) days ago\b').firstMatch(q);
    if (ago != null) {
      final n = int.tryParse(ago[1]!) ?? const {'two': 2, 'three': 3, 'four': 4, 'five': 5, 'six': 6}[ago[1]]!;
      return dayOf(offset(n));
    }
    if (RegExp(r'\b(?:this|last|past) week\b').hasMatch(q)) {
      return (offset(7).millisecondsSinceEpoch, nowMs + 1);
    }
    for (final (i, w) in _weekdays.indexed) {
      if (!q.contains(RegExp('\\b(?:on |last )?$w\\b'))) continue;
      var back = (now.weekday - (i + 1)) % 7;
      if (back == 0) back = 7;
      return dayOf(offset(back));
    }
    return null;
  }

}
