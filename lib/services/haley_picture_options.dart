// The owner's own picture settings, said with the request or set on the Generated images
// screen: shape or size ("a wide picture of ...", "at 1024 by 768"), steps ("with 8 steps",
// "in more detail") and seed ("seed 42", "same seed again"). Every picture path (voice on the
// screen, the wake card, the goal loop's media_image_generate, the Generated images screen and
// Pipeline Studio) sends them the same way to com.local.haley/generated_images 'generate'.
// FLUX honours size and steps; the small model makes one square size, and the answer says what
// was really made. Negative prompts, LoRA and inpainting are not offered: neither picture engine
// on the phone takes them.
final class PictureAsk {
  const PictureAsk(this.prompt, {this.width, this.height, this.steps, this.seed});
  final String prompt;
  final int? width, height, steps, seed;

  bool get custom => width != null || steps != null || seed != null;

  /// The argument for 'generate': the bare prompt when nothing was asked, as before.
  Object args({String? jobId}) => !custom && jobId == null
      ? prompt
      : {
          'prompt': prompt,
          if (jobId != null) 'jobId': jobId,
          if (seed != null) 'seed': seed,
          if (width != null) 'width': width,
          if (height != null) 'height': height,
          if (steps != null) 'steps': steps,
        };
}

final class HaleyPictureOptions {
  const HaleyPictureOptions._();

  /// The seed of the last picture made, for "same seed" / "the same picture again".
  static int? lastSeed;

  static const shapes = <String, (int, int)>{
    'square': (512, 512),
    'wide': (768, 512), 'landscape': (768, 512), 'horizontal': (768, 512),
    'widescreen': (896, 512), 'cinematic': (896, 512), 'banner': (1024, 384),
    'tall': (512, 768), 'portrait': (512, 768), 'vertical': (512, 768),
    'phone wallpaper': (448, 896), 'wallpaper for my phone': (448, 896),
    'large': (768, 768), 'big': (768, 768), 'high resolution': (1024, 1024), 'hd': (1024, 1024),
  };
  static final _shapeWords = shapes.keys.map(RegExp.escape).join('|');

  static final _size = RegExp(r'[,;]?\s*(?:(?:at|in|sized?|with a size of)\s+)?(\d{3,4})\s*(?:x|by|×)\s*(\d{3,4})(?:\s*(?:pixels|px))?', caseSensitive: false);
  static final _shape = RegExp('[,;]?\\s*(?:(?:in|as|at)\\s+)?(?:an?\\s+)?($_shapeWords)\\s+(?:format|shape|size|orientation|ratio|resolution)', caseSensitive: false);
  static final _steps = RegExp(r'[,;]?\s*(?:and\s+)?(?:with|in|using|at|use)\s+(\d{1,2})\s+steps?', caseSensitive: false);
  static final _detail = RegExp(r'[,;]?\s*(?:and\s+)?(?:in|with)\s+(?:more|extra|high|higher|the best|best)\s+(?:detail|quality)', caseSensitive: false);
  static final _seed = RegExp(r'[,;]?\s*(?:and\s+)?(?:with|using|use|on)?\s*(?:the\s+)?seed\s+(?:number\s+)?(\d{1,10})', caseSensitive: false);
  static final _sameSeed = RegExp(r'[,;]?\s*(?:and\s+)?(?:with|using|use)?\s*the\s+same\s+seed(?:\s+again| as before| as last time)?', caseSensitive: false);

  /// The settings said in [said] and the prompt without them.
  static PictureAsk read(String said) {
    var p = said;
    int? w, h, steps, seed;
    if (_size.firstMatch(p) case final m?) {
      w = int.parse(m[1]!);
      h = int.parse(m[2]!);
      p = p.replaceRange(m.start, m.end, '');
    } else if (_shape.firstMatch(p) case final m?) {
      (w, h) = shapes[m[1]!.toLowerCase()]!;
      p = p.replaceRange(m.start, m.end, '');
    }
    if (_steps.firstMatch(p) case final m?) {
      steps = int.parse(m[1]!).clamp(1, 12);
      p = p.replaceRange(m.start, m.end, '');
    } else if (_detail.firstMatch(p) case final m?) {
      steps = 8;
      p = p.replaceRange(m.start, m.end, '');
    }
    if (_seed.firstMatch(p) case final m?) {
      final n = int.tryParse(m[1]!);
      if (n != null && n <= 0x7fffffff) seed = n;
      p = p.replaceRange(m.start, m.end, '');
    } else if (_sameSeed.firstMatch(p) case final m?) {
      seed = lastSeed;
      p = p.replaceRange(m.start, m.end, '');
    }
    p = p.replaceAll(RegExp(r'\s+'), ' ').replaceAll(RegExp(r'^[\s,;]+|[\s,;]+$'), '').replaceAll(RegExp(r'\s+(?:and|with)$', caseSensitive: false), '');
    return PictureAsk(p.isEmpty ? said.trim() : p, width: w, height: h, steps: steps, seed: seed);
  }

  /// A shape word said before "picture of" ("make a wide picture of a castle"), kept with the
  /// description so [read] finds it: "a castle in wide format".
  static String withShape(String description, String before) {
    final m = RegExp('\\b($_shapeWords)\\b', caseSensitive: false).firstMatch(before);
    return m == null ? description : '$description in ${m[1]!.toLowerCase()} format';
  }

  /// Said once when the small model stood in for FLUX (LocalImage.standIn), with a space before; '' otherwise.
  static String note(Object? result) =>
      switch (result is Map ? result['note'] : null) { final String n when n.isNotEmpty => ' $n', _ => '' };

  /// Remembers the seed of a finished picture, and words what was made when the owner asked for
  /// settings (null otherwise, so ordinary answers stay as they were).
  static String? made(Object? result, PictureAsk ask) {
    final how = '${_made(result, ask) ?? ''}${note(result)}'.trim();
    return how.isEmpty ? null : how;
  }

  static String? _made(Object? result, PictureAsk ask) {
    if (result is! Map) return null;
    final seed = result['seed'];
    if (seed is int) lastSeed = seed;
    if (!ask.custom) return switch (result['by']) { final String by => 'Made by $by.', _ => null };
    final model = result['model']?.toString() ?? '';
    final w = result['width'], h = result['height'], steps = result['steps'];
    if (model.isEmpty || w is! int || h is! int) return null;
    if (result['by'] case final String by) return 'Made by $by with $model at $w by $h.';
    final sized = ask.width != null && (w != (ask.width! / 16).round() * 16 || h != (ask.height! / 16).round() * 16);
    final why = model == 'SDXS' && (ask.width != null || ask.steps != null)
        ? ' The small picture model makes one square size; choose FLUX in Model selection for other sizes.'
        : sized
            ? ' That is the nearest size the FLUX engine takes.'
            : '';
    return 'Made with $model at $w by $h, ${steps is int ? '$steps step${steps == 1 ? '' : 's'}, ' : ''}seed $seed.$why';
  }
}
