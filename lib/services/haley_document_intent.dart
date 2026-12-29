/// A résumé request without a filename needs a private document choice.
/// Never turn this into a basename guess or an installed-app lookup.
final _chooseResume = RegExp(
  r'^(?:(?:hey )?haley[ ,]+|please |(?:could|can|would) you )*'
  r'(?:open|show(?: me)?|view|pull up) (?:my r[eé]sum[eé]|(?:my|the) r[eé]sum[eé] document|my cv)'
  r'(?: please)?[.!?]*$',
  caseSensitive: false,
);

bool wantsResumeDocument(String words) =>
    _chooseResume.hasMatch(words.trim().replaceAll(RegExp(r'\s+'), ' '));
