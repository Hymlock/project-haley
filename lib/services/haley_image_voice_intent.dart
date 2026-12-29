import 'haley_picture_options.dart';

/// The visible local speech controller can route these explicit intents
/// before invoking a conversational model. Never parse OCR, app or model text.
sealed class HaleyImageVoiceIntent {
  const HaleyImageVoiceIntent();

  static final RegExp _request = RegExp(
    // However it is asked for: "give me a picture of", "I want a picture of", "get me an image of".
    r"^(?:(?:can|could|would|will) you |please )*"
    r"(?:(?:generate|make|create|draw|paint|show|give|get|do|produce|render|design|sketch)(?: me| us)?|(?:i (?:want|need)|i'd like|i would like|let me see|let's see|how about)(?: to (?:see|have|get))?) "
    r"(?:(?:an? |the |another |some )?(?:(?:new|quick|little|small|simple|nice|cool|square|wide|tall|portrait|landscape) )*(?:image|picture|pic|drawing|photo|painting|illustration|artwork|wallpaper)s? (?:of|with|showing) )(.+)$"
    // Said with no verb at all: "picture of a yellow kayak at sunrise".
    r"|^(?:an? )?(?:(?:quick|little|small|square|wide|tall) )*(?:image|picture|pic|drawing|painting|illustration) of ((?:an? |some ).+)$",
    caseSensitive: false,
  );
  // "Draw me a cat", "paint a sunset over the lake": drawing words need no "picture of".
  // ("Paint the fence" has no "a", so it is not a picture request.)
  static final RegExp _drawA = RegExp(
    r'^(?:(?:can|could|would|will) you |please )*(?:draw|paint|sketch) (?:me |us )?((?:an? |some )(?!(?:bath|conclusion|line|blank|breath)\b).+)$',
    caseSensitive: false,
  );
  static final RegExp _save = RegExp(
    r'^(?:(?:can|could|would) you |please )?save (?:that|this|the) '
    r'(?:image|picture) (?:to|in) (?:our |my |the )?pictures(?: folder)?$',
    caseSensitive: false,
  );

  static final RegExp _numbered = RegExp(
    r'^(?:(?:can|could|would) you |please )?(?:show|open) (?:me )?'
    r'(?:generated )?(?:image|picture) (?:number )?([1-9]|1[0-9]|20)$',
    caseSensitive: false,
  );
  static final RegExp _recent = RegExp(
    r'^(?:(?:can|could|would) you |please )?(?:show|open) (?:me )?'
    r'(?:the |my |that )?(?:last|latest|most recent|previous) '
    r'(?:generated )?(?:image|picture)(?: we generated)?$',
    caseSensitive: false,
  );
  static final RegExp _earlier = RegExp(
    r'^(?:(?:can|could|would) you |please )?(?:show|open) (?:me )?'
    r'(?:the|that) (?:image|picture) we generated earlier$',
    caseSensitive: false,
  );
  static final RegExp _list = RegExp(
    r'^(?:(?:can|could|would) you |please )?(?:list|show) (?:me )?'
    r'(?:the |my |all )?(?:generated (?:images|pictures)|'
    r'(?:images|pictures) (?:we|I|you|Haley) (?:have )?generated)$',
    caseSensitive: false,
  );
  static final RegExp _controls = RegExp(
    r'[\x00-\x1F\x7F\u202A-\u202E\u2066-\u2069]',
  );
  static final RegExp _separateAction = RegExp(
    r'\b(?:and then|then|and) (?:send|share|email|upload|delete|move|rename|open|save)\b',
    caseSensitive: false,
  );

  static HaleyImageVoiceIntent? fromOwnerTranscript(String speech) {
    if (speech.length > 520 || _controls.hasMatch(speech)) return null;
    var text = speech.trim().replaceAll(RegExp(r' +'), ' ');
    // Words said in the same breath as the wake phrase arrive with it, and with small talk.
    text = text
        .replaceFirst(
          RegExp(r"^(?:(?:hey|ok|okay),? )?(?:haley|hailey|hayley)[,.!]? ", caseSensitive: false), '')
        .replaceFirst(
          RegExp(r"^(?:(?:that'?s (?:okay|ok|fine)|okay|ok|well|so)[,.]? )+", caseSensitive: false), '')
        .replaceAll(RegExp(r'\bjust ', caseSensitive: false), '');
    text = text
        .replaceFirst(
          RegExp(r'(?:,? please)?[.!?]*$', caseSensitive: false),
          '',
        )
        .trim();
    if (_save.hasMatch(text)) return const SaveShownImageToPictures();
    if (_list.hasMatch(text)) return const ListGeneratedImages();
    if ((_recent.hasMatch(text) || _earlier.hasMatch(text))) {
      return const ShowLatestGeneratedImage();
    }
    final numbered = _numbered.firstMatch(text);
    if (numbered != null) {
      return ShowNumberedGeneratedImage(int.parse(numbered[1]!));
    }
    final request = _request.firstMatch(text) ?? _drawA.firstMatch(text);
    if (request == null) return null;
    final said = (request[1] ?? request[2] ?? '').trim();
    // "a wide picture of ...": the shape word said before it travels with the description.
    final description = HaleyPictureOptions.withShape(said, text.substring(0, text.length - said.length));
    if (description.isEmpty ||
        description.length > 400 ||
        _separateAction.hasMatch(description)) {
      return null;
    }
    return GenerateLocalImage(description);
  }
}

final class SaveShownImageToPictures extends HaleyImageVoiceIntent {
  const SaveShownImageToPictures();
}

final class ListGeneratedImages extends HaleyImageVoiceIntent {
  const ListGeneratedImages();
}

final class ShowLatestGeneratedImage extends HaleyImageVoiceIntent {
  const ShowLatestGeneratedImage();
}

final class ShowNumberedGeneratedImage extends HaleyImageVoiceIntent {
  const ShowNumberedGeneratedImage(this.number);
  final int number;
}

final class GenerateLocalImage extends HaleyImageVoiceIntent {
  const GenerateLocalImage(this.description);
  final String description;
}
