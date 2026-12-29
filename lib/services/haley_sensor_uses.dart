// Ready-made uses for the sensor record (design 8.3, the uses gallery): each one
// is a single alert on the one existing trigger engine (SensorAlert, watched by
// HaleySensorAlerts.java), not a new engine, list or store. A use is turned on
// by its button on the Sensors page or by saying its phrase; both write the same
// alert through SensorDesk.addAlert, so voice and tap end in the same state with
// the same undo. Everything starts off: a use exists only once the owner turns
// it on, and turning it off removes exactly its alert.
//
// Only streams the catalog can already watch are used, and every limit is a
// level the owner could have set by voice in the same words. Derived uses whose
// condition is not a level (a rate, a count that stands still) are not offered
// here rather than faked; they wait for the general condition work in Studio.
import 'haley_sensor_catalog.dart';
import 'haley_sensor_words.dart';

/// One ready use: what it is for, in the owner's words, and the alert it sets.
final class SensorUse {
  const SensorUse(this.id, this.title, this.area, this.about, this.level,
      {this.coolMinutes = 60, this.pastMinutes = 0, this.gateKey = ''});

  final String id, title, area, about;
  final SensorLevel level;
  final int coolMinutes;

  /// Minutes past the level first, then tell on coming back (the washer).
  final int pastMinutes;

  /// Another stream that must read 1 for this use to count (charging).
  final String gateKey;

  /// The stream this use watches; the group switch for it must be on for readings.
  SensorEntry get entry => SensorCatalog.of(level.key)!;

  /// How the owner asks for it, exactly as the desk answers it.
  String get phrase => 'turn on ${id.replaceAll('-', ' ')}';

  /// What will be said when it is turned on, in the owner's words.
  String get saidOn => '$title: ${entry.label.toLowerCase()} '
      '${level.over ? 'over' : 'under'} ${level.level}${entry.unit.isEmpty ? '' : ' ${entry.unit}'}'
      '${level.holdMinutes > 0 ? ' for ${level.holdMinutes} minutes' : ''}.';
}

abstract final class SensorUses {
  static const areas = ['Around the house', 'Out and about', 'My phone', 'My day', 'Safety'];

  /// The gallery, grouped as the design lists them. ids are stable: an alert
  /// made by one build is recognized as this use by the next.
  static const all = <SensorUse>[
    SensorUse('washer-done', 'Washer done', 'Around the house',
        'Shaking steadily for several minutes, then still: the wash has finished.',
        (key: 'movement_ms2', over: true, level: 1.0, holdMinutes: 0), pastMinutes: 3),
    SensorUse('it-got-dark', 'It got dark', 'Around the house',
        'The light falls below a lit room and stays there.',
        (key: 'light_lux', over: false, level: 5, holdMinutes: 5)),
    SensorUse('heat-warning', 'Heat warning', 'Around the house',
        'A room goes over 30 degrees and stays there.',
        (key: 'room_c', over: true, level: 30, holdMinutes: 10)),
    SensorUse('trip-log', 'Trip log', 'Out and about',
        'Your speed stays over 2 metres a second for a minute: a trip has likely started. Tells once, then stays quiet for an hour.',
        (key: 'speed_ms', over: true, level: 2, holdMinutes: 1)),
    SensorUse('fridge-warm', 'Fridge warm', 'Around the house',
        'Where the phone rests goes over 8 degrees for an hour: a fridge left open, or a warm room.',
        (key: 'room_c', over: true, level: 8, holdMinutes: 60)),
    SensorUse('left-behind', 'Left behind', 'Out and about',
        'No Bluetooth device is in reach for five minutes, such as when your watch or buds are left behind. It counts every nearby device, not one you pick.',
        (key: 'ble_count', over: false, level: 0.5, holdMinutes: 5)),
    SensorUse('weak-wifi', 'Weak Wi-Fi here', 'Out and about',
        'Your Wi-Fi signal is weaker than -80 dBm where you are standing.',
        (key: 'wifi_rssi', over: false, level: -80, holdMinutes: 0)),
    SensorUse('battery-low', 'Battery low', 'My phone',
        'The battery falls under 20 percent.',
        (key: 'battery_pct', over: false, level: 20, holdMinutes: 0)),
    SensorUse('charged-enough', 'Charged enough', 'My phone',
        'The battery reaches 80 percent while charging: kind to the battery.',
        (key: 'battery_pct', over: true, level: 80, holdMinutes: 0), gateKey: 'charging'),
    SensorUse('hot-battery', 'Hot battery', 'Safety',
        'The battery goes over 40 degrees. Long stretches there wear it out.',
        (key: 'battery_c', over: true, level: 40, holdMinutes: 10)),
    SensorUse('phone-overheating', 'Phone overheating', 'Safety',
        'Android says the phone is severely hot and slowing itself down.',
        (key: 'thermal_status', over: true, level: 3, holdMinutes: 0)),
    // Sounds the on-phone tagger names (no audio kept): each tells once, then waits. Heard only
    // while wake listening and Sound recognition are on.
    SensorUse('doorbell', 'Doorbell', 'Around the house',
        'Tells you when Haley may have heard a doorbell, while wake listening and Sound recognition are on. Handy with headphones on.',
        (key: 'sound_doorbell', over: true, level: 0.5, holdMinutes: 0), coolMinutes: 5),
    SensorUse('baby-crying', 'Baby crying', 'Around the house',
        'Tells you when Haley may have heard a baby crying, while wake listening and Sound recognition are on.',
        (key: 'sound_baby', over: true, level: 0.5, holdMinutes: 0), coolMinutes: 10),
    SensorUse('running-water', 'Running water', 'Around the house',
        'Tells you when Haley may have heard running water, at most every half hour: a tap or a hose left on. Needs wake listening and Sound recognition on.',
        (key: 'sound_water', over: true, level: 0.5, holdMinutes: 0), coolMinutes: 30),
    SensorUse('damp-room', 'Damp room', 'Around the house',
        'Humidity stays over 70 percent for half an hour: open a window before mould starts.',
        (key: 'humidity_pct', over: true, level: 70, holdMinutes: 30), coolMinutes: 240),
    SensorUse('storage-low', 'Storage low', 'My phone',
        'Free storage falls under 2 GB, before photos and updates start failing. Checked while Screen and storage is recorded.',
        (key: 'storage_free_gb', over: false, level: 2, holdMinutes: 0), coolMinutes: 1440),
    SensorUse('alarm-sound', 'Alarm sound', 'Safety',
        'Tells you when Haley may have heard an alarm going off (a smoke alarm, a clock or another beeper), while wake listening and Sound recognition are on. It is not a smoke detector and never calls anyone. Do not rely on it for safety.',
        (key: 'sound_alarm', over: true, level: 0.5, holdMinutes: 0), coolMinutes: 5),
    SensorUse('glass-breaking', 'Glass breaking', 'Safety',
        'Tells you when Haley may have heard glass breaking, while wake listening and Sound recognition are on. Do not rely on it for safety.',
        (key: 'sound_glass', over: true, level: 0.5, holdMinutes: 0), coolMinutes: 5),
  ];

  static SensorUse? of(String id) {
    for (final u in all) {
      if (u.id == id) return u;
    }
    return null;
  }

  /// A use named in these words ("turn on washer done", "washer done on"), or null.
  /// Longest id first, so one use's words never take another's.
  static SensorUse? find(String text) {
    final t = ' ${text.toLowerCase().replaceAll('-', ' ').replaceAll(RegExp(r'[^a-z0-9 ]+'), ' ').replaceAll(RegExp(r'\s+'), ' ').trim()} ';
    final sorted = [...all]..sort((a, b) => b.id.length.compareTo(a.id.length));
    for (final u in sorted) {
      final words = u.id.replaceAll('-', ' ');
      if (t.contains(' $words ') || t.contains(' ${u.title.toLowerCase()} ')) return u;
    }
    return null;
  }
}
