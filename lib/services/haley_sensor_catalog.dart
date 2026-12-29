import 'package:flutter/services.dart';

import 'haley_sensor_gate.dart';

/// How a stream's readings are rolled into one figure for a span.
enum SensorRoll { mean, counter, direction, last, print }

/// Whether this phone can give a stream.
enum SensorHas { yes, limited, no, unknown }

/// One stream of the sensor record: the single place its name, unit, switch, keep time and
/// hardware need are written. The page, the voice words, the settings row, the chart axis and
/// the phone side's list are all checked against this (test/haley_sensor_catalog_test.dart).
class SensorEntry {
  const SensorEntry(this.key, this.label, this.unit, this.group, this.needs,
      {this.roll = SensorRoll.mean, this.keepDays = 90, this.shown = true, this.words = const []});

  /// The name it is stored under; never reused for something else.
  final String key;
  final String label, unit;
  final HaleySensorGroup group;

  /// What the phone must have: "sensor:<Android type>", "feature:<name>", "api:<level>",
  /// "always", or several joined by "+" (all needed) .
  final String needs;
  final SensorRoll roll;

  /// Days the raw readings are kept by default; the summaries outlive them.
  final int keepDays;

  /// False for what is kept only to work other things out (radio fingerprints).
  final bool shown;
  final List<String> words;

  /// The owner's own switch for this one stream, under its group's switch. True means off.
  String get offKey => 'haley_sensor_off_$key';
}

abstract final class SensorCatalog {
  static const _env = HaleySensorGroup.environment, _bat = HaleySensorGroup.battery, _mot = HaleySensorGroup.motion;
  static const _rad = HaleySensorGroup.nearbyRadios, _loc = HaleySensorGroup.preciseLocation;
  static const _phone = HaleySensorGroup.phoneState;
  static const _wifi = 'feature:android.hardware.wifi', _ble = 'feature:android.hardware.bluetooth_le';
  static const _rtt = 'feature:android.hardware.wifi.rtt+api:28', _gps = 'feature:android.hardware.location';

  /// Everything paused at once, by the owner; the switches are left as they were.
  static const pausedKey = 'haley_sensor_paused';

  static const entries = <SensorEntry>[
    SensorEntry('camera_bpm', 'Camera pulse', 'bpm', _env, 'feature:android.hardware.camera.flash', words: ['finger pulse']),
    SensorEntry('light_lux', 'Light', 'lx', _env, 'sensor:5'),
    SensorEntry('pressure_hpa', 'Air pressure', 'hPa', _env, 'sensor:6'),
    SensorEntry('room_c', 'Room temperature', '°C', _env, 'sensor:13'),
    SensorEntry('humidity_pct', 'Humidity', '%', _env, 'sensor:12'),
    SensorEntry('thermal_status', 'Phone heat level', '', _env, 'api:29', roll: SensorRoll.last),
    SensorEntry('battery_pct', 'Battery', '%', _bat, 'always'),
    SensorEntry('battery_c', 'Battery temperature', '°C', _bat, 'always'),
    SensorEntry('battery_ma', 'Battery current', 'mA', _bat, 'battery_current'),
    SensorEntry('battery_w', 'Battery power', 'W', _bat, 'battery_current', words: ['battery power', 'charger power', 'charging power', 'watts', 'charging speed']),
    SensorEntry('charging', 'Charging', '', _bat, 'always', roll: SensorRoll.last),
    SensorEntry('movement_ms2', 'Movement', 'm/s²', _mot, 'sensor:1'),
    SensorEntry('heading_deg', 'Heading', '°', _mot, 'sensor:11', roll: SensorRoll.direction, words: ['heading', 'compass direction', 'which way i faced']),
    SensorEntry('near', 'Covered', '', _mot, 'sensor:8', roll: SensorRoll.last, words: ['covered', 'in my pocket', 'face down']),
    SensorEntry('magnetic_ut', 'Magnetic field', 'µT', _mot, 'sensor:2', words: ['magnetic field', 'magnetism', 'magnetometer']),
    SensorEntry('turn_dps', 'Turning', '°/s', _mot, 'sensor:4', words: ['turning', 'rotation', 'gyroscope', 'turn rate']),
    SensorEntry('pickups', 'Phone pickups', '', _mot, 'sensor:1', roll: SensorRoll.counter, words: ['pickups', 'phone pickups', 'times i picked up my phone', 'how often i pick up my phone']),
    SensorEntry('steps_total', 'Steps', '', HaleySensorGroup.stepTracking, 'sensor:19', roll: SensorRoll.counter),
    SensorEntry('wifi_rssi', 'Wi-Fi signal', 'dBm', _rad, _wifi),
    SensorEntry('wifi_count', 'Wi-Fi networks nearby', '', _rad, _wifi),
    SensorEntry('wifi_best_dbm', 'Strongest Wi-Fi nearby', 'dBm', _rad, _wifi, words: ['strongest wifi', 'strongest wi-fi']),
    SensorEntry('wifi_fp', 'Wi-Fi fingerprint', '', _rad, _wifi, roll: SensorRoll.print, keepDays: 14, shown: false),
    SensorEntry('wifi_rtt_aps', 'Routers that measure distance', '', _rad, _rtt, words: ['routers that measure distance']),
    SensorEntry('wifi_rtt_m', 'Distance to the router', 'm', _rad, _rtt),
    SensorEntry('ble_count', 'Bluetooth devices nearby', '', _rad, _ble),
    SensorEntry('gatt_bpm', 'Bluetooth heart rate', 'bpm', _rad, _ble, words: ['heart rate monitor']),
    SensorEntry('gatt_body_c', 'Bluetooth thermometer', 'C', _rad, _ble, words: ['body thermometer']),
    SensorEntry('gatt_rpm', 'Cycling cadence', 'rpm', _rad, _ble, words: ['bike cadence']),
    SensorEntry('gatt_battery', 'Sensor battery', '%', _rad, _ble, words: ['bluetooth sensor battery']),
    SensorEntry('gatt_air_c', 'Bluetooth temperature', 'C', _rad, _ble, words: ['external temperature']),
    SensorEntry('gatt_humidity', 'Bluetooth humidity', '%', _rad, _ble, words: ['external humidity']),
    SensorEntry('gatt_pressure', 'Bluetooth pressure', 'hPa', _rad, _ble, words: ['external pressure']),
    SensorEntry('ble_paired', 'Paired Bluetooth devices', '', _rad, _ble, roll: SensorRoll.last, words: ['paired bluetooth devices', 'paired devices', 'my paired devices']),
    SensorEntry('ble_best_dbm', 'Strongest Bluetooth nearby', 'dBm', _rad, _ble, words: ['strongest bluetooth']),
    SensorEntry('ble_fp', 'Bluetooth fingerprint', '', _rad, _ble, roll: SensorRoll.print, keepDays: 14, shown: false),
    SensorEntry('sound_doorbell', 'Doorbell', '', HaleySensorGroup.soundEvents, 'sound_tags', roll: SensorRoll.last),
    SensorEntry('sound_knock', 'Knock', '', HaleySensorGroup.soundEvents, 'sound_tags', roll: SensorRoll.last),
    SensorEntry('sound_alarm', 'Alarm sound', '', HaleySensorGroup.soundEvents, 'sound_tags', roll: SensorRoll.last),
    SensorEntry('sound_siren', 'Siren', '', HaleySensorGroup.soundEvents, 'sound_tags', roll: SensorRoll.last),
    SensorEntry('sound_baby', 'Baby crying', '', HaleySensorGroup.soundEvents, 'sound_tags', roll: SensorRoll.last),
    SensorEntry('sound_dog', 'Dog barking', '', HaleySensorGroup.soundEvents, 'sound_tags', roll: SensorRoll.last),
    SensorEntry('sound_glass', 'Breaking glass', '', HaleySensorGroup.soundEvents, 'sound_tags', roll: SensorRoll.last),
    SensorEntry('sound_water', 'Running water', '', HaleySensorGroup.soundEvents, 'sound_tags', roll: SensorRoll.last),
    SensorEntry('sound_phone', 'Phone ringing', '', HaleySensorGroup.soundEvents, 'sound_tags', roll: SensorRoll.last),
    SensorEntry('health_steps', 'Health Connect steps', '', HaleySensorGroup.healthConnect, 'api:28', roll: SensorRoll.last, words: ['imported steps']),
    SensorEntry('uwb_ready', 'UWB readiness', '', HaleySensorGroup.uwbRanging, 'feature:android.hardware.uwb+api:31', roll: SensorRoll.last, words: ['ultra wideband readiness']),
    SensorEntry('uwb_available', 'UWB', '', HaleySensorGroup.uwbRanging, 'feature:android.hardware.uwb+api:31', roll: SensorRoll.last, words: ['uwb', 'ultra wideband']),
    SensorEntry('lat', 'Latitude', '°', _loc, _gps, roll: SensorRoll.last, keepDays: 14, shown: false),
    SensorEntry('lon', 'Longitude', '°', _loc, _gps, roll: SensorRoll.last, keepDays: 14, shown: false),
    SensorEntry('place_accuracy_m', 'Location accuracy', 'm', _loc, _gps, words: ['location accuracy', 'gps accuracy']),
    SensorEntry('speed_ms', 'Speed', 'm/s', _loc, _gps),
    SensorEntry('gnss_sats', 'Satellites in view', '', _loc, _gps, roll: SensorRoll.last, words: ['satellites in view', 'satellites', 'gps satellites', 'how many satellites']),
    SensorEntry('screen_on', 'Screen on', '', _phone, 'always', words: ['screen on', 'screen use']),
    SensorEntry('storage_free_gb', 'Free storage', 'GB', _phone, 'always', words: ['free storage']),
  ];

  static SensorEntry? of(String key) {
    for (final e in entries) {
      if (e.key == key) return e;
    }
    return null;
  }

  static const _channel = MethodChannel('haley/sensor_record');

  /// What this phone has, asked of the phone itself from what it declares about its own parts
  /// (nothing is switched on to find out). A stream is "limited" when the part is there but
  /// comes with a caveat, and the note says which.
  static Future<Map<String, ({SensorHas has, String? note})>> onThisPhone() async {
    Map<Object?, Object?> facts;
    try {
      facts = await _channel.invokeMethod<Map<Object?, Object?>>('capabilities', {'needs': {for (final e in entries) ...e.needs.split('+')}.toList()}) ?? const {};
    } on MissingPluginException {
      facts = const {};
    } on PlatformException {
      facts = const {};
    }
    return {for (final e in entries) e.key: judge(e.needs, facts)};
  }

  /// The verdict for one stream from the phone's facts: every part needed must be there.
  static ({SensorHas has, String? note}) judge(String needs, Map<Object?, Object?> facts) {
    var has = SensorHas.yes;
    String? note;
    for (final need in needs.split('+')) {
      final f = facts[need];
      if (f is! Map) return (has: SensorHas.unknown, note: null);
      if (f['has'] != true) return (has: SensorHas.no, note: f['note'] as String?);
      if (f['note'] is String) {
        has = SensorHas.limited;
        note = f['note'] as String;
      }
    }
    return (has: has, note: note);
  }
}
