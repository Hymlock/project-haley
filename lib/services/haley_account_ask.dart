/// Requests about a connected account that need a model: "summarize my unread emails", "what did
/// Sam's last email say about the rent", "draft a reply to that", "what does the budget in my
/// drive say about rent", "which of my youtube subscriptions are about cooking". Reading only:
/// this names what to fetch; HaleyAccountRoute fetches it and HaleyAccountModel answers.
enum AskSource { mail, lastMail, drive, youtube }

enum AskJob { answer, draft, dictated, read }

enum AskWhere { either, online, phone }

class AccountAsk {
  const AccountAsk(this.source, this.job,
      {this.where = AskWhere.either, this.from, this.about, this.file, this.count = 1, this.unread = false,
       this.days, this.subscriptions = false, this.words = ''});
  final AskSource source;
  final AskJob job;

  /// Which model the owner named, if any.
  final AskWhere where;
  final String? from, about, file;
  final int count;
  final bool unread, subscriptions;

  /// Only mail from the last so many days (0: today).
  final int? days;

  /// The owner's own words for a dictated reply ("reply to that saying ...").
  final String words;

  static const _lead =
      r"^(?:(?:hey |ok |okay )?(?:haley|hailey|hayley)[, ]+)?(?:(?:can|could|would|will) you (?:please )?|please |i want to |i need to |go ahead and )*";
  static final _onlineLead = RegExp('(?<=$_lead)use (?:the |an |my )?(?:online|cloud) (?:model|ai) to ');
  static final _phoneLead = RegExp('(?<=$_lead)use (?:the |your |my )?(?:offline|local|on-?phone|phone|phone\'s) (?:model|ai) to ');
  static final _onlineTail = RegExp(r',? (?:(?:with|using|through) (?:the |an |my )?(?:online|cloud) (?:model|ai)|online)$');
  static final _phoneTail = RegExp(
      r",? (?:(?:with|using|through|on) (?:the |your |my )?(?:offline|local|on-?phone|phone|phone's|on-?device) (?:model|ai)|offline|on (?:the|my|this) phone)$");

  static final _brief = RegExp(
      r'\b(?:summar(?:ize|ise|y|ies)|sum up|gist|rundown|recap|overview|catch me up|explain|translate|action items?|to-?dos?|deadlines?|'
      r'important|urgent|needs? (?:a |my |an )?(?:reply|answer|response|attention)|main points?|key points?|compare|group|sort|'
      r'organi[sz]e|categori[sz]e|suggest|recommend|pick)\b');
  static final _question = RegExp('$_lead(?:tell me )?(?:what|whats|which|who|when|where|why|how|does|do|did|is|are|was|were|has|have|any)\\b');
  static final _content = RegExp(r'\b(?:say|says|said|mention|mentions|mentioned|ask|asks|asked|asking|want|wants|wanted|about|mean|means|tell)\b');

  static const _adj = r"(?:(?:last|latest|newest|most recent|recent|first|new|unread|today's|todays|yesterday's|yesterdays|other|gmail|work|[0-9]{1,2}|two|three|four|five|six|seven|eight|nine|ten) )*";
  static final _mail = RegExp("\\b(?:my|the|that|this|any of my|any|[a-z]+'s) $_adj(e-?mails?|inbox|mail|gmail)\\b(?! (?:address|password|account|app|signature|settings?|server|client))");
  static final _draft = RegExp(
      '$_lead(?:draft|write|compose|suggest|prepare)(?: me)? (?:(?:a|an|the|my) )?(?:[a-z]+ ){0,3}(?:reply|response|answer)\\b');
  static final _reply = RegExp('$_lead(?:reply|respond) to ');
  static final _that = RegExp(
      r"\b(?:summarize|summarise|sum up|explain|translate|gist of|summary of|reply to|respond to|response to|answer to|about) (?:that|it|this)(?: one)?(?: e-?mail| mail| message)?\b"
      r"|\bwhat (?:does|did|do) (?:it|that|this|he|she|they)\b.*\b(?:say|mean|want|ask)\b");
  static final _bareDraft = RegExp('$_lead(?:draft|write|compose|suggest|prepare)(?: me)? (?:(?:a|an) )?(?:[a-z]+ ){0,3}(?:reply|response)(?: (?:saying|that|to say).*)?\$');

  static const _drive = r'(?:in|from|on) (?:my )?(?:google )?drive';
  static final _driveRead = RegExp('${_lead}read(?: me)? (?:the |my )?(.+?) $_drive\$');
  static final _driveAsks = [
    RegExp('$_lead(?:what|when|where|who|how) (?:does|do|did) (?:the |my )?(.+?) $_drive (?:say|says|mention|tell)\\b'),
    RegExp('$_lead(?:what is|whats|what\'s) in (?:the |my )?(.+?) $_drive\$'),
    RegExp('$_lead(?:from|using|based on|according to) (?:the |my )?(.+?) $_drive,? .+\$'),
    RegExp('$_lead(?:summarize|summarise|sum up|explain|translate|recap|(?:give|get) me (?:a |the )?(?:summary|gist|rundown|overview|main points|key points) (?:of|from)) (?:the |my )?(.+?) $_drive\$'),
    RegExp('$_lead(?:what|when|where|who|which|how|does|is|are)\\b.+ (?:in|from|according to) (?:the |my )(.+?) $_drive\$'),
  ];
  static final _youtube = RegExp(r'\byoutube (playlists?|subscriptions?|channels?)\b|\b(playlists?|subscriptions?|channels?) on youtube\b');

  static const _numbers = {'two': 2, 'three': 3, 'four': 4, 'five': 5, 'six': 6, 'seven': 7, 'eight': 8, 'nine': 9, 'ten': 10};
  static const _stop = r"(?= (?:about|on|say|says|said|saying|mention|mentions|ask|asks|asking|want|wants|mean|means|that|and|to say|need|needs|important|urgent)\b|$)";
  static final _fromWho = RegExp('(?:e-?mails?|mail|inbox) from (.+?)$_stop');
  static final _whose = RegExp("\\b([a-z]+)'s $_adj(?:e-?mails?|mail)\\b");
  static final _aboutWhat = RegExp(r'(?:e-?mails?|mail) about (.+?)(?= from |$)');
  static final _time = RegExp(r"\b(today|yesterday|this morning|this week|last week|the last week|the past week)\b|\b(today|yesterday)'?s\b");
  static final _saying = RegExp(r'\b(?:saying|to say)\b[,:]? +(.+)$', caseSensitive: false, dotAll: true);

  /// [said] as plain lower-case words and [original] as spoken; [recentMail] when an email was
  /// just read out, so "that" and "it" have something to mean. Null when no model is needed.
  static AccountAsk? read(String said, {String? original, bool recentMail = false}) {
    var t = said;
    var where = AskWhere.either;
    if (_onlineTail.hasMatch(t) || _onlineLead.hasMatch(t)) {
      where = AskWhere.online;
      t = t.replaceFirst(_onlineTail, '').replaceFirst(_onlineLead, '');
    } else if (_phoneTail.hasMatch(t) || _phoneLead.hasMatch(t)) {
      where = AskWhere.phone;
      t = t.replaceFirst(_phoneTail, '').replaceFirst(_phoneLead, '');
    }

    if (_driveRead.firstMatch(t) case final m?) return AccountAsk(AskSource.drive, AskJob.read, file: m[1], where: where);
    for (final r in _driveAsks) {
      if (r.firstMatch(t) case final m?) return AccountAsk(AskSource.drive, AskJob.answer, file: m[1], where: where);
    }
    final brief = _brief.hasMatch(t);
    final asks = _question.hasMatch(t);
    if (_youtube.firstMatch(t) case final m? when brief || asks) {
      return AccountAsk(AskSource.youtube, AskJob.answer, where: where, subscriptions: !(m[1] ?? m[2]!).startsWith('playlist'));
    }

    final words = _saying.firstMatch(original ?? said)?[1]?.trim() ?? '';
    final reply = _reply.hasMatch(t);
    final draft = reply || _draft.hasMatch(t);
    final job = !draft ? AskJob.answer : (reply && words.isNotEmpty ? AskJob.dictated : AskJob.draft);
    if (recentMail && (_that.hasMatch(t) || _bareDraft.hasMatch(t))) {
      return AccountAsk(AskSource.lastMail, job, where: where, words: words);
    }
    final mail = _mail.firstMatch(t);
    if (mail == null || !(draft || brief || (asks && _content.hasMatch(t)))) return null;
    // The words after "saying" are the owner's message, not a description of the email.
    final about = t.replaceFirst(_saying, '').trim();
    final time = _time.firstMatch(about);
    final day = time?[1] ?? time?[2];
    var from = _fromWho.firstMatch(about)?[1]?.trim();
    if (from != null && _time.matchAsPrefix(from) != null) from = null;
    from ??= switch (_whose.firstMatch(about)?[1]) {
      null || 'today' || 'yesterday' || 'what' || 'who' || 'it' || 'that' => null,
      final who => who,
    };
    final noun = mail[0]!;
    final number = RegExp(r'\b(?:[0-9]{1,2}|two|three|four|five|six|seven|eight|nine|ten)\b').firstMatch(noun)?[0];
    final many = mail[1]!.endsWith('s') || mail[1] == 'inbox' || (mail[1] == 'gmail') || (mail[1] == 'mail' && !noun.contains(RegExp('last|latest|newest')));
    return AccountAsk(AskSource.mail, job,
        where: where,
        from: from,
        about: draft || asks ? null : _aboutWhat.firstMatch(about)?[1]?.trim(),
        unread: RegExp(r'\b(?:unread|new)\b').hasMatch(noun),
        days: switch (day) {
          null => null,
          'today' || 'this morning' => 0,
          'yesterday' => 1,
          _ => 7,
        },
        count: draft ? 1 : (number != null ? (_numbers[number] ?? int.parse(number)).clamp(1, 10) : (many ? 8 : 1)),
        words: words);
  }
}
