// Several pictures on screen at once as cards the owner can drag, pinch,
// stack and close, by touch or by voice ("show my last four pictures", "put
// them side by side", "stack them", "close the second one", "open the first
// one"). Positions are fractions of the screen, so layouts work at any size.
// Card numbers follow the order the cards were added, as spoken.
//
// Cards dock (owner, Dec 7): a card let go against a screen edge docks there and folds
// to its title; a card let go on a dock joins it; a dock moves as one. The docks live
// here in the board, not in the widget, so the wake panel's card layer (the same board
// run by the background engine) shows and changes the same docks.
import 'haley_file_actions.dart';
import 'haley_files_view.dart';
import 'dart:math' as math;
import 'dart:ui' show Offset, Rect;

import 'package:flutter/foundation.dart';
import 'haley_card_talk.dart';
import 'haley_vision_requirement.dart';
import 'haley_scoped_card_layout.dart';

import 'haley_picture_edits.dart';
import 'haley_photo_search.dart';
import 'haley_experience.dart';
import 'haley_undo.dart';

final class PictureCard {
  PictureCard(this.id, this.bytes, this.label, this.pos, {this.scale = 1, this.turn = 0}) : prompt = label;
  String? filesPath;
  final int id;
  Uint8List bytes;
  String label;

  /// What the picture was made from, for "make another like it".
  final String prompt;

  /// Top-left corner as fractions of the table (HaleyPictureBoard.table): the whole overlay
  /// while nothing is docked, the room beside and between the docks while something is.
  Offset pos;
  double scale;

  /// Rotation in radians (two-finger twist).
  double turn;

  /// Folded to its title. Only a docked card folds; leaving its dock opens it again.
  bool minimized = false;

  /// Height cap set by deliberate organizing, a fraction of the safe surface.
  double? organizedHeight;
}

/// A screen edge cards dock to.
enum DockEdge { left, right, top, bottom }

/// Cards docked together on one edge, in [ids] order (the first one carries the grip).
/// They lie in one column against the edge and move as one.
final class CardDock {
  CardDock(this.edge, this.along, this.ids);
  DockEdge edge;

  /// Where the dock starts along its edge, as a fraction of the overlay: from the top for
  /// the left and right edges, from the left for the top and bottom edges.
  double along;
  final List<int> ids;
  int get head => ids.first;
  bool get side => edge == DockEdge.left || edge == DockEdge.right;
}

/// Loads the newest pictures from the private library, newest first.
typedef RecentPictures = Future<List<({Uint8List bytes, String label})>> Function(int count);

/// Keeps an edited picture in the library; false when it could not.
typedef KeepPicture = Future<bool> Function(Uint8List bytes, String label);

/// Makes a fresh picture from [prompt]; it joins the table when it is done.
typedef MakeAnother = Future<String> Function(String prompt);

/// Looks at a picture and answers a question about it (the vision model); throws when it cannot.
typedef DescribePicture = Future<String> Function(Uint8List bytes, String question);

/// How "Organize" lays the cards out (owner, Dec 8: the All cards section of every card's
/// hold menu, and by voice). [stack] is the cascade. [byType] puts cards of one kind together
/// (on this table every card is a picture; the same picture's copies and edits share its
/// name, so they sit side by side); [byTime] puts the newest first. Both fill a grid.
enum BoardLayout { sideBySide, stack, grid, byType, byTime }

/// The All cards commands (owner, Dec 8).
enum AllCards { close, dock, undock, organize }

class HaleyPictureBoard {
  HaleyPictureBoard({required this.recent, required this.keep, this.makeAnother, this.describe, this.onlineReview});
  final Future<String?> Function(Uint8List, String, bool Function())? onlineReview;
  final DescribePicture? describe;
  final RecentPictures recent;
  final KeepPicture keep;
  final MakeAnother? makeAnother;

  /// Cards in paint order: the last one is in front.
  final cards = ValueNotifier<List<PictureCard>>(const []);

  /// Asks the shell to open full-screen viewing at this index of [inOrder].
  final openRequest = ValueNotifier<int?>(null);

  static const cardWidth = 0.44; // of the overlay width

  /// How close to an edge (fraction of the overlay) a card must be let go to dock there.
  static const dockSnap = 0.04;

  /// How wide a dock is, as a fraction of the overlay. Docks keep their strip of the screen
  /// to themselves: loose cards are drawn in the room left over (see [table]), so a dock never
  /// covers a card. On the phone (Dec 8) "dock the second one on the left" put the folded
  /// title right over picture 1's title, and the two labels read as one garbled line.
  static const dockWidth = 0.36;

  /// Keep each dock's whole strip of the screen free of loose cards (the Dec 8 morning
  /// layout). Off: docks take only their own titles' space (owner, Dec 8 evening).
  static const reserveDockStrips = false;
  static const dockGap = 0.01;

  /// The most a folded title and an open docked card take of the screen's height (the card
  /// layer draws them no taller), for the room top and bottom docks keep.
  // The controls row and the title under it, which now takes up to two lines (owner, Dec 30:
  // picture names were cut to one line).
  static const titleHeight = 0.115;
  static const openHeight = 0.32;
  int _next = 1;

  final _docks = <CardDock>[];

  /// The docks, oldest first.
  List<CardDock> get docks => List.unmodifiable(_docks);

  CardDock? dockOf(PictureCard c) {
    for (final d in _docks) {
      if (d.ids.contains(c.id)) return d;
    }
    return null;
  }

  bool isDocked(PictureCard c) => dockOf(c) != null;

  /// The cards on [d], first (the grip) to last.
  List<PictureCard> dockCards(CardDock d) => [
        for (final id in d.ids) ...cards.value.where((c) => c.id == id),
      ];

  bool get showing => cards.value.isNotEmpty;

  /// Cards by spoken number (the order they were added).
  List<PictureCard> get inOrder => [...cards.value]..sort((a, b) => a.id.compareTo(b.id));
  PictureCard? get front => cards.value.isEmpty ? null : cards.value.last;

  final _compareCards = Expando<PictureCard>();
  final _dockFootprints = <CardDock, ({DockEdge edge, double along, Rect area})>{};

  Rect? _coveredAtAnchor(CardDock dock) {
    final before = _dockFootprints[dock];
    return before != null && before.edge == dock.edge && before.along == dock.along
        ? before.area : null;
  }

  void _set(List<PictureCard> list) {
    _dockFootprints.removeWhere((dock, _) => !_docks.contains(dock));
    for (final dock in _docks) {
      final now = dockArea(dock);
      _dockFootprints[dock] = (
        edge: dock.edge,
        along: dock.along,
        area: _coveredAtAnchor(dock)?.expandToInclude(now) ?? now,
      );
    }
    cards.value = List.unmodifiable(list);
  }

  void add(Iterable<({Uint8List bytes, String label})> pictures) {
    final wasEmpty = cards.value.isEmpty;
    final list = [...cards.value];
    for (final p in pictures) {
      // Joining an open table: cascade near the middle, leaving the owner's layout alone.
      final k = list.length % 5;
      list.add(PictureCard(_next++, p.bytes, p.label, Offset(0.2 + 0.05 * k, 0.2 + 0.06 * k)));
    }
    _keepClear(list);
    _set(list);
    if (wasEmpty) arrange(cards.value.length <= 3 ? BoardLayout.sideBySide : BoardLayout.grid);
  }

  /// Shows one picture as a card. A picture already on the table comes to the front
  /// instead of being added twice; other cards keep their places.
  PictureCard show(Uint8List bytes, String label) {
    for (final c in cards.value) {
      if (identical(c.bytes, bytes) || listEquals(c.bytes, bytes)) {
        // A picture folded on a dock opens there.
        c.minimized = false;
        bringToFront(c);
        return c;
      }
    }
    add([(bytes: bytes, label: label)]);
    return cards.value.last;
  }

  void showFiles(String path) {
    final current = cards.value.where((c) => c.filesPath != null).firstOrNull;
    final card = current ?? PictureCard(_next++, Uint8List(0), 'Files', const Offset(0.08,0.12), scale:1.6);
    card.filesPath = path;
    card.minimized = false;
    // The place shown is the engine's one Files view; filesPath only marks this as the Files card.
    // [HaleyFilesView.resume] keeps the place Files was last at.
    HaleyFilesView.instance.go(path);
    _set([...cards.value.where((c) => c != card),card]);
  }

  void arrange(BoardLayout layout) {
    _undockAll();
    final list = laidOut(layout);
    final n = list.length;
    for (final (i, c) in list.indexed) {
      c.scale = 1;
      c.organizedHeight = null;
      c.turn = 0;
      c.pos = switch (layout) {
        BoardLayout.stack => Offset(0.28 + 0.03 * i, 0.15 + 0.04 * i),
        BoardLayout.sideBySide => Offset(n <= 1 ? 0.28 : (1 - cardWidth) * i / (n - 1), 0.25),
        BoardLayout.grid || BoardLayout.byType || BoardLayout.byTime => Offset((i % 2) * 0.5 + 0.03, 0.08 + (i ~/ 2) * 0.3),
      };
    }
    // Drawn in that order too, so a later card never hides an earlier one's title.
    _set(list);
  }

  // Updated by the renderer after layout; keyed by card, never by label or kind.
  Map<int, Rect> _visibleBounds = const {};
  Rect _windowArea = const Rect.fromLTWH(0, 0, 1, 1);
  void measuredCardBounds(Map<int, Rect> value, {Rect? windowArea}) {
    _visibleBounds = Map.unmodifiable(value);
    if (windowArea != null && !windowArea.isEmpty) _windowArea = windowArea;
  }

  Rect _toWindow(Rect value) => Rect.fromLTWH(
      _windowArea.left + value.left * _windowArea.width,
      _windowArea.top + value.top * _windowArea.height,
      value.width * _windowArea.width, value.height * _windowArea.height);

  Rect _inBoard(Rect value) => Rect.fromLTWH(
      (value.left - _windowArea.left) / _windowArea.width,
      (value.top - _windowArea.top) / _windowArea.height,
      value.width / _windowArea.width, value.height / _windowArea.height);

  Rect _cardFootprint(PictureCard c) {
    final dock = dockOf(c);
    return dock == null ? screenOf(c) : dockArea(dock);
  }

  /// Reorganize only these cards, keeping every other card at its existing place.
  bool _arrangeSelected(BoardLayout layout, Set<int> selected) {
    final picked = laidOut(layout).where((c) => selected.contains(c.id)).toList();
    if (picked.isEmpty) return false;
    final blockers = [
      for (final c in cards.value)
        if (!selected.contains(c.id))
          _visibleBounds[c.id] ?? _cardFootprint(c),
    ];
    final slots = HaleyScopedCardLayout.plan(picked.length, blockers,
        row: layout == BoardLayout.sideBySide, stack: layout == BoardLayout.stack);
    if (slots == null) return false;
    _placeSelected(picked, slots);
    return true;
  }

  void _placeSelected(List<PictureCard> picked, List<Rect> slots) {
    final selected = {for (final c in picked) c.id};
    for (final c in picked) _unhook(c);
    final tb = table;
    for (final (i, c) in picked.indexed) {
      final slot = slots[i];
      c
        ..pos = _toTable(slot.topLeft)
        ..scale = slot.width / (cardWidth * tb.width)
        ..turn = 0
        ..minimized = false
        ..organizedHeight = slot.height;
    }
    _set([...cards.value.where((c) => !selected.contains(c.id)), ...picked]);
  }

  /// Plan both surfaces once, using the same viewport and fixed obstacles.
  List<Map<String, Object?>>? _arrangeAcross(CardJob job, List<CardRef> all, BoardLayout layout, List<Rect> reserved) {
    if (all.any((c) => !c.layer && c.bounds == null)) return null;
    final byKey = {for (final c in cards.value) 'l:${c.id}': c};
    // The live Office card never scales (its page keeps its size), so it is not given a slot: it
    // stays where it is, as an obstacle, and the others are laid out around it (Dec 29: a picture
    // was placed over its buttons while Haley said "In a grid.").
    final selected = {for (final c in job.cards) if (c.layer || c.kind != 'office') c.key};
    final fixed = [
      ...reserved,
      for (final ref in all)
        if (!selected.contains(ref.key))
          if (byKey[ref.key] case final card?) _toWindow(_cardFootprint(card))
          else if (ref.bounds case final bounds?) bounds,
    ];
    final ordered = [for (final c in all) if (selected.contains(c.key)) c];
    if (layout == BoardLayout.byTime) {
      final reversed = ordered.reversed.toList();
      ordered..clear()..addAll(reversed);
    } else if (layout == BoardLayout.byType) {
      final kinds = {for (final c in ordered) c.kind};
      final grouped = [for (final kind in kinds) ...ordered.where((c) => c.kind == kind)];
      ordered..clear()..addAll(grouped);
    }
    final room = _windowArea.intersect(const Rect.fromLTRB(.03, .08, .97, .94));
    final slots = HaleyScopedCardLayout.plan(ordered.length, fixed, room: room,
        row: layout == BoardLayout.sideBySide, stack: layout == BoardLayout.stack);
    if (slots == null) return null;
    final local = <PictureCard>[], localSlots = <Rect>[], panelJobs = <Map<String, Object?>>[];
    for (final (i, c) in ordered.indexed) {
      final rect = slots[i];
      if (c.layer) {
        final entry = byKey[c.key];
        if (entry == null) return null;
        local.add(entry);
        localSlots.add(_inBoard(rect));
      } else {
        panelJobs.add({'key': c.key, 'act': 'place', 'rect': [rect.left, rect.top, rect.right, rect.bottom]});
      }
    }
    if (local.isNotEmpty) _placeSelected(local, localSlots);
    return panelJobs;
  }

  /// The cards in the order [layout] places them, first (top left) to last. Spoken numbers
  /// do not change: "picture 2" is still the second one added.
  List<PictureCard> laidOut(BoardLayout layout) {
    final list = inOrder;
    switch (layout) {
      case BoardLayout.byTime:
        return list.reversed.toList();
      case BoardLayout.byType:
        final kinds = <String>[];
        for (final c in list) {
          if (!kinds.contains(_kind(c))) kinds.add(_kind(c));
        }
        return [for (final k in kinds) ...list.where((c) => _kind(c) == k)];
      default:
        return list;
    }
  }

  static String _kind(PictureCard c) => c.prompt.trim().toLowerCase();

  /// Told of every All cards command, however it was given (menu, voice, the panel). Over
  /// other apps HaleyCardHost passes it to the wake panel so its own cards follow.
  void Function(AllCards act, DockEdge edge, BoardLayout layout)? onAllCards;
  bool coordinateOrganize = false;

  /// The All cards commands (every card's hold menu, the wake panel's native menu through
  /// haley/card_host "allCards", and voice): close, dock (to [edge], default left), undock,
  /// organize. Returns what Haley says.
  String allCards(AllCards act, {DockEdge edge = DockEdge.left, BoardLayout layout = BoardLayout.grid}) {
    final was = _was();
    final mine = HaleyUndo.instance.group == null;
    HaleyUndo.instance.group ??= UndoScope.current?.group ?? 'all-${identityHashCode(this)}-${_alls++}';
    try {
      return _allCards(act, edge, layout);
    } finally {
      _noteChange(was);
      if (mine) HaleyUndo.instance.group = null;
    }
  }

  int _alls = 0;

  String _allCards(AllCards act, DockEdge edge, BoardLayout layout) {
    // The wake panel's own cards follow, even when this table has none.
    onAllCards?.call(act, edge, layout);
    if (act == AllCards.organize && coordinateOrganize && onAllCards != null) return '';
    if (!showing) return 'There are no cards open.';
    switch (act) {
      case AllCards.close:
        closeAll();
        return 'Closed them.';
      case AllCards.dock:
        dockAll(edge);
        return 'Docked them ${_edgeName(edge)}.';
      case AllCards.undock:
        if (_docks.isEmpty) return 'None of them is docked.';
        undockAll();
        return 'Undocked them.';
      case AllCards.organize:
        if (_visibleBounds.isEmpty) {
          arrange(layout);
        } else {
          final refs = cardRefs;
          if (_arrangeAcross(CardJob(CardAct.organize, refs, every: true), refs, layout, const []) == null) {
            return 'I could not fit those cards in the visible space. Nothing was rearranged.';
          }
        }
        return switch (layout) {
          BoardLayout.sideBySide => 'Side by side.',
          BoardLayout.stack => 'Stacked.',
          BoardLayout.grid => 'In a grid.',
          BoardLayout.byType => 'Organized by type.',
          BoardLayout.byTime => 'Newest first.',
        };
    }
  }

  /// Touch: drag by [delta] fractions; the card comes to the front.
  void move(PictureCard c, Offset delta) {
    c.pos = Offset((c.pos.dx + delta.dx).clamp(-0.3, 0.95), (c.pos.dy + delta.dy).clamp(-0.1, 0.95));
    bringToFront(c);
  }

  void zoom(PictureCard c, double scale) {
    c.organizedHeight = null;
    c.scale = scale.clamp(0.5, 2.5);
    bringToFront(c);
  }

  void twist(PictureCard c, double radians) {
    c.turn = radians;
    bringToFront(c);
  }

  void bringToFront(PictureCard c) => _set([...cards.value.where((x) => x != c), c]);

  void sendToBack(PictureCard c) => _set([c, ...cards.value.where((x) => x != c)]);

  void resetSize(PictureCard c) {
    c
      ..organizedHeight = null
      ..scale = 1
      ..turn = 0;
    bringToFront(c);
  }

  /// A second card with the same picture, just offset from the first.
  PictureCard duplicate(PictureCard c) {
    final copy = PictureCard(_next++, c.bytes, c.label, c.pos + const Offset(0.05, 0.05), scale: c.scale, turn: c.turn);
    _keepClear([copy]);
    copy.filesPath=c.filesPath;
    _set([...cards.value, copy]);
    return copy;
  }

  // ---- Undo (HaleyUndo): the table as it was before a change ----

  ({List<({PictureCard card, Offset pos, double scale, double turn, bool minimized, double? organizedHeight})> cards, List<CardDock> docks}) _was() => (
        cards: [for (final c in cards.value) (card: c, pos: c.pos, scale: c.scale, turn: c.turn, minimized: c.minimized, organizedHeight: c.organizedHeight)],
        docks: [for (final d in _docks) CardDock(d.edge, d.along, [...d.ids])],
      );

  String _look() => [
        for (final c in cards.value) '${c.id} ${c.pos} ${c.scale} ${c.turn} ${c.minimized} ${c.organizedHeight}',
        for (final d in _docks) '${d.edge} ${d.along} ${d.ids}',
      ].join(';');

  /// Leaves the way back for whatever changed since [was]. Cards opened later stay open.
  void _noteChange(({List<({PictureCard card, Offset pos, double scale, double turn, bool minimized, double? organizedHeight})> cards, List<CardDock> docks}) was, {bool instead = false}) {
    String before() => [
          for (final c in was.cards) '${c.card.id} ${c.pos} ${c.scale} ${c.turn} ${c.minimized} ${c.organizedHeight}',
          for (final d in was.docks) '${d.edge} ${d.along} ${d.ids}',
        ].join(';');
    if (was.cards.isEmpty || before() == _look()) return;
    final gone = {for (final c in was.cards) if (!cards.value.contains(c.card)) c.card};
    final closed = gone.length;
    final added = {if (instead) ...cards.value};
    HaleyUndo.instance.did(() async => _swap(was, gone, added), kind: closed > 0 ? HaleyUndo.closed : null);
  }

  /// The table as in [to]: [back] come back if they were closed, [drop] close, others stay as they are.
  Undone _swap(({List<({PictureCard card, Offset pos, double scale, double turn, bool minimized, double? organizedHeight})> cards, List<CardDock> docks}) to, Set<PictureCard> back, Set<PictureCard> drop) {
    final now = _was();
    final open = {...cards.value};
    final there = [for (final c in to.cards) if (!drop.contains(c.card) && (open.contains(c.card) || back.contains(c.card))) c];
    if (there.isEmpty && !drop.any(open.contains)) return const Undone.gone();
    for (final c in there) {
      c.card
        ..pos = c.pos
        ..scale = c.scale
        ..turn = c.turn
        ..minimized = c.minimized
        ..organizedHeight = c.organizedHeight;
    }
    final had = {for (final c in there) c.card}, ids = {for (final c in had) c.id};
    _docks
      ..clear()
      ..addAll([
        for (final d in to.docks)
          if (d.ids.any(ids.contains)) CardDock(d.edge, d.along, [...d.ids.where(ids.contains)]),
      ]);
    _set([...had, ...cards.value.where((c) => !had.contains(c) && !drop.contains(c))]);
    final n = back.difference(open).length;
    return Undone.done(
        n == 1 ? 'The card is back.' : n > 1 ? 'The cards are back.' : drop.any(open.contains) ? 'Closed again.' : 'The cards are back how they were.',
        more: const {'cards': true},
        redo: () async => _swap(now, {...drop}, {...back}));
  }

  /// The owner closed one card by touch.
  void dismiss(PictureCard c) {
    final was = _was();
    close(c);
    _noteChange(was);
  }

  void close(PictureCard c) {
    _unhook(c);
    _set(cards.value.where((x) => x != c).toList());
  }

  void closeAll() {
    _docks.clear();
    _set(const []);
  }

  // ---- Docking ----

  void _changed() {
    if (reserveDockStrips) {
      _keepClear(cards.value);
    } else {
      // A new, moved or expanded dock may cover a loose card. A reorder,
      // repeated notification or shrink doesn't stake out new space.
      final changed = _docks.where((dock) {
        final before = _coveredAtAnchor(dock);
        return before == null || before.expandToInclude(dockArea(dock)) != before;
      }).toList();
      _nudgeOffDocks(cards.value, docks: changed);
    }
    _set(cards.value);
  }

  /// About how tall a loose card is, in widths of the table (its picture is not known here).
  static double _looseHeight(PictureCard c) => cardWidth * c.scale * 0.9;

  /// How far a top or bottom dock reaches into the screen.
  double _reach(CardDock d) {
    var h = 0.0;
    for (final c in dockCards(d)) {
      h += c.minimized ? titleHeight : openHeight;
    }
    return h;
  }

  /// The part of the screen the loose cards are drawn in, as fractions of the overlay: beside
  /// the side docks, below a top dock, above a bottom one. Card places and sizes are kept in
  /// the table's own terms, so a dock coming or going squeezes or frees the table and the
  /// owner's layout comes back as it was.
  Rect get table {
    // Owner, Dec 8: a dock holds only the space its titles cover. The strip beside it is no
    // longer kept empty: loose cards move over and past docks freely, and dock only when let
    // go against the edge or on a dock. So the table is the whole overlay.
    if (!reserveDockStrips) return const Rect.fromLTRB(0, 0, 1, 1);
    var l = 0.0, r = 1.0, t = 0.0, b = 1.0;
    for (final d in _docks) {
      switch (d.edge) {
        case DockEdge.left:
          l = dockWidth + dockGap;
        case DockEdge.right:
          r = 1 - dockWidth - dockGap;
        case DockEdge.top:
          t = math.max(t, _reach(d) + dockGap);
        case DockEdge.bottom:
          b = math.min(b, 1 - _reach(d) - dockGap);
      }
    }
    if (b - t < 0.2) b = math.min(1.0, t + 0.2);
    return Rect.fromLTRB(l, t, r, b);
  }

  /// Where a loose card is drawn, as fractions of the overlay (its height is about).
  Rect screenOf(PictureCard c) {
    final tb = table;
    return Rect.fromLTWH(tb.left + c.pos.dx * tb.width, tb.top + c.pos.dy * tb.height, cardWidth * c.scale * tb.width, c.organizedHeight ?? _looseHeight(c) * tb.width);
  }

  Offset _toTable(Offset screen) {
    final tb = table;
    return Offset((screen.dx - tb.left) / tb.width, (screen.dy - tb.top) / tb.height);
  }

  /// A loose card hanging off the table toward a dock is pulled back onto it, so no part of
  /// it goes under the dock.
  void _keepClear(Iterable<PictureCard> list) {
    if (_docks.isEmpty) return;
    if (!reserveDockStrips) {
      _nudgeOffDocks(list);
      return;
    }
    final edges = {for (final d in _docks) d.edge};
    final docked = {for (final d in _docks) ...d.ids};
    final tb = table;
    for (final c in list) {
      if (docked.contains(c.id)) continue;
      final w = cardWidth * c.scale, h = _looseHeight(c) * tb.width / tb.height;
      var x = c.pos.dx, y = c.pos.dy;
      if (edges.contains(DockEdge.right) && x + w > 1) x = 1 - w;
      if (edges.contains(DockEdge.left) && x < 0) x = 0;
      if (edges.contains(DockEdge.bottom) && y + h > 1) y = 1 - h;
      if (edges.contains(DockEdge.top) && y < 0) y = 0;
      c.pos = Offset(x, y);
    }
  }

  /// Where a dock's titles are, as fractions of the overlay.
  Rect dockArea(CardDock d) {
    final r = _reach(d);
    return switch (d.edge) {
      DockEdge.left => Rect.fromLTWH(0, d.along, dockWidth, r),
      DockEdge.right => Rect.fromLTWH(1 - dockWidth, d.along, dockWidth, r),
      DockEdge.top => Rect.fromLTWH(d.along, 0, dockWidth, r),
      DockEdge.bottom => Rect.fromLTWH(d.along, 1 - r, dockWidth, r),
    };
  }

  /// When a dock forms or a card arrives, a loose card under a dock's titles steps just clear
  /// of them, so no label is hidden. Only then: a card the owner drags may pass over a dock.
  void _nudgeOffDocks(Iterable<PictureCard> list, {Iterable<CardDock>? docks}) {
    final docked = {for (final d in _docks) ...d.ids};
    for (final c in list) {
      if (docked.contains(c.id)) continue;
      for (final d in docks ?? _docks) {
        final w = cardWidth * c.scale, h = _looseHeight(c);
        final card = Rect.fromLTWH(c.pos.dx, c.pos.dy, w, h);
        final area = dockArea(d).inflate(dockGap);
        if (!card.overlaps(area)) continue;
        var x = c.pos.dx, y = c.pos.dy;
        switch (d.edge) {
          case DockEdge.left:
            x = area.right;
          case DockEdge.right:
            x = area.left - w;
          case DockEdge.top:
            y = area.bottom;
          case DockEdge.bottom:
            y = area.top - h;
        }
        // Keep an existing side-by-side neighbor fixed. If this affected
        // card can still fit at a useful width, reduce only that card enough.
        if (docks != null && (d.edge == DockEdge.left || d.edge == DockEdge.right)) {
          var room = w;
          for (final other in cards.value) {
            if (identical(other, c) || docked.contains(other.id)) continue;
            final bounds = screenOf(other);
            if (bounds.top >= card.bottom || bounds.bottom <= card.top) continue;
            if (d.edge == DockEdge.left && bounds.left >= card.right) {
              room = (bounds.left - area.right).clamp(0.0, room);
            } else if (d.edge == DockEdge.right && bounds.right <= card.left) {
              room = (area.left - bounds.right).clamp(0.0, room);
            }
          }
          if (room >= 0.18 && room < w) {
            c.scale = room / cardWidth;
            if (d.edge == DockEdge.right) x = area.left - room;
          }
        }
        c.pos = Offset(x.clamp(-0.3, 0.95), y.clamp(-0.1, 0.95));
      }
    }
  }

  void _unhook(PictureCard c) {
    final d = dockOf(c);
    if (d == null) return;
    d.ids.remove(c.id);
    if (d.ids.isEmpty) _docks.remove(d);
  }

  void _undockAll() {
    for (final c in cards.value) {
      c.minimized = false;
    }
    _docks.clear();
  }

  static double _clampAlong(DockEdge edge, double along) =>
      edge == DockEdge.left || edge == DockEdge.right ? along.clamp(0.0, 0.9) : along.clamp(0.0, 1 - dockWidth);

  static double _alongOf(DockEdge edge, Rect at) => edge == DockEdge.left || edge == DockEdge.right ? at.top : at.left;

  /// Where a loose card is drawn, for voice and menus, which have no finger to go by.
  Rect _rectOf(PictureCard c) => screenOf(c);

  static DockEdge nearestEdge(Rect at) {
    final gaps = {
      DockEdge.left: at.left,
      DockEdge.right: 1 - at.right,
      DockEdge.top: at.top,
      DockEdge.bottom: 1 - at.bottom,
    };
    return gaps.entries.reduce((a, b) => b.value < a.value ? b : a).key;
  }

  /// The edge a card lying at [at] is against, or null when it is not against one.
  static DockEdge? edgeAt(Rect at) => _edgeAt(at);

  /// Whether a card lying at [a] is on the dock drawn at [b].
  static bool over(Rect a, Rect b) => _over(a, b);

  /// Whether a drag may dock a card (owner, Dec 10). On, a card docks only on purpose: flung at
  /// an edge, or dragged to it and held still there for a second. Off ("messy table"), a drag never
  /// docks; "dock these" and "tidy up" still do.
  bool autoDock = true;

  /// Set by the owner of the table to keep the switch across restarts.
  void Function(bool on)? saveAutoDock;

  static final _messy = RegExp(
      r'^(?:(?:turn|switch) (on|off) (?:the )?(?:messy table|auto(?:matic)?[- ]?dock(?:ing)?|card dock(?:ing)?|dock(?:ing)?)'
      r'|(?:turn|switch) (?:the )?(?:messy table|auto(?:matic)?[- ]?dock(?:ing)?|card dock(?:ing)?|dock(?:ing)?) (on|off)'
      r'|(messy table)(?: on| mode)?|(messy table off|tidy table|neat table)'
      r'|(stop|quit|dont|do not|no more) (?:auto[- ]?)?(?:docking|grabbing|snapping)(?: (?:the|my|these) (?:cards?|pictures?|photos?))?'
      r'|(start|allow|resume) (?:auto[- ]?)?(?:docking|snapping)(?: (?:the|my|these) (?:cards?|pictures?|photos?))?(?: again)?)$');

  String? _messyAnswer(String t) {
    final m = _messy.firstMatch(t.replaceAll("'", ''));
    if (m == null) return null;
    final aboutMessy = t.contains('messy');
    bool dockOn;
    if (m[1] != null || m[2] != null) {
      final on = (m[1] ?? m[2]) == 'on';
      dockOn = aboutMessy ? !on : on;
    } else if (m[3] != null || m[5] != null) {
      dockOn = false;
    } else {
      dockOn = true;
    }
    autoDock = dockOn;
    saveAutoDock?.call(dockOn);
    return dockOn
        ? 'Cards dock again when you fling one at an edge or hold it there.'
        : 'Messy table is on. Cards stay where you put them. Say dock these or tidy up when you want them put away.';
  }

  static DockEdge? _edgeAt(Rect at) {
    final e = nearestEdge(at);
    final gap = switch (e) {
      DockEdge.left => at.left,
      DockEdge.right => 1 - at.right,
      DockEdge.top => at.top,
      DockEdge.bottom => 1 - at.bottom,
    };
    return gap <= dockSnap ? e : null;
  }

  /// Let go over a dock: at least a fifth of the smaller of the two overlaps.
  static bool _over(Rect a, Rect b) {
    if (!a.overlaps(b)) return false;
    final i = a.intersect(b);
    final small = a.width * a.height < b.width * b.height ? a.width * a.height : b.width * b.height;
    return i.width * i.height >= 0.2 * small;
  }

  /// Docks [c] on [edge], folded to its title. With no [along] it joins the dock already on
  /// that edge, if there is one; otherwise it starts a dock where the card was.
  CardDock dock(PictureCard c, DockEdge edge, {double? along}) {
    if (along == null) {
      for (final d in _docks) {
        if (d.edge == edge) {
          join(c, d);
          return d;
        }
      }
    }
    _unhook(c);
    final d = CardDock(edge, _clampAlong(edge, along ?? _alongOf(edge, _rectOf(c))), [c.id]);
    _docks.add(d);
    c.minimized = true;
    _changed();
    return d;
  }

  /// Puts [c] on the dock [d] (last), folded to its title.
  void join(PictureCard c, CardDock d) {
    if (!_docks.contains(d) || d.ids.contains(c.id)) return;
    _unhook(c);
    d.ids.add(c.id);
    c.minimized = true;
    _changed();
  }

  /// Takes [c] off its dock; it opens and floats at [at] (fractions), or where it was before docking.
  void undock(PictureCard c, {Offset? at}) {
    if (!isDocked(c)) return;
    _unhook(c);
    c.minimized = false;
    if (at != null) {
      final p = _toTable(at);
      c.pos = Offset(p.dx.clamp(-0.3, 0.95), p.dy.clamp(-0.1, 0.95));
    }
    _keepClear([c]);
    bringToFront(c);
  }

  void undockAll() {
    _undockAll();
    _changed();
  }

  /// Folds [c] to its title. A loose card docks on its nearest edge first: only docked cards fold.
  void minimize(PictureCard c) {
    if (!isDocked(c)) {
      dock(c, nearestEdge(_rectOf(c)));
      return;
    }
    c.minimized = true;
    _changed();
  }

  /// Opens a folded card where it is docked.
  void restore(PictureCard c) {
    if (!c.minimized) return;
    c.minimized = false;
    _changed();
  }

  void toggleMinimized(PictureCard c) => c.minimized ? restore(c) : minimize(c);

  /// The end of a drag. [at] is where the card now lies and [groups] where each dock is
  /// drawn (by its first card's id), as fractions of the overlay. Let go on a dock, the card
  /// joins it (on its own dock it stays put); against an edge it docks there; anywhere else
  /// it floats at [at], open. A card [leaving] its dock (dragged off it) does not go back
  /// onto it, nor onto a new dock on the same edge: it comes off.
  void drop(PictureCard c, Rect at, {Map<int, Rect> groups = const {}, bool leaving = false, bool meant = true}) {
    final own = dockOf(c);
    // Not meant as a dock (no fling, no hold at the edge): the card lies where it was let go,
    // partly off the table if that is where it is (owner, Dec 10: a photo table, not a filer).
    for (final d in meant ? [..._docks] : const <CardDock>[]) {
      if (leaving && d == own) continue;
      final r = groups[d.head];
      if (r == null || !_over(at, r)) continue;
      if (d.ids.contains(c.id)) {
        _changed();
      } else {
        join(c, d);
      }
      return;
    }
    final edge = meant ? _edgeAt(at) : null;
    if (edge != null && !(leaving && own?.edge == edge)) {
      dock(c, edge, along: _alongOf(edge, at));
      return;
    }
    if (isDocked(c)) {
      undock(c, at: at.topLeft);
    } else {
      final p = _toTable(at.topLeft);
      c.pos = Offset(p.dx.clamp(-0.3, 0.95), p.dy.clamp(-0.1, 0.95));
      _keepClear([c]);
      bringToFront(c);
    }
  }

  /// The end of a drag on a dock's grip: the whole dock moves as one. Let go on another dock,
  /// the two become one; anywhere else it docks on the nearest edge, where it was let go.
  void moveGroup(CardDock d, Rect at, {Map<int, Rect> groups = const {}}) {
    if (!_docks.contains(d)) return;
    for (final o in [..._docks]) {
      if (o == d) continue;
      final r = groups[o.head];
      if (r == null || !_over(at, r)) continue;
      o.ids.addAll(d.ids);
      _docks.remove(d);
      _changed();
      return;
    }
    final edge = nearestEdge(at);
    d
      ..edge = edge
      ..along = _clampAlong(edge, _alongOf(edge, at));
    _changed();
  }

  /// Moves [c] to place [index] on its own dock (0 is the first, which carries the grip).
  /// False when it is not docked or already there.
  bool moveInDock(PictureCard c, int index) {
    final d = dockOf(c);
    if (d == null) return false;
    final from = d.ids.indexOf(c.id);
    final to = index.clamp(0, d.ids.length - 1);
    if (from == to) return false;
    d.ids
      ..removeAt(from)
      ..insert(to, c.id);
    _changed();
    return true;
  }

  /// Where a card dragged along its dock will land: past every other card whose middle it
  /// has passed. [middles] are the other cards' middles in dock order (without the dragged
  /// one), [at] the dragged card's middle, all along the dock.
  static int dockSlot(List<double> middles, double at) => middles.where((m) => m < at).length;

  /// How far each card on a dock steps aside while the card at [from] is dragged toward
  /// place [to] (null: off the dock, nobody moves). The cards between close up behind it and
  /// open a gap of its height where it will land. [sizes] are the cards' heights, in order.
  static List<double> dockShifts(List<double> sizes, int from, int? to) {
    final out = List<double>.filled(sizes.length, 0);
    if (to == null || to == from) return out;
    final h = sizes[from];
    if (to > from) {
      for (var k = from + 1; k <= to; k++) {
        out[k] = -h;
      }
    } else {
      for (var k = to; k < from; k++) {
        out[k] = h;
      }
    }
    return out;
  }

  /// Docks every card on [edge] together, in their spoken order.
  void dockAll(DockEdge edge) {
    final list = inOrder;
    if (list.isEmpty) return;
    CardDock? d;
    for (final x in _docks) {
      if (x.edge == edge) d = x;
    }
    d ??= dock(list.first, edge);
    for (final c in list) {
      join(c, d);
    }
  }

  /// The edit tool's surface: the front card.
  PictureSurface? get surface {
    final c = front;
    return c == null || c.filesPath != null ? null : _CardSurface(this, c);
  }

  static const _numbers = {'first': 1, 'one': 1, 'second': 2, 'two': 2, 'third': 3, 'three': 3, 'fourth': 4, 'four': 4, 'fifth': 5, 'five': 5, 'sixth': 6, 'six': 6, 'last': -1};

  int? _which(String t) {
    // Ordinals first ("the second one"), then "picture 2" or "number two"; a bare "one"
    // ("another one like ...") is not a number.
    final m = RegExp(r'\b(first|second|third|fourth|fifth|sixth|last)\b').firstMatch(t) ??
        RegExp(r'\b(?:picture|number|card) (\d|one|two|three|four|five|six)\b').firstMatch(t) ??
        RegExp(r'\b(\d)\b').firstMatch(t);
    if (m == null) return null;
    final w = m.group(1)!;
    return int.tryParse(w) ?? _numbers[w];
  }

  PictureCard? _card(String t) {
    final list = inOrder;
    final numbered = RegExp(r'\b(?:first|second|third|fourth|fifth|sixth|last|\d)\b').hasMatch(t) ||
        RegExp(r'\b(?:picture|number|card) (?:one|two|three|four|five|six)\b').hasMatch(t);
    // "Close that", "close my picture", "close the current card": the one in front.
    if (!numbered && RegExp(r'\b(?:that|this|it|the front|my (?:picture|photo|image|card)|the (?:picture|photo|image|card)|current)\b').hasMatch(t)) return front;
    final n = _which(t);
    if (n == null || list.isEmpty) return null;
    if (n == -1) return list.last;
    return n >= 1 && n <= list.length ? list[n - 1] : null;
  }

  // ---- card commands, the same for every kind of card (haley_card_talk.dart) ---------------

  final talk = CardTalk();

  /// Words about deleting the phone photos on the table are not a card command (HaleyPhotoTrash).
  bool Function(String words)? deletesPhotos;

  /// The cards on this table as the shared card commands see them.
  List<CardRef> get cardRefs => [
        for (final c in inOrder)
          CardRef('l:${c.id}', c.filesPath == null ? 'picture' : 'file', docked: isDocked(c), folded: c.minimized, layer: true),
      ];

  /// The number shown on a card and spoken for it: counted among its own kind.
  int numberOf(PictureCard c) => inOrder.where((x) => (x.filesPath == null) == (c.filesPath == null)).toList().indexOf(c) + 1;

  String? get _frontKey => front == null ? null : 'l:${front!.id}';

  /// Does what [words] ask of the open cards, or answers null when they are about something else.
  /// Over other apps [panel] are the wake panel's own cards, [order] every card's key in the order
  /// it was opened and [top] the one in front; what those cards have to do comes back in
  /// [CardsDone.panel] for the panel to carry out.
  CardsDone? command(String words, {List<CardRef> panel = const [], List<String> order = const [], String? top, List<Rect> blocked = const [], bool coordinated = false}) {
    final was = _was();
    final marks = HaleyUndo.instance.marks;
    final done = _command(words, panel: panel, order: order, top: top, blocked: blocked, coordinated: coordinated);
    if (HaleyUndo.instance.marks == marks) _noteChange(was);
    return done;
  }

  CardsDone? _command(String words, {List<CardRef> panel = const [], List<String> order = const [], String? top, List<Rect> blocked = const [], bool coordinated = false}) {
    if (deletesPhotos?.call(words) ?? false) return null;
    // The Files list in front: "open the second one", "go up" mean that list, not a card (B25).
    // Card words (close, bigger, dock) are never list words, so they still come here.
    if (HaleyFilesView.showing && HaleyFilesView.words(FileRequest.plainAsk(words)) != null) return null;
    // The wake card uses this same synchronous board entry point. A docking
    // preference affects the board, not a particular card or a queued job.
    final normalized = words.toLowerCase().trim().replaceFirst(RegExp(r'[.!?]+$'), '');
    final messy = _messyAnswer(normalized);
    if (messy != null) return CardsDone(messy, const []);
    final all = [...cardRefs, ...panel];
    if (order.isNotEmpty) {
      int at(CardRef c) {
        final i = order.indexOf(c.key);
        return i < 0 ? order.length : i;
      }

      final was = {for (var i = 0; i < all.length; i++) all[i].key: i};
      all.sort((a, b) => at(a) != at(b) ? at(a) - at(b) : was[a.key]! - was[b.key]!);
    }
    final meant = CardTalk.likely(words);
    final plan = talk.plan(words, all, top ?? _frontKey) ?? (meant == null ? null : talk.plan(meant, all, top ?? _frontKey));
    if (plan == null) return null;
    if (plan.jobs.isEmpty) return CardsDone(plan.say ?? '', const []);
    // Nobody listed the panel's cards here: an All cards command tells the panel itself.
    if (!coordinated && panel.isEmpty && order.isEmpty && plan.jobs.length == 1 && plan.jobs.single.every) {
      final job = plan.jobs.single;
      final act = switch (job.act) { CardAct.close => AllCards.close, CardAct.dock => AllCards.dock, CardAct.undock => AllCards.undock, CardAct.organize => AllCards.organize, _ => null };
      if (act != null) {
        return CardsDone(allCards(act, edge: DockEdge.values.asNameMap()[job.edge] ?? DockEdge.left,
            layout: BoardLayout.values.asNameMap()[job.edge] ?? BoardLayout.grid), const []);
      }
    }
    if (coordinated && plan.jobs.length > 1 && plan.jobs.any((j) => j.act == CardAct.organize)) {
      return const CardsDone('Ask me to organize those cards separately so I can use their current positions.', []);
    }
    final done = <CardJob>[], there = <Map<String, Object?>>[], untouched = <CardJob, List<CardRef>>{};
    final extra = <String>[];
    for (final job in plan.jobs) {
      final no = <CardRef>[];
      String? edge = job.edge;
      CardDock? shared;
      // The live channel promises geometry and must refuse an incomplete plan.
      // A native-only legacy caller can still send the existing organize job.
      if (job.act == CardAct.organize &&
          (coordinated || (panel.isNotEmpty && panel.every((c) => c.bounds != null)))) {
        final layout = BoardLayout.values.asNameMap()[edge] ?? BoardLayout.grid;
        final placed = _arrangeAcross(job, all, layout, blocked);
        if (placed == null) {
          return const CardsDone('I could not fit those cards in the visible space. Nothing was rearranged.', []);
        }
        there.addAll(placed);
        done.add(job);
        continue;
      }
      if (job.act == CardAct.organize && job.cards.any((c) => c.layer)) {
        final layout = BoardLayout.values.asNameMap()[edge] ?? BoardLayout.grid;
        if (job.every) {
          arrange(layout);
        } else {
          final selected = {for (final c in cards.value) if (job.cards.any((ref) => ref.key == 'l:${c.id}')) c.id};
          if (!_arrangeSelected(layout, selected)) {
            return const CardsDone('Those cards do not fit without moving other cards. Nothing was rearranged.', []);
          }
        }
      }
      for (final ref in job.cards) {
        if (!ref.layer) {
          final can = switch (job.act) {
            CardAct.undock => ref.docked,
            CardAct.unfold => ref.folded,
            CardAct.duplicate => ref.copies,
            CardAct.play || CardAct.resume || CardAct.pause || CardAct.stop => const {'sound', 'song', 'audio'}.contains(ref.kind),
            _ => true,
          };
          if (!can) {
            no.add(ref);
            continue;
          }
          if (job.act == CardAct.dock) edge ??= DockEdge.left.name;
          there.add({'key': ref.key, 'act': job.act.name, 'edge': edge});
          continue;
        }
        final c = cards.value.where((x) => 'l:${x.id}' == ref.key).firstOrNull;
        if (c == null) {
          no.add(ref);
          continue;
        }
        switch (job.act) {
          case CardAct.close:
            close(c);
          case CardAct.open:
            if (c.minimized) restore(c);
            bringToFront(c);
            openRequest.value = inOrder.indexOf(c);
          case CardAct.front:
            bringToFront(c);
          case CardAct.back:
            sendToBack(c);
          case CardAct.bigger:
            zoom(c, c.scale * 1.5);
          case CardAct.smaller:
            zoom(c, c.scale * 0.67);
          case CardAct.reset:
            resetSize(c);
          case CardAct.dock:
            final to = DockEdge.values.asNameMap()[edge] ?? dockOf(c)?.edge ?? nearestEdge(_rectOf(c));
            edge = to.name;
            // Cards docked by one request share one dock, and "dock them all" uses the one there.
            if (job.cards.length > 1 && shared == null) shared = _docks.where((d) => d.edge == to).firstOrNull;
            if (shared != null) {
              join(c, shared);
            } else {
              shared = dock(c, to);
            }
          case CardAct.undock:
            isDocked(c) ? undock(c) : no.add(ref);
          case CardAct.fold:
            minimize(c);
            if (job.cards.length == 1) edge = dockOf(c)?.edge.name;
          case CardAct.unfold:
            c.minimized ? restore(c) : no.add(ref);
          case CardAct.duplicate:
            final copy = duplicate(c);
            if (job.cards.length == 1) extra.add('; the copy is picture ${numberOf(copy)}.');
          case CardAct.organize: // laid out together, above
            break;
          case CardAct.play || CardAct.resume || CardAct.pause || CardAct.stop: // a picture makes no sound
            no.add(ref);
        }
      }
      final went = CardJob(job.act, job.cards, edge: edge, every: job.every, deleted: job.deleted);
      done.add(went);
      if (no.isNotEmpty) untouched[went] = no;
    }
    var say = CardTalk.tell(done, all, untouched: untouched);
    if (extra.length == 1 && done.length == 1) say = say.replaceFirst(RegExp(r'\.$'), extra.single);
    return CardsDone(say, there, quiet: done.any((j) => j.act == CardAct.play || j.act == CardAct.resume));
  }

  // "show my last four pictures", "my latest pictures as cards": a count or "last" is
  // needed, so plain "show my pictures" stays the numbered library list.
  static final _show = RegExp(r'\b(?:show|open|bring up|pull up|put up|lay out)\b.*\b(?:last|latest|recent|newest)\s*(\d+|two|three|four|five|six)?\s*(pictures|photos|images|picture|photo|image)\b');
  // Only cede a catalog/launcher request when the table itself is the target.
  // A picture or shortcut called "work table" still belongs to its own catalog.
  static bool requestsTable(String text) {
    final t = text.toLowerCase().trim().replaceFirst(RegExp(r'[.!?]+$'), '');
    final target = _table.firstMatch(t);
    if (target == null || target.end != t.length) return false;
    return _tablePrefix.hasMatch(t.substring(0, target.start).replaceAll(RegExp(r'\s+'), ' '));
  }

  static final _tablePrefix = RegExp(
    r"^(?:(?:please|can you|could you|would you) )?(?:(?:show(?: me)?|open|bring up|pull up|put up|lay out|launch) )?(?:(?:my|the|your|haley['’]?s) )?$",
  );

  static final _table = RegExp(r'\b(?:pictures? as cards|picture (?:work ?)?table|work ?table)\b');

  /// Whether the board takes this turn: "show my last four pictures" or "open my
  /// picture table" any time; the rest only while cards are on screen.
  /// Everyday words for docking (sweep, Dec 8): "move the card to the left" docks it there,
  /// "bring back the card" opens a folded card again.
  static String _plainDock(String t) {
    // Owner's phone, Dec 10: "doc pictures to the right" (dock, misheard), "pictures right",
    // "all my pictures on the right" (no verb), "close my gallery" (the pictures on the table).
    if (RegExp(r'\b(?:pictures?|photos?|images?|cards?|left|right|top|bottom)\b').hasMatch(t)) {
      t = t.replaceFirstMapped(RegExp(r'^(un)?doc\b'), (m) => '${m[1] ?? ''}dock');
    }
    t = t.replaceFirst(RegExp(r'^(?:get rid of|take (?:away|off|down)|lose) '), 'close ');
    // "My last picture", said alone, shows it.
    if (RegExp(r'^(?:my |the )?(?:last|latest|newest)(?: \w+)? (?:pictures?|photos?|images?)$').hasMatch(t)) return 'show $t';
    final bare = RegExp(r'^(?:all (?:of )?)?(?:my |the |these |those )?(?:pictures|photos|images|cards) (?:(?:on|to|at) (?:the )?)?(left|right|top|bottom)(?: side| edge)?$').firstMatch(t);
    if (bare != null) return 'dock all the pictures ${bare[1]}';
    t = t.replaceFirstMapped(RegExp(r'^(close|hide|dismiss|clear|put away) (?:my |the )?gallery$'), (m) => '${m[1]} all the pictures');
    final m = RegExp(r'^(?:move|put|send|snap|stick) (?:the |this |that |my )?(card|cards|picture|pictures|one|it|them|all(?: the)? (?:cards|pictures)|(?:first|second|third|fourth|fifth|last) (?:one|card|picture))(?: over)? (?:to|on|at) the (left|right)(?: side| edge)?$|^(?:move|put|send|snap|stick) (?:the |this |that |my )?(card|cards|picture|pictures|one|it|them) (?:to|on|at) the (top|bottom) (?:side|edge)$')
        .firstMatch(t);
    // "The card" with no number is the one in front.
    String one(String w) => const {'card', 'picture', 'one'}.contains(w) ? 'it' : w;
    if (m != null) return 'dock ${one((m[1] ?? m[3])!)} ${m[2] ?? m[4]}';
    final back = RegExp(r'^(?:bring back|restore|open up|reopen) (?:the |this |that |my )?(card|picture|one|it|(?:first|second|third|fourth|fifth|last) (?:one|card|picture))$').firstMatch(t);
    if (back != null) return 'unfold ${one(back[1]!)}';
    return t;
  }

  static final _otherThings = RegExp(
      r'\b(?:recordings?|songs?|music|videos?|files?|folders?|documents?|alarms?|timers?|messages?|texts?|e-?mails?|reminders?|meetings?|apps?|pandora|volume)\b');

  bool wants(String text) {
    if (deletesPhotos?.call(text) ?? false) return false;
    // The Files list in front takes its own words (the wake card asks here first; B25).
    if (HaleyFilesView.showing && HaleyFilesView.words(FileRequest.plainAsk(text)) != null) return false;
    if (_wants(text)) return true;
    final meant = CardTalk.likely(text);
    return showing && meant != null && _wants(meant);
  }

  bool _wants(String text) {
    if (HaleyPictureEditor.scopeCommand(text)) return false;
    final t = _plainDock(text.toLowerCase().trim().replaceFirst(RegExp(r'[.!?]+$'), ''));
    if (_show.hasMatch(t) || _table.hasMatch(t)) return true;
    if (_messy.hasMatch(t.replaceAll("'", ''))) return true;
    // An All cards command is taken even with no picture cards: the wake panel's own cards
    // (sound, recording, queue) follow it, and with none at all Haley says so.
    if (allCardsCommand.hasMatch(t)) return true;
    if (!showing) return false;
    if (talk.wants(t, cardRefs, _frontKey)) return true;
    // "What is picture number 3", "describe the second one": a question about a card on the table.
    if (_about.hasMatch(t) && _card(t) != null) return true;
    // Other things the owner may be talking about while the table is open.
    if (_otherThings.hasMatch(t)) return false;
    return RegExp(r'\b(?:side by side|next to each other|in a row|line them up|stack|pile|cascade|spread (?:them )?out|in a grid|tidy (?:them|up))\b').hasMatch(t) ||
        _organizeWords.hasMatch(t) ||
        _reorderWords.hasMatch(t) ||
        _dockWords.hasMatch(t) ||
        _foldWords.hasMatch(t) ||
        RegExp(r'\b(?:enlarge|bigger|larger|shrink|smaller)\b.*\b(?:one|picture|card)\b').hasMatch(t) ||
        RegExp(r'\b(?:close|hide|remove|delete|dismiss|put away)\b.*\b(?:one|picture|pictures|card|cards|all|them|that|this|it)\b').hasMatch(t) ||
        RegExp(r'\b(?:bring|move|send|put)\b.*\b(?:front|forward|top|back|behind|bottom)\b').hasMatch(t) ||
        RegExp(r'\b(?:duplicate|copy|reset)\b.*\b(?:one|picture|card|that|this|it|size)\b').hasMatch(t) ||
        RegExp(r'\b(?:make another|another one like|regenerate|redo)\b').hasMatch(t) ||
        RegExp(r'\b(?:open|full screen|enlarge|zoom in on)\b.*\b(?:one|picture|card|that|this|it)\b').hasMatch(t);
  }

  /// "Dock all the cards on the right", "undock every card", "organize the cards by type",
  /// "arrange all cards side by side", "close all my cards": an All cards command.
  static final allCardsCommand = RegExp(
      r'\b(?:close|clear|hide|dismiss|dock|undock|organi[sz]e|arrange|sort|group|stack|line up|tidy)\b.*\b(?:all|every|each)?\s*(?:the |my |of the |of my )?cards?\b');

  // "Organize the cards by type", "sort them newest first", "arrange the cards by time".
  static final _organizeWords = RegExp(
      r'\b(?:organi[sz]e|arrange|sort|group|lay out)\b.*\b(?:them|these|those|cards?|pictures?|everything|all|type|kind|time|date|newest|latest|grid|list|row|stack|cascade)\b');

  /// Organize by voice: by type, by time (newest first), a grid, side by side, a stack.
  String? _organizeAnswer(String t) {
    if (RegExp(r'\b(?:type|kind)\b').hasMatch(t)) return allCards(AllCards.organize, layout: BoardLayout.byType);
    if (RegExp(r'\b(?:time|date|newest|latest|recent)\b').hasMatch(t)) return allCards(AllCards.organize, layout: BoardLayout.byTime);
    if (RegExp(r'\b(?:side by side|in a row|row)\b').hasMatch(t)) return allCards(AllCards.organize, layout: BoardLayout.sideBySide);
    if (RegExp(r'\b(?:stack|cascade|pile)\b').hasMatch(t)) return allCards(AllCards.organize, layout: BoardLayout.stack);
    return allCards(AllCards.organize);
  }

  // "Dock it on the left", "undock them", "dock the second one": a card or an edge must be
  // named, so "hide the dock" is left alone.
  static final _dockWords = RegExp(r'\b(?:dock|undock)\b.*\b(?:one|picture|pictures|card|cards|all|them|that|this|it|left|right|top|bottom|side|edge)\b');

  // "Move the second card to the top of the dock", "move it down the dock".
  static final _reorderWords = RegExp(r'\b(?:move|put|drag|bring|send|take)\b.*\b(?:top|bottom|start|end|front|back|up|down|higher|lower)\b.*\bdock\b');

  /// Moving a card along its dock by voice.
  String _reorderAnswer(String t) {
    final c = _card(t);
    if (c == null) return CardTalk.askWhich;
    final n = inOrder.indexOf(c) + 1;
    final d = dockOf(c);
    if (d == null) return 'Picture $n is not docked.';
    final at = d.ids.indexOf(c.id), last = d.ids.length - 1;
    final to = (RegExp(r'\b(?:top|start|front)\b').hasMatch(t)
            ? 0
            : RegExp(r'\b(?:bottom|end|back)\b').hasMatch(t)
                ? last
                : RegExp(r'\b(?:up|higher)\b').hasMatch(t)
                    ? at - 1
                    : at + 1)
        .clamp(0, last);
    String where(int i) => i == 0 ? 'at the top of the dock' : i == last ? 'at the bottom of the dock' : 'number ${i + 1} on the dock';
    if (!moveInDock(c, to)) return 'Picture $n is already ${where(at)}.';
    return 'Picture $n is ${where(to)}.';
  }

  // "Minimize the second one", "fold it", "open that one up again": only for a card.
  static final _foldWords = RegExp(r'\b(?:minimi[sz]e|fold|collapse|unfold|unminimi[sz]e)\b.*\b(?:one|picture|card|cards|that|this|it)\b');

  static DockEdge? _spokenEdge(String t) => switch (RegExp(r'\b(left|right|top|bottom)\b').firstMatch(t)?.group(1)) {
        'left' => DockEdge.left,
        'right' => DockEdge.right,
        'top' => DockEdge.top,
        'bottom' => DockEdge.bottom,
        _ => null,
      };

  static String _edgeName(DockEdge e) => switch (e) {
        DockEdge.left => 'on the left',
        DockEdge.right => 'on the right',
        DockEdge.top => 'at the top',
        DockEdge.bottom => 'at the bottom',
      };

  /// Docking by voice: dock, undock, fold to the title, open again.
  String? _dockAnswer(String t) {
    final all = RegExp(r'\b(?:all|them|these|those|everything|pictures|photos|images|cards)\b').hasMatch(t);
    if (RegExp(r'\bundock\b').hasMatch(t)) {
      if (all) return allCards(AllCards.undock);
      final c = _card(t);
      if (c == null) return CardTalk.askWhich;
      final n = inOrder.indexOf(c) + 1;
      if (!isDocked(c)) return 'Picture $n is not docked.';
      undock(c);
      return 'Undocked picture $n.';
    }
    if (RegExp(r'\b(?:unfold|unminimi[sz]e)\b').hasMatch(t)) {
      final c = _card(t);
      if (c == null) return CardTalk.askWhich;
      final n = inOrder.indexOf(c) + 1;
      if (!c.minimized) return 'Picture $n is already open.';
      restore(c);
      return 'Picture $n is open on its dock.';
    }
    if (RegExp(r'\bdock\b').hasMatch(t)) {
      final edge = _spokenEdge(t);
      if (all) return allCards(AllCards.dock, edge: edge ?? DockEdge.left);
      final c = _card(t);
      if (c == null) return CardTalk.askWhich;
      final d = dock(c, edge ?? dockOf(c)?.edge ?? nearestEdge(_rectOf(c)));
      return 'Docked picture ${inOrder.indexOf(c) + 1} ${_edgeName(d.edge)}.';
    }
    // Minimize, fold, collapse.
    final c = _card(t);
    if (c == null) return CardTalk.askWhich;
    minimize(c);
    return 'Picture ${inOrder.indexOf(c) + 1} is folded to its title ${_edgeName(dockOf(c)!.edge)}.';
  }

  static final _about = RegExp(
      r"^(?:hey haley,? )?(?:what(?:'s| is| are| was)|what does|what do you see|who(?:'s| is)|describe|tell me about|tell me what|explain|read)\b.*"
      r"\b(?:picture|photo|image|card|number|one|first|second|third|fourth|fifth|sixth|last|that|this|it)\b");

  /// The same for a picture she was handed (haley_captures.dart).
  Future<String> lookAt(PictureCard c, String question, {
    bool Function()? stillActive, bool allowOnlineReview = false,
  }) => _answerAbout(c, question, stillActive: stillActive, allowOnlineReview: allowOnlineReview);

  /// A question about one card: the vision model looks at it; without it, what it was made from.
  Future<String> _answerAbout(PictureCard c, String text, {
    bool Function()? stillActive, bool allowOnlineReview = false,
  }) async {
    const gone = 'That picture changed or closed. Choose it again.';
    const unlock = 'Unlock your phone to read a picture.';
    final pixels = c.bytes;
    bool current() => stillActive?.call() != false && cards.value.contains(c) &&
        !c.minimized && c.filesPath == null && identical(c.bytes, pixels);
    Future<String?> blocked() async {
      if (HaleyExperience.locked) return unlock;
      if (!current()) return gone;
      final allowed = await HaleyPhotoSearch.mayReadDisplayedPhoto(pixels);
      if (HaleyExperience.locked) return unlock;
      if (!current()) return gone;
      return allowed ? null : "I can't read that photo with the current access.";
    }
    if (await blocked() case final reason?) return reason;
    final n = inOrder.indexOf(c) + 1;
    final from = c.prompt.trim().isEmpty || c.prompt == 'Picture' ? '' : ' It was made from: ${c.prompt}.';
    final look = describe;
    if (look != null) {
      try {
        final said = (await look(pixels, 'The owner asks about this picture: "$text". Answer in one to three short spoken sentences about what the picture shows.')).trim();
        if (await blocked() case final reason?) return reason;
        if (said.isNotEmpty) return 'Picture $n: $said';
      } on HaleyVisionRequirement catch (e) {
        if (await blocked() case final reason?) return reason;
        final online = onlineReview;
        if (allowOnlineReview && online != null && identical(front, c)) {
          final reply = await online(pixels, text, () => current() && identical(front, c) && !HaleyExperience.locked);
          if (await blocked() case final reason?) return reason;
          if (!identical(front, c)) return gone;
          if (reply != null) return reply;
        }
        return e.words;
      } on Object {
        // Inference itself failed: the current grant still governs the reply.
        if (await blocked() case final reason?) return reason;
      }
    }
    if (HaleyExperience.locked) return unlock;
    if (!current()) return gone;
    return from.isEmpty
        ? 'Picture $n is one from your library. I cannot look at pictures right now, and it has no description saved.'
        : 'Picture $n.$from I could not look at it just now, so that is its description, not what I see.';
  }

  /// [allowOnlineReview]: the wake card's layer, where an unavailable picture model can lead
  /// into its own one-photo review (HaleyWakePhotoReview).
  Future<String?> answer(String text, {bool allowOnlineReview = false}) async {
    if (!_wants(text)) text = CardTalk.likely(text) ?? text;
    final t = _plainDock(text.toLowerCase().trim().replaceFirst(RegExp(r'[.!?]+$'), ''));
    return (_show.hasMatch(t) || _table.hasMatch(t) ? null : command(t)?.say) ??
        await answerLoosely(text, allowOnlineReview: allowOnlineReview);
  }

  /// The ways of asking that are only about this table: organizing, the dock's order, questions
  /// about a picture, the newest pictures.
  Future<String?> answerLoosely(String text, {bool Function()? stillActive, bool allowOnlineReview = false}) async {
    final was = _was();
    final marks = HaleyUndo.instance.marks;
    final said = await _answerLoosely(text, stillActive, allowOnlineReview);
    if (HaleyUndo.instance.marks == marks) _noteChange(was);
    return said;
  }

  Future<String?> _answerLoosely(String text, bool Function()? stillActive, [bool allowOnlineReview = false]) async {
    final t = _plainDock(text.toLowerCase().trim().replaceFirst(RegExp(r'[.!?]+$'), ''));
    if (showing && !_show.hasMatch(t) && !_table.hasMatch(t) && _about.hasMatch(t)) {
      final c = _card(t);
      if (c?.filesPath != null) return 'This is the Files card, showing ${HaleyFilesView.instance.path}.';
      if (c != null) return _answerAbout(c, text, stillActive: stillActive, allowOnlineReview: allowOnlineReview);
    }
    final m = _show.firstMatch(t);
    if (m != null || _table.hasMatch(t)) {
      final word = m?.group(1);
      final one = m != null && !(m.group(2) ?? '').endsWith('s');
      final n = (int.tryParse(word ?? '') ?? _numbers[word] ?? (one ? 1 : 4)).clamp(1, 6);
      if (stillActive?.call() == false) return null;
      final got = await recent(n);
      if (stillActive?.call() == false) return null;
      if (got.isEmpty) return 'There are no pictures in your library yet. Say "make a picture of" something.';
      final was = _was();
      closeAll();
      add(got);
      _noteChange(was, instead: true);
      return got.length == 1 ? 'Here is your newest picture.' : 'Here are your ${got.length} newest pictures. Drag them around, or tap one to open it.';
    }
    if (_reorderWords.hasMatch(t)) return _reorderAnswer(t);
    if (_organizeWords.hasMatch(t)) {
      final said = _organizeAnswer(t);
      if (said != null) return said;
    }
    final messy = _messyAnswer(t);
    if (messy != null) return messy;
    if (_dockWords.hasMatch(t) || _foldWords.hasMatch(t)) {
      final said = _dockAnswer(t);
      if (said != null) return said;
    }
    if (RegExp(r'\b(?:enlarge|bigger|larger|shrink|smaller)\b').hasMatch(t)) {
      final c = _card(t);
      if (c == null) return CardTalk.askWhich;
      final bigger = RegExp(r'\b(?:enlarge|bigger|larger)\b').hasMatch(t);
      zoom(c, c.scale * (bigger ? 1.5 : 0.67));
      return '${bigger ? 'Bigger' : 'Smaller'}: picture ${inOrder.indexOf(c) + 1}.';
    }
    if (RegExp(r'\b(?:side by side|next to each other|in a row|line them up)\b').hasMatch(t)) {
      return allCards(AllCards.organize, layout: BoardLayout.sideBySide);
    }
    if (RegExp(r'\b(?:stack|pile|cascade)\b').hasMatch(t)) {
      return allCards(AllCards.organize, layout: BoardLayout.stack);
    }
    if (RegExp(r'\b(?:spread (?:them )?out|in a grid|tidy (?:them|up))\b').hasMatch(t)) {
      allCards(AllCards.organize);
      return 'Spread out.';
    }
    if (RegExp(r'\b(?:close|hide|remove|delete|dismiss|put away)\b').hasMatch(t)) {
      if (RegExp(r'\b(?:all|them|everything|the pictures|the cards)\b').hasMatch(t)) return allCards(AllCards.close);
      final c = _card(t);
      if (c == null) return CardTalk.askWhich;
      final n = inOrder.indexOf(c) + 1;
      close(c);
      return t.contains('delete') ? 'Took picture $n off the table. It is still in your picture library; delete it there in Generated images.' : 'Closed picture $n.';
    }
    if (RegExp(r'\b(?:make another|another one like|regenerate|redo)\b').hasMatch(t)) {
      final c = _card(t) ?? front;
      if (c == null || makeAnother == null) return 'I cannot make another one from here.';
      return makeAnother!(c.prompt);
    }
    if (RegExp(r'\b(?:duplicate|copy)\b').hasMatch(t)) {
      final c = _card(t);
      if (c == null) return CardTalk.askWhich;
      final n = inOrder.indexOf(c) + 1;
      duplicate(c);
      return 'Copied picture $n; the copy is picture ${inOrder.length}.';
    }
    if (RegExp(r'\breset\b').hasMatch(t)) {
      final c = _card(t);
      if (c == null) return CardTalk.askWhich;
      resetSize(c);
      return 'Picture ${inOrder.indexOf(c) + 1} is back to its normal size.';
    }
    if (RegExp(r'\b(?:bring|move|send|put)\b').hasMatch(t)) {
      final c = _card(t);
      if (c == null) return CardTalk.askWhich;
      if (RegExp(r'\b(?:back|behind|bottom)\b').hasMatch(t)) {
        sendToBack(c);
        return 'Picture ${inOrder.indexOf(c) + 1} is at the back.';
      }
      bringToFront(c);
      return 'Picture ${inOrder.indexOf(c) + 1} is in front.';
    }
    final c = _card(t);
    if (c == null) return CardTalk.askWhich;
    bringToFront(c);
    openRequest.value = inOrder.indexOf(c);
    return 'Opening picture ${inOrder.indexOf(c) + 1}.';
  }
}

/// What the card commands did: what to say, and what the wake panel's own cards have to do.
class CardsDone {
  const CardsDone(this.say, this.panel, {this.quiet = false});

  /// A sound starts: what she did is shown, not said over it.
  final bool quiet;
  final String say;
  final List<Map<String, Object?>> panel;
}

class _CardSurface implements PictureWorkSurface {
  _CardSurface(this.board, this.card);
  final HaleyPictureBoard board;
  final PictureCard card;
  @override
  Uint8List? get bytes => card.bytes;
  @override
  String get label => card.label;
  @override
  Object get editIdentity => card;

  @override
  Future<bool> saveNamedCopy(Uint8List bytes, String name) async =>
      board.cards.value.contains(card) && identical(card.bytes, bytes) && await board.keep(bytes, name);

  @override
  bool compareWithOriginal(Uint8List bytes, String label) {
    if (!board.cards.value.contains(card) || card.minimized) return false;
    final list = [...board.cards.value];
    var original = board._compareCards[card];
    if (original == null || !list.contains(original) || !identical(original.bytes, bytes)) {
      original = PictureCard(board._next++, bytes, 'Original: $label', const Offset(0.02, 0.25));
      board._compareCards[card] = original;
      list.add(original);
    }
    board._unhook(original);
    board._unhook(card);
    original
      ..minimized = false
      ..scale = 1
      ..pos = const Offset(0.02, 0.25);
    card
      ..scale = 1
      ..pos = const Offset(0.52, 0.25);
    board._set([...list.where((c) => c != card && c != original), original, card]);
    return true;
  }

  @override
  Future<PictureReplacement> replace(Uint8List bytes, String label, {bool keep = true}) async {
    final before = card.bytes;
    bool current() => !HaleyExperience.locked && identical(board.front, card) &&
        !card.minimized && card.filesPath == null && identical(card.bytes, before);
    if (!current()) return PictureReplacement.unconfirmed;
    if (keep && !await board.keep(bytes, label)) return PictureReplacement.unconfirmed;
    if (!current()) return keep ? PictureReplacement.keptOffscreen : PictureReplacement.unconfirmed;
    card
      ..bytes = bytes
      ..label = label;
    board._set([...board.cards.value]);
    return PictureReplacement.shown;
  }
}
