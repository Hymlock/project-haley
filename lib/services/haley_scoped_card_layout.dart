import 'dart:ui' show Offset, Rect;

/// A single visible-surface layout. All unrelated rectangles are obstacles.
/// The caller must apply either every proposed slot or none of them.
final class HaleyScopedCardLayout {
  const HaleyScopedCardLayout._();

  static List<Rect>? plan(int count, List<Rect> occupied,
      {bool row = false, bool stack = false, Rect room = const Rect.fromLTRB(.03, .08, .97, .94)}) {
    if (count < 1 || count > 20 || room.isEmpty) return null;
    const gap = .015;
    // Large, reachable cells first. Never pretend a tiny inaccessible slot fits.
    for (final (width, height) in const [(.44, .27), (.35, .23), (.28, .20), (.22, .17)]) {
      bool available(Rect candidate, List<Rect> placed) =>
          candidate.right <= room.right && candidate.bottom <= room.bottom &&
          !occupied.any((o) => o.inflate(gap).overlaps(candidate)) &&
          !placed.any((o) => o.inflate(gap).overlaps(candidate));
      for (var y = room.top; y + height <= room.bottom; y += .025) {
        final slots = <Rect>[];
        if (stack) {
          for (var x = room.left; x + width <= room.right; x += .025) {
            final group = [for (var i = 0; i < count; i++) Rect.fromLTWH(x + i * .023, y + i * .03, width, height)];
            if (group.every((c) => available(c, const []))) return group;
          }
        } else {
          for (var yy = y; yy + height <= room.bottom; yy += height + gap) {
            for (var x = room.left; x + width <= room.right; x += .025) {
              final c = Rect.fromLTWH(x, yy, width, height);
              if (!available(c, slots)) continue;
              slots.add(c);
              if (slots.length == count) return slots;
            }
            if (row) break;
          }
        }
      }
    }
    return null;
  }

  /// Translate a visual slot into the local origin of the Flutter safe area.
  static Rect inLocal(Rect slot, Offset origin) => slot.shift(-origin);
}
