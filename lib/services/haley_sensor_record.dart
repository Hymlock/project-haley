// The sensor record by voice and on the card (Stage 5 core, owner Dec 9): the streams the phone
// logs every 15 minutes (HaleySensorRecord.java, each group behind its own switch, off by
// default), charted, compared and correlated with the tools Haley already has: the document
// chart (HaleyHomeDocumentChart -> ChartData -> renderChartPng) on the picture table, and a model
// only to put the computed numbers into words. Every number said comes from the record; with no
// model at hand the numbers are said plainly.
import 'dart:async';
import 'dart:convert';
import 'dart:math' as math;

import 'package:flutter/services.dart';
import 'package:intl/intl.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'haley_filing.dart';
import 'haley_experience.dart';
import 'haley_library.dart' show LibraryKind;
import 'haley_calendar.dart';
import 'haley_document_tools.dart' show HaleyDocumentTools;
import 'haley_home_document_chart.dart';
import 'haley_intercepts.dart' show HaleyTurnResult;
import 'haley_owner_check.dart';
import 'haley_photo_search.dart';
import 'haley_sensor_desk.dart';
import 'haley_sensor_gate.dart';
import 'haley_sensor_live.dart';
import 'haley_sensor_query.dart' show SensorQuery, SensorTimes;
import 'haley_table_text.dart';
import 'haley_sensor_catalog.dart';
import 'haley_questions.dart';
import 'haley_time_words.dart';

/// One logged stream: what the owner calls it, its unit and its switch.
class SensorStream {
  const SensorStream(this.key, this.label, this.unit, this.group, this.words, {this.sum = false});
  final String key, label, unit;
  final HaleySensorGroup group;
  final List<String> words;
  /// Summed per period (steps) instead of averaged.
  final bool sum;
}

/// A time span asked for, and what it is called.
typedef SensorSpan = ({DateTime from, DateTime to, String said});

class HaleySensorRecord {
  HaleySensorRecord({
    Future<List<Map<String, Object?>>> Function(DateTime from, DateTime to)? query,
    Future<Map<String, Object?>> Function()? status,
    Future<Uint8List?> Function(String csv)? chart,
    Future<void> Function(Uint8List png, String label)? show,
    SensorDesk? desk,
    Future<int?> Function()? forget,
    Future<Map<String, Object?>?> Function()? sampleNow,
    Future<String?> Function(String csv, String about)? saveTable,
    Future<({List<Map<String, Object?>>? events, String? error})> Function(DateTime from, DateTime to, {required bool ask})? calendar,
    DateTime Function()? clock,
  })  : _sampleNow = sampleNow ?? (() => _channel.invokeMapMethod<String, Object?>('sampleNow')),
        _saveTable = saveTable,
        _calendar = calendar ?? HaleyCalendar.instance.between,
        _query = query ?? _nativeQuery,
        _status = status ?? _nativeStatus,
        _chart = chart ?? _documentChart,
        _show = show,
        desk = desk ?? SensorDesk.instance,
        _forget = forget ?? (() => _channel.invokeMethod<int>('forget')),
        clock = clock ?? DateTime.now;

  static final HaleySensorRecord instance = HaleySensorRecord();
  static const _channel = MethodChannel('haley/sensor_record');

  final Future<List<Map<String, Object?>>> Function(DateTime from, DateTime to) _query;
  final Future<Map<String, Object?>> Function() _status;
  final Future<Uint8List?> Function(String csv) _chart;
  final Future<void> Function(Uint8List png, String label)? _show;

  /// The charts, the saved ones, the alerts and what Haley noticed.
  final SensorDesk desk;
  final Future<int?> Function() _forget;
  final Future<Map<String, Object?>?> Function() _sampleNow;
  final Future<String?> Function(String csv, String about)? _saveTable;
  final Future<({List<Map<String, Object?>>? events, String? error})> Function(DateTime from, DateTime to, {required bool ask}) _calendar;
  final DateTime Function() clock;

  /// Both surfaces use the same per-reading native action, including Steps.
  static Future<String> resetStepCounter() =>
      restartReading('steps_total', 'Steps', '', erase: false);

  static final _sensorRestart = RegExp(
      r'^(?:please )?(?:restart|reset) (?:my |the )?(.+?)(?: sensor)?(?: and (keep|erase|delete) (?:its |the )?(?:data|history|readings))?$');

  static final _sensorInventory = RegExp(
      r'^(?:please )?(?:(?:what|which) (?:built[- ]in )?sensors (?:does (?:my|this|the) (?:phone|device) have'
      r'|are (?:on|in) (?:my|this|the) (?:phone|device))|list (?:my |the )?(?:built[- ]in )?sensors'
      r'(?: on (?:my|this|the) (?:phone|device))?)$');

  static const _sensorNames = <int, String>{
    1: 'accelerometer', 2: 'magnetic compass sensor', 3: 'orientation sensor',
    4: 'gyroscope', 5: 'light sensor', 6: 'air pressure sensor', 8: 'proximity sensor',
    9: 'gravity sensor', 10: 'linear acceleration sensor', 11: 'rotation sensor',
    12: 'humidity sensor', 13: 'room temperature sensor', 17: 'significant motion detector',
    18: 'step detector', 19: 'step counter', 21: 'heart rate sensor',
  };

  Future<HaleyTurnResult> _readSensorInventory(bool Function()? stillActive) async {
    bool active() => !HaleyExperience.locked && (stillActive?.call() ?? true);
    const unlock = HaleyTurnResult('Unlock your phone to check its sensor list.');
    const unavailable = HaleyTurnResult("I could not read the phone's sensor list.");
    if (!active()) return unlock;
    try {
      final entries = await _channel.invokeListMethod<Object?>('sensors');
      if (!active()) return unlock;
      if (entries == null) return unavailable;
      final types = <int>{};
      for (final row in entries.whereType<Map>()) {
        final type = row['type'];
        if (type is int && type > 0) types.add(type);
      }
      if (types.isEmpty) return entries.isEmpty
          ? const HaleyTurnResult('Android did not list any sensors on this phone.')
          : unavailable;
      final friendly = [for (final item in _sensorNames.entries) if (types.contains(item.key)) item.value];
      final shown = friendly.take(8).toList();
      final remaining = types.length - shown.length;
      if (shown.isEmpty) {
        return HaleyTurnResult('Android reports ${types.length} sensor types. Open Sensors for their device names.');
      }
      final extra = remaining > 0 ? ', plus $remaining more. Open Sensors for the full list.' : '.';
      return HaleyTurnResult("Android reports: ${shown.join(', ')}$extra This is the phone's sensor list, not a recording status.");
    } on Exception {
      return active() ? unavailable : unlock;
    }
  }

  static final _rawSensorRestart = RegExp(r'^(?:please )?restart (?:the )?sensor named (.+)$');

  Future<HaleyTurnResult> _restartRawSensor(String name) async {
    try {
      final entries = await _channel.invokeListMethod<Map>('sensors') ?? [];
      final matches = entries.where((r) => r['trigger'] != true && r['type'] is int &&
          r['name'] is String && HaleyReply.plain(r['name'] as String) == name).toList();
      if (matches.length != 1) return const HaleyTurnResult('I couldn’t identify one sensor with that name.');
      final row = matches.single, type = matches.single['type'] as int;
      if (SensorCatalog.entries.any((e) => e.needs == 'sensor:$type')) {
        return const HaleyTurnResult('Use the sensor’s name on its Sensors page to choose whether to keep its history.');
      }
      return HaleyTurnResult(await restartReading('sensor:$type', row['name'] as String, '', erase: false));
    } on Exception {
      return const HaleyTurnResult('I couldn’t read the phone’s sensor list.');
    }
  }

  ({SensorEntry entry, bool erase})? _oneSensorRestart(String text) {
    final m = _sensorRestart.firstMatch(HaleyReply.plain(text));
    if (m == null) return null;
    final name = m[1]!;
    final labels = <String>{
      for (final e in SensorCatalog.entries)
        if (HaleyReply.plain(e.label) == name) e.key,
    };
    final keys = labels.isNotEmpty ? labels : <String>{
      for (final e in SensorCatalog.entries)
        if (e.words.any((w) => HaleyReply.plain(w) == name)) e.key,
      if (name == 'location coordinates') 'lat',
      for (final e in streams)
        if (e.words.any((w) => HaleyReply.plain(w) == name)) e.key,
      if (name == 'step counter' || name == 'step count') 'steps_total',
    };
    if (keys.length != 1) return null;
    for (final e in SensorCatalog.entries) {
      if (e.key == keys.single) return (entry: e, erase: m[2] == 'erase' || m[2] == 'delete');
    }
    return null;
  }

  static Future<String?> restartSource(String key) async {
    if (!key.startsWith('gatt_')) return '';
    try {
      return await _channel.invokeMethod<String>('selectedSensor', {'key': key});
    } on Exception {
      return null;
    }
  }

  static Future<String> restartReading(String key, String label, String source, {required bool erase}) async {
    try {
      final r = await _channel.invokeMethod<String>('restartSensorReading',
          {'key': key, 'source': source, 'erase': erase});
      if (r == 'restarted' || r == 'erased' || r == 'restarted_live_only') {
        if (key == 'steps_total') {
          SensorLive.instance.stepCounterReset();
        } else {
          SensorLive.instance.readingRestarted(key);
        }
      }
      if (r == 'erased_paused' || r == 'erased_no_baseline') SensorLive.instance.readingRestarted(key);
      if (r == 'erased' || r == 'erased_paused' || r == 'erased_no_baseline') {
        await SensorDesk.instance.afterSensorErasure(key);
      }
      return switch (r) {
        'restarted' => key == 'steps_total'
            ? 'Step counter reset to zero. Recorded history is unchanged.'
            : '$label restarted in Haley. Recorded history is unchanged.',
        'erased' => 'Restarted $label and erased its saved readings in Haley.',
        'restarted_live_only' => 'Restarted $label. Haley doesn’t save readings for this sensor.',
        'erased_paused' => 'Erased saved readings for $label. Recording stays off or paused.',
        'erased_no_baseline' => 'Erased saved steps, but could not reset the live count. Check Physical activity access.',
        'paused' => '$label is off or paused. Haley kept its history and did not enable it.',
        'locked' => 'Unlock the phone first. Nothing was changed.',
        'changed' => 'The selected Bluetooth sensor changed. Nothing was erased or restarted.',
        'no_baseline' => 'Could not reset the live count. Check Physical activity access. History was kept.',
        _ => erase ? 'Could not verify that $label was erased. Check the history before retrying.'
            : 'Could not restart $label.',
      };
    } on Exception {
      return 'Could not verify the change to $label.';
    }
  }

  ({SensorEntry entry, String source, DateTime at, Object id})? _pendingSensorErase;

  static final _resetSteps = RegExp(r"^(?:please )?(?:reset|zero(?: out)?|clear) (?:my |the |haley['’]s )?(?:step counter|step count)$");

  static const streams = [
    SensorStream('camera_bpm', 'Camera pulse', 'bpm', HaleySensorGroup.environment, ['camera pulse','finger pulse']),
    SensorStream('light_lux', 'Light', 'lx', HaleySensorGroup.environment, ['light', 'brightness', 'lux', 'light level', 'light levels']),
    SensorStream('pressure_hpa', 'Air pressure', 'hPa', HaleySensorGroup.environment, ['air pressure', 'pressure', 'barometer']),
    SensorStream('room_c', 'Room temperature', '°C', HaleySensorGroup.environment, ['room temperature', 'room temp', 'air temperature']),
    SensorStream('humidity_pct', 'Humidity', '%', HaleySensorGroup.environment, ['humidity']),
    SensorStream('thermal_status', 'Phone heat level', '', HaleySensorGroup.environment, ['phone heat', 'heat level', 'thermal', 'how hot my phone']),
    SensorStream('battery_pct', 'Battery', '%', HaleySensorGroup.battery, ['battery level', 'battery percent', 'battery percentage', 'battery charge', 'battery']),
    SensorStream('battery_c', 'Battery temperature', '°C', HaleySensorGroup.battery, ['battery temperature', 'battery temp', 'battery heat']),
    SensorStream('battery_ma', 'Battery current', 'mA', HaleySensorGroup.battery, ['battery current', 'charging current', 'current draw', 'power draw']),
    SensorStream('charging', 'Charging', '', HaleySensorGroup.battery, ['charging', 'charging times', 'when i charge']),
    SensorStream('sound_doorbell', 'Doorbell', '', HaleySensorGroup.soundEvents, ['doorbell']),
    SensorStream('sound_knock', 'Knock', '', HaleySensorGroup.soundEvents, ['knock']),
    SensorStream('sound_alarm', 'Alarm sound', '', HaleySensorGroup.soundEvents, ['alarm sound']),
    SensorStream('sound_siren', 'Siren', '', HaleySensorGroup.soundEvents, ['siren']),
    SensorStream('sound_baby', 'Baby crying', '', HaleySensorGroup.soundEvents, ['baby crying']),
    SensorStream('sound_dog', 'Dog barking', '', HaleySensorGroup.soundEvents, ['dog barking']),
    SensorStream('sound_glass', 'Breaking glass', '', HaleySensorGroup.soundEvents, ['breaking glass']),
    SensorStream('sound_water', 'Running water', '', HaleySensorGroup.soundEvents, ['running water']),
    SensorStream('sound_phone', 'Phone ringing', '', HaleySensorGroup.soundEvents, ['phone ringing']),
    SensorStream('health_steps', 'Health Connect steps', '', HaleySensorGroup.healthConnect, ['health connect steps', 'imported steps']),
    SensorStream('uwb_ready', 'UWB readiness', '', HaleySensorGroup.uwbRanging, ['uwb readiness']),
    SensorStream('steps', 'Steps', '', HaleySensorGroup.stepTracking, ['steps', 'step count', 'walking'], sum: true),
    SensorStream('speed_ms', 'Speed', 'm/s', HaleySensorGroup.preciseLocation, ['speed', 'how fast']),
    SensorStream('gnss_sats', 'Satellites in view', '', HaleySensorGroup.preciseLocation, ['satellites in view', 'satellites', 'gps satellites', 'how many satellites']),
    SensorStream('movement_ms2', 'Movement', 'm/s²', HaleySensorGroup.motion, ['movement', 'motion', 'activity level', 'how much i moved']),
    SensorStream('wifi_count', 'Wi-Fi networks nearby', '', HaleySensorGroup.nearbyRadios, ['wifi networks', 'wi-fi networks', 'networks nearby', 'wifi', 'wi-fi']),
    SensorStream('wifi_rssi', 'Wi-Fi signal', 'dBm', HaleySensorGroup.nearbyRadios, ['wifi signal', 'wi-fi signal', 'signal strength']),
    SensorStream('ble_count', 'Bluetooth devices nearby', '', HaleySensorGroup.nearbyRadios, ['bluetooth devices', 'devices nearby', 'bluetooth']),
    SensorStream('gatt_bpm', 'Bluetooth heart rate', 'bpm', HaleySensorGroup.nearbyRadios, ['heart rate monitor']),
    SensorStream('gatt_body_c', 'Bluetooth thermometer', 'C', HaleySensorGroup.nearbyRadios, ['body thermometer']),
    SensorStream('gatt_rpm', 'Cycling cadence', 'rpm', HaleySensorGroup.nearbyRadios, ['bike cadence']),
    SensorStream('gatt_battery', 'Sensor battery', '%', HaleySensorGroup.nearbyRadios, ['bluetooth sensor battery']),
    SensorStream('gatt_air_c', 'Bluetooth temperature', 'C', HaleySensorGroup.nearbyRadios, ['external temperature']),
    SensorStream('gatt_humidity', 'Bluetooth humidity', '%', HaleySensorGroup.nearbyRadios, ['external humidity']),
    SensorStream('gatt_pressure', 'Bluetooth pressure', 'hPa', HaleySensorGroup.nearbyRadios, ['external pressure']),
    SensorStream('ble_paired', 'Paired Bluetooth devices', '', HaleySensorGroup.nearbyRadios, ['paired bluetooth devices', 'paired devices', 'my paired devices']),
    SensorStream('wifi_rtt_m', 'Distance to the router', 'm', HaleySensorGroup.nearbyRadios, ['distance to the router', 'router distance']),
    SensorStream('pickups', 'Phone pickups', '', HaleySensorGroup.motion, ['pickups', 'phone pickups', 'times i picked up my phone', 'how often i pick up my phone'], sum: true),
  ];

  static final _recordWord = RegExp(r'\b(?:sensors?|sensor (?:record|data|log|readings?)|readings)\b');
  static final _patterns = RegExp(
      r'\b(?:patterns?|insights?|trends?|correlat\w*|anything (?:interesting|unusual)|what (?:do you |can you )?(?:see|notice|find)|connections?|relat\w+|analy[sz]e)\b');
  /// "Do I walk more on days with meetings", "compare my steps with my calendar".
  static final _calendarWord = RegExp(r'\b(?:calendar|meetings?|appointments?|events?|busy days?)\b');
  static final _calendarAsk = RegExp(r'\b(?:compare|correlat\w*|relat\w+|patterns?|affect\w*|chang\w+|differ\w*|connect\w*|more|less|higher|lower|during|on days with)\b');
  // A question or a comparison, never an order ("turn off Wi-Fi during meetings").
  static final _asksOrCompares = RegExp(r'^(?:(?:can|could|would) you |please |hey )*(?:do|does|did|is|are|was|were|am|how|what|which|compare|correlate|show|tell me|any|chart|check)\b');
  static bool _asksCalendar(String t) =>
      _asksOrCompares.hasMatch(t) &&
      _calendarWord.hasMatch(t) &&
      _calendarAsk.hasMatch(t) &&
      (_recordWord.hasMatch(t) || named(t).isNotEmpty || RegExp(r'\b(?:walk|move)\b').hasMatch(t));
  static final _forgetAsk = RegExp(r'^(?:please )?(?:delete|erase|forget|clear|wipe) (?:all of )?(?:my |the )?sensor (?:record|data|log|history|readings)$');
  static final _statusAsk = RegExp(
      r'^(?:what (?:sensors )?(?:are you|is haley) (?:recording|logging|tracking)|is (?:my |the )?sensor (?:record|logging) on|which sensors are (?:on|recorded|logged))[?.!]*$');
  static final _nowAsk = RegExp(r'^(?:take|record|log|save) (?:a |one )?sensor reading(?:s)?(?: now)?[.!]*$');
  static final _stepsAsk = RegExp(
      r'^how many steps (?:have i (?:taken|walked|done)|did i (?:take|walk|do)|'
      r'today|yesterday|this week|last week|this month|last month|on \d{4}-\d{2}-\d{2})\b');
  static bool privateRecordedStepsWords(String words) =>
      _stepsAsk.hasMatch(words.trim().toLowerCase());
  static bool privateCalendarComparisonWords(String words) =>
      _asksCalendar(words.trim().toLowerCase());
  static const privateCalendarQueueLabel = 'Private sensor and calendar comparison';
  static const privateCalendarQueueNote =
      'Ask for a sensor and calendar comparison separately. Private results stay out of the queue.';

  static const privateStepsQueueLabel = 'Private saved Steps request';
  static const privateStepsQueueNote =
      'Ask for saved Steps separately. Private results stay out of the queue.';

  static final _stepsDate = RegExp(r'\bon (\d{4})-(\d{2})-(\d{2})$');
  static final _stepsWithoutRange = RegExp(
      r'^how many steps (?:have i (?:taken|walked|done)|did i (?:take|walk|do))$');

  // Teaching a place always names it a place, room or spot ("this is great" is not one).
  static final _nameAsk = RegExp(
      r"^(?:remember |save |mark )?(?:this|here) (?:place|room|spot) (?:is|as) (?:my |the |our )?([a-z][a-z' ]{1,30})$|^(?:remember|save|mark|call|name) (?:this|here) (?:place|room|spot) (?:as )?(?:my |the |our )?([a-z][a-z' ]{1,30})$");
  static final _roomAsk = RegExp(r"^(?:which|what) room am i in|^where am i in the (?:house|home|flat|apartment)|^am i (?:in|at) (?:the |my )?([a-z' ]+)$");
  static final _whereAsk = RegExp(
      r"^(?:where (?:have i been|did i (?:go|spend (?:my |the )?(?:time|day)))|how long (?:was i|did i spend) (?:in|at) (?:the |my )?([a-z' ]+?)|(?:which|what) (?:rooms|places) (?:was i|have i been) in)\b");
  static final _forgetPlaces = RegExp(r'^(?:forget|delete|clear) (?:all )?(?:my |the )?(?:named )?(?:places|rooms)$');
  static final _saveAsk = RegExp(
      r'^(?:save|export|put|keep|make) (?:all )?(?:of )?(?:my |the )?sensor (?:record|data|log|history|readings)(?: as| into| in| to)? (?:a |my )?(?:spreadsheet|table|csv|document|file)\b|^(?:save|make) (?:a |my )?(?:spreadsheet|table|csv) of (?:my |the )?sensor (?:record|data|readings)');
  static const _placesKey = 'haley_sensor_places_v1';

  ({DateTime at, Object id})? _pendingForget;

  /// The streams named, longest phrase first: "battery temperature" is not also "battery", and
  /// "charging current" is not also "charging".
  static List<SensorStream> named(String t) {
    var s = ' ${t.toLowerCase().replaceAll(RegExp(r"[^a-z0-9' ]+"), ' ')} ';
    final phrases = [for (final st in streams) for (final w in st.words) (w: w, st: st)]
      ..sort((a, b) => b.w.length.compareTo(a.w.length));
    final out = <SensorStream>[];
    for (final p in phrases) {
      if (!s.contains(' ${p.w} ')) continue;
      if (!out.contains(p.st)) out.add(p.st);
      s = s.replaceAll(' ${p.w} ', ' # ');
    }
    // In the order said.
    final low = ' ${t.toLowerCase()} ';
    int at(SensorStream st) => st.words.map((w) => low.indexOf(w)).where((i) => i >= 0).fold(1 << 30, math.min);
    return out..sort((a, b) => at(a).compareTo(at(b)));
  }

  static bool _placesLoaded = false;

  bool wants(String text) {
    final t = text.trim().toLowerCase().replaceAll(RegExp(r'[?.!]+$'), '');
    if (_sensorInventory.hasMatch(t) || _resetSteps.hasMatch(t) || _oneSensorRestart(t) != null ||
        _rawSensorRestart.hasMatch(HaleyReply.plain(t))) return true;
    if (_pendingSensorErase case final p?) {
      if (clock().difference(p.at) < const Duration(minutes: 1) &&
          HaleyReply.read(t, verbs: const {'erase', 'delete'}) != null) return true;
    }
    if (!_placesLoaded) {
      _placesLoaded = true;
      unawaited(_places().then((_) {}, onError: (Object _) {}));
    }
    if (_pendingForget case final pending?) {
      if (clock().difference(pending.at) < const Duration(minutes: 1) &&
          HaleyReply.read(t, verbs: const {'delete'}) != null) return true;
    }
    return _own(t) || desk.wants(text);
  }

  /// The record's own controls, places, steps and calendar; the rest is the desk's.
  bool _own(String t) {
    if (_forgetAsk.hasMatch(t) || _statusAsk.hasMatch(t) || _nowAsk.hasMatch(t)) return true;
    if (_nameAsk.hasMatch(t) || _roomAsk.hasMatch(t) || _whereAsk.hasMatch(t) || _forgetPlaces.hasMatch(t) || _saveAsk.hasMatch(t)) {
      // "Am I in the kitchen" only for a place she was taught.
      final m = _roomAsk.firstMatch(t);
      if (m != null && m[1] != null) return _knownNames.contains(m[1]!.trim());
      return true;
    }
    if (_patterns.hasMatch(t) && _recordWord.hasMatch(t)) return true;
    if (_asksCalendar(t)) return true;
    if (_stepsAsk.hasMatch(t)) return true;
    return false;
  }

  /// The span said, or today; with [explicitOnly], null when none was said.
  SensorSpan? span(String t, {bool explicitOnly = false}) {
    final now = clock();
    final day = DateTime(now.year, now.month, now.day);
    final m = RegExp(r'\b(?:the )?(?:last|past) (\d{1,3}|two|three|four|five|six|seven|ten|twelve|24|48) (hours?|days?|weeks?)\b').firstMatch(t);
    if (m != null) {
      final n = int.tryParse(m[1]!) ??
          const {'two': 2, 'three': 3, 'four': 4, 'five': 5, 'six': 6, 'seven': 7, 'ten': 10, 'twelve': 12}[m[1]!]!;
      final unit = m[2]!.replaceAll(RegExp(r's$'), '');
      final range = unit == 'hour'
          ? SensorTimes('hour', n).at(now)
          : SensorTimes('day', unit == 'week' ? n * 7 : n).at(now);
      return (from: range.from, to: range.to, said: 'over the last $n $unit${n == 1 ? '' : 's'}');
    }
    // The Android record query includes its upper millisecond; the chart's
    // calendar ranges end *before* the next local day/week. Bridge that
    // difference rather than crediting the first sample of the next period.
    SensorSpan calendar(SensorTimes times, {bool completed = false}) {
      final range = times.at(now);
      return (from: range.from,
          to: completed ? range.to.subtract(const Duration(milliseconds: 1)) : range.to,
          said: times.said);
    }
    if (RegExp(r'\byesterday\b').hasMatch(t)) {
      return calendar(const SensorTimes('calendar day', 1, back: 1), completed: true);
    }
    if (RegExp(r'\bthis week\b').hasMatch(t)) return calendar(const SensorTimes('calendar week', 1));
    if (RegExp(r'\blast week\b').hasMatch(t)) {
      return calendar(const SensorTimes('calendar week', 1, back: 1), completed: true);
    }
    if (RegExp(r'\bthis month\b').hasMatch(t)) return calendar(const SensorTimes('calendar month', 1));
    if (RegExp(r'\blast month\b').hasMatch(t)) {
      return calendar(const SensorTimes('calendar month', 1, back: 1), completed: true);
    }
    if (RegExp(r'\b(?:today|so far)\b').hasMatch(t)) return (from: day, to: now, said: 'today');
    if (RegExp(r'\btonight|last night\b').hasMatch(t)) {
      final last = t.contains('last night');
      final evening = DateTime(day.year, day.month, day.day - (last ? 1 : 0), 18);
      final morning = DateTime(day.year, day.month, day.day + (last ? 0 : 1), 8);
      final until = morning.isAfter(now) ? now : morning.subtract(const Duration(milliseconds: 1));
      return (from: evening, to: until, said: last ? 'last night' : 'tonight');
    }
    return explicitOnly ? null : (from: day, to: now, said: 'today');
  }

  Future<HaleyTurnResult?> answer(String text, {bool Function()? stillActive}) async {
    final t = text.trim().toLowerCase().replaceAll(RegExp(r'[?.!]+$'), '');
    if (_sensorInventory.hasMatch(t)) return _readSensorInventory(stillActive);
    final queued = Zone.current[HaleyDocumentTools.turnKey] != null ||
        Zone.current[#haleyScreenSeveralSteps] == true;
    if (queued && privateRecordedStepsWords(t)) {
      return const HaleyTurnResult(privateStepsQueueNote, result: {'privateRead': true});
    }
    if (queued && privateCalendarComparisonWords(t)) {
      return const HaleyTurnResult(privateCalendarQueueNote, result: {'privateRead': true});
    }
    bool active() => !HaleyExperience.locked && stillActive?.call() != false;
    if (_pendingSensorErase case final p?) {
      final reply = HaleyReply.read(t, verbs: const {'erase', 'delete'});
      if (reply != null) {
        if (queued) {
          return const HaleyTurnResult('I cannot confirm a sensor erase in the queue. Ask separately.');
        }
        final reviewing = HaleyQuestions.instance.current?.owner == 'sensors';
        _pendingSensorErase = null;
        if (clock().difference(p.at) >= const Duration(minutes: 1)) {
          return const HaleyTurnResult('That question timed out. Nothing was erased.');
        }
        if (!reviewing || reply != HaleyReply.yes || HaleyExperience.locked ||
            !(stillActive?.call() ?? true)) return const HaleyTurnResult('Nothing was erased.');
        if (await HaleyOwnerCheck.instance.stops('Erase the saved readings for ${p.entry.label}') case final why?) {
          return HaleyTurnResult(why);
        }
        if (HaleyExperience.locked || !(stillActive?.call() ?? true)) {
          return const HaleyTurnResult('Nothing was erased.');
        }
        return HaleyTurnResult(await restartReading(p.entry.key, p.entry.label, p.source, erase: true));
      }
    }
    if (_pendingForget != null && HaleyReply.read(t, verbs: const {'delete'}) != null) {
      if (queued) {
        return const HaleyTurnResult('I cannot confirm a sensor erase in the queue. Ask separately.');
      }
      final pending = _pendingForget!;
      final reviewing = HaleyQuestions.instance.current?.owner == 'sensors';
      _pendingForget = null;
      if (clock().difference(pending.at) >= const Duration(minutes: 1)) return const HaleyTurnResult('That question timed out. Nothing was deleted.');
      if (!reviewing || !active()) return const HaleyTurnResult('Nothing was deleted.');
      if (!HaleyReply.isYes(t, verbs: const {'delete'})) return const HaleyTurnResult('Kept. Nothing was deleted.');
      if (await HaleyOwnerCheck.instance.stops('Delete the sensor record') case final why?) return HaleyTurnResult(why);
      if (!active()) return const HaleyTurnResult('Nothing was deleted.');
      final n = await _forget();
      if (n != null) await desk.afterSensorErasure(SensorDesk.allHistory);
      return HaleyTurnResult(n == null ? 'I could not delete the sensor record.' : 'Deleted the sensor record ($n day files).');
    }
    if (_forgetAsk.hasMatch(t)) {
      if (queued) {
        return const HaleyTurnResult('I cannot erase the sensor record in the queue. Ask separately.');
      }
      if (!active()) return const HaleyTurnResult('Unlock your phone to review erasing the sensor record.');
      _pendingSensorErase = null;
      final pending = (at: clock(), id: Object());
      _pendingForget = pending;
      return HaleyTurnResult(HaleyQuestions.instance.ask('sensors', 'Delete everything in the sensor record? This cannot be undone. Say yes or no.',
          waiting: () => identical(_pendingForget?.id, pending.id) &&
              clock().difference(pending.at) < const Duration(minutes: 1),
          drop: () { if (identical(_pendingForget?.id, pending.id)) _pendingForget = null; },
          dropOnOtherRequest: true, verbs: const {'delete'}, always: 'sensors.delete', quiet: ''));
    }
    if (_resetSteps.hasMatch(t)) return HaleyTurnResult(await resetStepCounter());
    if (_rawSensorRestart.firstMatch(HaleyReply.plain(t)) case final raw?) {
      return _restartRawSensor(raw[1]!);
    }
    if (_oneSensorRestart(t) case final request?) {
      final entry = request.entry;
      if (request.erase && queued) {
        return const HaleyTurnResult('I cannot erase that sensor in the queue. Ask separately.');
      }
      final source = await restartSource(entry.key);
      if (source == null) return const HaleyTurnResult('I could not identify the selected Bluetooth sensor.');
      if (!request.erase) return HaleyTurnResult(await restartReading(entry.key, entry.label, source, erase: false));
      _pendingForget = null;
      final pending = (entry: entry, source: source, at: clock(), id: Object());
      _pendingSensorErase = pending;
      return HaleyTurnResult(HaleyQuestions.instance.ask('sensors',
        'Restart ${entry.label} and permanently erase its saved readings in Haley? Other sensors stay unchanged.',
        waiting: () => identical(_pendingSensorErase?.id, pending.id) &&
            clock().difference(pending.at) < const Duration(minutes: 1),
        drop: () { if (identical(_pendingSensorErase?.id, pending.id)) _pendingSensorErase = null; },
        keeps: true, dropOnOtherRequest: true,
        verbs: const {'erase', 'delete'}));
    }
    // An alert or a saved chart does not need anything to be recorded; the desk says what it needs.
    if (!_own(t)) return desk.answer(text);
    final status = await _status();
    if (_stepsAsk.hasMatch(t)) {
      final recording = status[HaleySensorGroup.stepTracking.key];
      if (recording is! bool) {
        return const HaleyTurnResult('I could not check the Steps record.',
            result: {'privateRead': true});
      }
      final when = _stepsSpan(t);
      if (when == null) {
        return const HaleyTurnResult(
            'I could not read that date. Try last month or give a date with the year.',
            result: {'privateRead': true});
      }
      // The switch controls new samples, not the record the owner chose to keep.
      return _recordedSteps(when, stillActive, recordingNote: !recording
          ? ' Steps recording is off.' : status['paused'] == true
              ? ' Steps recording is paused.' : '');
    }
    final on = [for (final g in HaleySensorGroup.values) if (status[g.key] == true) g];
    if (_statusAsk.hasMatch(t)) {
      return HaleyTurnResult(on.isEmpty
          ? _offLine
          : 'I am recording ${on.map(SensorDesk.groupName).join(', ')} every 15 minutes, on this phone only.');
    }
    if (_nowAsk.hasMatch(t)) {
      if (on.isEmpty) return const HaleyTurnResult(_offLine);
      final row = await _sampleNow();
      if (row == null) return const HaleyTurnResult('I could not take a reading just now.');
      final said = [
        for (final s in streams)
          if (row[s.key] is num) '${s.label.toLowerCase()} ${_fmt((row[s.key] as num).toDouble())}${s.unit.isEmpty ? '' : ' ${s.unit}'}'
      ];
      return HaleyTurnResult(said.isEmpty ? 'The phone gave no readings for the groups that are on.' : 'Recorded: ${said.join(', ')}.', result: const {'privateRead': true});
    }
    if (_forgetPlaces.hasMatch(t)) {
      if (!await _savePlaces([])) return const HaleyTurnResult(_notKept);
      return const HaleyTurnResult('Forgot the places and rooms you named. The sensor record itself is kept.');
    }
    if (on.isEmpty) return const HaleyTurnResult(_offLine);
    final teach = _nameAsk.firstMatch(t);
    if (teach != null) return _teach((teach[1] ?? teach[2])!.trim(), on);
    final room = _roomAsk.firstMatch(t);
    if (room != null) return _which(room[1]?.trim());
    final where = _whereAsk.firstMatch(t);
    if (where != null) return _where(t, where[1]?.trim());
    if (_saveAsk.hasMatch(t)) return _export(t, on, stillActive);

    if (_asksCalendar(t)) return _withCalendar(t, on, stillActive);
    if (_patterns.hasMatch(t) && _recordWord.hasMatch(t)) return _insights(on, stillActive);

    return null;
  }

  static const _offLine = SensorDesk.offLine;

  // ---- the numbers ------------------------------------------------------------------------

  SensorSpan? _stepsSpan(String text) {
    final now = clock();
    SensorSpan? wholeDay(DateTime from) {
      if (from.isAfter(now)) return null;
      final next = DateTime(from.year, from.month, from.day + 1);
      return (from: from,
          to: next.isAfter(now) ? now : next.subtract(const Duration(milliseconds: 1)),
          said: 'on ${DateFormat.yMMMMd('en_US').format(from)}');
    }

    if (_stepsDate.firstMatch(text) case final date?) {
      final (year, month, day) = (int.parse(date[1]!), int.parse(date[2]!), int.parse(date[3]!));
      final from = DateTime(year, month, day);
      // Dart normalizes out-of-range dates. Refuse them rather than reading another day.
      if (year < 1 || from.year != year || from.month != month || from.day != day) return null;
      return wholeDay(from);
    }
    if (RegExp(r'\bon (.+ (20\d\d))$').firstMatch(text) case final named?) {
      final read = HaleyTimeWords.read(named[1]!, now, loose: false);
      final date = read.date;
      if (date == null || date.year != int.parse(named[2]!) ||
          read.times.isNotEmpty || read.days.isNotEmpty || read.part != null || read.rest != '§') return null;
      return wholeDay(date);
    }
    return span(text, explicitOnly: !_stepsWithoutRange.hasMatch(text));
  }

  Future<HaleyTurnResult> _recordedSteps(SensorSpan when, bool Function()? stillActive,
      {required String recordingNote}) async {
    HaleyTurnResult reply(String words) => HaleyTurnResult(words, result: const {'privateRead': true});
    bool active() => !HaleyExperience.locked && (stillActive?.call() ?? true);
    if (!active()) return reply('The Steps request ended.');
    if (when.to.isBefore(when.from)) return reply('No steps were saved ${when.said}.');

    final history = desk.watchHistory(SensorQuery(['steps_total']));
    try {
      // SensorSpan uses an inclusive last millisecond; chart queries use an
      // exclusive end. Native bins already account for the sample before the
      // range and device restarts, so don't infer differences from raw rows.
      final buckets = await desk.recordedStepBins(when.from, when.to.add(const Duration(milliseconds: 1)));
      if (!active()) return reply('The Steps request ended.');
      if (!history.current()) return reply('Steps history changed while I was reading it. Ask again.');
      final data = buckets.where((bin) => bin.n > 0).toList();
      if (data.isEmpty) return reply('No steps were saved ${when.said}.$recordingNote');
      if (data.any((bin) => !bin.inc.isFinite || bin.inc < 0)) {
        return reply('I could not verify the recorded steps ${when.said}.');
      }
      final steps = data.fold<double>(0, (sum, bin) => sum + bin.inc);
      if (!steps.isFinite) return reply('I could not verify the recorded steps ${when.said}.');
      if (steps == 0 && data.length == 1 && data.single.n == 1 && !data.single.coarse) {
        return reply('There is one saved reading ${when.said}, but not enough to report a step total.');
      }
      final note = data.any((bin) => bin.coarse) ? ' Some older readings are summarized.' : '';
      return reply('${steps.round()} steps ${when.said}, from the sensor record.$note$recordingNote');
    } on Exception {
      if (!active()) return reply('The Steps request ended.');
      if (!history.current()) return reply('Steps history changed while I was reading it. Ask again.');
      return reply('I could not read the Steps history.');
    } finally {
      history.close();
    }
  }

  static double? _mean(List<double> v) => v.isEmpty ? null : v.reduce((a, b) => a + b) / v.length;

  static String _fmt(double v) => v.abs() >= 100 ? v.round().toString() : v.toStringAsFixed(v.abs() >= 10 ? 1 : 2).replaceAll(RegExp(r'\.?0+$'), '');

  /// What the desk found in the record, with the time at named places and the calendar beside it.
  Future<HaleyTurnResult> _insights(List<HaleySensorGroup> on, bool Function()? stillActive) async {
    bool active() => !HaleyExperience.locked && stillActive?.call() != false;
    final found = await desk.noticed();
    final when = (from: clock().subtract(const Duration(days: 14)), to: clock(), said: 'over the last two weeks');
    final rows = await _query(when.from, when.to);
    final facts = <String>[];
    final places = await _places();
    if (places.isNotEmpty) {
      final top = _timeAt(rows, places).entries.where((e) => e.key != null).toList()..sort((a, b) => b.value.compareTo(a.value));
      if (top.isNotEmpty) facts.add('Most time at ${top.take(3).map((e) => '${e.key} (${_dur(e.value)})').join(', ')}.');
    }
    // The calendar only when Haley may already read it; patterns never bring up Android's question.
    final cal = await _calendar(when.from, when.to, ask: false);
    if (cal.events case final events?) {
      final live = [for (final s in streams) if (on.contains(s.group)) s];
      final stepDays = live.any((s) => s.sum) && events.any((e) => e['allDay'] != true)
          ? await _calendarStepDays(when, active) : const <DateTime, double>{};
      if (active()) facts.addAll(_calendarFacts(rows, live, events, stepDays ?? const {}).take(3));
    }
    if (facts.isEmpty) return found;
    return HaleyTurnResult('${found.spoken} ${facts.join(' ')}', display: [found.display ?? found.spoken, ...facts].join('\n'), result: const {'privateRead': true});
  }

  Future<HaleyTurnResult> _withCalendar(String t, List<HaleySensorGroup> on, bool Function()? stillActive) async {
    bool active() => !HaleyExperience.locked && stillActive?.call() != false;
    const ended = HaleyTurnResult('The calendar comparison ended.', result: {'privateRead': true});
    if (!active()) return ended;
    var asked = named(t);
    if (asked.isEmpty && RegExp(r'\bwalk\b').hasMatch(t)) asked = [streams.firstWhere((s) => s.key == 'steps')];
    if (asked.isEmpty && RegExp(r'\bmove\b').hasMatch(t)) asked = [streams.firstWhere((s) => s.key == 'movement_ms2')];
    final off = asked.where((s) => !on.contains(s.group)).toList();
    if (asked.isNotEmpty && off.length == asked.length) {
      return HaleyTurnResult('${off.map((s) => s.label).join(' and ')} ${off.length == 1 ? 'is' : 'are'} not being recorded. '
          'Turn on ${off.map((s) => SensorDesk.groupName(s.group)).toSet().join(' and ')} on the Sensors page.');
    }
    final live = [for (final s in asked.isEmpty ? streams : asked) if (on.contains(s.group)) s];
    final when = span(t, explicitOnly: true) ?? (from: clock().subtract(const Duration(days: 14)), to: clock(), said: 'over the last two weeks');
    if (live.isNotEmpty && live.every((s) => s.sum) && when.to.difference(when.from) > const Duration(days: 62)) {
      return const HaleyTurnResult('Pick a range of two months or less to compare saved Steps with calendar events.',
          result: {'privateRead': true});
    }
    final cal = await _calendar(when.from, when.to, ask: true);
    if (!active()) return ended;
    final events = cal.events;
    const private = {'privateRead': true};
    if (events == null) return HaleyTurnResult(cal.error!, result: private);
    final timed = [for (final e in events) if (e['allDay'] != true) e];
    if (timed.isEmpty) return HaleyTurnResult('Your calendar has no timed events ${when.said}, so there is nothing to compare.', result: private);
    final rows = live.any((s) => !s.sum) ? await _query(when.from, when.to) : const <Map<String, Object?>>[];
    final stepDays = live.any((s) => s.sum) ? await _calendarStepDays(when, active) : const <DateTime, double>{};
    if (!active()) return ended;
    if (stepDays == null && live.every((s) => s.sum)) {
      return const HaleyTurnResult('I could not verify the saved Steps for that comparison. Ask again.',
          result: {'privateRead': true});
    }
    final facts = _calendarFacts(rows, live, events, stepDays ?? const {}, all: asked.isNotEmpty);
    if (stepDays == null && facts.isNotEmpty) facts.add('I could not verify the saved Steps.');
    if (facts.isEmpty) {
      return HaleyTurnResult(asked.isEmpty
          ? 'I found no clear difference during your ${timed.length} calendar events ${when.said}, or there are too few readings so far.'
          : 'There are not enough readings during and outside your ${timed.length} calendar events ${when.said} to compare yet.', result: private);
    }
    return HaleyTurnResult('With your ${timed.length} calendar event${timed.length == 1 ? '' : 's'} ${when.said}: ${facts.join(' ')} '
        'That does not say the events cause it.', result: const {'privateRead': true});
  }

  /// Completed local days only. Use the same settled counter increments as the
  /// chart, not differences of raw totals across resets or missing samples.
  Future<Map<DateTime, double>?> _calendarStepDays(SensorSpan when, bool Function() active) async {
    if (!active() || when.to.difference(when.from) > const Duration(days: 62)) return const {};
    DateTime midnight(DateTime d) => DateTime(d.year, d.month, d.day);
    final floor = midnight(when.from);
    final from = when.from == floor ? floor : DateTime(floor.year, floor.month, floor.day + 1);
    // SensorSpan uses an inclusive last millisecond; the native query is exclusive.
    final atEnd = midnight(when.to.add(const Duration(milliseconds: 1)));
    final today = midnight(clock());
    final until = atEnd.isBefore(today) ? atEnd : today;
    if (!until.isAfter(from)) return const {};
    final history = desk.watchHistory(SensorQuery(['steps_total']));
    try {
      final bins = await desk.recordedStepBins(from, until, civilDays: true)
          .timeout(const Duration(seconds: 4));
      if (!active() || !history.current()) return null;
      final days = <DateTime, double>{};
      final invalid = <DateTime>{};
      for (final b in bins) {
        if (b.n <= 0 || b.at.isBefore(from) || !b.at.isBefore(until)) continue;
        final day = midnight(b.at);
        final total = (days[day] ?? 0) + b.inc;
        if (b.inc < 0 || !total.isFinite) {
          invalid.add(day);
        } else {
          days[day] = total;
        }
      }
      for (final day in invalid) {
        days.remove(day);
      }
      return days;
    } on Exception {
      return null;
    } finally {
      history.close();
    }
  }

  /// How the streams differ during calendar events from the same hours without one, and steps on
  /// days with events from days without. Only clear differences, unless [all] was asked for.
  /// Titles are not used.
  List<String> _calendarFacts(List<Map<String, Object?>> rows, List<SensorStream> live, List<Map<String, Object?>> events,
      Map<DateTime, double> stepDays, {bool all = false}) {
    final spans = [
      for (final e in events)
        if (e['allDay'] != true && e['begin'] is num && e['end'] is num && (e['end'] as num) > (e['begin'] as num))
          (from: (e['begin'] as num).toInt(), to: (e['end'] as num).toInt())
    ];
    if (spans.isEmpty) return const [];
    bool during(int t) => spans.any((s) => t >= s.from && t < s.to);
    final found = <({double size, String say})>[];
    for (final s in live.where((s) => !s.sum)) {
      final inside = <int, List<double>>{}, outside = <int, List<double>>{};
      final every = <double>[];
      for (final r in rows) {
        final v = (r[s.key] as num?)?.toDouble();
        if (v == null) continue;
        final t = (r['t'] as num).toInt();
        (during(t) ? inside : outside).putIfAbsent(DateTime.fromMillisecondsSinceEpoch(t).hour, () => []).add(v);
        every.add(v);
      }
      // Each reading in an event against the usual for its own hour, so day and night do not decide it.
      var n = 0, a = 0.0, b = 0.0;
      for (final h in inside.keys) {
        final usual = outside[h];
        if (usual == null || usual.length < 2) continue;
        for (final v in inside[h]!) {
          n++;
          a += v;
          b += _mean(usual)!;
        }
      }
      if (n < 4) continue;
      a /= n;
      b /= n;
      final mean = _mean(every)!;
      final sd = math.sqrt(_mean([for (final v in every) (v - mean) * (v - mean)])!);
      final size = sd == 0 ? 0.0 : (a - b).abs() / sd;
      if (size < 0.5 && !all) continue;
      final unit = s.unit.isEmpty ? '' : ' ${s.unit}';
      found.add((size: size, say: size < 0.2
          ? '${s.label} was about the same during events (${_fmt(a)}$unit) as at those hours without one (${_fmt(b)}$unit).'
          : '${s.label} was ${a > b ? 'higher' : 'lower'} during events: ${_fmt(a)}$unit, against ${_fmt(b)}$unit at the same hours without one.'));
    }
    if (stepDays.isNotEmpty) {
      bool has(DateTime d) {
        final from = d.millisecondsSinceEpoch, to = DateTime(d.year, d.month, d.day + 1).millisecondsSinceEpoch;
        return spans.any((s) => s.from < to && s.to > from);
      }

      final busy = [for (final e in stepDays.entries) if (has(e.key)) e.value], free = [for (final e in stepDays.entries) if (!has(e.key)) e.value];
      if (busy.length >= 2 && free.length >= 2) {
        final a = _mean(busy)!, b = _mean(free)!;
        final size = b == 0 && a == 0 ? 0.0 : (a - b).abs() / math.max(a, b);
        if (all || size >= 0.2) {
          found.add((size: size * 2, say: 'On days with events you took about ${a.round()} steps, and ${b.round()} on days without.'));
        }
      }
    }
    found.sort((x, y) => y.size.compareTo(x.size));
    return [for (final f in found) f.say];
  }

  // ---- named places and rooms (Wi-Fi and Bluetooth fingerprints, or a fix) ----------------

  static final Set<String> _knownNames = {};

  /// The named places are a list of where the owner lives and goes, so they are kept in the
  /// sealed sensor store, not in plain settings. A list still in the old plain setting is moved
  /// across once, read back, and only then removed from there. Where there is no phone side at
  /// all (a host test), the old setting is the only place there is.
  static bool? _sealedPlaces;

  static Future<String?> _readPlaces() async {
    final p = await SharedPreferences.getInstance();
    final old = p.getString(_placesKey);
    if (_sealedPlaces == false) return old;
    try {
      var kept = await _channel.invokeMethod<String>('blob', {'name': 'places'});
      _sealedPlaces = true;
      if (old != null) {
        if (kept == null) {
          final wrote = await _channel.invokeMethod<bool>('setBlob', {'name': 'places', 'text': old});
          kept = wrote == true ? await _channel.invokeMethod<String>('blob', {'name': 'places'}) : null;
        }
        // Still there in plain only when the sealed copy could not be made; it is tried again next time.
        if (kept != null) await p.remove(_placesKey);
      }
      return kept ?? old;
    } on MissingPluginException {
      _sealedPlaces = false;
      return old;
    } on PlatformException {
      return null;
    }
  }

  static Future<bool> _writePlaces(String json) async {
    if (_sealedPlaces == null) await _readPlaces();
    if (_sealedPlaces == false) {
      return (await SharedPreferences.getInstance()).setString(_placesKey, json);
    }
    try {
      return await _channel.invokeMethod<bool>('setBlob', {'name': 'places', 'text': json}) == true;
    } on PlatformException {
      return false;
    } on MissingPluginException {
      return false;
    }
  }

  Future<List<Map<String, Object?>>> _places() async {
    final raw = await _readPlaces();
    final list = <Map<String, Object?>>[];
    if (raw != null) {
      try {
        for (final e in jsonDecode(raw) as List) {
          if (e is Map) list.add(e.cast<String, Object?>());
        }
      } on FormatException {
        // A damaged list is the same as none.
      }
    }
    _knownNames
      ..clear()
      ..addAll(list.map((e) => '${e['name']}'));
    return list;
  }

  /// The named places that have a location, for "when I get home" starts.
  static Future<List<Map<String, Object?>>> locatedPlaces() async => [
        for (final p in await HaleySensorRecord.instance._places())
          if (p['lat'] is num && p['lon'] is num) {'name': p['name'], 'lat': p['lat'], 'lon': p['lon']},
      ];

  /// Called after the list of named places changes.
  static void Function()? onPlacesChanged;

  /// False when the list could not be kept: the caller then says so and nothing has changed.
  Future<bool> _savePlaces(List<Map<String, Object?>> list) async {
    if (!await _writePlaces(jsonEncode(list))) return false;
    _knownNames
      ..clear()
      ..addAll(list.map((e) => '${e['name']}'));
    onPlacesChanged?.call();
    return true;
  }

  static const _notKept = 'I could not save that just now, so nothing has changed. Try again in a moment.';

  /// "hash:rssi" entries of one row's Wi-Fi and Bluetooth fingerprints.
  static Map<String, int> _prints(Map<String, Object?> row) {
    final out = <String, int>{};
    for (final k in const ['wifi_fp', 'ble_fp']) {
      final v = row[k];
      if (v is! String) continue;
      try {
        for (final e in jsonDecode(v) as List) {
          final parts = '$e'.split(':');
          if (parts.length == 2 && parts[0] != '?') out['${k[0]}${parts[0]}'] = int.tryParse(parts[1]) ?? -100;
        }
      } on FormatException {
        continue;
      }
    }
    return out;
  }

  static double _metres(double la1, double lo1, double la2, double lo2) {
    const r = 6371000.0;
    final p1 = la1 * math.pi / 180, p2 = la2 * math.pi / 180;
    final dp = p2 - p1, dl = (lo2 - lo1) * math.pi / 180;
    final a = math.sin(dp / 2) * math.sin(dp / 2) + math.cos(p1) * math.cos(p2) * math.sin(dl / 2) * math.sin(dl / 2);
    return 2 * r * math.asin(math.sqrt(a));
  }

  /// The named place a row was taken at, or null: the most shared radios (at least a quarter of
  /// them), else a fix within 100 m.
  static String? _match(Map<String, Object?> row, List<Map<String, Object?>> places) {
    final mine = _prints(row);
    String? best;
    var score = 0.0;
    for (final p in places) {
      final theirs = (p['prints'] as Map?)?.cast<String, Object?>() ?? const {};
      if (mine.isNotEmpty && theirs.isNotEmpty) {
        final shared = mine.keys.where(theirs.containsKey).length;
        final union = {...mine.keys, ...theirs.keys}.length;
        final j = shared / union;
        if (j >= 0.25 && j > score) {
          score = j;
          best = '${p['name']}';
        }
      }
    }
    if (best != null) return best;
    final la = row['lat'], lo = row['lon'];
    if (la is num && lo is num) {
      for (final p in places) {
        final pla = p['lat'], plo = p['lon'];
        if (pla is num && plo is num && _metres(la.toDouble(), lo.toDouble(), pla.toDouble(), plo.toDouble()) < 100) return '${p['name']}';
      }
    }
    return null;
  }

  /// Time at each named place (null: places not named), a round counting for 15 minutes.
  static Map<String?, Duration> _timeAt(List<Map<String, Object?>> rows, List<Map<String, Object?>> places) {
    final out = <String?, Duration>{};
    for (final r in rows) {
      if (_prints(r).isEmpty && r['lat'] is! num) continue;
      final k = _match(r, places);
      out[k] = (out[k] ?? Duration.zero) + const Duration(minutes: 15);
    }
    return out;
  }

  static String _dur(Duration d) {
    final h = d.inHours, m = d.inMinutes % 60;
    if (h == 0) return '$m minutes';
    return m == 0 ? '$h hour${h == 1 ? '' : 's'}' : '$h hour${h == 1 ? '' : 's'} $m minutes';
  }

  Future<HaleyTurnResult> _teach(String name, List<HaleySensorGroup> on) async {
    if (!on.contains(HaleySensorGroup.nearbyRadios) && !on.contains(HaleySensorGroup.preciseLocation)) {
      return const HaleyTurnResult('To learn places, turn on Nearby Wi-Fi and Bluetooth, or Place and speed, on the Sensors page.');
    }
    final row = await _sampleNow();
    if (row == null) return const HaleyTurnResult('I could not take a reading just now.');
    final prints = _prints(row);
    final la = row['lat'], lo = row['lon'];
    if (prints.isEmpty && la is! num) {
      return const HaleyTurnResult('I could not hear any Wi-Fi or Bluetooth here, or get a location, so I cannot learn this place yet.');
    }
    final list = await _places();
    final at = list.indexWhere((p) => p['name'] == name);
    final old = at < 0 ? const <String, Object?>{} : list[at];
    final merged = {...?(old['prints'] as Map?)?.cast<String, Object?>(), ...prints};
    final place = <String, Object?>{
      'name': name,
      'prints': merged,
      if (la is num) 'lat': la else if (old['lat'] != null) 'lat': old['lat'],
      if (lo is num) 'lon': lo else if (old['lon'] != null) 'lon': old['lon'],
    };
    if (at < 0) {
      list.add(place);
    } else {
      list[at] = place;
    }
    if (!await _savePlaces(list)) return const HaleyTurnResult(_notKept);
    return HaleyTurnResult('${at < 0 ? 'Learned' : 'Updated'} "$name" from ${prints.length} nearby radios'
        '${la is num ? ' and its location' : ''}. Say it again in other corners of it to make it surer.');
  }

  Future<HaleyTurnResult> _which(String? asked) async {
    final places = await _places();
    if (places.isEmpty) return const HaleyTurnResult('You have not named any rooms or places yet. Stand in one and say "this room is the kitchen".');
    final row = await _sampleNow();
    final here = row == null ? null : _match(row, places);
    if (asked != null) {
      return HaleyTurnResult(here == asked ? 'Yes, you look to be in the $asked.' : here == null ? 'I cannot tell; this does not match a place you named.' : 'No, this looks like the $here.', result: const {'privateRead': true});
    }
    return HaleyTurnResult(here == null ? 'This does not match any place you named.' : 'You look to be in the $here.', result: const {'privateRead': true});
  }

  Future<HaleyTurnResult> _where(String t, String? one) async {
    final places = await _places();
    if (places.isEmpty) return const HaleyTurnResult('You have not named any rooms or places yet. Stand in one and say "this room is the kitchen".');
    final when = span(t)!;
    final time = _timeAt(await _query(when.from, when.to), places);
    if (time.isEmpty) return HaleyTurnResult('There are no Wi-Fi, Bluetooth or place readings ${when.said}.');
    if (one != null) {
      final d = time[one];
      return HaleyTurnResult(d == null ? 'I have no readings at the $one ${when.said}.' : 'About ${_dur(d)} at the $one ${when.said}.', result: const {'privateRead': true});
    }
    final list = time.entries.toList()..sort((a, b) => b.value.compareTo(a.value));
    final said = [for (final e in list) '${e.key ?? 'places you have not named'} ${_dur(e.value)}'];
    final csv = ['Place,Hours', for (final e in list) '${e.key ?? 'Not named'},${(e.value.inMinutes / 60).toStringAsFixed(2)}'].join('\n');
    var shown = false;
    if (list.length >= 2) {
      try {
        final png = await _chart(csv);
        final show = _show ??
            (HaleyPhotoSearch.showOnTable == null ? null : (Uint8List p, String l) => HaleyPhotoSearch.showOnTable!([(bytes: p, label: l)]));
        if (png != null && show != null) {
          HaleyFiling.made(kind: LibraryKind.charts, bytes: png, ext: 'png', title: 'Places ${when.said}', source: 'Sensors', same: true);
          await show(png, 'Places ${when.said}');
          shown = true;
        }
      } on Object {
        shown = false;
      }
    }
    return HaleyTurnResult('${shown ? 'Here is the chart. ' : ''}${when.said[0].toUpperCase()}${when.said.substring(1)}: ${said.join(', ')}.',
        display: csv, result: const {'privateRead': true});
  }

  // ---- the record as a table to keep and edit ------------------------------------------------

  Future<HaleyTurnResult> _export(String t, List<HaleySensorGroup> on, bool Function()? stillActive) async {
    bool active() => !HaleyExperience.locked && (stillActive?.call() ?? true);
    const stopped = HaleyTurnResult('The request ended before the sensor export finished.');
    if (!active()) return stopped;
    final when = span(t, explicitOnly: true) ?? (from: clock().subtract(const Duration(days: 30)), to: clock(), said: 'over the last 30 days');
    final keys = {
      for (final stream in streams) if (on.contains(stream.group)) stream.sum ? 'steps_total' : stream.key,
      'lat', 'lon', 'wifi_fp', 'ble_fp',
    };
    final history = desk.watchHistory(SensorQuery(keys.toList()));
    try {
      final readings = await _query(when.from, when.to);
      if (!active()) return stopped;
      if (!history.current()) return const HaleyTurnResult(SensorDesk.exportChanged);
      Object? reading(Map<String, Object?> row, SensorStream stream) =>
          row[stream.sum ? 'steps_total' : stream.key];
      bool usable(Object? value) => value is num && value.isFinite;
      final enabled = streams.where((s) => on.contains(s.group)).toList();
      final from = when.from.millisecondsSinceEpoch, to = when.to.millisecondsSinceEpoch;
      final rows = [
        for (final row in readings)
          if (row['t'] case final int at when at >= from && at <= to &&
              enabled.any((s) => usable(reading(row, s))))
            row,
      ];
      final cols = [for (final s in enabled) if (rows.any((r) => usable(reading(r, s)))) s];
      if (rows.isEmpty || cols.isEmpty) return HaleyTurnResult('There are no readings ${when.said} to save.');
      final places = await _places();
      if (!active()) return stopped;
      final csv = [
        ['Time', for (final s in cols) s.sum ? 'Step counter' : s.unit.isEmpty ? s.label : '${s.label} (${s.unit})', if (places.isNotEmpty) 'Place'].join(','),
        for (final r in rows)
          [
            DateTime.fromMillisecondsSinceEpoch((r['t'] as num).toInt()).toIso8601String().substring(0, 16).replaceFirst('T', ' '),
            for (final s in cols) usable(reading(r, s)) ? _fmt((reading(r, s) as num).toDouble()) : '',
            if (places.isNotEmpty) HaleyTableText.writeCell(_match(r, places) ?? ''),
          ].join(','),
      ].join('\n');
      if (!history.current()) return const HaleyTurnResult(SensorDesk.exportChanged);
      final about = 'sensor record ${when.said}';
      final save = _saveTable;
      final name = save == null ? await SensorDesk.librarySave(csv, about, stillCurrent: () => active() && history.current()) : await save(csv, about);
      if (!active()) return stopped;
      if (name == null) {
        return HaleyTurnResult(history.current() ? 'I could not save the table.' : SensorDesk.exportChanged);
      }
      return HaleyTurnResult('Saved ${rows.length} readings ${when.said} as "$name" in Haley\'s Documents. '
          'Say open $name to chart or change it.');
    } finally {
      history.close();
    }
  }

  // ---- the phone --------------------------------------------------------------------------

  static Future<List<Map<String, Object?>>> _nativeQuery(DateTime from, DateTime to) async {
    final raw = await _channel.invokeListMethod<Object?>('query',
        {'from': from.millisecondsSinceEpoch, 'to': to.millisecondsSinceEpoch, 'limit': 20000});
    return [for (final r in raw ?? const []) if (r is Map) r.cast<String, Object?>()];
  }

  static Future<Map<String, Object?>> _nativeStatus() async {
    try {
      return (await _channel.invokeMapMethod<String, Object?>('status')) ?? const {};
    } on MissingPluginException {
      return const {};
    } on PlatformException {
      return const {};
    }
  }

  static Future<Uint8List?> _documentChart(String csv) async {
    final r = await HaleyHomeDocumentChart.preview(csv);
    final png = r['png'];
    return png is Uint8List ? png : null;
  }
}
