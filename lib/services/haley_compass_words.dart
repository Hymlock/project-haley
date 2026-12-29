/// Keep the visual compass separate from a spoken reading of magnetic heading.
final _openCompass = RegExp(
  r'^(?:(?:hey )?haley[ ,]+|please )*(?:open|show(?: me)?|start|turn on) '
  r'(?:the |a |my )?compass(?: tool)?(?: please)?[.!?]*$',
  caseSensitive: false,
);

bool wantsCompass(String words) =>
    _openCompass.hasMatch(words.trim().replaceAll(RegExp(r'\s+'), ' '));

final _bearing = RegExp(
  r"^(?:(?:please|tell me|hey haley|haley) +)*(?:which way is (?:north|east|south|west)|where is north|"
  r"(?:which|what) (?:way|direction) am i (?:facing|pointing|headed|heading)|"
  r"what(?:'s|s| is) my (?:heading|direction|bearing)|(?:check |use )?(?:the )?compass(?: heading| reading)?|"
  r"what does the compass say)[?.! ]*$", caseSensitive: false,
);

bool asksMagneticHeading(String words) =>
    _bearing.hasMatch(words.trim().replaceAll(RegExp(r'\s+'), ' '));
