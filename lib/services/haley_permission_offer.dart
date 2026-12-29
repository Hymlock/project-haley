import 'haley_notes_check.dart';
import 'haley_questions.dart';

// Owner, Dec 10: "if a permission is not on and Haley is asked to do something that one needs
// to be on for, she will let the user know; that's for any setting that has a permission to
// it." One shared rule over every reply, on Haley's screen and on the card: a reply that names
// a permission or switch to turn on also offers to open Permissions, and the owner's yes
// opens it. No feature adds its own offer.
final class HaleyPermissionOffer {
  HaleyPermissionOffer({DateTime Function()? clock}) : _clock = clock ?? DateTime.now;
  static final instance = HaleyPermissionOffer();
  final DateTime Function() _clock;

  static const question = 'Want me to open Permissions? Say yes.';

  // "Turn on "Photo search" in Permissions.", "Connect it in Permissions with one tap",
  // "Turn on notification access for Haley in Permissions.", "... in Settings first."
  static final _names = RegExp(
      r"\b(?:turn(?: it)? on|switch(?: it)? on|choose (?:one|a folder|an approved folder)|check that|needs? [^.?!]+ turned on|allow|grant|enable|connect(?: it)?|reconnect(?: it)?)\b[^.?!]*\bin (?:haley['\u2019]s )?(?:permissions|settings|haley settings|permissions screen|connected accounts)\b",
      caseSensitive: false);
  static const _verbs = {'please', 'open it', 'open permissions', 'open them'};

  DateTime? _until;
  bool get waiting => _until != null && _clock().isBefore(_until!);

  /// The reply with the offer added when it names something to turn on; otherwise unchanged.
  /// Every reply passes through here, so any other reply ends a waiting offer.
  String offer(String reply) {
    reply = HaleyNotesCheck.warn(reply);
    final r = reply.trimRight();
    if (r.endsWith(question)) return reply; // already offered on the way out
    if (r.isEmpty || r.endsWith('?') || r.contains('Say yes') || !_names.hasMatch(r)) {
      _until = null;
      return reply;
    }
    _until = _clock().add(const Duration(seconds: 60));
    return HaleyQuestions.instance.ask('permissions', '$r $question',
        waiting: () => waiting, drop: () => _until = null, verbs: _verbs, always: 'permissions.open');
  }

  /// The owner's answer to a waiting offer: true opens Permissions, false leaves it, null is
  /// something else (the offer is dropped and the words go on as a new request).
  bool? answer(String said) {
    if (!waiting) return null;
    _until = null;
    return switch (HaleyReply.read(said, verbs: _verbs)) {
      null => null,
      HaleyReply.no => false,
      _ => true,
    };
  }
}
