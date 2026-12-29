import 'package:flutter/services.dart';

import 'haley_experience.dart';
import 'haley_intercepts.dart';
import 'haley_photo_search.dart';
import 'haley_picture_board.dart';

abstract final class HaleyPictureText {
  static const _document = MethodChannel('haley/document');
  static final _words = RegExp(
      r'^(?:please )?(?:what does (?:this|that|it) say|read (?:this|that|the) (?:picture|photo|image|sign|label)|read (?:the )?(?:text|words) (?:in|on) (?:this|that|the) (?:picture|photo|image|sign|label))(?: for me)?[.!?]*$',
      caseSensitive: false);

  static bool wants(String words) => _words.hasMatch(words.trim());

  /// No vision-model fallback: a request to read words must use OCR.
  static Future<HaleyTurnResult> read(PictureCard card, {required bool Function() stillActive}) async {
    final bytes = card.bytes;
    bool current() => !HaleyExperience.locked && stillActive() &&
        identical(card.bytes, bytes) && !card.minimized && card.filesPath == null;
    const gone = HaleyTurnResult('The picture changed or closed. Choose it again.');
    const denied = HaleyTurnResult("I can't read that photo with the current access.");
    const unavailable = HaleyTurnResult('The on-device picture reader could not read this picture.');
    if (!current()) return gone;
    if (bytes.isEmpty || bytes.length > 8 * 1024 * 1024) {
      return const HaleyTurnResult('That picture is too large or empty. Try a smaller picture.');
    }
    try {
      final granted = await HaleyPhotoSearch.mayReadDisplayedPhoto(bytes);
      if (!current()) return gone;
      if (!granted) return denied;
      final result = await _document.invokeMapMethod<String, Object?>('readPictureText', {'bytes': bytes})
          .timeout(const Duration(seconds: 20));
      if (!current()) return gone;
      final sameGrant = await HaleyPhotoSearch.mayReadDisplayedPhoto(bytes);
      if (!current()) return gone;
      if (!sameGrant) return denied;
      if (result?['status'] == 'LOCKED') return const HaleyTurnResult('Unlock your phone to read a picture.');
      if (result?['status'] == 'NO_TEXT') return const HaleyTurnResult('I could not find readable words in that picture.');
      if (result?['status'] != 'OK' || result?['text'] is! String) return unavailable;
      final words = (result!['text'] as String).trim();
      if (words.isEmpty) return unavailable;
      return HaleyTurnResult(
        result['truncated'] == true ? 'Here is the first part I could read: $words' : words,
        result: const {'privateRead': true},
      );
    } on Exception {
      return current() ? unavailable : gone;
    }
  }
}
