/// Explicit media-app requests are matched before Jarvis's generic play path.
enum ExplicitMediaRoute {
  openPandora,
  openYouTube,
  pandoraStation;

  static final _pandoraStation = RegExp(
    r'^(?:open|play|start|put on|launch)\s+.+\s+(?:on|in|with)\s+pandora(?: radio)?(?: app)?$',
  );

  static ExplicitMediaRoute? parse(String command) {
    final text = command
        .trim()
        .toLowerCase()
        .replaceAll(RegExp(r'[.!?]+$'), '')
        .replaceAll(RegExp(r'\s+'), ' ')
        .replaceFirst(RegExp(r'^(?:(?:can|could) you |please )+'), '')
        .replaceFirst(RegExp(r',? please$'), '')
        .replaceFirst(RegExp(r' for me$'), '');
    return switch (text) {
      'open pandora' ||
      'open pandora radio' ||
      'open pandora app' ||
      'open pandora radio app' ||
      'launch pandora' ||
      'launch pandora radio' => openPandora,
      'open youtube' || 'open youtube app' || 'launch youtube' => openYouTube,
      'play pandora' || 'play pandora radio' => pandoraStation,
      _ when _pandoraStation.hasMatch(text) => pandoraStation,
      _ => null,
    };
  }

  Future<String> reply(Future<bool> Function(String) openKnownMediaApp) async {
    switch (this) {
      case openPandora:
      case openYouTube:
        final app = this == openPandora ? 'Pandora' : 'YouTube';
        return await openKnownMediaApp(app)
            ? 'I asked Android to open $app.'
            : "I couldn't open $app on this device.";
      case pandoraStation:
        return "I don't have a verified Pandora station shortcut for that request yet.";
    }
  }
}
