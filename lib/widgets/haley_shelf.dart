import 'dart:async';

import '../theme/app_theme.dart';
import 'package:flutter/gestures.dart';
import 'package:flutter/physics.dart';
import 'package:flutter/services.dart';
// The pull-up shelf (layout A): Haley's screen stays the only screen, and every other
// feature is one swipe up. Sections first, then that section's controls, in the same sheet.
import '../theme/haley_look.dart';
import 'package:flutter/material.dart';

import '../services/haley_app_control.dart';
import '../services/haley_shelf_catalog.dart';
import 'haley_motion.dart';

class HaleyShelf extends StatefulWidget {
  const HaleyShelf({
    super.key,
    required this.openPage,
    required this.say,
    this.sections = haleyShelf,
  });

  /// Opens one of Haley's own pages (the home screen's own opener, shared with voice).
  final Future<bool> Function(AppPage page) openPage;

  /// Sends a request down the typed route.
  final void Function(String request) say;

  final List<ShelfSection> sections;

  static const closed = 0.075;
  static double resting(double height) =>
      height <= 0 ? closed : (HaleyDesign.touch / height).clamp(closed, 0.5);

  static const open = 0.62;
  static const full = 0.92;

  @override
  State<HaleyShelf> createState() => HaleyShelfState();
}

class HaleyShelfState extends State<HaleyShelf> with SingleTickerProviderStateMixin {
  static Color get _cyan => haleyAccent;
  static const _panel = Color(0xF2090E17);

  final _sheet = DraggableScrollableController();
  ShelfSection? _section;

  double _rest = HaleyShelf.closed;
  bool get isOpen => _sheet.isAttached && _sheet.size > _rest + 0.02;

  @override
  void initState() {
    super.initState();
    _spring = AnimationController.unbounded(vsync: this)
      ..addListener(() {
        if (_sheet.isAttached) _sheet.jumpTo(_spring.value.clamp(_rest, HaleyShelf.full));
      });
  }

  @override
  void dispose() {
    _spring.dispose();
    _sheet.dispose();
    super.dispose();
  }

  Future<void> _moveTo(double size, [double velocity = 0]) async {
    if (!_sheet.isAttached) return;
    if (HaleyDesign.motion(context) == Duration.zero) {
      _sheet.jumpTo(size);
      return;
    }
    final done = Completer<void>();
    _spring.value = _sheet.size;
    _spring.animateWith(SpringSimulation(_feel, _sheet.size, size, velocity, snapToEnd: true))
        .whenCompleteOrCancel(done.complete);
    await done.future;
  }

  /// A finger lets go: the shelf carries on at the speed it had and settles at the nearest stop
  /// in that direction. While it moves a finger can take it again at any point.
  static final _feel = SpringDescription.withDampingRatio(mass: 1, stiffness: 320, ratio: 0.74);
  late final AnimationController _spring;
  VelocityTracker? _speed;

  void _held(PointerDownEvent e) {
    _spring.stop();
    _speed = VelocityTracker.withKind(e.kind)..addPosition(e.timeStamp, e.position);
  }

  void _released(double height) {
    final up = -(_speed?.getVelocity().pixelsPerSecond.dy ?? 0) / height;
    _speed = null;
    // After the sheet's own answer to the release, which this one takes the place of.
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted || !_sheet.isAttached || _speed != null || _spring.isAnimating) return;
      final stops = [_rest, HaleyShelf.open, HaleyShelf.full];
      final size = _sheet.size;
      if (stops.any((s) => (s - size).abs() < 0.002)) return;
      final heading = size + up * 0.18;
      stops.sort((a, b) => (a - heading).abs().compareTo((b - heading).abs()));
      unawaited(_moveTo(stops.first, up));
    });
    WidgetsBinding.instance.scheduleFrame();
  }

  /// Closes the shelf; true when it was open (the back button uses this).
  bool close() {
    if (!isOpen) return false;
    if (_section != null) {
      setState(() => _section = null);
    } else {
      _moveTo(_rest);
    }
    return true;
  }

  Future<void> _run(ShelfEntry entry) async {
    // A page opens on top of the shelf, so the shelf stays where it is: Back returns to the
    // same category at the same place. Only something that happens on the main screen itself
    // (a spoken request, a new chat, a dialog) puts the shelf away first.
    final stays =
        entry.screen != null ||
        (entry.page != null && entry.page != AppPage.newChat);
    if (!stays) {
      setState(() => _section = null);
      await _moveTo(_rest);
      if (!mounted) return;
    }
    if (entry.page != null) {
      await widget.openPage(entry.page!);
    } else if (entry.screen != null) {
      await Navigator.of(
        context,
      ).push(MaterialPageRoute<void>(builder: entry.screen!));
    } else if (entry.dialog != null) {
      await showDialog<void>(context: context, builder: entry.dialog!);
    } else {
      widget.say(entry.say!);
    }
  }

  @override
  Widget build(BuildContext context) {
    return LayoutBuilder(
      builder: (context, box) {
        _rest = HaleyShelf.resting(box.maxHeight);
        final tiles = <Widget>[];
        final sensors = widget.sections
            .expand((s) => s.entries)
            .where((e) => e.page == AppPage.sensors)
            .firstOrNull;
        for (final section in widget.sections) {
          if (section.id == 'settings' && sensors != null) {
            tiles.add(
              _tile(
                'sensors',
                sensors.title,
                sensors.icon,
                () => _run(sensors),
              ),
            );
          }
          tiles.add(
            _tile(
              section.id,
              section.title,
              section.icon,
              () => setState(() => _section = section),
            ),
          );
        }
        final columns =
            box.maxWidth >= 360 &&
                MediaQuery.textScalerOf(context).scale(14) <= 17
            ? 2
            : 1;
        return Listener(
          onPointerDown: _held,
          onPointerMove: (e) => _speed?.addPosition(e.timeStamp, e.position),
          onPointerUp: (_) => _released(box.maxHeight),
          onPointerCancel: (_) => _released(box.maxHeight),
          child: DraggableScrollableSheet(
          controller: _sheet,
          initialChildSize: _rest,
          minChildSize: _rest,
          maxChildSize: HaleyShelf.full,
          snap: !MediaQuery.disableAnimationsOf(context),
          snapSizes: const [HaleyShelf.open],
          builder: (context, scroll) {
            final section = _section;
            return Container(
              decoration: BoxDecoration(
                color: _panel,
                borderRadius: const BorderRadius.vertical(
                  top: Radius.circular(HaleyDesign.radius),
                ),
                border: Border.all(color: _cyan.withValues(alpha: 0.35)),
                boxShadow: [
                  BoxShadow(
                    color: _cyan.withValues(alpha: 0.12),
                    blurRadius: 18,
                    spreadRadius: 1,
                  ),
                ],
              ),
              child: Material(
                type: MaterialType.transparency,
                child: CustomScrollView(
                  controller: scroll,
                  slivers: [
                    SliverToBoxAdapter(child: _handle(section)),
                    if (section == null)
                      SliverPadding(
                        padding: const EdgeInsets.fromLTRB(14, 4, 14, 28),
                        sliver: SliverList.builder(
                          itemCount: (tiles.length / columns).ceil(),
                          itemBuilder: (context, row) => HaleyArrives(order: row, child: Padding(
                            padding: const EdgeInsets.only(bottom: 10),
                            child: IntrinsicHeight(
                              child: Row(
                                crossAxisAlignment: CrossAxisAlignment.stretch,
                                children: [
                                  Expanded(child: tiles[row * columns]),
                                  if (columns == 2 &&
                                      row * columns + 1 < tiles.length) ...[
                                    const SizedBox(width: 10),
                                    Expanded(child: tiles[row * columns + 1]),
                                  ],
                                ],
                              ),
                            ),
                          )),
                        ),
                      )
                    else
                      SliverPadding(
                        padding: const EdgeInsets.only(bottom: 28),
                        sliver: SliverList(
                          delegate: SliverChildBuilderDelegate(
                            (context, i) => HaleyArrives(
                              key: ValueKey('${section.id}-$i'),
                              order: i,
                              child: _entryTile(section.entries[i]),
                            ),
                            childCount: section.entries.length,
                          ),
                        ),
                      ),
                  ],
                ),
              ),
            );
          },
        ));
      },
    );
  }

  Widget _handle(ShelfSection? section) {
    return Semantics(
      button: true,
      label: section == null
          ? 'Everything Haley can do. Swipe up or tap to open.'
          : 'Back to all sections',
      child: InkWell(
        key: const ValueKey('haley-shelf-handle'),
        borderRadius: const BorderRadius.vertical(top: Radius.circular(HaleyDesign.radius)),
        onTap: () {
          if (section != null) {
            setState(() => _section = null);
          } else {
            _moveTo(isOpen ? _rest : HaleyShelf.open);
          }
        },
        child: Padding(
          padding: const EdgeInsets.fromLTRB(16, 8, 16, 13),
          child: Column(
            children: [
              Container(
                width: 44,
                height: 4,
                decoration: BoxDecoration(
                  color: _cyan.withValues(alpha: 0.7),
                  borderRadius: BorderRadius.circular(2),
                ),
              ),
              const SizedBox(height: 8),
              Row(
                mainAxisAlignment: MainAxisAlignment.center,
                children: [
                  if (section != null) ...[
                    Icon(Icons.arrow_back, size: 16, color: _cyan),
                    const SizedBox(width: 6),
                  ],
                  Flexible(
                    child: Text(
                      section?.title ?? 'Everything Haley can do',
                      style: TextStyle(
                        color: _cyan,
                        height: 1.3,
                        fontSize: HaleyDesign.small,
                        fontWeight: FontWeight.w700,
                      ),
                    ),
                  ),
                ],
              ),
            ],
          ),
        ),
      ),
    );
  }

  Widget _tile(String id, String title, IconData icon, VoidCallback activate) {
    return Material(
      color: _cyan.withValues(alpha: 0.07),
      borderRadius: BorderRadius.circular(HaleyDesign.radius),
      child: InkWell(
        key: ValueKey('haley-shelf-$id'),
        borderRadius: BorderRadius.circular(HaleyDesign.radius),
        onTap: () {
          HapticFeedback.selectionClick();
          activate();
        },
        child: Container(
          decoration: BoxDecoration(
            borderRadius: BorderRadius.circular(HaleyDesign.radius),
            border: Border.all(color: _cyan.withValues(alpha: 0.3)),
          ),
          constraints: const BoxConstraints(minHeight: 64),
          padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
          child: Row(
            children: [
              Icon(icon, color: _cyan, size: 22),
              const SizedBox(width: 10),
              Expanded(
                child: Text(
                  title,
                  style: const TextStyle(
                    color: Colors.white,
                    fontWeight: FontWeight.w600,
                    fontSize: HaleyDesign.label,
                  ),
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }

  Widget _entryTile(ShelfEntry entry) {
    return ListTile(
      leading: Icon(entry.icon, color: _cyan),
      title: Text(
        entry.title,
        style: const TextStyle(
          color: Colors.white,
          fontWeight: FontWeight.w600,
        ),
      ),
      subtitle: Text(
        entry.subtitle,
        style: TextStyle(color: Colors.white.withValues(alpha: 0.65)),
      ),
      trailing: Icon(
        entry.say != null ? Icons.keyboard_voice_outlined : Icons.chevron_right,
        color: _cyan.withValues(alpha: 0.7),
        size: 18,
      ),
      onTap: () => _run(entry),
    );
  }
}
