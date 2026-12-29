// "Start dictating": what is said goes into the box the owner's cursor is in, in whatever app
// (owner, Dec 13). The typing itself is the wake card's (HaleyDictation.java); this is the one way
// in, the same from her screen and the card.
import 'package:flutter/services.dart';

import 'haley_ask.dart';
import 'haley_document_workspace.dart';
import 'haley_experience.dart';
import 'haley_headless_turn.dart';
import 'haley_intercepts.dart';
import 'haley_otp.dart';
import 'screen_automation_service.dart';

final class HaleyDictation {
  const HaleyDictation({this.controlOn});
  final Future<bool> Function()? controlOn;

  static const _card = MethodChannel('com.local.haley/local_voice');
  static const _companion = MethodChannel('haley/companion');
  static final _literal = RegExp(r'^(?:(?:please|can you|could you)\s+)?type[ \t]+', caseSensitive: false);
  static final _notAnInsertion = RegExp(r'^type (?:of|[12] diabetes|instead)\b', caseSensitive: false);
  static final _targetOrAction = RegExp(
      r'\b(?:(?:in|into|inside) (?:the|this|that|my) [^.!?;]*\b(?:box|field|app|bar|editor)\b'
      r'|(?:and(?: then)?|then|[;.!?]\s*)\s*(?:send|submit|post|press|tap|open|call|email|delete|share|run)\b)',
      caseSensitive: false);
  static final _controls = RegExp(r'[\x00-\x1f\x7f-\x9f\u2028\u2029]');

  /// Claim literal requests before the generic splitter can interpret any of the text as a task.
  /// A new Haley document still owns its own editing requests.
  static bool wantsLiteral(String said) {
    final t = said.trimLeft();
    final prefix = _literal.firstMatch(t);
    return prefix != null && !wants(t) && !HaleyOtp.wants(t) &&
        !_notAnInsertion.hasMatch('type ' + t.substring(prefix.end));
  }

  /// Not while a new Haley document, or an Office document the owner is working in, is there:
  /// "type ..." is for it. A text box elsewhere keeps it otherwise.
  static bool ownsLiteral(String said) =>
      !HaleyDocumentWorkspace.instance.takesDictation &&
      !(HaleyDocumentWorkspace.instance.isOffice && HaleyDocumentWorkspace.inFront()) &&
      wantsLiteral(said);

  static Future<HaleyTurnResult> insertLiteral(String said, {required bool withoutScreen}) async {
    HaleyTurnResult reply(String words, {bool locked = false}) =>
        HaleyTurnResult(words, result: {'privateRead': true, if (locked) 'needsUnlock': true});
    bool locked() => HaleyExperience.locked || (withoutScreen && !HaleyHeadlessTurn.cardUnlocked);
    if (locked()) return reply('Unlock your phone first, then ask again.', locked: true);
    final ask = HaleyAsk.current;
    if (ask == null || ask.locked || ask.parent != null || ask.words.trim() != said.trim() ||
        !const {AskSource.ownerVoice, AskSource.ownerTyped}.contains(ask.source)) {
      return reply('Ask for that on your phone as a separate request.');
    }
    final t = said.trimLeft();
    final literal = t.substring(_literal.firstMatch(t)!.end).trimRight();
    if (literal.isEmpty || literal.length > 1000 || _controls.hasMatch(t) ||
        _targetOrAction.hasMatch(literal)) {
      return reply('Ask me to type just the text in one line. I don’t send it or pick a box.');
    }
    if (!withoutScreen || ask.surface != AskSurface.card) {
      return reply('Tap the box you want to type into, then ask from Haley’s wake card.');
    }
    String? status;
    try {
      final receipt = await _companion.invokeMapMethod<String, Object?>('typeFocused', literal);
      status = receipt?['status'] as String?;
    } on PlatformException catch (_) {
    } on MissingPluginException catch (_) {}
    if (locked() || status == 'LOCKED') return reply('Unlock your phone first, then check the box.', locked: true);
    return switch (status) {
      'OK' => reply('Typed it into the box.'),
      'NEEDS_SCREEN_CONTROL' => reply(off),
      'NO_CARD' => reply('Tap the box and ask from Haley’s wake card.'),
      'NO_FIELD' => reply('Tap the box you want me to type into, then ask again.'),
      'RECORDING_MACRO' => reply('Finish recording the macro before asking me to type that.'),
      'PROTECTED' => reply('I left that protected or formatted box unchanged.'),
      'UNKNOWN' => reply('I could not verify the text. Check the box before trying again.'),
      _ => reply('I could not put the text into that box.'),
    };
  }

  static const off = 'Turn on Haley Screen Control in Permissions and I can type what you say.';

  static final _ask = RegExp(r'^(?:please |can you |could you )?(?:(?:start|begin|resume) (?:the )?(?:dictating|dictation|voice typing)'
      r'|take (?:a )?dictation|dictate(?: for me| this| here| into this(?: box)?)?|voice typing'
      r'|type (?:what|everything|whatever) i say|type (?:as|while) i (?:talk|speak)|let me dictate)(?: please| now)?$');

  static bool wants(String said) =>
      _ask.hasMatch(said.trim().toLowerCase().replaceAll('’', "'").replaceAll(RegExp(r'[.!?]+$'), ''));

  Future<HaleyTurnResult> answer(String said, {required bool withoutScreen}) async {
    if (HaleyExperience.locked || (withoutScreen && !HaleyHeadlessTurn.cardUnlocked)) {
      return const HaleyTurnResult('Unlock your phone and I\'ll type what you say.', result: {'needsUnlock': true});
    }
    // A new document of hers takes dictation by itself, line by line.
    if (HaleyDocumentWorkspace.instance.takesDictation) {
      return HaleyTurnResult('Go ahead. What you say goes into "${HaleyDocumentWorkspace.instance.source?.name ?? 'your document'}".');
    }
    if (!await (controlOn ?? ScreenAutomationService.instance.isServiceEnabled)()) return const HaleyTurnResult(off);
    if (withoutScreen) return const HaleyTurnResult('Dictating.', result: {'dictate': true});
    var shown = false;
    try {
      shown = await _card.invokeMethod<bool>('startDictation') ?? false;
    } on PlatformException catch (_) {
    } on MissingPluginException catch (_) {}
    return HaleyTurnResult(shown ? '' : 'I can only type into other apps as your phone\'s assistant. Choose Haley as the assistant in Permissions.');
  }
}
