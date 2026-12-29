// Existing offline QuickJS scratchpad handoff (product path).
// Bridge: MethodChannel haley/code_scratchpad — available | open only (no scripts).
import 'package:flutter/services.dart';

/// Owner request to open the visible scratchpad (not run code over the bridge).
String? matchOpenScratchpad(String command) {
  final t = command
      .trim()
      .replaceAll(RegExp(r'[.!?]+$'), '')
      .replaceAll(RegExp(r'\s+'), ' ');
  if (t.isEmpty || t.length > 80) return null;
  if (RegExp(
    r'^(?:please )?(?:open|show|launch) (?:the )?(?:javascript |js |code )?scratchpad$',
    caseSensitive: false,
  ).hasMatch(t)) {
    return 'open';
  }
  return null;
}

enum ScratchpadOpenResult {
  opened(
    'Opening the JavaScript scratchpad. Run code only with the on-screen Run button.',
  ),
  unavailable('The JavaScript scratchpad is not available in this build.'),
  notReady(
    'Could not open the scratchpad. Unlock the phone and keep Haley in front, then try again.',
  );

  const ScratchpadOpenResult(this.message);
  final String message;
}

/// Shared open path for settings button and Haley voice/typed.
final class HaleyCodeScratchpad {
  HaleyCodeScratchpad({MethodChannel? channel})
    : _channel = channel ?? const MethodChannel('haley/code_scratchpad');

  final MethodChannel _channel;

  Future<bool> available() async {
    try {
      return await _channel.invokeMethod<bool>('available') ?? false;
    } on MissingPluginException {
      return false;
    } on PlatformException {
      return false;
    }
  }

  /// Opens the isolated scratchpad Activity when unlocked/focused. Never sends script.
  Future<bool> open() async {
    try {
      return await _channel.invokeMethod<bool>('open') ?? false;
    } on MissingPluginException {
      return false;
    } on PlatformException {
      return false;
    }
  }

  Future<ScratchpadOpenResult> requestOpen() async {
    if (!await available()) return ScratchpadOpenResult.unavailable;
    return await open()
        ? ScratchpadOpenResult.opened
        : ScratchpadOpenResult.notReady;
  }

  /// Owner-facing result for speech and the HUD.
  Future<String> openFromOwner() async => (await requestOpen()).message;
}
