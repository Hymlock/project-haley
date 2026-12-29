/// Exact requests to inspect what is already visible, never to open a URL.
/// Pure Dart so the skill catalog and command runtime use the same words.
final _visibleScreen = RegExp(
  r"^(?:(?:hey )?(?:haley|jarvis)[, ]+)?(?:(?:can|could|would) you )?(?:please )?"
  r"(?:summari[sz]e (?:this |the |my |that )?(?:whole |entire |full )?screen|"
  r"summari[sz]e what (?:i am|i'm) looking at|what(?: is|'s) on (?:(?:my|this|the) screen|this page))"
  r"(?: (?:for me|please))?[.?!]*$",
  caseSensitive: false,
);

bool isVisibleScreenSummaryRequest(String said) =>
    _visibleScreen.hasMatch(said.trim().replaceAll('’', "'"));
