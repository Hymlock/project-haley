import '../theme/app_theme.dart';
import 'package:flutter/material.dart';

import '../theme/haley_look.dart';

/// How Haley's pages of switches and connections are laid out (owner, Dec 12: "It needs to be neat
/// and orderly"). Everything stands in three columns: a round mark, the words, and one control
/// against the right edge. Every control starts and ends at the same place, whatever the row says.
abstract final class HaleyGrid {
  static const edge = 14.0, mark = 36.0, gap = 12.0, control = 104.0;

  /// Where the words start.
  static const words = edge + mark + gap;
}

/// A titled group: its name over one card, with a thin line between the rows.
class HaleyGroup extends StatelessWidget {
  const HaleyGroup({super.key, required this.title, this.about = '', this.control, required this.rows});
  final String title, about;

  /// Stands in the right-hand column beside [about], for a switch over the whole group.
  final Widget? control;
  final List<Widget> rows;

  @override
  Widget build(BuildContext context) {
    final t = Theme.of(context);
    final lined = [
      if (control != null) HaleyRow(title: about.isEmpty ? title : about, quiet: true, control: control),
      ...rows,
    ];
    return Padding(
      padding: const EdgeInsets.only(bottom: 20),
      child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
        Padding(
          padding: const EdgeInsets.fromLTRB(4, 0, 4, 8),
          child: Semantics(
            header: true,
            child: Text(title, style: TextStyle(fontSize: HaleyDesign.label, fontWeight: FontWeight.w800, letterSpacing: 0.4, color: t.colorScheme.primary)),
          ),
        ),
        if (control == null && about.isNotEmpty)
          Padding(padding: const EdgeInsets.fromLTRB(4, 0, 4, 8), child: HaleySmall(about)),
        if (lined.isNotEmpty)
          Card(
            margin: EdgeInsets.zero,
            clipBehavior: Clip.antiAlias,
            child: HaleyTiles(child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
              for (final (i, row) in lined.indexed) ...[if (i > 0) const Divider(height: 1, indent: HaleyGrid.edge, endIndent: HaleyGrid.edge), row],
            ])),
          ),
      ]),
    );
  }
}

/// Ready-made tiles (switches, lists) inside a group read and stand like the rows beside them.
class HaleyTiles extends StatelessWidget {
  const HaleyTiles({super.key, required this.child});
  final Widget child;

  @override
  Widget build(BuildContext context) {
    final c = Theme.of(context).colorScheme;
    final text = Theme.of(context).textTheme.bodyMedium ?? const TextStyle();
    return ListTileTheme.merge(
      contentPadding: const EdgeInsets.symmetric(horizontal: HaleyGrid.edge, vertical: 2),
      titleTextStyle: text.copyWith(fontSize: HaleyDesign.label, fontWeight: FontWeight.w700, color: c.onSurface),
      subtitleTextStyle: text.copyWith(fontSize: HaleyDesign.small, height: 1.35, color: c.onSurfaceVariant),
      child: child,
    );
  }
}

/// One row. [mark], [title] with [state] and [detail] under it, and [control] at the right. With
/// [more] the whole row opens and closes it, and an arrow stands in the control's place.
class HaleyRow extends StatefulWidget {
  const HaleyRow({super.key, this.mark, this.tint, this.over = '', required this.title, this.state, this.detail = '', this.control, this.more = const [], this.onTap, this.quiet = false, this.wide = false, this.open = false});
  final IconData? mark;
  final Color? tint;
  final String title, detail;

  /// A small line over the name: the place this row stands for.
  final String over;
  final (IconData, String)? state;
  final Widget? control;
  final List<Widget> more;
  final VoidCallback? onTap;

  /// Starts open, for a row the owner was brought to.
  final bool open;

  /// [state] and [detail] run under the control too, for rows with more to say than fits beside it.
  final bool wide;

  /// For a sentence instead of a name.
  final bool quiet;

  @override
  State<HaleyRow> createState() => _HaleyRowState();
}

class _HaleyRowState extends State<HaleyRow> {
  // Kept with the page, so a row stays open when the list is drawn again.
  late bool _open = widget.open || widget.key is PageStorageKey && PageStorage.maybeOf(context)?.readState(context) == true;

  void _turn() {
    setState(() => _open = !_open);
    if (widget.key is PageStorageKey) PageStorage.maybeOf(context)?.writeState(context, _open);
  }

  @override
  Widget build(BuildContext context) {
    final w = widget, t = Theme.of(context);
    final tint = w.tint ?? t.colorScheme.primary;
    final opens = w.more.isNotEmpty;
    final control = w.control ?? (opens ? Icon(_open ? Icons.expand_less_rounded : Icons.expand_more_rounded, color: t.colorScheme.onSurfaceVariant)
        : w.onTap != null ? Icon(Icons.chevron_right_rounded, color: t.colorScheme.onSurfaceVariant) : null);
    // Read aloud, a button says what it is for: "Open: Camera", not one "Open" after another.
    final button = control is! HaleyButton ? null : Semantics(
      button: true,
      enabled: control.onPressed != null,
      label: '${control.label}: ${w.over.isEmpty ? '' : '${w.over}, '}${w.title}',
      onTap: control.onPressed,
      excludeSemantics: true,
      child: control,
    );
    // Large text on a narrow screen: the words take the row, and the button stands under them.
    final stacked = button != null && MediaQuery.textScalerOf(context).scale(14) >= 19;
    final under = [
      if (w.state case (final icon, final words))
        Padding(
          padding: const EdgeInsets.only(top: 3),
          child: Row(children: [
            Icon(icon, size: 13, color: tint.ink(context)),
            const SizedBox(width: 4),
            Flexible(child: Text(words, style: TextStyle(fontSize: HaleyDesign.small, fontWeight: FontWeight.w700, color: tint.ink(context)))),
          ]),
        ),
      if (w.detail.isNotEmpty) Padding(padding: const EdgeInsets.only(top: 3), child: HaleySmall(w.detail)),
    ];
    final below = stacked || w.wide && under.isNotEmpty;
    final row = ConstrainedBox(
      constraints: BoxConstraints(minHeight: below ? 48 : 60),
      child: Padding(
        padding: EdgeInsets.fromLTRB(HaleyGrid.edge, 10, HaleyGrid.edge, below ? 0 : 10),
        child: Row(children: [
          if (w.mark != null) ...[
            Container(
              width: HaleyGrid.mark,
              height: HaleyGrid.mark,
              decoration: BoxDecoration(color: tint.withValues(alpha: 0.12), shape: BoxShape.circle),
              child: Icon(w.mark, size: 20, color: tint.ink(context)),
            ),
            const SizedBox(width: HaleyGrid.gap),
          ],
          Expanded(
            child: Column(crossAxisAlignment: CrossAxisAlignment.start, mainAxisSize: MainAxisSize.min, children: [
              if (w.over.isNotEmpty)
                Text(w.over, style: TextStyle(fontSize: HaleyDesign.small, height: 1.4, fontWeight: FontWeight.w700, letterSpacing: 0.3, color: t.colorScheme.primary)),
              if (w.quiet)
                HaleySmall(w.title)
              else
                Row(children: [
                  Flexible(child: Text(w.title, style: const TextStyle(fontSize: HaleyDesign.label, fontWeight: FontWeight.w700))),
                  // The button has the control's place, so the arrow stands with the name.
                  if (opens && w.control != null)
                    Icon(_open ? Icons.expand_less_rounded : Icons.expand_more_rounded, size: 18, color: t.colorScheme.onSurfaceVariant),
                ]),
              if (!below) ...under,
            ]),
          ),
          if (control != null && !stacked) ...[
            const SizedBox(width: HaleyGrid.gap),
            if (button != null) SizedBox(width: HaleyGrid.control, child: button) else control,
          ],
        ]),
      ),
    );
    final head = !below ? row : Column(crossAxisAlignment: CrossAxisAlignment.stretch, mainAxisSize: MainAxisSize.min, children: [
      row,
      Padding(
        padding: EdgeInsets.fromLTRB(w.mark == null ? HaleyGrid.edge : HaleyGrid.words, 0, HaleyGrid.edge, 12),
        child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [...under, if (stacked) ...[const SizedBox(height: 8), SizedBox(width: double.infinity, child: button)]]),
      ),
    ]);
    final tap = opens ? _turn : w.onTap;
    final motion = HaleyDesign.motion(context);
    final body = Column(crossAxisAlignment: CrossAxisAlignment.stretch, mainAxisSize: MainAxisSize.min, children: [
      if (tap == null) head else Semantics(button: true, expanded: opens ? _open : null, child: InkWell(onTap: tap, child: head)),
      if (opens && _open)
        Padding(
          padding: EdgeInsets.fromLTRB(w.mark == null ? HaleyGrid.edge : HaleyGrid.words, 0, 0, 10),
          child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: w.more),
        ),
    ]);
    // With animations off there is nothing to animate, and Flutter refuses a size change of no length.
    return motion == Duration.zero ? body : AnimatedSize(duration: motion, alignment: Alignment.topCenter, curve: Curves.easeOutCubic, child: body);
  }
}

/// The button of a row: always as wide as its column, so buttons line up under each other.
class HaleyButton extends StatelessWidget {
  const HaleyButton(this.label, this.onPressed, {super.key});
  final String label;
  final VoidCallback? onPressed;

  @override
  Widget build(BuildContext context) => OutlinedButton(
        style: OutlinedButton.styleFrom(
          minimumSize: const Size(HaleyGrid.control, HaleyDesign.touch),
          padding: const EdgeInsets.symmetric(horizontal: 8),
          shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(HaleyDesign.radius)),
          textStyle: const TextStyle(fontSize: HaleyDesign.label, fontWeight: FontWeight.w700),
        ),
        onPressed: onPressed,
        child: Text(label, textAlign: TextAlign.center),
      );
}

/// A switch inside an open row or a group, with its control in the same right-hand column.
class HaleySwitchRow extends StatelessWidget {
  const HaleySwitchRow(this.title, this.value, this.onChanged, {super.key, this.detail = '', this.inset = 0});
  final String title, detail;
  final bool value;
  final ValueChanged<bool>? onChanged;
  final double inset;

  @override
  Widget build(BuildContext context) => SwitchListTile(
        contentPadding: EdgeInsets.only(left: inset, right: HaleyGrid.edge),
        title: Text(title),
        subtitle: detail.isEmpty ? null : Text(detail),
        value: value,
        onChanged: onChanged,
      );
}

/// Explaining words under a name.
class HaleySmall extends StatelessWidget {
  const HaleySmall(this.text, {super.key});
  final String text;

  @override
  Widget build(BuildContext context) =>
      Text(text, style: TextStyle(fontSize: HaleyDesign.small, height: 1.35, color: Theme.of(context).colorScheme.onSurfaceVariant));
}
