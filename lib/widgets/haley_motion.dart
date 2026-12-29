import 'package:flutter/material.dart';

import '../theme/app_theme.dart';

/// One item of a list taking its place: it rises and fades in when it is new, or when its key
/// is, and stands still with reduced motion. Give it a key that is the item's own.
class HaleyArrives extends StatefulWidget {
  const HaleyArrives({super.key, this.order = 0, required this.child});

  /// Its place on the page when a whole list opens: each starts a moment after the one above.
  final int order;
  final Widget child;

  @override
  State<HaleyArrives> createState() => _HaleyArrivesState();
}

class _HaleyArrivesState extends State<HaleyArrives> with SingleTickerProviderStateMixin {
  late final _c = AnimationController(vsync: this);
  late final Animation<double> _in;
  bool _started = false;

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    if (_started) {
      if (MediaQuery.disableAnimationsOf(context)) _c.value = 1;
      return;
    }
    _started = true;
    // A line met by scrolling was there already.
    final met = context.findAncestorStateOfType<ScrollableState>()?.position.isScrollingNotifier.value ?? false;
    final whole = met ? Duration.zero : HaleyDesign.motion(context);
    final wait = 40 * widget.order.clamp(0, 6);
    final all = whole.inMilliseconds + wait;
    _in = CurvedAnimation(parent: _c, curve: Interval(whole == Duration.zero ? 0 : wait / all, 1, curve: Curves.easeOutCubic));
    if (whole == Duration.zero) {
      _c.value = 1;
    } else {
      _c.duration = Duration(milliseconds: all);
      _c.forward();
    }
  }

  @override
  void dispose() {
    _c.dispose();
    super.dispose();
  }

  // The height is right from the start, so what is under a finger never moves.
  @override
  Widget build(BuildContext context) => FadeTransition(
        opacity: _in,
        child: SlideTransition(position: Tween(begin: const Offset(0, 0.12), end: Offset.zero).animate(_in), child: widget.child),
      );
}

/// A list whose lines arrive, and close up when they are taken away, instead of jumping.
class HaleyMovingList<T> extends StatefulWidget {
  const HaleyMovingList({super.key, required this.items, required this.id, required this.line});
  final List<T> items;
  final Object Function(T item) id;
  final Widget Function(BuildContext context, T item) line;

  @override
  State<HaleyMovingList<T>> createState() => _HaleyMovingListState<T>();
}

class _HaleyMovingListState<T> extends State<HaleyMovingList<T>> {
  late List<(Object, T, bool)> _lines = [for (final i in widget.items) (widget.id(i), i, true)];

  @override
  void didUpdateWidget(HaleyMovingList<T> old) {
    super.didUpdateWidget(old);
    final next = [for (final i in widget.items) (widget.id(i), i, true)];
    final here = next.map((l) => l.$1).toSet();
    // What was taken away stays where it stood until it has closed.
    final moves = HaleyDesign.motion(context) != Duration.zero;
    for (final (at, l) in _lines.indexed) {
      if (moves && !here.contains(l.$1)) next.insert(at.clamp(0, next.length), (l.$1, l.$2, false));
    }
    _lines = next;
  }

  @override
  Widget build(BuildContext context) => ListView.builder(
        shrinkWrap: true,
        itemCount: _lines.length,
        itemBuilder: (context, i) {
          final (id, item, stays) = _lines[i];
          return TweenAnimationBuilder<double>(
            key: ValueKey(id),
            tween: Tween(begin: 1, end: stays ? 1 : 0),
            duration: HaleyDesign.motion(context),
            curve: Curves.easeInOutCubic,
            onEnd: stays ? null : () => setState(() => _lines.removeWhere((l) => l.$1 == id && !l.$3)),
            builder: (_, open, child) => ClipRect(
              child: Align(
                alignment: Alignment.topCenter,
                heightFactor: open,
                child: Opacity(opacity: open, child: child),
              ),
            ),
            child: IgnorePointer(
              ignoring: !stays,
              child: ExcludeSemantics(excluding: !stays, child: HaleyArrives(order: i, child: widget.line(context, item))),
            ),
          );
        },
      );
}
