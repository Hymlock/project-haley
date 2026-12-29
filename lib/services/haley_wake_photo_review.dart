import 'dart:async';
import 'dart:convert';
import 'dart:math';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart' show MethodChannel, Uint8List;

import '../app.dart';
import 'haley_multi_request.dart';
import 'haley_vision_provider.dart';

/// One online photo review on the wake card (job 13; design in
/// test/coverage/wake-photo-approval-design.md).
///
/// The card layer shows the exact normalized thumbnail, the question, the
/// provider, model and address, and the wake panel reads the same question
/// back. Only a tap on this sheet, or the panel's reply carrying this
/// receipt after the read-back was heard to the end in the same unlocked
/// session, approves. The receipt is used once. A newer review, no, a
/// timeout, a lock or the panel closing retire it, and it never revives.
/// The model choice is never the approval, and there is no standing yes.
class HaleyWakePhotoReview {
  HaleyWakePhotoReview._();

  static const _panel = MethodChannel('haley/card_host');
  static const _inbox = MethodChannel('haley/headless_inbox');

  /// How long the sheet waits for an answer before keeping the photo.
  @visibleForTesting
  static Duration wait = const Duration(seconds: 60);

  static _Receipt? _pending;
  static BuildContext? _sheet;

  @visibleForTesting
  static String? get pendingToken => _pending?.token;

  /// The panel's answer to the read-back: only the open receipt, and only once.
  /// A spoken yes counts only while its exact sheet is still on screen.
  static bool reply(Object? token, bool yes, {bool tapped = false}) {
    final r = _pending;
    if (r == null || token is! String || token != r.token || r.done.isCompleted) return false;
    final sheet = _sheet;
    final visible = tapped || (sheet != null && sheet.mounted);
    _pending = null;
    _closeSheet();
    r.done.complete(yes && visible);
    return true;
  }

  /// Retires any open review: nothing is sent for it.
  static void cancel() {
    final r = _pending;
    _pending = null;
    _closeSheet();
    if (r != null && !r.done.isCompleted) r.done.complete(false);
  }

  static void _closeSheet() {
    final c = _sheet;
    _sheet = null;
    if (c != null && c.mounted) Navigator.of(c).pop();
  }

  /// The card layer's online fallback when the local picture model cannot run.
  /// Null means there is no online review to offer (the board then says why).
  static Future<String?> review(Uint8List image, String question, bool Function() active, {
    Future<bool> Function()? sameSource,
    HaleyVisionProvider provider = const HaleyVisionProvider(),
    Future<bool> Function()? unlockedCheck,
  }) async {
    // Several steps in one breath cannot carry a photo approval.
    if ((HaleyMultiRequest.split(question)?.length ?? 1) != 1) return null;
    cancel(); // a newer request retires an older review
    Future<bool> unlocked() async {
      try {
        final open = unlockedCheck != null ? await unlockedCheck() : await _inbox.invokeMethod<bool>('unlocked') == true;
        if (!open || !active()) return false;
        return (sameSource == null || await sameSource()) && active();
      } on Object {
        return false;
      }
    }
    return provider.describeReviewedPhoto(image, question,
      active: active, unlocked: unlocked, review: (shown) => _ask(shown, active));
  }

  static Future<bool> _ask(HaleyVisionReview shown, bool Function() active) async {
    if (!active()) return false;
    // The exact sheet comes first: without it on the card layer there is nothing to approve.
    final nav = PrivateAgentApp.navigatorKey.currentState;
    if (nav == null || !nav.mounted) return false;
    final random = Random.secure();
    final r = _Receipt(base64Url.encode(List.generate(18, (_) => random.nextInt(256))));
    _pending = r;
    final drawn = Completer<bool>();
    final seen = ValueNotifier(false);
    unawaited(showDialog<void>(
      context: nav.context,
      barrierDismissible: false,
      builder: (ctx) {
        _sheet = ctx;
        void answer(bool yes) {
          if (_sheet == ctx) _sheet = null;
          Navigator.of(ctx).pop();
          reply(r.token, yes && active(), tapped: true);
        }
        return AlertDialog(
          title: Text('Send this photo to ${shown.provider}?'),
          content: SingleChildScrollView(child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            mainAxisSize: MainAxisSize.min,
            children: [
              // The photo itself must be decoded and drawn: until its first frame is on
              // screen nothing can be sent, and a decode error keeps it on the phone.
              Image.memory(shown.photo, height: 140, fit: BoxFit.contain,
                frameBuilder: (_, child, frame, _) {
                  if (frame != null) {
                    WidgetsBinding.instance.addPostFrameCallback((_) {
                      if (!drawn.isCompleted) drawn.complete(ctx.mounted && identical(_sheet, ctx));
                      if (ctx.mounted && !seen.value) seen.value = true;
                    });
                  }
                  return child;
                },
                errorBuilder: (_, _, _) {
                  if (!drawn.isCompleted) drawn.complete(false);
                  return const Text('This photo could not be shown, so it will not be sent.');
                }),
              Text(shown.question),
              const SizedBox(height: 8),
              Text('${shown.model}\n${shown.destination}\nOnly this photo and question will be sent. Your provider may charge for it.'),
            ],
          )),
          actions: [
            TextButton(onPressed: () => answer(false), child: const Text('Keep on phone')),
            ValueListenableBuilder<bool>(valueListenable: seen, builder: (_, onScreen, _) =>
                FilledButton(onPressed: onScreen ? () => answer(true) : null, child: const Text('Send this photo'))),
          ],
        );
      },
    ).whenComplete(() {
      if (!drawn.isCompleted) drawn.complete(false);
      WidgetsBinding.instance.addPostFrameCallback((_) => seen.dispose());
      // Closed any other way (the panel closing over it): the photo stays.
      if (identical(_pending, r)) cancel();
    }));
    final onScreen = await drawn.future.timeout(const Duration(seconds: 5), onTimeout: () => false);
    if (!onScreen || !active() || !identical(_pending, r)) {
      if (identical(_pending, r)) cancel();
      return false;
    }
    final say = 'Send this one photo and your question to ${shown.provider}, ${shown.model}? '
        'It may cost money. Say yes to send, or no to keep it on the phone.';
    bool told;
    try {
      told = await _panel.invokeMethod<bool>('photoReview', {'token': r.token, 'say': say}) == true;
    } on Object {
      told = false;
    }
    if (!told || !active() || !identical(_pending, r)) {
      if (identical(_pending, r)) cancel();
      return false;
    }
    final yes = await r.done.future.timeout(wait, onTimeout: () {
      if (identical(_pending, r)) cancel();
      return false;
    });
    return yes && active();
  }
}

class _Receipt {
  _Receipt(this.token);
  final String token;
  final done = Completer<bool>();
}
