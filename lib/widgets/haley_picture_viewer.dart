import '../theme/app_theme.dart';
import 'dart:math' as math;
import 'dart:ui' show ImageFilter, instantiateImageCodec;

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:photo_view/photo_view.dart';
import 'package:photo_view/photo_view_gallery.dart';
import 'package:share_plus/share_plus.dart';
import '../theme/haley_look.dart';

/// Picture actions shared by every place Haley shows a picture: open full screen, save a copy
/// in the owner's Haley folder, share through Android, and details.
class HaleyPictureActions {
  static const _images = MethodChannel('com.local.haley/generated_images');

  static bool _isPng(Uint8List b) => b.length > 4 && b[0] == 0x89 && b[1] == 0x50;

  static Future<void> save(BuildContext context, Uint8List bytes) async {
    final messenger = ScaffoldMessenger.maybeOf(context);
    String? where;
    try {
      where = await _images.invokeMethod<String>('saveToPictures', bytes);
    } on PlatformException {
      where = null;
    } on MissingPluginException {
      where = null;
    }
    messenger?.showSnackBar(SnackBar(
      content: Text(where == null ? 'The picture could not be saved.' : 'Saved to $where'),
    ));
  }

  static Future<void> share(BuildContext context, Uint8List bytes) async {
    final messenger = ScaffoldMessenger.maybeOf(context);
    final png = _isPng(bytes);
    try {
      await SharePlus.instance.share(ShareParams(files: [
        XFile.fromData(bytes,
            mimeType: png ? 'image/png' : 'image/jpeg', name: png ? 'haley-picture.png' : 'haley-picture.jpg'),
      ]));
    } on Exception {
      messenger?.showSnackBar(const SnackBar(content: Text('Android could not open sharing.')));
    }
  }

  /// [made]: only a caller that knows Haley generated the picture passes true. Shared,
  /// opened, edited or mixed pictures leave it false, so Details never claims a false origin.
  static Future<void> details(BuildContext context, Uint8List bytes, {bool made = false, String? title}) async {
    final codec = await instantiateImageCodec(bytes);
    final frame = await codec.getNextFrame();
    final w = frame.image.width, h = frame.image.height;
    frame.image.dispose();
    if (!context.mounted) return;
    final kb = (bytes.length / 1024).toStringAsFixed(0);
    await showDialog<void>(
      context: context,
      builder: (c) => AlertDialog(
        title: const Text('Picture details'),
        // Its whole name first (owner, Dec 30: picture information cut off), and it scrolls.
        content: SingleChildScrollView(child: Text(facts(title, w, h, png: _isPng(bytes), kb: kb, made: made))),
        actions: [TextButton(onPressed: () => Navigator.pop(c), child: const Text('Close'))],
      ),
    );
  }

  /// What Details says: the picture's whole name, its size and kind, and Haley as its maker only
  /// when she made it.
  static String facts(String? title, int w, int h, {required bool png, required String kb, required bool made}) =>
      '${title == null || title.trim().isEmpty ? '' : '${title.trim()}\n'}$w × $h pixels\n${png ? 'PNG' : 'JPEG'}, $kb KB'
      '${made ? '\n$madeLine' : ''}';

  /// True of every picture in her library: made here, or by a connected service she asked, or
  /// her edit of a picture; "on this phone" is not (owner, Dec 30).
  static const madeLine = 'Made by Haley. Also kept in Generated images.';

  /// The card table's own actions for a picture (bring to front, send to back, duplicate,
  /// reset size, edit, make another, take off the table), set by the table. Each puts the
  /// picture on the table first when it is not there yet. Null when there is no table.
  static List<HaleyPictureMenuItem> Function(BuildContext context, Uint8List bytes)? tableItems;

  /// The one picture menu, the same wherever it opens: hold on a picture, hold on a card, or
  /// More in the full-screen viewer (owner, Dec 7: one standard menu with the most choices).
  /// [fullScreen]: the first entry is "Show as a card" instead of "Open full screen".
  static Future<void> menu(BuildContext context, List<Uint8List> images, int index,
      {bool showOpen = true, bool fullScreen = false, String? title, bool made = false}) async {
    final bytes = images[index];
    final table = tableItems?.call(context, bytes) ?? const <HaleyPictureMenuItem>[];
    final items = <HaleyPictureMenuItem>[
      if (fullScreen && toCardHere != null)
        HaleyPictureMenuItem(Icons.picture_in_picture_alt_rounded, 'Show as a card', toCardHere!)
      else if (showOpen && !fullScreen)
        HaleyPictureMenuItem(Icons.open_in_full, 'Open full screen', () async => HaleyPictureViewer.open(context, images, index, made: made,
            titles: title == null ? null : [for (var i = 0; i < images.length; i++) i == index ? title : null])),
      ...table,
      HaleyPictureMenuItem(Icons.download_rounded, 'Save to device', () async => save(context, bytes), sub: 'In your Haley folder'),
      HaleyPictureMenuItem(Icons.share_rounded, 'Share', () async => share(context, bytes)),
      HaleyPictureMenuItem(Icons.info_outline, 'Details', () async => details(context, bytes, made: made, title: title)),
      ...tableTail?.call(context, bytes) ?? const <HaleyPictureMenuItem>[],
    ];
    await cardMenu(context, items, title: title);
  }

  /// Shared card-menu presentation. A file can pass its exact safe actions without
  /// fabricating picture bytes or accidentally offering image save/share.
  static Future<void> cardMenu(BuildContext context, List<HaleyPictureMenuItem> items, {String? title}) async {
    await showModalBottomSheet<void>(
      context: context,
      showDragHandle: true,
      isScrollControlled: true,
      builder: (sheet) => SafeArea(
        child: SingleChildScrollView(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              if (title != null)
                Padding(padding: const EdgeInsets.only(bottom: 4), child: Text(title, style: Theme.of(sheet).textTheme.titleSmall)),
              for (final it in items)
                ListTile(
                  dense: true,
                  leading: Icon(it.icon),
                  title: Text(it.label),
                  subtitle: it.sub == null ? null : Text(it.sub!),
                  onTap: () {
                    Navigator.pop(sheet);
                    it.run();
                  },
                ),
              ?allCards?.call(sheet),
            ],
          ),
        ),
      ),
    );
  }

  /// The All cards section (Close all, Dock all, Organize >), shown under every card's own
  /// entries while cards are on the table; set by the table. [sheet] is the open menu.
  static Widget? Function(BuildContext sheet)? allCards;

  /// The table's closing entry ("Take off the table"), kept last in the menu.
  static List<HaleyPictureMenuItem> Function(BuildContext context, Uint8List bytes)? tableTail;

  /// Set by the full-screen viewer while it is open: leaves full screen for the card.
  static Future<void> Function()? toCardHere;
}

/// One entry of the picture menu.
class HaleyPictureMenuItem {
  final IconData icon;
  final String label;
  final String? sub;
  final Future<void> Function() run;
  const HaleyPictureMenuItem(this.icon, this.label, this.run, {this.sub});
}

/// A picture thumbnail: tap opens the full-screen viewer, hold opens the menu.
class HaleyPicture extends StatelessWidget {
  final List<Uint8List> images;
  final int index;
  final double? width;

  /// Haley generated these pictures (see [HaleyPictureActions.details]).
  final bool made;
  const HaleyPicture({super.key, required this.images, this.index = 0, this.width, this.made = false});

  @override
  Widget build(BuildContext context) {
    return Semantics(
      button: true,
      label: 'Picture. Tap to open, hold for options.',
      child: GestureDetector(
        onTap: () {
          final box = context.findRenderObject();
          HaleyPictureViewer.open(context, images, index, source: box is RenderBox && box.hasSize
              ? box.localToGlobal(Offset.zero) & box.size : null, made: made);
        },
        onLongPress: () => HaleyPictureActions.menu(context, images, index, made: made),
        child: ClipRRect(
          borderRadius: BorderRadius.circular(HaleyDesign.radius),
          child: Image.memory(images[index], width: width, fit: BoxFit.contain, gaplessPlayback: true),
        ),
      ),
    );
  }
}

/// What the owner can ask of an open full-screen picture: every button it has, and moving to a
/// picture by number.
enum ViewerAct { close, card, zoomIn, zoomOut, left, right, flip, reset, next, previous, page, save, share, details, menu }

const _viewerNumbers = {
  'one': 1, 'first': 1, '1st': 1, 'two': 2, 'second': 2, '2nd': 2, 'three': 3, 'third': 3, '3rd': 3, 'four': 4, 'fourth': 4, '4th': 4,
  'five': 5, 'fifth': 5, '5th': 5, 'six': 6, 'sixth': 6, '6th': 6, 'last': -1,
};

/// The viewer command in [words], or null. The whole request has to be about the picture on screen
/// ("send it", "exit full screen"), so "send a text to Mom" or "close Spotify" goes on to the rest
/// of Haley while a picture is open.
({ViewerAct act, int? number})? viewerAsk(String words) {
  var t = words.toLowerCase().replaceAll('’', "'").replaceAll(RegExp(r'[.!?,]+'), ' ').replaceAll(RegExp(r'full ?-?screen(?:ed)?'), 'fullscreen').replaceAll(RegExp(r'\s+'), ' ').trim();
  t = t
      .replaceFirst(RegExp(r"^(?:(?:hey |okay |ok )?haley |okay |ok |now |and |then |please |just |can you |could you |would you |will you |i want to |i'd like to |let's |go ahead and )+"), '')
      .replaceFirst(RegExp(r'(?: (?:please|now|for me|again|a (?:little|bit)(?: (?:bit|more))?|some more|more|haley|thanks|thank you))+$'), '')
      .trim();
  ({ViewerAct act, int? number}) did(ViewerAct a, [int? n]) => (act: a, number: n);
  bool all(String p) => RegExp('^(?:$p)\$').hasMatch(t);
  const num = r'(?:number )?(?:\d|one|two|three|four|five|six)';
  const ord = r'(?:first|second|third|fourth|fifth|sixth|last|1st|2nd|3rd|4th|5th|6th)';
  const pic = r'(?:picture|photo|image|pic|drawing|cartoon)';
  // The picture on screen, however it is named.
  const it = '(?:it|this|that|(?:the |this |that |my )?(?:$pic|one)(?: $num)?|the $ord (?:$pic|one))';
  // The view itself.
  const view = '(?:(?:the |this |that )?(?:fullscreen(?: (?:$pic|view|mode|editor|viewer))?|(?:$pic )?(?:editor|viewer|view|preview)|big $pic)(?: (?:mode|view|editor|viewer))?)';

  if (all('(?:(?:close|exit|leave|quit|end|stop|dismiss|hide|get out of|go out of|come out of|back out of|get rid of|turn off|cancel|shut)(?: out(?: of)?)? (?:$view|$it|fullscreen $it)(?: (?:fullscreen|editor|viewer|view))?'
      '|close|exit|quit|dismiss|done|i\'m done|im done|get out|back out|go back|back|un ?fullscreen|close out'
      '|(?:go |take me |get )?back to (?:the |my )?(?:cards?|pictures|table|home|home screen|desktop)|(?:make|turn) it (?:normal|not fullscreen)|(?:take|get) $it (?:out of|off) fullscreen)')) {
    return did(ViewerAct.close);
  }
  if (all('(?:(?:show|make|turn|put|open|view|keep)(?: $it)?(?: back)? (?:as|into|to|in|on)? ?(?:a |the )?(?:card|card view|small card)|card view|pop ?-?(?:up|out)|minimi[sz]e(?: $it)?|(?:make|turn) $it (?:into )?a card)')) {
    return did(ViewerAct.card);
  }
  if (all('(?:zoom|get|move|go|come)(?: $it)?(?: way)? (?:in|closer)(?: (?:on|to) $it)?|zoom(?: $it)?|(?:make|get) $it (?:bigger|larger)|enlarge(?: $it)?|bigger|larger|closer')) return did(ViewerAct.zoomIn);
  if (all('(?:zoom|get|move|go)(?: $it)?(?: way)? (?:out|back|further away|farther away)(?: (?:on|from) $it)?|make $it smaller|shrink(?: $it)?|smaller')) return did(ViewerAct.zoomOut);
  if (all('(?:turn|flip|rotate)(?: $it)? (?:upside down|around|over|180(?: degrees)?)')) return did(ViewerAct.flip);
  if (all('(?:rotate|turn|spin|tilt)(?: $it)? (?:to the )?(?:left|counter ?-?clockwise|anti ?-?clockwise)(?: $it)?')) return did(ViewerAct.left);
  if (all('(?:rotate|spin)(?: $it)?|(?:rotate|turn|spin|tilt)(?: $it)? (?:to the )?(?:right|clockwise|sideways|90 degrees)|turn it')) return did(ViewerAct.right);
  if (all('(?:reset|fit|straighten)(?: $it)?(?: (?:to (?:the )?screen|the zoom|zoom|size|on (?:the )?screen))?|(?:show (?:me )?)?the whole (?:thing|$pic)|(?:normal|original|actual) size|(?:back to|make it) (?:normal|original)(?: size)?|reset (?:the )?(?:zoom|rotation|view|size)')) return did(ViewerAct.reset);
  if (all('(?:(?:show|go to|see|view)(?: me)? )?(?:the )?next(?: (?:one|$pic))?|(?:go |swipe |move )?forward|swipe (?:left|over)')) return did(ViewerAct.next);
  if (all('(?:(?:show|go to|go back to|see|view)(?: me)? )?(?:the )?(?:previous|prior|one before)(?: (?:one|$pic))?|(?:go|swipe|move) back (?:one|a $pic)|(?:go )?back one|swipe right|the one before')) return did(ViewerAct.previous);
  final page = RegExp('^(?:(?:show|go to|open|see|view|switch to|fullscreen|bring up|jump to)(?: me)?(?: back to)? )?(?:(?:the )?($ord) (?:$pic|one)|(?:the )?$pic (?:number )?(\\d|one|two|three|four|five|six)|number (\\d|one|two|three|four|five|six))(?: (?:in )?fullscreen)?\$').firstMatch(t);
  if (page != null) {
    final w = page.group(1) ?? page.group(2) ?? page.group(3)!;
    return did(ViewerAct.page, int.tryParse(w) ?? _viewerNumbers[w]);
  }
  if (all('(?:save|download|keep)(?: (?:a copy(?: of)?|$it))*(?: (?:to|in|on) (?:my |the )?(?:phone|device|gallery|photos|pictures|library)(?: folder)?)?')) return did(ViewerAct.save);
  if (all('(?:share|send)(?: $it)?(?: (?:to someone|with someone))?|share')) return did(ViewerAct.share);
  if (all('(?:show(?: me)? )?(?:the |its )?(?:$pic )?(?:details|info|information|properties)(?: (?:of|for|about|on) $it)?|how big is $it|what size is $it')) return did(ViewerAct.details);
  if (all('(?:(?:show|open)(?: me)? )?(?:the |its )?(?:$pic )?(?:menu|options|choices|more options|more)(?: (?:of|for) $it)?|what can i do with $it')) return did(ViewerAct.menu);
  return null;
}

/// Full-screen viewer in Haley's own look (photo_view underneath): pinch or double-tap to
/// zoom, drag to pan, two-finger rotate, swipe between pictures, hold for the menu, and a
/// glass action bar. While open, Haley's voice commands drive it through [handleVoice].
class HaleyPictureViewer extends StatefulWidget {
  final List<Uint8List> images;
  final int initialIndex;

  /// Haley generated these pictures (see [HaleyPictureActions.details]).
  final bool made;

  /// Each picture's name, shown whole at the top when it is open; null or shorter: none.
  final List<String?>? titles;
  const HaleyPictureViewer({super.key, required this.images, this.initialIndex = 0, this.made = false, this.titles});

  static _HaleyPictureViewerState? _active;

  /// True while a full-screen picture is open; floating picture cards step aside for it.
  static final ValueNotifier<bool> showing = ValueNotifier(false);

  /// Puts a picture on the card table; set by the table. Null when there is no table.
  static void Function(Uint8List bytes)? toCard;

  /// True while a picture is open full screen.
  static bool get isOpen => _active != null;

  /// The picture on screen now, for Haley's picture tools (crop, rotate, QR).
  static Uint8List? get currentImage {
    final a = _active;
    return a == null ? null : a.widget.images[a._index];
  }

  static Future<void> open(BuildContext context, List<Uint8List> images, int index, {Rect? source, bool made = false, List<String?>? titles}) {
    if (index < 0 || index >= images.length || images[index].isEmpty) {
      ScaffoldMessenger.maybeOf(context)?.showSnackBar(
        const SnackBar(content: Text('Picture unavailable. Try opening it from your library.')),
      );
      return Future<void>.value();
    }
    final reduced = MediaQuery.disableAnimationsOf(context);
    return Navigator.of(context).push<void>(PageRouteBuilder<void>(
      opaque: false,
      barrierColor: Colors.black,
      transitionDuration: reduced ? Duration.zero : const Duration(milliseconds: 220),
      reverseTransitionDuration: reduced ? Duration.zero : const Duration(milliseconds: 180),
      pageBuilder: (_, _, _) => HaleyDark(child: HaleyPictureViewer(images: images, initialIndex: index, made: made, titles: titles)),
      transitionsBuilder: (route, animation, _, child) {
        if (reduced) return child;
        final size = MediaQuery.sizeOf(route);
        final target = Offset.zero & size;
        final origin = source?.intersect(target);
        final start = origin == null || !origin.isFinite || origin.isEmpty
            ? Rect.fromCenter(center: target.center, width: size.width * .92, height: size.height * .92)
            : origin;
        final t = Curves.easeOutCubic.transform(animation.value);
        final frame = Rect.lerp(start, target, t)!;
        final scale = frame.shortestSide == 0 ? 1.0 :
            (frame.width / size.width).clamp(frame.height / size.height, 1.0);
        return ClipPath(
          clipper: _PictureFrame(frame, 16 * (1 - t)),
          child: Transform.translate(
            offset: frame.center - target.center,
            child: Transform.scale(scale: scale, child: FadeTransition(opacity: animation, child: child)),
          ),
        );
      },
    ));
  }

  /// Voice control for the open picture. Returns the reply Haley should say, or null when the
  /// words are not a picture command (or no picture is open).
  static String? handleVoice(String words) => handleAll(words);

  /// One control or several ("rotate it and zoom in"), each done in turn; null, with nothing done,
  /// when any part is about something else.
  static String? handleAll(String words) {
    final parts = words.split(RegExp(r'\s*(?:,| and then | then | and )\s*(?=\w)', caseSensitive: false)).where((p) => p.trim().isNotEmpty).toList();
    if (_active == null) return null;
    if (parts.length < 2 || viewerAsk(words) != null) return _active!._voice(words);
    if (parts.any((p) => viewerAsk(p) == null)) return null;
    final said = [for (final p in parts) ?_active?._voice(p)];
    return said.isEmpty ? null : said.join(' ');
  }

  @override
  State<HaleyPictureViewer> createState() => _HaleyPictureViewerState();
}

class _HaleyPictureViewerState extends State<HaleyPictureViewer> {
  late final PageController _pages = PageController(initialPage: widget.initialIndex);
  late int _index = widget.initialIndex;
  final _controllers = <int, PhotoViewController>{};
  final _scaleStates = <int, PhotoViewScaleStateController>{};

  PhotoViewController _controller(int i) => _controllers.putIfAbsent(i, PhotoViewController.new);
  PhotoViewScaleStateController _scaleState(int i) =>
      _scaleStates.putIfAbsent(i, PhotoViewScaleStateController.new);

  @override
  void initState() {
    super.initState();
    HaleyPictureViewer._active = this;
    WidgetsBinding.instance.addPostFrameCallback((_) => HaleyPictureViewer.showing.value = HaleyPictureViewer._active != null);
  }

  @override
  void dispose() {
    if (identical(HaleyPictureViewer._active, this)) {
      HaleyPictureViewer._active = null;
      WidgetsBinding.instance.addPostFrameCallback((_) => HaleyPictureViewer.showing.value = HaleyPictureViewer._active != null);
    }
    _pages.dispose();
    for (final c in _controllers.values) {
      c.dispose();
    }
    for (final c in _scaleStates.values) {
      c.dispose();
    }
    super.dispose();
  }

  void _zoom(double factor) {
    final c = _controller(_index);
    final now = c.scale ?? 1;
    c.scale = (now * factor).clamp(0.2, 12.0);
  }

  void _rotate(double turns) {
    final c = _controller(_index);
    c.rotation = c.rotation + turns * 2 * math.pi;
  }

  void _reset() {
    _controller(_index).rotation = 0;
    _scaleState(_index).reset();
  }

  /// The open picture's whole name, or null.
  String? get _title {
    final all = widget.titles;
    final t = all != null && _index < all.length ? all[_index]?.trim() : null;
    return t == null || t.isEmpty ? null : t;
  }

  void _go(int delta) {
    final target = (_index + delta).clamp(0, widget.images.length - 1);
    if (target != _index) {
      _pages.animateToPage(target, duration: const Duration(milliseconds: 250), curve: Curves.easeOut);
    }
  }

  Future<void> _menu() async {
    HaleyPictureActions.toCardHere = HaleyPictureViewer.toCard == null ? null : () async { _asCard(); };
    try {
      await HaleyPictureActions.menu(context, widget.images, _index, fullScreen: true, made: widget.made, title: _title);
    } finally {
      HaleyPictureActions.toCardHere = null;
    }
  }

  /// Leaves full screen and shows this picture as a card instead.
  bool _asCard() {
    final put = HaleyPictureViewer.toCard;
    if (put == null) return false;
    final bytes = widget.images[_index];
    Navigator.of(context).maybePop();
    put(bytes);
    return true;
  }

  /// Leaves full screen, with any menu or details open over it; the cards stay as they were.
  void _close() {
    final route = ModalRoute.of(context);
    final nav = Navigator.of(context);
    if (route == null) return;
    nav.popUntil((r) => r == route || r.isFirst);
    nav.pop();
  }

  String? _voice(String words) {
    final ask = viewerAsk(words);
    if (ask == null) return null;
    final bytes = widget.images[_index];
    switch (ask.act) {
      case ViewerAct.close:
        _close();
        return 'Closed full screen.';
      case ViewerAct.card:
        if (HaleyPictureViewer.toCard == null) return 'I cannot show it as a card here.';
        _asCard();
        return 'Showing it as a card.';
      case ViewerAct.zoomIn:
        _zoom(1.5);
        return 'Zooming in.';
      case ViewerAct.zoomOut:
        _zoom(1 / 1.5);
        return 'Zooming out.';
      case ViewerAct.left:
        _rotate(-0.25);
        return 'Rotated left.';
      case ViewerAct.right:
        _rotate(0.25);
        return 'Rotated.';
      case ViewerAct.flip:
        _rotate(0.5);
        return 'Turned upside down.';
      case ViewerAct.reset:
        _reset();
        return 'Showing the whole picture.';
      case ViewerAct.next:
        if (_index >= widget.images.length - 1) return 'This is the last picture.';
        _go(1);
        return 'Next picture.';
      case ViewerAct.previous:
        if (_index == 0) return 'This is the first picture.';
        _go(-1);
        return 'Previous picture.';
      case ViewerAct.page:
        final n = ask.number == -1 ? widget.images.length : ask.number!;
        if (n < 1 || n > widget.images.length) {
          return widget.images.length == 1 ? 'There is only one picture open.' : 'There are ${widget.images.length} pictures open.';
        }
        _go(n - 1 - _index);
        return 'Picture $n.';
      case ViewerAct.save:
        HaleyPictureActions.save(context, bytes);
        return 'Saving it to your Pictures folder.';
      case ViewerAct.share:
        HaleyPictureActions.share(context, bytes);
        return 'Opening sharing.';
      case ViewerAct.details:
        HaleyPictureActions.details(context, bytes, made: widget.made, title: _title);
        return 'Here are its details.';
      case ViewerAct.menu:
        _menu();
        return 'Here are the choices.';
    }
  }

  Widget _glass({required Widget child, EdgeInsets padding = const EdgeInsets.all(6)}) {
    return ClipRRect(
      borderRadius: BorderRadius.circular(HaleyDesign.radius),
      child: BackdropFilter(
        filter: ImageFilter.blur(sigmaX: 14, sigmaY: 14),
        child: Container(
          padding: padding,
          decoration: BoxDecoration(
            color: Colors.white.withValues(alpha: 0.08),
            borderRadius: BorderRadius.circular(HaleyDesign.radius),
            border: Border.all(color: Colors.white.withValues(alpha: 0.15)),
          ),
          child: child,
        ),
      ),
    );
  }

  Widget _action(IconData icon, String label, VoidCallback onTap) {
    return Tooltip(
      message: label,
      child: InkResponse(
        onTap: onTap,
        radius: 26,
        child: Padding(
          padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 6),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              Icon(icon, color: Colors.white, size: 22, semanticLabel: label),
              const SizedBox(height: 2),
              Text(label, style: const TextStyle(color: Colors.white70, fontSize: HaleyDesign.small)),
            ],
          ),
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final primary = Theme.of(context).colorScheme.primary;
    final many = widget.images.length > 1;
    return Scaffold(
      backgroundColor: Colors.black,
      body: Stack(
        children: [
          GestureDetector(
            onLongPress: _menu,
            child: PhotoViewGallery.builder(
              pageController: _pages,
              itemCount: widget.images.length,
              gaplessPlayback: true,
              enableRotation: true,
              backgroundDecoration: const BoxDecoration(color: Colors.black),
              onPageChanged: (i) => setState(() => _index = i),
              loadingBuilder: (_, _) => Center(child: CircularProgressIndicator(color: primary)),
              builder: (context, i) => PhotoViewGalleryPageOptions(
                imageProvider: MemoryImage(widget.images[i]),
                controller: _controller(i),
                scaleStateController: _scaleState(i),
                minScale: PhotoViewComputedScale.contained,
                maxScale: PhotoViewComputedScale.contained * 8,
                initialScale: PhotoViewComputedScale.contained,
                semanticLabel: widget.made ? 'Picture Haley made' : 'Picture ${i + 1} of ${widget.images.length}',
              ),
            ),
          ),
          SafeArea(
            child: Padding(
              padding: const EdgeInsets.fromLTRB(12, 8, 12, 0),
              child: Row(
                children: [
                  _glass(
                    child: IconButton(
                      tooltip: 'Close',
                      color: Colors.white,
                      icon: const Icon(Icons.close_rounded),
                      onPressed: _close,
                    ),
                  ),
                  if (_title case final name?)
                    Expanded(
                      child: Padding(
                        padding: const EdgeInsets.symmetric(horizontal: 8),
                        child: _glass(
                          padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
                          // A very long name scrolls in its own space and never covers the picture.
                          child: ConstrainedBox(
                            constraints: BoxConstraints(maxHeight: MediaQuery.sizeOf(context).height * .25),
                            child: SingleChildScrollView(
                              child: Text(name, key: const ValueKey('viewer-title'), softWrap: true,
                                  style: const TextStyle(color: Colors.white, fontWeight: FontWeight.w600)),
                            ),
                          ),
                        ),
                      ),
                    )
                  else
                    const Spacer(),
                  if (HaleyPictureViewer.toCard != null)
                    _glass(
                      child: IconButton(
                        tooltip: 'Show as a card',
                        color: Colors.white,
                        icon: const Icon(Icons.picture_in_picture_alt_rounded),
                        onPressed: _asCard,
                      ),
                    ),
                  if (many) const SizedBox(width: 8),
                  if (many)
                    _glass(
                      padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 8),
                      child: Text('${_index + 1} of ${widget.images.length}',
                          style: const TextStyle(color: Colors.white, fontWeight: FontWeight.w600)),
                    ),
                ],
              ),
            ),
          ),
          Align(
            alignment: Alignment.bottomCenter,
            child: SafeArea(
              child: Padding(
                padding: const EdgeInsets.fromLTRB(8, 0, 8, 14),
                child: _glass(
                  // Every option stays whole on a narrow phone or with large text: they go on to a
                  // second row instead of running off the screen (owner, Dec 30).
                  child: Wrap(
                    key: const ValueKey('viewer-actions'),
                    alignment: WrapAlignment.center,
                    children: [
                      _action(Icons.zoom_in_rounded, 'Zoom in', () => _zoom(1.5)),
                      _action(Icons.zoom_out_rounded, 'Zoom out', () => _zoom(1 / 1.5)),
                      _action(Icons.rotate_right_rounded, 'Rotate', () => _rotate(0.25)),
                      _action(Icons.download_rounded, 'Save',
                          () => HaleyPictureActions.save(context, widget.images[_index])),
                      _action(Icons.share_rounded, 'Share',
                          () => HaleyPictureActions.share(context, widget.images[_index])),
                      _action(Icons.more_horiz_rounded, 'More',
                          _menu),
                    ],
                  ),
                ),
              ),
            ),
          ),
        ],
      ),
    );
  }
}

class _PictureFrame extends CustomClipper<Path> {
  const _PictureFrame(this.frame, this.radius);
  final Rect frame;
  final double radius;
  @override
  Path getClip(Size size) => Path()..addRRect(RRect.fromRectAndRadius(frame, Radius.circular(radius)));
  @override
  bool shouldReclip(_PictureFrame old) => old.frame != frame || old.radius != radius;
}
