// The unknown-tracker check (design 1.6, brief step 4): a Bluetooth device
// that keeps turning up near you, in different hours, and is still there now,
// may be travelling with you. Fingerprints are the record's salted hashes:
// they mean nothing outside this install, and no name or address is ever
// shown. This is a possible match, never a certain one: a neighbour's device
// on the same commute can look the same, and the answer says so.
import 'dart:convert';

abstract final class SensorTracker {
  static const notWatching = 'Tracker watching not possible: Nearby Bluetooth is off.';

  /// One fingerprint sighting: when, and the salted hashes seen then.
  static Set<String> hashesOf(Object? fp) {
    if (fp is String) {
      try {
        final v = jsonDecode(fp);
        if (v is List) return {for (final e in v) '$e'.split(':').first};
      } on Object {
        return const {};
      }
    }
    if (fp is List) return {for (final e in fp) '$e'.split(':').first};
    return const {};
  }

  /// A device travelling with the owner, or null. The places must differ
  /// between its first and last hour (a device always at home is a
  /// neighbour's, not a tracker), and a paired device is the owner's own.
  /// [placeOf] names the saved place a round was in, or null away from them.
  static String? travelling(List<({DateTime at, Set<String> hashes})> rounds,
      {int hours = 3, required String? Function(DateTime at) placeOf, Set<String> paired = const {}}) {
    if (rounds.length < 2) return null;
    final sorted = [...rounds]..sort((a, b) => a.at.compareTo(b.at));
    final latest = sorted.last.hashes;
    for (final h in latest) {
      if (paired.contains(h)) continue;
      final seenAt = <DateTime>[];
      final seen = <int>{};
      for (final r in sorted) {
        if (r.hashes.contains(h)) {
          seen.add(r.at.year * 1000000 + r.at.month * 10000 + r.at.day * 100 + r.at.hour);
          seenAt.add(r.at);
        }
      }
      if (seen.length < hours) continue;
      final first = placeOf(seenAt.first), last = placeOf(seenAt.last);
      if (first != null && first == last) continue; // always in the same place
      return h;
    }
    return null;
  }

  static String answer(String? hash) => hash == null
      ? 'No Bluetooth device in the record has kept turning up near you across different hours and is still there now. That does not prove there is no tracker; it only means none matched. A device on the same commute as you can look the same, and I cannot tell them apart.'
      : 'One Bluetooth device has kept turning up near you across several hours and is still nearby now. It may be travelling with you: check bags and pockets for a tracker you do not know. It may also be a neighbour\'s device on the same route; I cannot tell them apart, so this is a possible match, not a certain one.';
}
