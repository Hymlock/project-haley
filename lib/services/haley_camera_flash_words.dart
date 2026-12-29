final _explicitCameraFlash = RegExp(
  r'^(?:turn|switch|put) (on|off) (?:the |my )?flash (?:for|on) '
  r"(?:the |my |haley'?s )?(?:live )?camera$"
  r'|^(?:turn|switch|put) (on|off) (?:the |my )?camera flash$'
  r'|^(?:turn|switch|put) (?:the |my )?camera flash (on|off)$',
);

/// Only an explicit request about the camera. A bare 'flashlight' is separate.
bool? cameraFlashState(String words) {
  final said = words
      .toLowerCase()
      .trim()
      .replaceAll('’', "'")
      .replaceFirst(
        RegExp(r'^(?:(?:hey )?haley[ ,]+|please |can you |could you )+'),
        '',
      )
      .replaceFirst(RegExp(r'[.!?]+$'), '')
      .replaceAll(RegExp(r'\s+'), ' ')
      .trim();
  final match = _explicitCameraFlash.firstMatch(said);
  return match == null ? null : (match[1] ?? match[2] ?? match[3]) == 'on';
}
