// Picture edits without a model: rotate, flip, crop, resize, brightness,
// contrast, colour, black and white, and a clean-up for reading text. Spoken
// requests become a short list of operations that Android applies to the
// picture on screen (haley/picture_edit, Bitmap and ColorMatrix only). Every
// edit makes a new copy in the private picture library; the original stays.
import 'package:flutter/services.dart';
import 'haley_undo.dart';
import 'haley_experience.dart';
import 'haley_photo_search.dart';

final class PictureOp {
  const PictureOp(this.op, this.args, this.spoken);
  final String op;
  final Map<String, Object> args;

  /// How the edit is said back ("rotated left").
  final String spoken;

  Map<String, Object> toMap() => {'op': op, ...args};
  @override
  String toString() => '$op$args';
}

final class PictureEditResult {
  const PictureEditResult(this.status, [this.bytes]);
  final String status;
  final Uint8List? bytes;
  bool get ok => status == 'OK' && bytes != null;
}

abstract interface class PictureEngine {
  Future<PictureEditResult> apply(Uint8List bytes, List<PictureOp> ops);
}

class AndroidPictureEngine implements PictureEngine {
  static const _ch = MethodChannel('haley/picture_edit');
  @override
  Future<PictureEditResult> apply(Uint8List bytes, List<PictureOp> ops) async {
    try {
      final r = await _ch.invokeMapMethod<String, Object?>('apply', {'bytes': bytes, 'ops': [for (final o in ops) o.toMap()]});
      final out = r?['bytes'];
      return PictureEditResult('${r?['status'] ?? 'FAILED'}', out is Uint8List ? out : null);
    } on PlatformException {
      return const PictureEditResult('FAILED');
    } on MissingPluginException {
      return const PictureEditResult('NOT_IN_BUILD');
    }
  }
}

/// A change to what is in a picture ("make the cow purple", "remove the car"), made by the
/// picture model that can edit (FLUX.2 klein, com.local.haley/generated_images "change").
abstract interface class PictureChanger {
  Future<({String status, Uint8List? bytes, String why})> change(Uint8List bytes, String wanted);
}

class AndroidPictureChanger implements PictureChanger {
  static const _ch = MethodChannel('com.local.haley/generated_images');
  @override
  Future<({String status, Uint8List? bytes, String why})> change(Uint8List bytes, String wanted) async {
    try {
      final r = await _ch.invokeMapMethod<String, Object?>('change', {'bytes': bytes, 'prompt': wanted});
      final out = r?['bytes'];
      return (status: '${r?['status'] ?? 'FAILED'}', bytes: out is Uint8List ? out : null, why: '${r?['why'] ?? r?['folder'] ?? ''}');
    } on PlatformException {
      return (status: 'FAILED', bytes: null, why: '');
    } on MissingPluginException {
      return (status: 'NOT_IN_BUILD', bytes: null, why: '');
    }
  }
}

/// A durable save can finish after the owner changes the view. A kept copy
/// is not the same outcome as actually applying it to the original surface.
enum PictureReplacement { shown, keptOffscreen, unconfirmed }

/// The picture an edit applies to: the front card on the picture board, or
/// the picture in the panel.
abstract interface class PictureSurface {
  Uint8List? get bytes;
  String get label;

  /// Replaces the selected picture with [bytes], keeping a copy if required.
  Future<PictureReplacement> replace(Uint8List bytes, String label, {bool keep = true});
}

/// Capabilities of the existing movable picture board. No new filesystem target.
abstract interface class PictureWorkSurface implements PictureSurface {
  Object get editIdentity;
  Future<bool> saveNamedCopy(Uint8List bytes, String name);
  bool compareWithOriginal(Uint8List bytes, String label);
}

typedef _PictureFrame = ({Uint8List bytes, String label});

class _PictureTimeline {
  _PictureTimeline(this.current) : original = current;
  _PictureFrame current;
  final _PictureFrame original;
  final undo = <_PictureFrame>[];
  final redo = <_PictureFrame>[];

  void remember(_PictureFrame next) {
    undo.add(current);
    if (undo.length > 10) undo.removeAt(0);
    redo.clear();
    current = next;
  }
}

class HaleyPictureEdits {
  HaleyPictureEdits._();

  static const _colours = r'red|orange|yellow|green|blue|purple|violet|pink|brown|black|white|gold|silver|grey|gray';

  static final _pictureWord = RegExp(r'\b(?:it|this|that|the (?:picture|photo|image|pic)|picture|photo|image)\b');

  /// The edits in [text], or null when it is not a picture edit request.
  static List<PictureOp>? parse(String text) {
    final t = text.toLowerCase().replaceAll(RegExp(r"[^a-z0-9:%' ]"), ' ').replaceAll(RegExp(r'\s+'), ' ').trim()
        .replaceFirst(RegExp(r'^(?:hey |ok |okay )?(?:haley|hailey|hayley)\s+'), '')
        .replaceFirst(RegExp(r'^(?:please |can you |could you |would you )+'), '');
    // One side only ("trim the top, not the sides"): no one-side crop yet, so it is not turned
    // into an all-edge crop; the editor says what it can do instead.
    if (RegExp(r'\b(?:dont|do not|not|without) (?:crop|cropping|trim|trimming|cut|cutting|touch|touching|change|changing) (?:the )?(?:sides|edges|other sides)\b').hasMatch(t)) return null;
    final ops = <PictureOp>[];
    for (final clause in t.replaceAll('black and white', 'black-white').split(RegExp(r'\s+(?:and then|then|and|also)\s+|\s*,\s*'))) {
      final op = _one(clause.trim());
      if (op != null) ops.add(op);
    }
    return ops.isEmpty ? null : ops;
  }

  static PictureOp? _one(String c) {
    RegExpMatch? m;
    if (RegExp(r'^rotate\b').hasMatch(c) || (RegExp(r'\b(?:rotate|turn)\b').hasMatch(c) && _pictureWord.hasMatch(c))) {
      if (RegExp(r'\b(?:180|upside down|around)\b').hasMatch(c)) return const PictureOp('rotate', {'degrees': 180}, 'turned upside down');
      if (RegExp(r'\b(?:left|anti ?clockwise|counter ?clockwise|270)\b').hasMatch(c)) return const PictureOp('rotate', {'degrees': 270}, 'rotated left');
      if (RegExp(r'\b(?:right|clockwise|90|sideways)\b').hasMatch(c) || c.startsWith('rotate')) return const PictureOp('rotate', {'degrees': 90}, 'rotated right');
    }
    if (RegExp(r'\b(?:flip|mirror)\b').hasMatch(c)) {
      return RegExp(r'\b(?:vertical|vertically|upside down|top to bottom)\b').hasMatch(c)
          ? const PictureOp('flip', {'axis': 'vertical'}, 'flipped top to bottom')
          : const PictureOp('flip', {'axis': 'horizontal'}, 'mirrored');
    }
    if (RegExp(r'\b(?:crop|cut down|trim)\b').hasMatch(c)) {
      if (RegExp(r'\bsquare\b').hasMatch(c)) return const PictureOp('crop', {'aspectW': 1, 'aspectH': 1}, 'cropped square');
      if ((m = RegExp(r'\b(\d{1,2})\s*(?:by|x|:|to)\s*(\d{1,2})\b').firstMatch(c)) != null) {
        final w = int.parse(m!.group(1)!), h = int.parse(m.group(2)!);
        if (w > 0 && h > 0) return PictureOp('crop', {'aspectW': w, 'aspectH': h}, 'cropped to $w by $h');
      }
      if (RegExp(r'\b(?:wide|widescreen|landscape)\b').hasMatch(c)) return const PictureOp('crop', {'aspectW': 16, 'aspectH': 9}, 'cropped wide');
      if (RegExp(r'\b(?:portrait|tall|phone)\b').hasMatch(c)) return const PictureOp('crop', {'aspectW': 9, 'aspectH': 16}, 'cropped tall');
      for (final (w, args) in <(String, Map<String, Object>)>[
        ('left half', {'right': 0.5}), ('right half', {'left': 0.5}), ('top half', {'bottom': 0.5}), ('bottom half', {'top': 0.5}),
        ('middle', {'left': 0.2, 'top': 0.2, 'right': 0.8, 'bottom': 0.8}), ('centre', {'left': 0.2, 'top': 0.2, 'right': 0.8, 'bottom': 0.8}),
        ('center', {'left': 0.2, 'top': 0.2, 'right': 0.8, 'bottom': 0.8}),
      ]) {
        if (c.contains(w)) return PictureOp('crop', args, 'cropped to the $w');
      }
      if (RegExp(r'\b(?:edges?|borders?|sides)\b').hasMatch(c) || _pictureWord.hasMatch(c)) {
        return const PictureOp('crop', {'left': 0.1, 'top': 0.1, 'right': 0.9, 'bottom': 0.9}, 'edges trimmed');
      }
    }
    if ((m = RegExp(r'\b(?:resize|scale|shrink|make)\b.*?\b(\d{3,4})\s*(?:pixels?|px)?\s*(?:wide|across)?\b').firstMatch(c)) != null &&
        RegExp(r'\b(?:resize|scale|shrink|wide|pixels?|px)\b').hasMatch(c)) {
      final w = int.parse(m!.group(1)!).clamp(64, 4096);
      return PictureOp('resize', {'width': w}, 'resized to $w pixels wide');
    }
    if (RegExp(r'\b(?:half (?:the )?size|smaller|shrink)\b').hasMatch(c) && !RegExp(r'\btext\b').hasMatch(c)) return const PictureOp('resize', {'scale': 0.5}, 'half the size');
    if (RegExp(r'\b(?:double (?:the )?size|bigger|larger|enlarge)\b').hasMatch(c)) return const PictureOp('resize', {'scale': 2.0}, 'twice the size');
    if (RegExp(r'\b(?:black and white|black-white|greyscale|grayscale|monochrome)\b').hasMatch(c)) return const PictureOp('grayscale', {}, 'black and white');
    if (RegExp(r'\b(?:clean (?:it |this |the \w+ )?up|clearer|easier to read|for reading|sharpen the text)\b').hasMatch(c)) {
      return const PictureOp('ocr_clean', {}, 'cleaned up for reading');
    }
    final much = RegExp(r'\b(?:much|a lot|way|really|very)\b').hasMatch(c);
    if (RegExp(r'\b(?:brighter|lighter|brighten|lighten)\b').hasMatch(c)) return PictureOp('brightness', {'amount': much ? 0.4 : 0.2}, much ? 'much brighter' : 'brighter');
    if (RegExp(r'\b(?:darker|darken|dimmer)\b').hasMatch(c)) return PictureOp('brightness', {'amount': much ? -0.4 : -0.2}, much ? 'much darker' : 'darker');
    if (RegExp(r'\bcontrast\b').hasMatch(c)) {
      final less = RegExp(r'\b(?:less|lower|reduce|decrease|softer)\b').hasMatch(c);
      return PictureOp('contrast', {'factor': less ? (much ? 0.6 : 0.8) : (much ? 1.6 : 1.3)}, less ? 'less contrast' : 'more contrast');
    }
    if (RegExp(r'\b(?:colou?rful|vivid|vibrant|saturat\w*|punchier)\b').hasMatch(c)) {
      final less = RegExp(r'\b(?:less|lower|reduce|decrease|desaturate)\b').hasMatch(c);
      return PictureOp('saturation', {'factor': less ? 0.6 : (much ? 1.8 : 1.4)}, less ? 'less colourful' : 'more colourful');
    }
    if (RegExp(r'\b(?:muted|washed out|faded)\b').hasMatch(c)) return const PictureOp('saturation', {'factor': 0.6}, 'more muted');
    return null;
  }

  /// "Make the cow purple": a change to one thing in the picture, which needs
  /// model editing. Said honestly, never as "I'm a text assistant".
  static bool isRecolour(String text) => RegExp('\\b(?:make|turn|colou?r|paint|change)\\b.*\\b(?:$_colours)\\b').hasMatch(text.toLowerCase());

  static final _change = RegExp(
      r"^(?:(?:can|could|would) you |please )*(?:"
      r"(?:change|edit|alter|modify|redo|rework|redraw|restyle|repaint) (?:this|the|that|my|it)\b.+"
      r"|(?:remove|erase|delete|take out|get rid of) .+"
      r"|(?:add|put) .+ (?:to|in|into|on|onto|behind|beside|next to|above|under) .+"
      r"|replace .+ with .+"
      r"|(?:make|turn) (?:it|this|that|(?:this|that|the|my) (?:picture|photo|image)) (?:look like|into|in the style of|a |an ).+"
      r"|give (?:it|him|her|them|the .+?) .+"
      // The picture in front as the source of a new one (owner, Dec 10).
      r"|(?:make|create|generate|draw|paint)(?: me)? (?:a |an |another )?(?:new )?(?:picture|image|photo|version|one|drawing|painting) (?:from|out of|based on|using|with) (?:this|that|it|the (?:picture|photo|image))\b.*"
      r"|use (?:this|that|it|the (?:picture|photo|image))(?: (?:picture|photo|image|one))? (?:to (?:make|create|draw|generate)|as (?:a |the |my )?(?:source|reference|base|start(?:ing point)?|input)) .+"
      r"|turn (?:this|that|it|the (?:picture|photo|image))(?: (?:picture|photo|image|one))? into .+"
      r")$",
      caseSensitive: false);

  /// A change to what is in the picture, in any words: recolouring one thing, removing or
  /// adding something, replacing, restyling. Only asked while a picture is in front.
  static bool isChange(String text) =>
      !_wholePicture.hasMatch(text.trim()) && (isRecolour(text) || _change.hasMatch(text.trim().replaceAll(RegExp(r'[.!?]+$'), '')));

  /// "Delete these four photos", "remove it", "get rid of picture two": the pictures themselves,
  /// not something in one (owner, Dec 11: the front photo was edited for 81 seconds).
  static final _wholePicture = RegExp(
      r"^(?:(?:hey |ok |okay )?(?:haley|hailey|hayley),? |(?:can|could|would|will) you |please )*(?:remove|erase|delete|trash|take out|get rid of|throw (?:away|out)) "
      r"(?:(?:all|both|every|each|of|the|this|that|these|those|my|them|it|and|first|second|third|fourth|fifth|sixth|last|latest|newest|next|other|number|phone|camera"
      r"|\d+|one|two|three|four|five|six|photos?|pictures?|images?|pics?|shots?|screenshots?|cards?|ones)\b[ ,]*)+"
      r"(?:(?:from|on|off|in) (?:my |the |this )?(?:phone|device|gallery|camera roll|library|table|screen))?(?: ?please| ?now)?[.!?]*$",
      caseSensitive: false);

  static bool isUndo(String text) => RegExp(r'^(?:please )?undo(?: that| the last edit| that edit| it)?[.!]?$').hasMatch(text.toLowerCase().trim());

  static String describe(List<PictureOp> ops) {
    final parts = [for (final o in ops) o.spoken];
    return parts.length < 2 ? parts.join() : '${parts.sublist(0, parts.length - 1).join(', ')} and ${parts.last}';
  }
}

/// Applies spoken edits to whichever picture is in front.
class HaleyPictureEditor {
  HaleyPictureEditor({required this.engine, required this.surface, this.changer});
  final PictureEngine engine;

  /// The model that changes what is in a picture; null where there is none (tests, old builds).
  final PictureChanger? changer;

  /// The picture in front right now, or null when none is shown.
  final PictureSurface? Function() surface;

  final _history = Expando<_PictureTimeline>();
  _PictureTimeline? _singlePanelHistory;

  static String _editWords(String text) => text.trim()
      .replaceFirst(RegExp(r'^(?:hey haley |haley |please |can you |could you )+', caseSensitive: false), '');
  static final _undo = RegExp(r'^undo(?: (?:that|it|the last edit|that edit|(?:just )?(?:the )?(?:last )?picture edit))?[.!?]?$', caseSensitive: false);
  static final _redo = RegExp(r'^redo(?: (?:that|it|the last edit|that edit|(?:the )?(?:last )?picture edit))?[.!?]?$', caseSensitive: false);
  static final _targetedRedo = RegExp(r'^redo (?:the )?(?:crop|rotation|brightness change|flip|resize)\b', caseSensitive: false);
  static final _saveAs = RegExp(r'^save (?:the |this |that |my )?(?:edited )?(?:picture|photo|image|pic) as (.+)$', caseSensitive: false);
  static final _compare = RegExp(r'^(?:show|compare) (?:me )?(?:the )?original(?:(?: and | with | next to )(?:the )?edited (?:picture|copy|version))? side by side[.!?]?$', caseSensitive: false);

  static bool scopeCommand(String text) {
    final t = _editWords(text);
    return _compare.hasMatch(t) || _saveAs.hasMatch(t) || _targetedRedo.hasMatch(t) ||
        (RegExp(r'\bpicture\b', caseSensitive: false).hasMatch(t) &&
            (_redo.hasMatch(t) || _undo.hasMatch(t)));
  }

  _PictureTimeline _timeline(PictureSurface surface, Uint8List bytes) {
    final key = surface is PictureWorkSurface ? surface.editIdentity : null;
    final prior = key == null ? _singlePanelHistory : _history[key];
    if (prior != null && identical(prior.current.bytes, bytes) && prior.current.label == surface.label) return prior;
    final fresh = _PictureTimeline((bytes: bytes, label: surface.label));
    if (key == null) { _singlePanelHistory = fresh; } else { _history[key] = fresh; }
    return fresh;
  }

  /// "Undo" while this very edit is the one on its picture; undone by hand already, it is passed over.
  void _leaveWayBack(PictureSurface s, _PictureTimeline timeline, _PictureFrame edit) => HaleyUndo.instance.did(() async {
        if (!identical(timeline.current.bytes, edit.bytes) || timeline.undo.isEmpty) return const Undone.gone();
        if (!_stillSelected(s, edit.bytes)) return const Undone.failed('Bring that picture to the front, then say undo.');
        final frame = timeline.undo.last;
        if (await _blocked(s, edit.bytes, alsoRead: frame.bytes) case final reason?) {
          return Undone.failed(reason);
        }
        if (!identical(timeline.current.bytes, edit.bytes) ||
            timeline.undo.isEmpty || !identical(timeline.undo.last.bytes, frame.bytes)) {
          return const Undone.gone();
        }
        final selected = surface();
        if (HaleyExperience.locked || selected == null ||
            await selected.replace(frame.bytes, frame.label, keep: false) != PictureReplacement.shown) {
          return const Undone.failed('I could not restore that picture.');
        }
        timeline.undo.removeLast();
        timeline.redo.add(timeline.current);
        timeline.current = frame;
        return const Undone.done('The picture is back to before that edit. The edited copy is still in your picture library.');
      });

  bool _stillSelected(PictureSurface starting, Uint8List bytes) {
    final now = surface();
    if (!identical(now?.bytes, bytes)) return false;
    if (starting is PictureWorkSurface) {
      return now is PictureWorkSurface && identical(starting.editIdentity, now.editIdentity);
    }
    return now is! PictureWorkSurface;
  }

  /// Only while a picture is shown, so "turn it up" or "make it louder" never land here.
  bool wants(String text) {
    if (scopeCommand(text)) return true;
    final words = _editWords(text);
    final mine = HaleyPictureEdits.parse(text) != null || HaleyPictureEdits.isChange(text) || _undo.hasMatch(words) || _redo.hasMatch(words);
    if (mine && surface()?.bytes != null) return true; // the surface is looked up only for picture words
    return namesEdit(text);
  }

  /// An edit said to a named picture ("crop the picture square", "straighten the photo"), with or
  /// without one in front: answered here, never by the document tools or the chat (role-play,
  /// Dec 9: "straighten the photo" went to documents).
  static final _grayExisting = RegExp(
      r'^(?:(?:hey )?haley[ ,]+|please |(?:can|could|would) you )*'
      r'(?:make|turn|convert) (?:the|this|that|my) (?:picture|photo|image|pic) '
      r'(?:(?:to|into) )?(?:black and white|grayscale|greyscale|monochrome)(?: please)?[.!?]*$',
      caseSensitive: false);

  static bool namesEdit(String text) {
    if (scopeCommand(text) || _grayExisting.hasMatch(text.trim())) return true;
    final t = text.toLowerCase();
    return _noun.hasMatch(t) && !_making.hasMatch(t) &&
        (_editVerb.hasMatch(t) || HaleyPictureEdits.parse(text) != null || HaleyPictureEdits.isChange(text));
  }

  static final _noun = RegExp(r'\b(?:picture|photo|image|pic)s?\b');
  static final _making = RegExp(r'\b(?:make|draw|create|generate|paint|render|sketch|design)\b(?: me| us)? (?:a|an|another|some|the) (?:new )?(?:picture|image|photo|drawing)s?\b|\b(?:picture|image|photo|drawing)s? of\b');
  static final _editVerb = RegExp(r'\b(?:edit|crop|trim|rotate|flip|mirror|straighten|brighten|brighter|darken|darker|lighten|lighter|black(?:-| and )white|gr[ae]yscale|undo|redo|recolou?r)\b');
  static const _canDo = 'I can crop, rotate, flip, resize, make it brighter, darker, more or less colourful, or black and white, '
      'or change what is in it.';

  static const _locked = 'Unlock your phone before editing the picture.';
  static const _keptOffscreen = 'I saved a copy in your private picture library, but did not replace the picture on screen.';
  static const _unconfirmed = 'I could not confirm that the edit was kept. The picture on screen was not replaced.';

  Future<String?> _blocked(PictureSurface selection, Uint8List current, {Uint8List? alsoRead}) async {
    String? checkView() => HaleyExperience.locked ? _locked : !_stillSelected(selection, current)
        ? 'The selected picture changed before the edit finished. Nothing was applied.' : null;
    if (checkView() case final reason?) return reason;
    final currentGrant = await HaleyPhotoSearch.mayReadDisplayedPhoto(current);
    if (checkView() case final reason?) return reason;
    if (!currentGrant) return "I can't use that photo with the current access. Nothing was applied.";
    if (alsoRead != null && !identical(alsoRead, current)) {
      final priorGrant = await HaleyPhotoSearch.mayReadDisplayedPhoto(alsoRead);
      if (checkView() case final reason?) return reason;
      if (!priorGrant) return "I can't use the original photo with the current access. Nothing was applied.";
    }
    return null;
  }

  Future<String?> answer(String text) async {
    if (HaleyExperience.locked) return _locked;
    final s = surface();
    final before = s?.bytes;
    if (s == null || before == null) {
      return namesEdit(text)
          ? 'There is no picture in front of me to edit. Say "show my last picture" or "show the second picture", then tell me the edit.'
          : null;
    }
    final words = _editWords(text);
    final timeline = _timeline(s, before);
    final save = _saveAs.firstMatch(words);
    if (save != null) {
      final name = save[1]!.trim().replaceFirst(RegExp(r'[.!?]+$'), '').trim();
      if (RegExp(r"\b(?:after i approve|if i approve|ask me first|don.t save|do not save|without saving)\b", caseSensitive: false).hasMatch(name)) {
        return 'No copy was saved. Ask again with only the name when you are ready.';
      }
      if (name.isEmpty || name.runes.length > 100 || name == '.' || name == '..' ||
          RegExp(r'[/\\:\x00-\x1f\x7f]').hasMatch(name)) {
        return 'Choose a simple name for the private picture copy. Nothing was saved.';
      }
      if (s is! PictureWorkSurface) return 'Open the picture as a card to save a named copy.';
      if (await _blocked(s, before) case final reason?) return reason;
      return await s.saveNamedCopy(before, name)
          ? 'Saved a new copy named $name in your private picture library.'
          : 'I could not save that copy. The picture is unchanged.';
    }
    if (_compare.hasMatch(words)) {
      final original = timeline.original;
      if (identical(original.bytes, before)) return 'You are already looking at the original picture.';
      if (s is! PictureWorkSurface) return 'Open the picture as a card to compare it with the original.';
      if (await _blocked(s, before, alsoRead: original.bytes) case final reason?) return reason;
      return s.compareWithOriginal(original.bytes, original.label)
          ? 'The original is on the left and the edit is on the right.'
          : 'I could not show the comparison. The picture is unchanged.';
    }
    if (_targetedRedo.hasMatch(words)) {
      return 'I can redo the most recently undone edit, not skip to a named operation. Say redo picture edit to restore that step.';
    }
    final undo = _undo.hasMatch(words), redo = _redo.hasMatch(words);
    if (undo || redo) {
      final from = undo ? timeline.undo : timeline.redo;
      final into = undo ? timeline.redo : timeline.undo;
      if (from.isEmpty) return undo ? 'There is no picture edit to undo.' : 'There is no picture edit to redo.';
      final frame = from.last;
      if (await _blocked(s, before, alsoRead: frame.bytes) case final reason?) return reason;
      if (from.isEmpty || !identical(from.last.bytes, frame.bytes)) return _unconfirmed;
      final restored = await s.replace(frame.bytes, frame.label, keep: false);
      if (restored != PictureReplacement.shown) {
        return restored == PictureReplacement.keptOffscreen ? _keptOffscreen : 'I could not restore that picture.';
      }
      from.removeLast();
      into.add(timeline.current);
      timeline.current = frame;
      return undo ? 'Undone. The edited copy is still in your picture library.'
          : 'Redone. The original is kept too.';
    }

    final ops = HaleyPictureEdits.parse(text);
    if (ops == null) {
      if (!HaleyPictureEdits.isChange(text)) return namesEdit(text) ? 'I cannot do that to a picture yet. $_canDo' : null;
      const simple = 'I can still make the whole picture brighter, darker, more or less colourful, or black and white.';
      final c = changer;
      if (c == null) return 'Changing what is in a picture is not in this build yet. $simple';
      if (await _blocked(s, before) case final reason?) return reason;
      final wanted = text.trim();
      final made = await c.change(before, wanted.length > 400 ? wanted.substring(0, 400) : wanted);
      if (await _blocked(s, before) case final reason?) return reason;
      if (made.status != 'OK' || made.bytes == null) {
        return switch (made.status) {
          'NO_MODEL' => 'Changing what is in a picture needs the FLUX picture model, and it is not on this phone yet. '
              'Its files go in ${made.why.isEmpty ? 'its models folder' : made.why}; Model selection shows it. $simple',
          'BUSY' => 'I am still working on another picture. Ask again when it is done.',
          'BAD_IMAGE' => 'I could not read that picture.',
          'STOPPED' => 'Stopped. The picture is unchanged.',
          'NOT_IN_BUILD' => 'Changing what is in a picture is not in this build yet. $simple',
          _ => 'I could not change the picture${made.why.isEmpty ? '' : ' (${made.why})'}. It is unchanged.',
        };
      }
      final label = '${s.label} ($wanted)';
      final next = (bytes: made.bytes!, label: label.length > 300 ? label.substring(0, 300) : label);
      final replaced = await s.replace(next.bytes, next.label);
      if (replaced != PictureReplacement.shown) {
        return replaced == PictureReplacement.keptOffscreen ? _keptOffscreen : _unconfirmed;
      }
      timeline.remember(next);
      _leaveWayBack(s, timeline, next);
      return 'Here is the changed picture. The original is kept too; say undo to see it again.';
    }
    if (await _blocked(s, before) case final reason?) return reason;
    final r = await engine.apply(before, ops);
    if (await _blocked(s, before) case final reason?) return reason;
    if (!r.ok) {
      return switch (r.status) {
        'TOO_BIG' => 'That picture is too big for me to edit on the phone.',
        'BAD_IMAGE' => 'I could not read that picture.',
        'NOT_IN_BUILD' => 'Picture editing is not in this build yet.',
        _ => 'That edit did not work, and the picture is unchanged.',
      };
    }
    final what = HaleyPictureEdits.describe(ops);
    final label = '${s.label} ($what)';
    final next = (bytes: r.bytes!, label: label.length > 300 ? label.substring(0, 300) : label);
    final replaced = await s.replace(next.bytes, next.label);
    if (replaced != PictureReplacement.shown) {
      return replaced == PictureReplacement.keptOffscreen ? _keptOffscreen : _unconfirmed;
    }
    timeline.remember(next);
    _leaveWayBack(s, timeline, next);
    return 'Done: $what. The original is kept too.';
  }
}
