/// Opening the instrument is distinct from asking for a single spoken reading.
final _openSpiritLevel = RegExp(
  r'^(?:(?:hey )?haley[ ,]+|please )*(?:open|show(?: me)?|start|turn on) '
  r'(?:the |a |my )?(?:spirit |bubble )?level(?: tool)?(?: please)?[.!?]*$',
  caseSensitive: false,
);

bool wantsSpiritLevel(String words) =>
    _openSpiritLevel.hasMatch(words.trim().replaceAll(RegExp(r'\s+'), ' '));
