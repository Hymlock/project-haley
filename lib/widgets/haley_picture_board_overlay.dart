import '../theme/app_theme.dart';
import 'dart:async';

import 'package:flutter/foundation.dart' show listEquals;
import 'package:flutter/gestures.dart' show DragStartBehavior;
import 'package:flutter/material.dart';
import 'package:flutter/services.dart' show HapticFeedback;
import 'dart:typed_data';

import '../app.dart';
import '../screens/haley_files_screen.dart';
import '../services/haley_picture_board.dart';
import '../services/haley_pictures.dart';
import 'haley_card_host.dart' show HaleyCardHost, HaleyTouchArea;
import 'haley_picture_viewer.dart';

/// Haley's picture work table over whatever is on screen: cards to drag, pinch to size,
/// twist to turn, tap to open full screen (photo_view), hold for options. Voice drives the
/// same table ("line them up", "enlarge the second one", "send it to the back").
///
/// Docking (owner, Dec 7): let a card go against a screen edge and it docks there, folded to
/// its title; let one go on a dock and it joins it; drag a dock by its grip and it moves as
/// one; tap a docked card's title to open or fold it; drag a docked card clear to take it off.
/// The docks are in the board, so the same widget shows them over other apps (HaleyCardHost).
/// How many lines a card's title takes before "…": two, never one (owner, Dec 18 and Dec 30:
/// picture information cut off). Opened, its whole name shows.
const haleyCardTitleLines = 2;

class HaleyPictureBoardOverlay extends StatefulWidget {
  const HaleyPictureBoardOverlay({super.key, required this.board, this.attach = true});
  final HaleyPictureBoard board;

  /// Inside Haley: new pictures from her screen join the table. Over other apps the
  /// background engine has no screen, and the wake panel hands it pictures itself.
  final bool attach;

  @override
  State<HaleyPictureBoardOverlay> createState() => _HaleyPictureBoardOverlayState();
}

class _HaleyPictureBoardOverlayState extends State<HaleyPictureBoardOverlay> with SingleTickerProviderStateMixin {
  double _startScale = 1;
  double _startTurn = 0;
  Offset _startPos = Offset.zero;

  // Docking: where things are drawn, so a drop can tell what it landed on.
  final _stackKey = GlobalKey();
  final _looseKeys = <int, GlobalKey>{};
  final _dockedKeys = <int, GlobalKey>{};
  final _groupKeys = <int, GlobalKey>{};

  // A docked card (or a whole dock, by its grip) follows the finger here; the board
  // changes when it is let go.
  double _openMax = double.infinity;
  int? _dragCard;
  int? _dragGroup;
  Offset _drag = Offset.zero;

  // Reordering a dock (owner, Dec 8: "It's got to be good"). The dragged title is lifted and
  // drawn above everything; the others slide apart to open a gap where it will land; each
  // new place gives a haptic tick; let go, it glides into the gap. The rules (where it lands,
  // who steps aside) are HaleyPictureBoard.dockSlot and dockShifts.
  CardDock? _reDock;
  // The loose card under the finger: drawn above the docks while it moves.
  int? _movingLoose;
  // Docking on purpose (owner, Dec 10): the edge the moving card is against, and whether it has
  // been held still there for a second (owner, Dec 12: half a second was too quick). Only then does the edge glow and letting go docks it. A press
  // and hold that never moved the card is the menu, and never reaches this.
  DockEdge? _holdEdge;
  String? _holdZone;
  bool _holdArmed = false;
  Timer? _holdTimer;
  Offset _holdAt = Offset.zero;
  static const _holdTime = Duration(seconds: 1);
  static const _holdSlop = 10.0;

  /// The place under the finger is what counts for a big card: one nearly as wide as the screen is
  /// always close to an edge, wherever it is moved (owner, Dec 12).
  static bool _fingerNear(DockEdge e, Offset f) => switch (e) {
        DockEdge.left => f.dx <= 0.15,
        DockEdge.right => f.dx >= 0.85,
        DockEdge.top => f.dy <= 0.12,
        DockEdge.bottom => f.dy >= 0.88,
      };

  void _trackHold(PictureCard c, Offset global) {
    DockEdge? edge;
    String? zone;
    if (board.autoDock && (c.pos - _startPos).distance >= 0.01) {
      final drawn = _fraction(_key(_looseKeys, c.id));
      if (drawn != null) {
        final at = board.screenOf(c);
        final rect = Rect.fromLTWH(at.left, at.top, drawn.width, drawn.height);
        // On a dock that is already there, or against an edge.
        final finger = _fingerAt(global);
        for (final g in _groupRects().entries) {
          final near = rect.width < 0.5 && rect.height < 0.5 || finger != null && g.value.inflate(0.05).contains(finger);
          if (near && HaleyPictureBoard.over(rect, g.value)) zone = 'dock-${g.key}';
        }
        if (zone == null) {
          edge = HaleyPictureBoard.edgeAt(rect);
          final across = edge == DockEdge.left || edge == DockEdge.right ? rect.width : rect.height;
          if (edge != null && across >= 0.5 && (finger == null || !_fingerNear(edge, finger))) edge = null;
          zone = edge?.name;
        }
      }
    }
    // Still moving: the second starts again, so only holding still docks.
    if (zone == _holdZone && (zone == null || (global - _holdAt).distance <= _holdSlop)) return;
    _holdAt = global;
    _holdTimer?.cancel();
    setState(() {
      _holdEdge = edge;
      _holdZone = zone;
      _holdArmed = false;
    });
    if (zone == null) return;
    _holdTimer = Timer(_holdTime, () {
      if (!mounted || _holdZone != zone) return;
      HapticFeedback.selectionClick();
      setState(() => _holdArmed = true);
    });
  }

  /// Where the finger is, in fractions of the card layer.
  Offset? _fingerAt(Offset global) {
    final layer = _stackKey.currentContext?.findRenderObject();
    if (layer is! RenderBox || !layer.hasSize || layer.size.isEmpty) return null;
    final at = layer.globalToLocal(global);
    return Offset(at.dx / layer.size.width, at.dy / layer.size.height);
  }

  /// The edge a fling is aimed at, or null when it was not a fling.
  DockEdge? _flungAt(Velocity v) {
    final p = v.pixelsPerSecond;
    if (!board.autoDock || p.distance < 1800) return null;
    return p.dx.abs() >= p.dy.abs() ? (p.dx < 0 ? DockEdge.left : DockEdge.right) : (p.dy < 0 ? DockEdge.top : DockEdge.bottom);
  }

  Widget _dockGlow(DockEdge e) {
    final side = e == DockEdge.left || e == DockEdge.right;
    final glow = IgnorePointer(
      child: Container(
        key: ValueKey('dock-glow-${e.name}'),
        width: side ? 14 : null,
        height: side ? null : 14,
        decoration: BoxDecoration(
          color: Theme.of(context).colorScheme.primary.withValues(alpha: 0.55),
          boxShadow: [BoxShadow(color: Theme.of(context).colorScheme.primary.withValues(alpha: 0.8), blurRadius: 24, spreadRadius: 6)],
        ),
      ),
    );
    return switch (e) {
      DockEdge.left => Positioned(left: 0, top: 0, bottom: 0, child: glow),
      DockEdge.right => Positioned(right: 0, top: 0, bottom: 0, child: glow),
      DockEdge.top => Positioned(top: 0, left: 0, right: 0, child: glow),
      DockEdge.bottom => Positioned(bottom: 0, left: 0, right: 0, child: glow),
    };
  }
  List<Rect> _reRects = const [];
  Rect? _reColumn;
  int _reFrom = 0;
  int? _reSlot;
  int _shiftRound = 0;
  late final AnimationController _settle;
  int? _settleCard;
  Rect _settleFrom = Rect.zero;
  Offset _settleTo = Offset.zero;
  static const slideTime = Duration(milliseconds: 170);
  static const settleTime = Duration(milliseconds: 220);

  HaleyPictureBoard get board => widget.board;

  GlobalKey _key(Map<int, GlobalKey> keys, int id) => keys.putIfAbsent(id, GlobalKey.new);

  /// Where a widget is laid out, as fractions of the card layer, moved by [shift] pixels (a
  /// drag the last frame may not have drawn yet).
  Rect? _fraction(GlobalKey key, {Offset shift = Offset.zero}) {
    final box = key.currentContext?.findRenderObject();
    final layer = _stackKey.currentContext?.findRenderObject();
    if (box is! RenderBox || layer is! RenderBox || !box.hasSize || !layer.hasSize || !box.attached) return null;
    final size = layer.size;
    if (size.isEmpty) return null;
    final at = layer.globalToLocal(box.localToGlobal(Offset.zero)) + shift;
    return Rect.fromLTWH(at.dx / size.width, at.dy / size.height, box.size.width / size.width, box.size.height / size.height);
  }

  Map<int, Rect> _groupRects() {
    final rects = <int, Rect>{};
    for (final d in board.docks) {
      final key = _groupKeys[d.head];
      final r = key == null ? null : _fraction(key);
      if (r != null) rects[d.head] = r;
    }
    return rects;
  }

  /// A loose card let go after a drag: it may dock or join a dock.
  void _looseDropped(PictureCard c, {Velocity velocity = Velocity.zero}) {
    final held = _holdArmed;
    _holdTimer?.cancel();
    if (_holdZone != null || _holdArmed) {
      setState(() {
        _holdEdge = null;
        _holdZone = null;
        _holdArmed = false;
      });
    }
    if ((c.pos - _startPos).distance < 0.01) return;
    // Its size as drawn; its place from the board, which the last frame may not show yet.
    final drawn = _fraction(_key(_looseKeys, c.id));
    if (drawn == null) return;
    final at = board.screenOf(c);
    final flung = _flungAt(velocity);
    if (flung != null && !held) {
      board.dock(c, flung);
      return;
    }
    board.drop(c, Rect.fromLTWH(at.left, at.top, drawn.width, drawn.height), groups: _groupRects(), meant: held);
  }

  /// Where a widget is laid out on the card layer, in its pixels.
  Rect? _px(GlobalKey key) {
    final box = key.currentContext?.findRenderObject();
    final layer = _stackKey.currentContext?.findRenderObject();
    if (box is! RenderBox || layer is! RenderBox || !box.hasSize || !layer.hasSize || !box.attached) return null;
    return layer.globalToLocal(box.localToGlobal(Offset.zero)) & box.size;
  }

  Rect? _asFraction(Rect px) {
    final layer = _stackKey.currentContext?.findRenderObject();
    if (layer is! RenderBox || !layer.hasSize || layer.size.isEmpty) return null;
    final s = layer.size;
    return Rect.fromLTWH(px.left / s.width, px.top / s.height, px.width / s.width, px.height / s.height);
  }

  /// The dragged title, where the finger has it.
  Rect get _lifted => _reRects[_reFrom].shift(_drag);

  /// A docked card picked up: the dock's places are taken as they lie now.
  void _pickUp(PictureCard c, CardDock d) {
    final rects = <Rect>[];
    for (final x in board.dockCards(d)) {
      final r = _px(_key(_dockedKeys, x.id));
      if (r == null) return;
      rects.add(r);
    }
    final column = _px(_key(_groupKeys, d.head));
    if (column == null) return;
    _settle.stop();
    setState(() {
      _settleCard = null;
      _dragCard = c.id;
      _reDock = d;
      _reRects = rects;
      _reColumn = column;
      _reFrom = d.ids.indexOf(c.id);
      _reSlot = _reFrom;
      _drag = Offset.zero;
    });
  }

  /// The place it would land now; null once it is off the dock (it will come off).
  int? _slotNow() {
    final column = _reColumn!;
    final g = _lifted;
    final room = Rect.fromLTRB(column.left - 24, column.top - g.height / 2, column.right + 24, column.bottom + g.height / 2);
    if (!room.contains(g.center)) return null;
    return HaleyPictureBoard.dockSlot([for (var k = 0; k < _reRects.length; k++) if (k != _reFrom) _reRects[k].center.dy], g.center.dy);
  }

  void _carry(Offset delta) {
    if (_dragCard == null || _reDock == null) return;
    _drag += delta;
    final slot = _slotNow();
    if (slot != _reSlot) {
      _reSlot = slot;
      _tick();
    }
    setState(() {});
  }

  /// One light tick for each new place. Over other apps the background engine has no activity
  /// to vibrate through, so the card layer asks the panel too (haley/card_host "tick").
  void _tick() {
    HapticFeedback.selectionClick().catchError((Object _) {});
    if (!widget.attach) HaleyCardHost.channel.invokeMethod<void>('tick').catchError((Object _) {});
  }

  void _putDown() => setState(() {
        _dragCard = null;
        _reDock = null;
        _drag = Offset.zero;
        _shiftRound++;
      });

  /// Let go: in its dock it glides into the gap; off the dock it comes off, onto another dock
  /// or against another edge, or loose.
  void _letGo(PictureCard c) {
    final d = _reDock;
    if (_dragCard == null || d == null) return;
    final slot = _reSlot, lifted = _lifted, from = _reFrom, rects = _reRects;
    final groups = _groupRects()..remove(d.head);
    final at = _asFraction(lifted);
    _putDown();
    if (slot != null) {
      _settleCard = c.id;
      _settleFrom = lifted;
      _settleTo = Offset(rects[from].left, slot <= from ? rects[slot].top : rects[slot].bottom - rects[from].height);
      board.moveInDock(c, slot);
      _settle.forward(from: 0);
      return;
    }
    if (at != null) board.drop(c, at, groups: groups, leaving: true);
  }

  /// A dock let go by its grip: the whole dock moves as one.
  void _groupDropped(CardDock d) {
    final moved = _drag.distance;
    final at = _fraction(_key(_groupKeys, d.head), shift: _drag);
    final groups = _groupRects();
    setState(() {
      _dragGroup = null;
      _drag = Offset.zero;
    });
    if (moved < 8 || at == null) return;
    board.moveGroup(d, at, groups: groups);
  }

  BuildContext? get _nav => PrivateAgentApp.navigatorKey.currentContext;

  @override
  void initState() {
    super.initState();
    _settle = AnimationController(vsync: this, duration: settleTime)
      ..addListener(() => setState(() {}))
      ..addStatusListener((status) {
        if (status == AnimationStatus.completed && mounted) setState(() => _settleCard = null);
      });
    if (widget.attach) attachPictureTable();
    board.openRequest.addListener(_openRequested);
    HaleyPictureViewer.showing.addListener(_viewerChanged);
    // The viewer's "Card" button: the picture goes back to (or onto) the table.
    HaleyPictureViewer.toCard = (bytes) => board.show(bytes, 'Picture');
    HaleyPictureActions.tableItems = _tableItems;
    HaleyPictureActions.tableTail = _tableTail;
    // Over other apps the wake panel's own cards follow (HaleyPictureBoard.onAllCards).
    HaleyPictureActions.allCards = (sheet) => board.showing ? HaleyAllCardsSection(board: board, sheet: sheet) : null;
  }

  void _viewerChanged() {
    if (mounted) setState(() {});
  }

  @override
  void dispose() {
    _holdTimer?.cancel();
    _settle.dispose();
    board.openRequest.removeListener(_openRequested);
    HaleyPictureViewer.showing.removeListener(_viewerChanged);
    super.dispose();
  }

  void _openRequested() {
    final i = board.openRequest.value;
    if (i == null) return;
    board.openRequest.value = null;
    _openAt(i);
  }

  /// The cards float above every screen, so anything opened from one (its menu, the edit
  /// sheet, the full-screen viewer) would come up behind them. They step aside while it is open.
  int _covered = 0;

  Future<void> _aside(Future<void> Function() show) async {
    setState(() => _covered++);
    try {
      await show();
    } finally {
      if (mounted) setState(() => _covered--);
    }
  }

  void _openAt(int i) {
    final nav = _nav;
    if (nav == null) return;
    final card = board.inOrder[i];
    if (card.filesPath != null) {
      _aside(() async { await Navigator.of(nav).push(MaterialPageRoute<void>(builder: (_) => const HaleyFilesScreen())); });
      return;
    }
    final pictures = board.inOrder.where((c)=>c.filesPath == null).toList();
    final key = [_looseKeys[card.id], _dockedKeys[card.id]]
        .whereType<GlobalKey>().where((k) => k.currentContext != null).firstOrNull;
    final box = key?.currentContext?.findRenderObject();
    final source = box is RenderBox && box.hasSize && box.attached
        ? MatrixUtils.transformRect(box.getTransformTo(null), Offset.zero & box.size) : null;
    _aside(() => HaleyPictureViewer.open(nav, [for(final c in pictures)c.bytes], pictures.indexOf(card), source: source, made: false,
        titles: [for (final c in pictures) c.label]));
  }

  void _say(String text) {
    final nav = _nav;
    if (nav != null) ScaffoldMessenger.maybeOf(nav)?.showSnackBar(SnackBar(content: Text(text)));
  }

  Future<void> _edit(PictureCard c, String words) async {
    board.bringToFront(c);
    final said = await haleyPictureEditor.answer(words);
    if (said != null) _say(said);
  }

  /// Hold on a card: the one picture menu (HaleyPictureActions.menu), the same as in full screen.
  Future<void> _options(PictureCard c) async {
    final nav = _nav;
    if (nav == null) return;
    if (c.filesPath != null) {
      // All actions refer to this exact visible card, not the current front card
      // or the placeholder picture used to render the Files shell.
      Future<void> act(void Function() action) async {
        if (board.cards.value.contains(c)) action();
      }
      await _aside(() => HaleyPictureActions.cardMenu(nav, [
        HaleyPictureMenuItem(Icons.folder_open, 'Open in Files', () => act(() {
          final i = board.inOrder.indexOf(c);
          if (i >= 0) _openAt(i);
        })),
        ..._commonTableItems(() => c, board.isDocked(c), guard: () => board.cards.value.contains(c)),
        HaleyPictureMenuItem(Icons.close, 'Take off the table', () => act(() => board.close(c))),
      ], title: 'Files'));
      return;
    }
    final pictures = board.inOrder.where((x)=>x.filesPath == null).toList();
    final n = pictures.indexOf(c) + 1;
    await _aside(() => HaleyPictureActions.menu(nav, [for (final x in pictures) x.bytes], n - 1,
        title: c.label.trim().isEmpty || c.label.trim() == 'Picture' ? 'Picture $n' : 'Picture $n · ${c.label.trim()}', made: false));
  }

  /// The table's entries in the shared picture menu; the picture goes on the table first if needed.
  List<HaleyPictureMenuItem> _tableItems(BuildContext nav, Uint8List bytes) {
    PictureCard card() => board.show(bytes, 'Picture');
    return [
      ..._commonTableItems(card, _dockedBytes(bytes)),
      HaleyPictureMenuItem(Icons.tune, 'Edit', () => _editSheet(card()), sub: 'Rotate, crop, brighter, black and white…'),
      HaleyPictureMenuItem(Icons.autorenew, 'Make another like this', () async {
        final make = board.makeAnother;
        if (make != null) _say(await make(card().prompt));
      }),
    ];
  }

  List<HaleyPictureMenuItem> _commonTableItems(PictureCard Function() card, bool docked, {bool Function()? guard}) {
    Future<void> act(void Function(PictureCard) action) async {
      if (guard?.call() != false) action(card());
    }
    return [
      HaleyPictureMenuItem(Icons.flip_to_front, 'Bring to front', () => act(board.bringToFront)),
      HaleyPictureMenuItem(Icons.flip_to_back, 'Send to back', () => act(board.sendToBack)),
      HaleyPictureMenuItem(Icons.copy_all_outlined, 'Duplicate', () => act((c) => board.duplicate(c))),
      HaleyPictureMenuItem(Icons.fit_screen_outlined, 'Reset size', () => act(board.resetSize)),
      if (docked)
        HaleyPictureMenuItem(Icons.open_with, 'Undock', () => act(board.undock), sub: 'Take it off its dock')
      else
        HaleyPictureMenuItem(Icons.vertical_split_outlined, 'Dock to the edge', () => act(board.minimize), sub: 'Folds to its title; drag a dock by its grip'),
      HaleyPictureMenuItem(board.autoDock ? Icons.dashboard_customize_outlined : Icons.grid_view, board.autoDock ? 'Messy table' : 'Dock at the edges again', () async {
        if (guard?.call() == false) return;
        board.autoDock = !board.autoDock;
        board.saveAutoDock?.call(board.autoDock);
        _say(board.autoDock ? 'Cards dock when you fling one at an edge or hold it there.' : 'Messy table is on. Cards stay where you put them.');
      }, sub: board.autoDock ? 'Cards stay where you drop them, even off the edge' : 'Fling a card at an edge, or hold it there'),
    ];
  }

  bool _dockedBytes(Uint8List bytes) =>
      board.cards.value.any((c) => (identical(c.bytes, bytes) || listEquals(c.bytes, bytes)) && board.isDocked(c));

  List<HaleyPictureMenuItem> _tableTail(BuildContext nav, Uint8List bytes) => [
        HaleyPictureMenuItem(Icons.close, 'Take off the table', () async {
          for (final c in board.inOrder) {
            if (identical(c.bytes, bytes) || listEquals(c.bytes, bytes)) board.close(c);
          }
        }, sub: 'It stays in your picture library'),
      ];

  Future<void> _editSheet(PictureCard c) async {
    final nav = _nav;
    if (nav == null) return;
    const edits = [
      ('Rotate left', 'rotate it left'), ('Rotate right', 'rotate it right'), ('Mirror', 'flip it'),
      ('Crop square', 'crop it to a square'), ('Trim edges', 'crop the edges'), ('Brighter', 'make it brighter'),
      ('Darker', 'make it darker'), ('More contrast', 'more contrast'), ('More colour', 'more colourful'),
      ('Black and white', 'black and white'), ('Clean up for reading', 'clean it up for reading'), ('Half size', 'make it half the size'),
      ('Undo', 'undo'),
    ];
    await _aside(() => showModalBottomSheet<void>(
      context: nav,
      showDragHandle: true,
      builder: (sheet) => SafeArea(
        child: Padding(
          padding: const EdgeInsets.fromLTRB(12, 0, 12, 12),
          child: Wrap(spacing: 6, runSpacing: 6, children: [
            for (final (label, words) in edits)
              ActionChip(
                label: Text(label),
                onPressed: () {
                  Navigator.pop(sheet);
                  _edit(c, words);
                },
              ),
          ]),
        ),
      ),
    ));
  }

  /// Card titles are white on the card's dark face, whatever the screen's theme.
  static TextStyle? _titleStyle(BuildContext context) => Theme.of(context).textTheme.labelMedium?.copyWith(color: Colors.white);

  /// The face of every card on the layer: solid and dark, with no backdrop blur. The wake
  /// panel draws this layer over other apps, where a see-through glass card let whatever lay
  /// under a title (another card's title, the app's own text) show through it, and a backdrop
  /// blur has nothing of the app to blur there anyway.
  static Widget cardFace({Key? key, required Widget child, double lift = 0}) => Container(
        key: key,
        padding: const EdgeInsets.all(6),
        decoration: BoxDecoration(
          color: faceColor,
          borderRadius: BorderRadius.circular(HaleyDesign.radius),
          border: Border.all(color: const Color(0x24FFFFFF)),
          boxShadow: [
            BoxShadow(
              color: Color.fromRGBO(0, 0, 0, 0.35 + 0.25 * lift),
              blurRadius: 10 + 14 * lift,
              offset: Offset(0, 3 + 7 * lift),
            ),
          ],
        ),
        child: child,
      );

  /// The same dark as the wake panel's own cards.
  static const faceColor = Color(0xF00C121E);

  Widget _image(PictureCard c) => c.filesPath != null ? SizedBox(height: MediaQuery.sizeOf(context).height * .38, child:HaleyFilesScreen(key:ValueKey('files-${c.id}'),compact:true)) : ClipRRect(
        borderRadius: BorderRadius.circular(HaleyDesign.radius),
        child: Image.memory(c.bytes, fit: BoxFit.contain, gaplessPlayback: true),
      );

  /// One card on a dock: its title always, the picture when it is open. While a title on its
  /// dock is dragged, the others slide aside by [HaleyPictureBoard.dockShifts], and the
  /// dragged one keeps its place (unseen) while it is drawn lifted above everything.
  Widget _dockedCard(PictureCard c, CardDock d, List<PictureCard> order) {
    final i = d.ids.indexOf(c.id);
    final shifts = _reDock == d && _dragCard != null ? HaleyPictureBoard.dockShifts([for (final r in _reRects) r.height], _reFrom, _reSlot) : null;
    final shift = shifts != null && i < shifts.length ? shifts[i] : 0.0;
    final away = _dragCard == c.id || _settleCard == c.id;
    return KeyedSubtree(
      key: _key(_dockedKeys, c.id),
      child: TweenAnimationBuilder<double>(
        key: ValueKey('dock-shift-${c.id}-$_shiftRound'),
        tween: Tween<double>(end: shift),
        duration: slideTime,
        curve: Curves.easeOutCubic,
        builder: (context, dy, child) => Transform.translate(offset: Offset(0, dy), child: child),
        child: Opacity(
          opacity: away ? 0 : 1,
          child: HaleyTouchArea(
            child: GestureDetector(
              // The card follows the finger from where it was touched, losing nothing to the slop.
              dragStartBehavior: DragStartBehavior.down,
              onTap: () => board.toggleMinimized(c),
              onLongPress: () => _options(c),
              onPanStart: (_) => _pickUp(c, d),
              onPanUpdate: (e) => _carry(e.delta),
              onPanEnd: (_) => _letGo(c),
              onPanCancel: () {
                if (_dragCard == c.id) _putDown();
              },
              child: _dockedFace(c, d, order),
            ),
          ),
        ),
      ),
    );
  }

  /// The dragged title above everything: lifted while it is carried, then gliding into its
  /// new place as the lift settles.
  Widget? _liftedCard(List<PictureCard> order) {
    final id = _dragCard ?? _settleCard;
    if (id == null) return null;
    PictureCard? c;
    for (final x in board.cards.value) {
      if (x.id == id) c = x;
    }
    final d = c == null ? null : board.dockOf(c);
    if (c == null || d == null) return null;
    final Rect r;
    final double lift;
    if (_dragCard != null) {
      if (_reDock == null) return null;
      r = _lifted;
      lift = 1;
    } else {
      final t = Curves.easeOutCubic.transform(_settle.value);
      r = Offset.lerp(_settleFrom.topLeft, _settleTo, t)! & _settleFrom.size;
      lift = 1 - t;
    }
    return Positioned(
      key: const ValueKey('dock-lifted'),
      left: r.left,
      top: r.top,
      width: r.width,
      child: IgnorePointer(
        child: Transform.scale(scale: 1 + 0.04 * lift, child: _dockedFace(c, d, order, lift: lift, grip: false)),
      ),
    );
  }

  Widget _closeButton(PictureCard c, int number) => Tooltip(
        message: 'Close card $number',
        child: InkWell(
          onTap: () => board.dismiss(c),
          child: const Padding(
            padding: EdgeInsets.all(4),
            child: Icon(Icons.close, size: 18),
          ),
        ),
      );

  Widget _dockedFace(PictureCard c, CardDock d, List<PictureCard> order, {double lift = 0, bool grip = true}) {
    final head = d.head == c.id;
    return Material(
            type: MaterialType.transparency,
            child: cardFace(
              key: ValueKey(lift > 0 || !grip ? 'card-face-lifted-${c.id}' : 'card-face-${c.id}'),
              lift: lift,
              child: Column(mainAxisSize: MainAxisSize.min, children: [
                Row(children: [
                  if (head && grip)
                    GestureDetector(
                      key: ValueKey('dock-grip-${c.id}'),
                      dragStartBehavior: DragStartBehavior.down,
                      behavior: HitTestBehavior.opaque,
                      onPanStart: (_) => setState(() {
                        _dragGroup = d.head;
                        _drag = Offset.zero;
                      }),
                      onPanUpdate: (e) => setState(() => _drag += e.delta),
                      onPanEnd: (_) => _groupDropped(d),
                      onPanCancel: () => setState(() {
                        _dragGroup = null;
                        _drag = Offset.zero;
                      }),
                      child: const Padding(
                        padding: EdgeInsets.only(right: 4),
                        child: Icon(Icons.drag_indicator, size: 20, semanticLabel: 'Move the dock'),
                      ),
                    )
                  else if (head)
                    const Padding(padding: EdgeInsets.only(right: 4), child: Icon(Icons.drag_indicator, size: 20)),
                  CircleAvatar(radius: 11, child: Text('${board.numberOf(c)}', style: const TextStyle(fontSize: HaleyDesign.small))),
                  const Spacer(),
                  InkWell(
                    onTap: () => board.toggleMinimized(c),
                    child: Padding(
                      padding: const EdgeInsets.all(4),
                      child: Icon(c.minimized ? Icons.unfold_more : Icons.unfold_less, size: 18, semanticLabel: c.minimized ? 'Open' : 'Fold to title'),
                    ),
                  ),
                  _closeButton(c, board.numberOf(c)),
                ]),
                // The title on its own line, the dock's full width (owner, Dec 8: docked labels
                // must stay visible; beside the buttons a narrow dock left only "…").
                Align(
                  alignment: Alignment.centerLeft,
                  child: Text(c.label, key: ValueKey('dock-title-${c.id}'), maxLines: haleyCardTitleLines, overflow: TextOverflow.ellipsis, style: _titleStyle(context)),
                ),
                if (!c.minimized) ...[
                  const SizedBox(height: 4),
                  GestureDetector(
                    onTap: () {
                      board.bringToFront(c);
                      _openAt(board.inOrder.indexOf(c));
                    },
                    // No taller than the room a top or bottom dock keeps for it.
                    child: ConstrainedBox(constraints: BoxConstraints(maxHeight: _openMax), child: _image(c)),
                  ),
                ],
              ]),
            ),
    );
  }

  /// A dock: its cards in one column against its edge, moving as one.
  Widget _dock(CardDock d, BoxConstraints box, double w, List<PictureCard> order) {
    final column = Transform.translate(
      key: _key(_groupKeys, d.head),
      offset: _dragGroup == d.head ? _drag : Offset.zero,
      child: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [for (final c in board.dockCards(d)) _dockedCard(c, d, order)],
      ),
    );
    final along = d.along * (d.side ? box.maxHeight : box.maxWidth);
    return switch (d.edge) {
      DockEdge.left => Positioned(key: ValueKey('dock-${d.head}'), left: 0, top: along, width: w, child: column),
      DockEdge.right => Positioned(key: ValueKey('dock-${d.head}'), right: 0, top: along, width: w, child: column),
      DockEdge.top => Positioned(key: ValueKey('dock-${d.head}'), top: 0, left: along, width: w, child: column),
      DockEdge.bottom => Positioned(key: ValueKey('dock-${d.head}'), bottom: 0, left: along, width: w, child: column),
    };
  }

  void _rememberCardBounds() {
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted) return;
      final surface = _stackKey.currentContext?.findRenderObject();
      if (surface is! RenderBox || !surface.hasSize || surface.size.isEmpty) return;
      final measured = <int, Rect>{};
      for (final c in board.cards.value) {
        final key = board.isDocked(c) ? _dockedKeys[c.id] : _looseKeys[c.id];
        final box = key?.currentContext?.findRenderObject();
        if (box is! RenderBox || !box.attached || !box.hasSize) continue;
        final rect = MatrixUtils.transformRect(box.getTransformTo(surface), Offset.zero & box.size);
        measured[c.id] = Rect.fromLTRB(rect.left / surface.size.width, rect.top / surface.size.height,
            rect.right / surface.size.width, rect.bottom / surface.size.height);
      }
      final logical = View.of(context).physicalSize / View.of(context).devicePixelRatio;
      final area = MatrixUtils.transformRect(surface.getTransformTo(null), Offset.zero & surface.size);
      board.measuredCardBounds(measured, windowArea: Rect.fromLTRB(area.left / logical.width,
          area.top / logical.height, area.right / logical.width, area.bottom / logical.height));
    });
  }

  Widget _withinOrganizedSlot(PictureCard c, Widget child) => c.organizedHeight == null
      ? child
      : SingleChildScrollView(primary: false, child: child);

  @override
  Widget build(BuildContext context) => ValueListenableBuilder<List<PictureCard>>(
        valueListenable: board.cards,
        builder: (context, cards, _) {
          if (cards.isEmpty || _covered > 0 || HaleyPictureViewer.showing.value) return const SizedBox.shrink();
          final order = board.inOrder;
          _rememberCardBounds();
          return SafeArea(
            child: LayoutBuilder(builder: (context, box) {
              final w = box.maxWidth * HaleyPictureBoard.cardWidth;
              final dw = box.maxWidth * HaleyPictureBoard.dockWidth;
              final table = board.table;
              _openMax = (HaleyPictureBoard.openHeight * box.maxHeight - 82).clamp(40.0, double.infinity);
              Widget loose(PictureCard c) =>
                    Positioned(
                      key: ValueKey(c.id),
                      // On the table: the room beside and between the docks.
                      left: (table.left + c.pos.dx * table.width) * box.maxWidth,
                      top: (table.top + c.pos.dy * table.height) * box.maxHeight,
                      width: w * c.scale * table.width,
                      height: c.organizedHeight == null ? null : c.organizedHeight! * box.maxHeight,
                      child: Transform.rotate(
                        key: _key(_looseKeys, c.id),
                        angle: c.turn,
                        child: HaleyTouchArea(child: GestureDetector(
                          onTap: () {
                            board.bringToFront(c);
                            _openAt(board.inOrder.indexOf(c));
                          },
                          onLongPress: () => _options(c),
                          onScaleStart: (_) {
                            setState(() => _movingLoose = c.id);
                            _startScale = c.scale;
                            _startTurn = c.turn;
                            _startPos = c.pos;
                          },
                          onScaleUpdate: (d) {
                            board.move(c, Offset(d.focalPointDelta.dx / (box.maxWidth * table.width), d.focalPointDelta.dy / (box.maxHeight * table.height)));
                            if (d.pointerCount > 1) {
                              board.zoom(c, _startScale * d.scale);
                              board.twist(c, _startTurn + d.rotation);
                            }
                            _trackHold(c, d.focalPoint);
                          },
                          // Let go against an edge or on a dock: it docks (owner, Dec 7).
                          onScaleEnd: (end) {
                            setState(() => _movingLoose = null);
                            _looseDropped(c, velocity: end.velocity);
                          },
                          child: Material(
                            type: MaterialType.transparency,
                            child: cardFace(
                              key: ValueKey('card-face-${c.id}'),
                              child: _withinOrganizedSlot(c, Column(mainAxisSize: MainAxisSize.min, children: [
                                // A card squeezed beside a dock keeps its title: on a narrow card the
                                // title takes its own line under the buttons (phone test, Dec 9).
                                LayoutBuilder(builder: (context, head) {
                                  final narrow = head.maxWidth < 150;
                                  final title = Text(c.label, key: ValueKey('card-title-${c.id}'), maxLines: haleyCardTitleLines, overflow: TextOverflow.ellipsis, style: _titleStyle(context));
                                  final buttons = <Widget>[
                                  CircleAvatar(radius: 11, child: Text('${board.numberOf(c)}', style: const TextStyle(fontSize: HaleyDesign.small))),
                                  const SizedBox(width: 6),
                                  if (!narrow) Expanded(child: title),
                                  InkWell(
                                    onTap: () {
                                      board.bringToFront(c);
                                      _openAt(board.inOrder.indexOf(c));
                                    },
                                    child: const Padding(
                                      padding: EdgeInsets.all(4),
                                      child: Icon(Icons.open_in_full, size: 17, semanticLabel: 'Full screen'),
                                    ),
                                  ),
                                  _closeButton(c, board.numberOf(c)),
                                ];
                                  if (!narrow) return Row(children: buttons);
                                  return Column(crossAxisAlignment: CrossAxisAlignment.start, mainAxisSize: MainAxisSize.min, children: [
                                    FittedBox(fit: BoxFit.scaleDown, alignment: Alignment.centerLeft, child: Row(mainAxisSize: MainAxisSize.min, children: buttons)),
                                    title,
                                  ]);
                                }),
                                const SizedBox(height: 4),
                                _image(c),
                              ])),
                            ),
                          ),
                        )),
                      ),
                    );
              return Stack(key: _stackKey, children: [
                for (final c in cards)
                  if (!board.isDocked(c) && c.id != _movingLoose) loose(c),
                // Docks sit above loose cards, so a folded title is never lost under a picture.
                for (final d in board.docks) _dock(d, box, dw, order),
                // A loose card being moved passes over the docks (owner, Dec 8).
                for (final c in cards)
                  if (!board.isDocked(c) && c.id == _movingLoose) loose(c),
                // The edge lights up once a card has been held against it: let go and it docks.
                if (_holdArmed && _holdEdge != null) _dockGlow(_holdEdge!),
                // The title being moved along its dock, above everything.
                ?_liftedCard(order),
              ]);
            }),
          );
        },
      );
}

/// The All cards section of every card's hold menu (owner, Dec 8 06:46 and 06:47 EST): Close
/// all, Dock all (left, or the edge picked beside it), Undock all while something is docked,
/// and one Organize row whose flyout holds the layouts. Kept to a few compact rows.
class HaleyAllCardsSection extends StatelessWidget {
  const HaleyAllCardsSection({super.key, required this.board, required this.sheet});
  final HaleyPictureBoard board;

  /// The open menu; it closes before a command runs.
  final BuildContext sheet;

  static const layouts = [
    (BoardLayout.grid, Icons.grid_view_rounded, 'Grid'),
    (BoardLayout.sideBySide, Icons.view_column_outlined, 'Side by side'),
    (BoardLayout.stack, Icons.filter_none_rounded, 'Stack'),
    (BoardLayout.byType, Icons.category_outlined, 'By type'),
    (BoardLayout.byTime, Icons.schedule_rounded, 'By time, newest first'),
  ];

  static const edges = [
    (DockEdge.left, Icons.border_left_rounded, 'left'),
    (DockEdge.top, Icons.border_top_rounded, 'top'),
    (DockEdge.right, Icons.border_right_rounded, 'right'),
    (DockEdge.bottom, Icons.border_bottom_rounded, 'bottom'),
  ];

  void _do(AllCards act, {DockEdge edge = DockEdge.left, BoardLayout layout = BoardLayout.grid}) {
    if (sheet.mounted) Navigator.pop(sheet);
    board.allCards(act, edge: edge, layout: layout);
  }

  /// The Organize flyout, opened beside its row.
  Future<void> _organize(BuildContext row) async {
    final box = row.findRenderObject();
    final over = Navigator.of(row).overlay?.context.findRenderObject();
    if (box is! RenderBox || over is! RenderBox) return;
    final r = box.localToGlobal(Offset.zero, ancestor: over) & box.size;
    final pick = await showMenu<BoardLayout>(
      context: row,
      position: RelativeRect.fromLTRB(r.right - 240, r.top - 8, over.size.width - r.right + 12, over.size.height - r.top),
      color: _HaleyPictureBoardOverlayState.faceColor,
      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(HaleyDesign.radius), side: const BorderSide(color: Color(0x24FFFFFF))),
      items: [
        for (final (layout, icon, label) in layouts)
          PopupMenuItem<BoardLayout>(
            key: ValueKey('organize-${layout.name}'),
            value: layout,
            height: 40,
            child: Row(children: [Icon(icon, size: 18), const SizedBox(width: 12), Flexible(child: Text(label, maxLines: 2, overflow: TextOverflow.ellipsis))]),
          ),
      ],
    );
    if (pick != null) _do(AllCards.organize, layout: pick);
  }

  Widget _row(BuildContext context, String key, IconData icon, String label, VoidCallback onTap, {Widget? trailing}) => ListTile(
        key: ValueKey(key),
        dense: true,
        visualDensity: const VisualDensity(vertical: -2),
        leading: Icon(icon),
        title: Text(label),
        trailing: trailing,
        onTap: onTap,
      );

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final n = board.cards.value.length;
    return Column(
      key: const ValueKey('all-cards'),
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        const Divider(height: 12, indent: 16, endIndent: 16),
        Padding(
          padding: const EdgeInsets.fromLTRB(20, 2, 20, 2),
          child: Text('ALL CARDS · $n', style: theme.textTheme.labelSmall?.copyWith(letterSpacing: 1.2, color: theme.colorScheme.onSurfaceVariant)),
        ),
        _row(context, 'all-close', Icons.clear_all_rounded, 'Close all', () => _do(AllCards.close)),
        _row(
          context,
          'all-dock',
          Icons.vertical_split_outlined,
          'Dock all',
          () => _do(AllCards.dock),
          trailing: Row(mainAxisSize: MainAxisSize.min, children: [
            for (final (edge, icon, name) in edges)
              IconButton(
                key: ValueKey('all-dock-${edge.name}'),
                tooltip: 'Dock all ${name == 'left' || name == 'right' ? 'on the $name' : 'at the $name'}',
                visualDensity: VisualDensity.compact,
                iconSize: 20,
                // Left is what Dock all does on its own.
                color: edge == DockEdge.left ? theme.colorScheme.primary : null,
                icon: Icon(icon),
                onPressed: () => _do(AllCards.dock, edge: edge),
              ),
          ]),
        ),
        if (board.docks.isNotEmpty) _row(context, 'all-undock', Icons.open_with, 'Undock all', () => _do(AllCards.undock)),
        Builder(
          builder: (row) => _row(row, 'all-organize', Icons.dashboard_customize_outlined, 'Organize', () => _organize(row),
              trailing: const Icon(Icons.chevron_right_rounded)),
        ),
      ],
    );
  }
}
