/// Exact Android display requests. A room, device name, or home qualifier
/// deliberately does not match: those requests stay with Home Assistant.
enum HaleyPhoneNightLight {
  on,
  off,
  status,
  open;

  static const _target =
      r"(?:(?:the |my )?phone'?s? |android(?:'s)? |the |my )?night ?light";
  static const _suffix =
      r'(?: (?:on|for) (?:my |the |this )?(?:phone|screen|display|android))?';

  static final _front = RegExp(
    '^(?:(?:turn|switch|put) (on|off)|(enable|disable)) $_target$_suffix\$',
  );
  static final _back = RegExp(
    '^(?:(?:turn|switch|put) )?$_target (on|off)$_suffix\$',
  );
  static final _open = RegExp(
    '^(?:open|show) (?:me )?$_target(?: settings)?$_suffix\$',
  );
  static final _status = RegExp(
    '^(?:is|check (?:if|whether)) $_target(?: (?:is|turned))? (?:on|off|enabled|disabled)$_suffix\$',
  );

  static HaleyPhoneNightLight? parse(String words) {
    final text = words
        .trim()
        .toLowerCase()
        .replaceAll('’', "'")
        .replaceFirst(
          RegExp(
            r'^(?:(?:hey )?(?:haley|jarvis)[ ,]+|(?:please|could you|can you|would you) +)+',
          ),
          '',
        )
        .replaceFirst(RegExp(r'[?.!,]+$'), '')
        .replaceAll(RegExp(r'\s+'), ' ')
        .replaceFirst(RegExp(r' (?:please|for me)$'), '')
        .trim();
    final f = _front.firstMatch(text);
    final state =
        f?.group(1) ?? f?.group(2) ?? _back.firstMatch(text)?.group(1);
    if (state != null) return state == 'on' || state == 'enable' ? on : off;
    if (_status.hasMatch(text)) return status;
    if (_open.hasMatch(text)) return open;
    return null;
  }
}
