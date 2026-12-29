// An email to one address: who it is for, the subject if one was said, what it says, and the
// phone's own mail composer opened for review (the 'launch' entry, a mailto: link).
//
// "Draft an email to sam@example.com saying this is a test", "write an email to ann at example
// dot com about Friday saying see you there", "email sam@example.com that I am running late".
// The words are the owner's own (nothing is written for them), no model is asked, and the email
// is only ever opened in the mail app: the owner presses send. One literal address only, the
// same rule as the document draft (HaleyDocumentWorkspace.normalizeDraftRecipient); a name or a
// list is answered once, honestly, and nothing is opened.
//
// "Email this document to ..." / "draft an email with this photo to ..." stay the document
// tools' (matchDocumentEmailDraft): those attach the open document.
import 'haley_document_voice.dart' show matchChartEmailDraft, matchDocumentEmailDraft;
import 'haley_document_workspace.dart' show HaleyDocumentWorkspace;

/// [to]: the owner's words for the recipient; [address]: those words as one address, or null.
typedef EmailAsk = ({String to, String? address, String subject, String body});
typedef EmailAnswer = ({String spoken, Uri? launch});

final class HaleyEmailRoute {
  const HaleyEmailRoute._();

  static const _lead =
      r"(?:(?:hey |ok |okay )?(?:haley |hailey |hayley )?(?:can|could|would|will) you (?:please )?|please |"
      r"i (?:want|need|would like|'d like) (?:you )?to |go ahead and |help me )*";
  static const _mail = r'(?:a |an |the |me an? )?(?:new |quick |short )?(?:e-?mail|mail)(?: message)?';
  static const _subject = r'(?:with (?:the |a )?subject(?: line)?|subject(?: line)?|titled|called|about|regarding|re)';
  static const _says =
      r"(?:saying|that says|which says|to say|and say|that reads|reading|telling (?:him|her|them)|"
      r"with (?:the )?(?:text|message|body)|and (?:the )?(?:text|message|body) (?:is|says)|body|that|:|,)";

  static final _to = RegExp(
      '^$_lead(?:draft|write|compose|send|prepare|start|create|make|type(?: up)?) $_mail to (.+?)'
      '(?: $_subject (.+?))?(?: $_says(?: that)? (.+))?\$',
      caseSensitive: false);
  static final _verb = RegExp(
      '^$_lead(?:e-?mail) (.+?)(?: $_subject (.+?))?(?: $_says(?: that)? (.+))?\$',
      caseSensitive: false);

  static String _clean(String s) => s.trim().replaceAll(RegExp(r'^[\s"“,:]+|[\s"”.!,]+$'), '');

  /// Reads a request to write an email, or null when [said] is not one. `Email <words>` counts
  /// only when the words name one address ("email this document to ..." is not this).
  static EmailAsk? read(String said) {
    final t = said.trim().replaceAll(RegExp(r'\s+'), ' ').replaceAll(RegExp(r'[!?]+$'), '');
    if (t.isEmpty || t.length > 1500 || matchDocumentEmailDraft(t) != null ||
        matchChartEmailDraft(t) != null) return null;
    var m = _to.firstMatch(t);
    final loose = m == null;
    m ??= _verb.firstMatch(t);
    if (m == null) return null;
    final to = _clean(m[1]!);
    if (to.isEmpty) return null;
    final address = HaleyDocumentWorkspace.normalizeDraftRecipient(to);
    if (loose && address == null) return null;
    return (to: to, address: address, subject: _clean(m[2] ?? ''), body: _clean(m[3] ?? ''));
  }

  /// A named sender belongs in the envelope, never in copied subject/body words.
  /// Keep the ordinary parser and its one-recipient validation after removing
  /// only the caller's sender clause.
  static (String, EmailAsk)? readNamed(String said, RegExp sender) {
    final t = said.trim().replaceAll(RegExp(r'\s+'), ' ').replaceAll(RegExp(r'[!?]+$'), '');
    if (t.isEmpty || t.length > 1500) return null;
    for (final clause in sender.allMatches(t)) {
      final rest = t.replaceRange(clause.start, clause.end, '');
      final fields = _to.firstMatch(rest) ?? _verb.firstMatch(rest);
      if (fields == null) continue;
      final body = fields[3];
      final bodyStart = body == null ? rest.length : rest.length - body.length;
      if (body != null && clause.start >= bodyStart) continue;
      final subject = fields[2];
      if (subject != null) {
        final start = rest.lastIndexOf(subject, bodyStart);
        if (start >= 0 && clause.start >= start && clause.start <= start + subject.length) continue;
      }
      final ask = read(rest);
      if (ask != null) return (clause[1]!.toLowerCase(), ask);
    }
    return null;
  }

  static String _sentence(String s) => s.isEmpty ? s : s[0].toUpperCase() + s.substring(1);

  /// The mail composer link: the address, the subject when one was said, and the words.
  static Uri composer(String address, {String subject = '', String body = ''}) {
    final query = [
      if (subject.isNotEmpty) 'subject=${Uri.encodeComponent(subject)}',
      if (body.isNotEmpty) 'body=${Uri.encodeComponent(body)}',
    ].join('&');
    return Uri.parse('mailto:$address${query.isEmpty ? '' : '?$query'}');
  }

  /// The reply for a request to write an email, with the composer to open when it is complete.
  /// Null when [said] is not such a request. Never sends, never asks a model, one answer only.
  static EmailAnswer? answer(String said) {
    final ask = read(said);
    if (ask == null) return null;
    final address = ask.address;
    if (address == null) {
      return (
        spoken: 'I can only address an email to one full email address, like name at example dot com, '
            'so nothing was written. Ask again with the address.',
        launch: null
      );
    }
    if (ask.body.isEmpty) return (spoken: 'What should the email to $address say?', launch: null);
    final subject = _sentence(ask.subject);
    final body = _sentence(ask.body);
    return (
      spoken: 'Here is your email to $address${subject.isEmpty ? '' : ', subject "$subject"'}: "$body". '
          'It is open in your mail app for you to check. Nothing is sent until you press send.',
      launch: composer(address, subject: subject, body: body)
    );
  }
}