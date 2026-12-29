import 'package:flutter/material.dart';

/// Keeps every page where the owner left it (owner, Dec 12: "when you go backwards, you always
/// want to go back where you came from").
///
/// A page that draws a spinner, a guide or anything else for a moment loses its list, and the
/// list that comes back starts at the top. This stands once above all pages and puts it back, so
/// no page has to remember to. The place belongs to the open page: one opened afresh starts at
/// its top. A list counts as the same one when it stands in the same spot of the same page and
/// begins with the same words, so the next step of a guide, or another item's page, is left alone.
class HaleyPlace extends StatefulWidget {
  const HaleyPlace({super.key, required this.child});
  final Widget child;

  @override
  State<HaleyPlace> createState() => _HaleyPlaceState();
}

class _Spot {
  double at = 0;
  String? top;
  ScrollableState? list;
}

class _HaleyPlaceState extends State<HaleyPlace> {
  final _pages = Expando<Map<String, _Spot>>('places');
  final _known = Expando<_Spot>('lists');

  /// Lists still on their way back to a place: a long list only knows its length bit by bit.
  final _returning = Expando<double>('returning');

  static ScrollableState? _list(BuildContext? c) {
    if (c == null || !c.mounted) return null;
    return c.findAncestorStateOfType<ScrollableState>();
  }

  /// Where the list stands in its page, from the page down, and the page itself.
  static (Object, String)? _where(ScrollableState list) {
    final route = ModalRoute.of(list.context);
    if (route == null) return null;
    final path = StringBuffer();
    var text = false;
    list.context.visitAncestorElements((e) {
      final w = e.widget;
      if (w is EditableText) text = true;
      if (text || w is ModalBarrier || w.runtimeType.toString() == '_ModalScope<dynamic>' || e is StatefulElement && e.state is OverlayState) return false;
      path.write('${w.runtimeType}');
      if (w.key case final ValueKey<Object?> k) path.write('#${k.value}');
      final slot = e.slot;
      if (slot is int) path.write('@$slot');
      if (slot is IndexedSlot) path.write('@${slot.index}');
      path.write('/');
      return true;
    });
    return text ? null : (route, '$path');
  }

  /// The first words in the list.
  static String? _top(ScrollableState list) {
    String? found;
    void look(Element e) {
      if (found != null) return;
      final w = e.widget;
      if (w is Text) {
        found = w.data ?? w.textSpan?.toPlainText();
      } else {
        e.visitChildren(look);
      }
    }

    list.context.visitChildElements(look);
    return found;
  }

  bool _metrics(ScrollMetricsNotification n) {
    if (n.metrics.axis != Axis.vertical) return false;
    final list = _list(n.context);
    if (list == null || !list.mounted) return false;
    if (_known[list] == null) {
      final where = _where(list);
      if (where == null) return false;
      final spots = _pages[where.$1] ??= {};
      final spot = spots[where.$2] ??= _Spot();
      final before = spot.list;
      final top = _top(list);
      _known[list] = spot;
      // The list that was here is gone, and this one begins as it did.
      if (before != null && !before.mounted && spot.at > 0 && top != null && top == spot.top && list.position.pixels <= 0) {
        _returning[list] = spot.at;
      } else {
        spot.at = list.position.pixels;
      }
      spot
        ..list = list
        ..top = top;
    }
    _goOn(list);
    return false;
  }

  void _goOn(ScrollableState list) {
    final to = _returning[list];
    if (to == null) return;
    final p = list.position;
    if (!p.hasContentDimensions) return;
    final reach = to.clamp(p.minScrollExtent, p.maxScrollExtent);
    if (reach == to) _returning[list] = null;
    if ((p.pixels - reach).abs() > 0.5) p.jumpTo(reach);
  }

  bool _scrolled(ScrollNotification n) {
    if (n.metrics.axis != Axis.vertical) return false;
    final list = _list(n.context);
    final spot = list == null ? null : _known[list];
    if (list == null || spot == null) return false;
    // The owner's own finger always wins.
    if (n is ScrollStartNotification && n.dragDetails != null) _returning[list] = null;
    if (_returning[list] == null && identical(spot.list, list)) spot.at = n.metrics.pixels;
    return false;
  }

  @override
  Widget build(BuildContext context) => NotificationListener<ScrollMetricsNotification>(
        onNotification: _metrics,
        child: NotificationListener<ScrollNotification>(onNotification: _scrolled, child: widget.child),
      );
}
