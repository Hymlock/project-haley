import '../widgets/haley_pulse_panel.dart';
import '../services/haley_app_control.dart' show AppPage;
import '../widgets/haley_loading.dart';
// The Sensors place (owner, Dec 13): every sensor on this phone with its live reading and its own
// page, the charts, what Haley noticed, the alerts, the record, and the things that use sensors
// (planes overhead, air gestures, the charging readout, the network check). Everything here can
// also be asked for by voice; both go through SensorDesk.
import 'dart:async';
import 'dart:math' as math;

import 'package:flutter/material.dart';
import 'package:permission_handler/permission_handler.dart';
import 'package:flutter/services.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../services/haley_owner_check.dart';
import '../services/haley_sensor_catalog.dart';
import '../services/haley_sensor_desk.dart';
import '../services/haley_experience.dart';
import '../services/haley_sensor_fall.dart';
import '../services/haley_sensor_uses.dart';
import '../services/haley_sensor_gate.dart';
import '../services/haley_sensor_insight.dart';
import '../services/haley_sensor_live.dart';
import '../services/haley_sensor_query.dart';
import '../services/haley_sensor_record.dart';
import '../services/haley_sensor_words.dart';
import '../services/settings_service.dart';
import '../widgets/air_gestures_hud_widget.dart';
import '../widgets/airspace_radar_dialog.dart';
import '../widgets/arc_reactor_charging_dialog.dart';
import '../widgets/haley_rows.dart';
import '../widgets/haley_sensor_chart.dart';
import '../widgets/network_audit_dialog.dart';
import 'haley_nearby_screen.dart';
import 'haley_spirit_level_screen.dart';

const _channel = MethodChannel('haley/sensor_record');

IconData sensorIcon(String key) => switch (key) {
      'light_lux' => Icons.light_mode_outlined,
      'pressure_hpa' => Icons.speed_outlined,
      'room_c' => Icons.thermostat_outlined,
      'humidity_pct' => Icons.water_drop_outlined,
      'thermal_status' || 'battery_c' => Icons.device_thermostat_outlined,
      'battery_pct' => Icons.battery_5_bar_outlined,
      'battery_ma' || 'battery_w' => Icons.bolt_outlined,
      'charging' => Icons.power_outlined,
      'movement_ms2' => Icons.vibration_outlined,
      'heading_deg' => Icons.explore_outlined,
      'near' => Icons.back_hand_outlined,
      'magnetic_ut' => Icons.album_outlined,
      'turn_dps' => Icons.screen_rotation_outlined,
      'steps_total' => Icons.directions_walk_outlined,
      'wifi_rssi' || 'wifi_count' || 'wifi_best_dbm' => Icons.wifi_outlined,
      'wifi_rtt_m' || 'wifi_rtt_aps' => Icons.router_outlined,
      'ble_count' || 'ble_best_dbm' => Icons.bluetooth_outlined,
      'uwb_available' => Icons.sensors_outlined,
      'place_accuracy_m' || 'speed_ms' || 'gnss_sats' => Icons.place_outlined,
      'screen_on' => Icons.smartphone_outlined,
      'storage_free_gb' => Icons.sd_storage_outlined,
      _ => Icons.sensors_outlined,
    };

/// What each reading is, in plain words, with what it cannot tell.
String sensorAbout(String key) => switch (key) {
      'light_lux' => 'How much light falls on the front of the phone. A lit room is around 100 to 500 lx, daylight thousands. Face down or in a pocket it reads the pocket, not the room.',
      'pressure_hpa' => 'The air\'s pressure. It falls before bad weather and as you climb: about 1 hPa for 8 metres.',
      'room_c' => 'The air around the phone. A phone in use warms itself, so it can read high.',
      'humidity_pct' => 'How damp the air around the phone is.',
      'thermal_status' => 'Android\'s own heat level: 0 is normal, 1 light, 2 moderate, 3 severe and up, where the phone slows itself down.',
      'battery_pct' => 'How full the battery is.',
      'battery_c' => 'The temperature inside the battery. Over 40°C for long stretches wears it out.',
      'battery_ma' => 'The current in or out of the battery. Phone makers report it differently, so compare it with itself rather than with another phone.',
      'battery_w' => 'The power going into the battery while charging, or out of it (minus) in use, worked out from its voltage and current.',
      'charging' => 'Whether the phone is charging.',
      'movement_ms2' => 'How much the phone moves beyond lying still.',
      'heading_deg' => 'Which way the top of the phone points: 0 is magnetic north, 90 is east from it. Metal and magnets nearby throw it off; move the phone in a figure of eight to settle it.',
      'near' => 'Whether something is close over the top of the screen, such as a pocket, a hand or your ear.',
      'magnetic_ut' => 'The strength of the magnetic field. The earth\'s is about 25 to 65 µT; much more means a magnet, steel or wiring close by. It does not tell which.',
      'turn_dps' => 'How fast the phone is turning.',
      'pickups' => 'Times the phone was picked up after lying still, counted in each reading round. A round that starts already moving is not counted.',
      'steps_total' => 'The phone\'s step counter, less the shaking that was not walking, such as in a car. You can reset the live count to zero without changing the steps in your charts.',
      'wifi_rssi' => 'How strong your Wi-Fi is here: -50 dBm is strong, -80 weak.',
      'wifi_count' => 'How many Wi-Fi networks are in reach.',
      'wifi_best_dbm' => 'The strongest network in reach, yours or not.',
      'wifi_rtt_aps' => 'How many routers nearby can measure their distance to the phone.',
      'wifi_rtt_m' => 'The measured distance to the closest router that supports it. Walls add to it.',
      'ble_count' => 'How many Bluetooth devices are in reach.',
      'ble_paired' => 'How many Bluetooth devices you have paired with this phone. Only the count is kept, never a name or address.',
      'ble_best_dbm' => 'The strongest Bluetooth signal in reach.',
      'uwb_available' || 'uwb_ready' => 'This version checks UWB readiness only. Measuring distance requires a second device that shares its UWB address.',
      'place_accuracy_m' => 'How exactly the phone knows where it is.',
      'gnss_sats' => 'How many satellites the last fix could see. More, spread out, usually means a better fix; indoors it can be none.',
      'speed_ms' => 'How fast you were going at each location reading.',
      'screen_on' => 'Whether the screen was on at each reading.',
      'storage_free_gb' => 'How much storage is free.',
      _ => '',
    };

String _groupTitle(HaleySensorGroup g) => switch (g) {
      HaleySensorGroup.environment => 'Light, air and heat',
      HaleySensorGroup.battery => 'Battery',
      HaleySensorGroup.motion => 'Movement and direction',
      HaleySensorGroup.stepTracking => 'Steps',
      HaleySensorGroup.nearbyRadios => 'Nearby Wi-Fi and Bluetooth',
      HaleySensorGroup.soundEvents => 'Sound recognition',
      HaleySensorGroup.healthConnect => 'Health Connect',
      HaleySensorGroup.uwbRanging => 'Ultra wideband',
      HaleySensorGroup.preciseLocation => 'Place and speed',
      HaleySensorGroup.phoneState => 'Screen and storage',
      HaleySensorGroup.biometricReview => 'Biometric checks',
    };

/// A live figure in the words of its own sensor.
String liveWords(SensorEntry e, SensorReading r) {
  if (r.values.isEmpty) return '';
  final v = r.values.first;
  return switch (e.key) {
    'charging' => v > 0.5 ? 'Charging' : 'Not charging',
    'near' => v > 0.5 ? 'Covered' : 'Clear',
    'screen_on' => v > 0.5 ? 'On' : 'Off',
    'thermal_status' => const ['Normal', 'Light', 'Moderate', 'Severe', 'Critical', 'Emergency', 'Shutting down'][v.round().clamp(0, 6)],
    'heading_deg' => '${v.round() % 360}° ${const ['N', 'NE', 'E', 'SE', 'S', 'SW', 'W', 'NW'][((v + 22.5) ~/ 45) % 8]}',
    'movement_ms2' => SensorQueries.withUnit((v - 9.80665).abs(), e.unit),
    'steps_total' => '${v.round()}',
    _ => SensorQueries.withUnit(v, e.unit),
  };
}

Widget haleyCompassPage() => SensorPage(SensorCatalog.of('heading_deg')!, desk: SensorDesk.instance);

void openSensorPage(BuildContext context, Widget page) => Navigator.of(context).push(MaterialPageRoute<void>(builder: (_) => page));

/// The uses gallery (design 8.3): ready uses grouped by what people want, each
/// with one switch. The switch and the spoken phrase write the same alert.
class SensorUsesScreen extends StatefulWidget {
  const SensorUsesScreen({super.key, required this.desk});
  final SensorDesk desk;

  @override
  State<SensorUsesScreen> createState() => _SensorUsesScreenState();
}

class _SensorUsesScreenState extends State<SensorUsesScreen> {
  bool _fallOn = false;
  String _fallContact = '', _fallProblem = '';

  @override
  void initState() {
    super.initState();
    unawaited(_fall());
  }

  Future<void> _fall() async {
    final on = await HaleySensorFall.on();
    final contact = await HaleySensorFall.contact();
    final problem = await HaleySensorFall.problem();
    if (mounted) setState(() {
      _fallOn = on;
      _fallContact = contact;
      _fallProblem = problem;
    });
  }

  @override
  Widget build(BuildContext context) => Scaffold(
        appBar: AppBar(title: const Text('Ready-made uses')),
        body: ListenableBuilder(
          listenable: widget.desk,
          builder: (context, _) => ListView(padding: const EdgeInsets.fromLTRB(14, 14, 14, 40), children: [
            HaleyGroup(title: 'Safety check', rows: [
              HaleyRow(
                mark: Icons.emergency_outlined,
                title: 'Fall check',
                detail: _fallProblem.isNotEmpty ? _fallProblem : _fallContact.isEmpty
                    ? 'Off until you name the contact it would message. Say "turn on fall check for" and their name.'
                    : 'Contact: $_fallContact. Needs wake listening and Text permission. Tap the alert or say "I am okay" to cancel within one minute.',
                control: Semantics(label: 'Fall check', child: Switch(
                  value: _fallOn,
                  onChanged: (v) async {
                    final said = v ? await HaleySensorFall.turnOn() : await HaleySensorFall.turnOff();
                    await _fall();
                    if (context.mounted) _say(context, said);
                  },
                )),
              ),
            ]),
            for (final area in SensorUses.areas)
              if (SensorUses.all.any((u) => u.area == area) || _tools.any((x) => x.area == area))
                HaleyGroup(title: area, rows: [
                  // Tools that measure now, from the sensors' own pages: nothing to turn on.
                  for (final x in _tools.where((x) => x.area == area))
                    if (x.key == null || SensorCatalog.of(x.key!) != null)
                      HaleyRow(
                        mark: Icons.straighten_outlined,
                        title: x.page.title,
                        detail: x.about,
                        onTap: () => openSensorPage(context,
                            x.key == null ? const HaleySpiritLevelScreen() : SensorPage(SensorCatalog.of(x.key!)!, desk: widget.desk)),
                      ),
                  for (final u in SensorUses.all.where((x) => x.area == area))
                    HaleyRow(
                      mark: Icons.auto_awesome_outlined,
                      title: u.title,
                      detail: u.about,
                      control: Semantics(label: u.title, child: Switch(
                        value: widget.desk.useOn(u),
                        onChanged: (v) async {
                          if (v) {
                            final said = await widget.desk.turnOnUse(u);
                            if (context.mounted) _say(context, said.spoken);
                          } else if (!await widget.desk.setUse(u, false) && context.mounted) {
                            _say(context, 'I could not change that use just now.');
                          }
                        },
                      )),
                    ),
                ]),
          ]),
        ),
      );
}

/// The measuring tools in the uses gallery (design 8.3), each the sensor's existing page, and
/// each named for what it honestly measures.
const _tools = <({String area, AppPage page, String about, String? key})>[
  (area: 'Around the house', page: AppPage.spiritLevel, about: 'A live bubble and angle from the motion sensor.', key: null),
  (area: 'Around the house', page: AppPage.lightCheck, about: 'How bright it is where the phone is, in lux. Uncalibrated.', key: 'light_lux'),
  (area: 'Around the house', page: AppPage.metalSweep, about: 'Sweep the phone along a wall: the magnetic reading rises near metal such as screws or pipes. It cannot see wood studs.', key: 'magnetic_ut'),
  (area: 'Out and about', page: AppPage.altimeter, about: 'On the Air pressure page: mark a spot, then compare somewhere else to see how much higher or lower it is. An estimate, not a map height.', key: 'pressure_hpa'),
  (area: 'My phone', page: AppPage.chargingPower, about: 'The power going into the battery right now, measured by the phone. Not the charger’s rated wattage.', key: 'battery_w'),
  (area: 'My day', page: AppPage.stepCounter, about: 'Steps counted by the phone’s step sensor.', key: 'steps_total'),
];

void _say(BuildContext context, String words) => ScaffoldMessenger.maybeOf(context)
  ?..hideCurrentSnackBar()
  ..showSnackBar(SnackBar(content: Text(words)));

class HaleySensorsScreen extends StatefulWidget {
  const HaleySensorsScreen({super.key, this.desk});
  final SensorDesk? desk;

  @override
  State<HaleySensorsScreen> createState() => _HaleySensorsScreenState();
}

class _HaleySensorsScreenState extends State<HaleySensorsScreen> {
  late final SensorDesk desk = widget.desk ?? SensorDesk.instance;
  Map<String, ({SensorHas has, String? note})> _has = const {};
  List<Map<Object?, Object?>> _all = const [];
  Map<String, List<double?>> _day = const {};
  int _days = 0;
  bool _paused = false, _gestures = false;

  @override
  void initState() {
    super.initState();
    unawaited(_load());
  }

  Future<void> _load() async {
    await desk.load();
    final has = await SensorCatalog.onThisPhone();
    final p = await SharedPreferences.getInstance();
    var all = const <Map<Object?, Object?>>[], days = 0;
    var day = const <String, List<double?>>{};
    try {
      all = [for (final m in await _channel.invokeListMethod<Object?>('sensors') ?? const []) if (m is Map) m];
      days = ((await _channel.invokeMapMethod<String, Object?>('status'))?['days'] as num?)?.toInt() ?? 0;
      if (days > 0) {
        final v = await desk.view(SensorQuery([for (final e in SensorCatalog.entries) if (e.shown) e.key], times: const SensorTimes('hour', 24), bucket: SensorBucket.hour));
        day = {for (final l in v.lines) l.entry.key: l.values};
      }
    } on MissingPluginException {
      // No phone side here.
    } on PlatformException {
      // The record did not answer; the live readings still show.
    }
    if (!mounted) return;
    setState(() {
      _has = has;
      _all = all;
      _days = days;
      _day = day;
      _paused = p.getBool(SensorCatalog.pausedKey) ?? false;
      _gestures = p.getBool('haley_timer_gestures') ?? false;
    });
    if (days > 0) unawaited(desk.lookAgain());
  }

  Future<void> _pref(String key, bool on) async {
    await (await SharedPreferences.getInstance()).setBool(key, on);
    try {
      await _channel.invokeMethod<void>('arm');
    } on MissingPluginException {
      // Armed at the next start.
    }
    await _load();
  }

  Future<void> _group(HaleySensorGroup g, bool on) async {
    final ok = await SensorDesk.setGroup(g, on);
    if (!mounted) return;
    if (!ok) _say(context, 'Android did not give the permission that needs, so it stays off.');
    await _load();
  }

  @override
  Widget build(BuildContext context) {
    final on = [for (final g in HaleySensorGroup.values) if (SettingsService.instance.sensorAllowed(g)) g];
    return Scaffold(
      appBar: AppBar(title: const Text('Sensors')),
      body: ListenableBuilder(
        listenable: desk,
        builder: (context, _) => RefreshIndicator(
          onRefresh: _load,
          child: ListView(padding: const EdgeInsets.fromLTRB(14, 14, 14, 40), children: [
            HaleyGroup(title: 'The record', rows: [
              HaleyRow(
                mark: _paused ? Icons.pause_circle_outline : Icons.fiber_manual_record_outlined,
                title: on.isEmpty ? 'Nothing is being recorded' : _paused ? 'Recording is paused' : 'Recording every 15 minutes',
                detail: on.isEmpty
                    ? 'Turn on a group below to start. Readings are sealed and stay on this phone.'
                    : '${[for (final g in on) _groupTitle(g)].join(', ')}. ${_days == 0 ? 'Nothing recorded yet.' : '$_days day${_days == 1 ? '' : 's'} kept, sealed on this phone.'}',
                control: on.isEmpty ? null : Semantics(label: 'Recording', child: Switch(value: !_paused, onChanged: (v) => _pref(SensorCatalog.pausedKey, !v))),
              ),
              HaleyRow(
                mark: Icons.straighten_outlined,
                title: 'Spirit level',
                detail: 'A live bubble from the phone’s motion sensor.',
                onTap: () => openSensorPage(context, const HaleySpiritLevelScreen()),
              ),
              HaleyRow(
                mark: Icons.explore_outlined,
                title: 'Compass',
                detail: 'See which way the top of your phone points from magnetic north.',
                onTap: () => openSensorPage(context, haleyCompassPage()),
              ),
              HaleyRow(
                mark: Icons.add_chart_outlined,
                title: 'Make a chart',
                detail: 'Any sensors together, over any time, filtered and grouped your way.',
                onTap: () => openSensorPage(context, SensorChartScreen(desk: desk)),
              ),
            ]),
            _noticed(context),
            if (desk.charts.isNotEmpty)
              HaleyGroup(title: 'My charts', rows: [
                for (final c in desk.charts)
                  HaleyRow(mark: Icons.insert_chart_outlined, title: c.name, detail: c.query.title, onTap: () => openSensorPage(context, SensorChartScreen(desk: desk, query: c.query, name: c.name))),
              ]),
            SensorAlertGroup(desk: desk),
            HaleyGroup(title: 'Ready-made uses', rows: [
              HaleyRow(
                mark: Icons.auto_awesome_outlined,
                title: 'Ready-made uses',
                detail: 'Washer done, hot battery, it got dark and more, each with one switch. Or say "turn on washer done".',
                onTap: () => openSensorPage(context, SensorUsesScreen(desk: desk)),
              ),
            ]),
            for (final g in HaleySensorGroup.values)
              if (SensorCatalog.entries.any((e) => e.group == g && e.shown)) _sensors(context, g),
            _others(context),
            HaleyGroup(title: 'Private sensor records', rows: [
              for (final key in const ['lat', 'wifi_fp', 'ble_fp'])
                HaleyRow(mark: Icons.lock_outline,
                  title: key == 'lat' ? 'Location coordinates' : SensorCatalog.of(key)!.label,
                  detail: 'Restart and choose what happens to the records. Values stay hidden.',
                  onTap: () => openSensorPage(context, SensorPage(SensorCatalog.of(key)!, desk: desk))),
            ]),
            _uses(context),
            if (_days > 0)
              HaleyGroup(title: 'Delete', rows: [
                HaleyRow(
                  mark: Icons.delete_outline,
                  title: 'Delete the whole record',
                  detail: 'Every reading, for good. This cannot be undone.',
                  onTap: _forget,
                ),
              ]),
          ]),
        ),
      ),
    );
  }

  bool _deletingRecord = false;
  bool _checkingRecordVisibility = false;
  bool _recordReviewLeft = false;

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    if (ModalRoute.isCurrentOf(context) == false && _checkingRecordVisibility) {
      _recordReviewLeft = true;
    }
  }

  Future<void> _forget() async {
    if (_deletingRecord) return;
    final route = ModalRoute.of(context);
    _recordReviewLeft = false;
    bool current() => mounted && !_recordReviewLeft && (route?.isCurrent ?? true);
    if (!current()) return;
    _deletingRecord = true;
    try {
      final yes = await showDialog<bool>(
        context: context,
        builder: (c) => AlertDialog(
          title: const Text('Delete the whole sensor record?'),
          content: const Text('Every reading is deleted for good. Your alerts and switches stay.'),
          actions: [
            TextButton(onPressed: () => Navigator.pop(c, false), child: const Text('Keep it')),
            FilledButton(onPressed: () => Navigator.pop(c, true), child: const Text('Delete')),
          ],
        ),
      );
      if (yes != true || !current()) return;
      // The confirmation dialog itself is intentional. After it closes,
      // leaving this page while Android checks ownership expires the review.
      _checkingRecordVisibility = true;
      if (await HaleyOwnerCheck.instance.stops('Delete the sensor record') case final why?) {
        if (current()) _say(context, why);
        return;
      }
      // Android may answer after this screen was closed or covered.
      if (!current()) return;
      int? n;
      try {
        n = await _channel.invokeMethod<int>('forget');
      } on PlatformException {
        n = null;
      }
      if (!current()) return;
      _say(context, n == null ? 'I could not delete the sensor record.' : 'The sensor record is deleted.');
      await _load();
    } finally {
      _checkingRecordVisibility = false;
      _deletingRecord = false;
    }
  }

  Widget _noticed(BuildContext context) {
    final offer = desk.offered;
    final told = desk.toldFindings;
    final looked = desk.lookedAt;
    return HaleyGroup(title: 'What I noticed', rows: [
      HaleyRow(
        mark: Icons.lightbulb_outline,
        title: 'One notice a day',
        detail: 'Haley offers one thing she noticed, once a day, only if you turn this on. Asking "what have you noticed" always works.',
        control: Semantics(label: 'One notice a day', child: Switch(
          value: SettingsService.instance.sensorNoticeAllowed,
          onChanged: (v) async {
            await SettingsService.instance.setSensorNoticeAllowed(v);
            if (v) unawaited(desk.dailyOffer());
            if (context.mounted) setState(() {});
          },
        )),
      ),
      if (offer != null) SensorFindingRow(offer, desk: desk),
      for (final f in told.where((x) => x.id != offer?.id).take(5)) SensorFindingRow(f, desk: desk),
      HaleyRow(
        quiet: true,
        title: desk.looking
            ? 'Looking through the record…'
            : looked == null
                ? 'I look for things that go together, change or stand out once there are a few days of readings.'
                : told.isEmpty
                    ? 'Nothing stands out in ${desk.lookedDays} days.${desk.lookedDays < 14 ? ' Most patterns need about two weeks.' : ''}'
                    : 'From ${desk.lookedDays} days and ${desk.lookedTests} comparisons. Going together does not mean one causes the other.',
        control: HaleyButton('Look again', desk.looking ? null : () => desk.lookAgain(force: true)),
      ),
    ]);
  }

  Widget _sensors(BuildContext context, HaleySensorGroup g) {
    final on = SettingsService.instance.sensorAllowed(g);
    final here = <SensorEntry>[], missing = <SensorEntry>[];
    for (final e in SensorCatalog.entries) {
      if (e.group == g && e.shown) (_has[e.key]?.has == SensorHas.no ? missing : here).add(e);
    }
    return HaleyGroup(
      title: _groupTitle(g),
      about: on ? 'Recording' : 'Not recording',
      control: here.isEmpty ? null : Semantics(label: _groupTitle(g), child: Switch(value: on, onChanged: (v) => _group(g, v))),
      rows: [
        for (final e in here)
          _SensorRow(e, has: _has[e.key], day: _day[e.key], onTap: () async {
            await Navigator.of(context).push(MaterialPageRoute<void>(builder: (_) => SensorPage(e, desk: desk, has: _has[e.key], part: _part(e))));
            await _load();
          }),
        if (missing.isNotEmpty) HaleyRow(quiet: true, title: 'Not on this phone: ${[for (final e in missing) e.label.toLowerCase()].join(', ')}.'),
      ],
    );
  }

  /// The phone's own description of the part behind a reading.
  Map<Object?, Object?>? _part(SensorEntry e) {
    final type = int.tryParse(e.needs.startsWith('sensor:') ? e.needs.substring(7) : '');
    return type == null ? null : _all.where((m) => m['type'] == type).firstOrNull;
  }

  Widget _others(BuildContext context) {
    final known = {for (final e in SensorCatalog.entries) if (e.needs.startsWith('sensor:')) int.tryParse(e.needs.substring(7))};
    final rest = [for (final m in _all) if (!known.contains(m['type']) && m['trigger'] != true) m];
    if (rest.isEmpty) return const SizedBox.shrink();
    return HaleyGroup(title: 'More parts in this phone', rows: [
      HaleyRow(
        key: const PageStorageKey('more-sensors'),
        mark: Icons.memory_outlined,
        title: '${rest.length} more sensors',
        detail: 'Parts the phone lists that Haley does not record. Open one to see its live readings.',
        more: [
          for (final m in rest)
            ListTile(
              dense: true,
              title: Text('${m['name']}'),
              subtitle: Text('${m['maker']}'),
              trailing: const Icon(Icons.chevron_right_rounded),
              onTap: () => openSensorPage(context, SensorPartScreen(m)),
            ),
        ],
      ),
    ]);
  }

  Widget _uses(BuildContext context) {
    void dialog(Widget d) => showDialog<void>(context: context, builder: (_) => d);
    return HaleyGroup(title: 'Things you can do with them', rows: [
      HaleyRow(mark: Icons.flight_outlined, title: 'Planes and satellites overhead', detail: 'Live flights above you and the space station. Needs online features.', onTap: () => dialog(const AirspaceRadarDialog())),
      HaleyRow(mark: Icons.devices_other_outlined, title: 'Devices around me', detail: 'TVs, speakers, printers, computers, Bluetooth and USB.', onTap: () => openSensorPage(context, const HaleyNearbyScreen())),
      HaleyRow(mark: Icons.security_outlined, title: 'Wi-Fi network check', detail: 'Devices on your Wi-Fi and any open camera and login ports. Only for your own network.', onTap: () => dialog(const NetworkAuditDialog())),
      HaleyRow(mark: Icons.pan_tool_outlined, title: 'Air gestures', detail: 'Wave a hand over the top of the phone to skip, pause or take a screenshot.', onTap: () => dialog(const AirGesturesHudWidget())),
      HaleyRow(mark: Icons.bolt_outlined, title: 'Charging readout', detail: 'How fast the phone is charging right now.', onTap: () => dialog(const ArcReactorChargingDialog())),
      HaleyRow(
        mark: Icons.vibration_outlined,
        title: 'Shake or flip to stop a timer',
        detail: 'Motion is watched only while one of Haley\'s timers rings.',
        control: Semantics(label: 'Shake or flip to stop a timer', child: Switch(value: _gestures, onChanged: (v) => _pref('haley_timer_gestures', v))),
      ),
    ]);
  }
}

class _SensorRow extends StatelessWidget {
  const _SensorRow(this.e, {this.has, this.day, required this.onTap});
  final SensorEntry e;
  final ({SensorHas has, String? note})? has;
  final List<double?>? day;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final color = Theme.of(context).colorScheme.primary;
    return LiveReading(e.key, builder: (context, r) {
      final latest = day?.whereType<double>().lastOrNull;
      final words = r != null && r.values.isNotEmpty
          ? liveWords(e, r)
          : latest != null ? 'Last read ${SensorQueries.withUnit(latest, e.unit)}' : r?.none ?? '…';
      return HaleyRow(
        mark: sensorIcon(e.key),
        title: e.label,
        detail: words,
        onTap: onTap,
        control: (day?.whereType<double>().length ?? 0) > 1 ? SensorSpark(day!, color: color) : null,
      );
    });
  }
}

class SensorFindingRow extends StatelessWidget {
  const SensorFindingRow(this.f, {super.key, required this.desk});
  final SensorInsight f;
  final SensorDesk desk;

  @override
  Widget build(BuildContext context) => HaleyRow(
        key: PageStorageKey('finding-${f.id}'),
        mark: switch (f.kind) {
          InsightKind.together => Icons.compare_arrows_outlined,
          InsightKind.condition => Icons.event_repeat_outlined,
          InsightKind.unusual => Icons.priority_high_outlined,
          InsightKind.change || InsightKind.trend => Icons.trending_up_outlined,
          InsightKind.habit => Icons.schedule_outlined,
          InsightKind.record => Icons.emoji_events_outlined,
        },
        title: f.text,
        more: [
          Wrap(spacing: 8, children: [
            TextButton.icon(icon: const Icon(Icons.insert_chart_outlined), label: const Text('Show me'), onPressed: () => openSensorPage(context, SensorChartScreen(desk: desk, query: f.query))),
            TextButton.icon(
                icon: Icon(desk.opinions[f.id] == 'useful' ? Icons.thumb_up : Icons.thumb_up_outlined), label: const Text('Useful'),
                onPressed: () => desk.opine(f, desk.opinions[f.id] == 'useful' ? null : 'useful')),
            TextButton.icon(icon: const Icon(Icons.close), label: const Text("Don't tell me again"), onPressed: () => desk.opine(f, 'never')),
          ]),
        ],
      );
}

/// The alerts, all of them or one sensor's.
class SensorAlertGroup extends StatelessWidget {
  const SensorAlertGroup({super.key, required this.desk, this.only});
  final SensorDesk desk;
  final SensorEntry? only;

  Future<void> _change(BuildContext context, List<SensorAlert> Function(List<SensorAlert>) to, String undone) async {
    if (!await desk.changeAlerts(to, undone) && context.mounted) _say(context, 'I could not change the alerts just now.');
  }

  Future<void> _add(BuildContext context) async {
    if (only?.key.startsWith('sound_') == true) {
      final reply = await desk.soundAlert(only!);
      if (context.mounted) _say(context, reply.spoken);
      return;
    }
    final l = await showDialog<SensorLevel>(context: context, builder: (_) => _AlertDialog(only));
    if (l == null || !context.mounted) return;
    final ok = await desk.addAlert(l);
    final may = await desk.mayAlert();
    if (!context.mounted) return;
    _say(context, !ok ? 'I could not set that alert just now.' : may ? 'The alert is on.' : 'The alert is on, but notifications are off for Haley in Android\'s settings, so you would not see it.');
  }

  @override
  Widget build(BuildContext context) => HaleyGroup(title: 'Tell me when', rows: [
        for (final a in desk.alerts)
          if (only == null || a.level.key == only!.key)
            HaleyRow(
              key: PageStorageKey('alert-${a.id}'),
              mark: Icons.notifications_active_outlined,
              title: a.said,
              detail: SensorDesk.watchedLive(a.level.key) ? '' : 'Looked at every 15 minutes while it is recorded.',
              control: Row(mainAxisSize: MainAxisSize.min, children: [
                IconButton(tooltip: 'Delete this alert', icon: const Icon(Icons.delete_outline, size: 20), onPressed: () => _change(context, (now) => [for (final x in now) if (x.id != a.id) x], 'That sensor alert is back.')),
                Semantics(label: a.said, child: Switch(value: a.on, onChanged: (v) => _change(context, (now) => [for (final x in now) x.id == a.id ? SensorAlert(x.id, x.level, on: v, coolMinutes: x.coolMinutes, pastMinutes: x.pastMinutes, gateKey: x.gateKey) : x], 'That sensor alert is as it was.'))),
              ]),
            ),
        HaleyRow(
          mark: Icons.add_alert_outlined,
          title: 'Add an alert',
          detail: 'A notification when a reading goes over or under a level. Or say "tell me if my battery goes over 42 degrees".',
          onTap: () => _add(context),
        ),
      ]);
}

class _AlertDialog extends StatefulWidget {
  const _AlertDialog(this.only);
  final SensorEntry? only;

  @override
  State<_AlertDialog> createState() => _AlertDialogState();
}

class _AlertDialogState extends State<_AlertDialog> {
  late String _key = widget.only?.key ?? 'battery_c';
  bool _over = true;
  int _hold = 0;
  final _level = TextEditingController();

  @override
  void dispose() {
    _level.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final e = SensorCatalog.of(_key)!;
    final at = double.tryParse(_level.text.trim().replaceAll(',', '.'));
    return AlertDialog(
      title: const Text('Tell me when'),
      content: SingleChildScrollView(
        child: Column(mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.stretch, children: [
          if (widget.only == null)
            DropdownButtonFormField<String>(
              initialValue: _key, isExpanded: true,
              items: [for (final x in SensorCatalog.entries) if (SensorWords.canWatch(x)) DropdownMenuItem(value: x.key, child: Text(x.label))],
              onChanged: (v) => setState(() => _key = v ?? _key),
            )
          else
            Text(e.label, style: Theme.of(context).textTheme.titleMedium),
          const SizedBox(height: 12),
          SegmentedButton<bool>(
            segments: const [ButtonSegment(value: true, label: Text('goes over')), ButtonSegment(value: false, label: Text('goes under'))],
            selected: {_over}, onSelectionChanged: (s) => setState(() => _over = s.first),
          ),
          const SizedBox(height: 12),
          TextField(
            controller: _level, autofocus: true, onChanged: (_) => setState(() {}),
            keyboardType: const TextInputType.numberWithOptions(decimal: true, signed: true),
            decoration: InputDecoration(labelText: 'Level', suffixText: e.unit),
          ),
          const SizedBox(height: 12),
          DropdownButtonFormField<int>(
            initialValue: _hold, decoration: const InputDecoration(labelText: 'And stays there'),
            items: const [
              DropdownMenuItem(value: 0, child: Text('at once')), DropdownMenuItem(value: 1, child: Text('1 minute')),
              DropdownMenuItem(value: 5, child: Text('5 minutes')), DropdownMenuItem(value: 15, child: Text('15 minutes')), DropdownMenuItem(value: 60, child: Text('1 hour')),
            ],
            onChanged: (v) => setState(() => _hold = v ?? 0),
          ),
        ]),
      ),
      actions: [
        TextButton(onPressed: () => Navigator.pop(context), child: const Text('Cancel')),
        FilledButton(onPressed: at == null ? null : () => Navigator.pop(context, (key: _key, over: _over, level: at, holdMinutes: _hold)), child: const Text('Set')),
      ],
    );
  }
}

/// One sensor: its live reading, its history, what was noticed about it, its alerts and its switch.
class SensorPage extends StatefulWidget {
  const SensorPage(this.entry, {super.key, required this.desk, this.has, this.part});
  final SensorEntry entry;
  final SensorDesk desk;
  final ({SensorHas has, String? note})? has;
  final Map<Object?, Object?>? part;

  @override
  State<SensorPage> createState() => _SensorPageState();
}

// Inactive alone can be an ordinary dialog or a transient focus change.
bool _sensorExportBackgrounded(AppLifecycleState state) =>
    state == AppLifecycleState.hidden || state == AppLifecycleState.paused ||
    state == AppLifecycleState.detached;

class _SensorPageState extends State<SensorPage> with WidgetsBindingObserver {
  SensorEntry get e => widget.entry;
  String get _label => e.key == 'lat' ? 'Location coordinates' : e.label;
  late SensorQuery _q = SensorQuery([e.key], times: SensorTimes.today, form: e.roll == SensorRoll.counter ? SensorForm.bars : SensorForm.line);
  bool _kept = true;

  /// The pressure marked for the height-difference tool (instant tools, step 5).
  double? _markedHpa;
  StreamSubscription<String>? _localToolsReset;
  StreamSubscription<SensorResetEvent>? _nativeToolsReset;

  /// Height in metres from air pressure, against sea-level pressure. Weather
  /// moves it too, so a difference over minutes is the honest use.
  static double _altitude(double hpa) => 44330 * (1 - math.pow(hpa / 1013.25, 0.1903).toDouble());

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    final live = SensorLive.instance;
    _localToolsReset = live.localRestarts.listen(_resetTransientTools);
    _nativeToolsReset = live.nativeResetEvents.listen((event) => _resetTransientTools(event.key),
        onError: (Object _) {});
    SharedPreferences.getInstance().then((p) {
      if (mounted) setState(() => _kept = !(p.getBool(e.offKey) ?? false));
    });
  }

  void _resetTransientTools(String key) {
    if (!mounted || (key != e.key && key != SensorDesk.allHistory)) return;
    setState(() {
      // A pressure mark and a completed pulse preview are derived from
      // the previous live session, even when its saved history is kept.
      _markedHpa = null;
      _historyRevision++;
    });
  }

  @override
  void dispose() {
    unawaited(_localToolsReset?.cancel());
    unawaited(_nativeToolsReset?.cancel());
    WidgetsBinding.instance.removeObserver(this);
    super.dispose();
  }

  String? _deviceNote;
  bool _choosing = false;
  bool _watchingDeviceChoice = false;
  bool _deviceChoiceLeft = false;
  bool _reading = false;
  Future<void> _connectedReading() async {
    if (_reading) return;
    _reading = true;
    try {
      final note = await _channel.invokeMethod<String>(e.key == 'health_steps' ? 'importSteps' : 'allowUwb');
      if (mounted) setState(() => _deviceNote = note ?? 'Reading unavailable.');
    } on Exception {
      if (mounted) setState(() => _deviceNote = 'Check access on this phone and try again.');
    } finally {
      _reading = false;
    }
  }

  Future<void> _pickDevice() async {
    if (_choosing || _exporting || _restartingSensor) return;
    final route = ModalRoute.of(context);
    final key = e.key;
    _deviceChoiceLeft = false;
    bool current() => mounted && !_deviceChoiceLeft && e.key == key &&
        (route?.isCurrent ?? true) && !HaleyExperience.locked;
    if (!current()) return;
    _choosing = true;
    _watchingDeviceChoice = true;
    try {
      final asksPermission = await _channel.invokeMethod<bool>('needsSensorConnect') == true;
      if (!current()) return;
      if (asksPermission) {
        await Permission.bluetoothConnect.request();
        if (!current()) return;
      }
      final previous = await _channel.invokeMethod<String>('selectedSensor', {'key': key});
      if (!current() || previous == null) return;
      final devices = await _channel.invokeMapMethod<String,String>('pairedSensors') ?? {};
      if (!current()) return;
      _watchingDeviceChoice = false;
      final address = await showDialog<String>(context: context, builder: (d) => SimpleDialog(
        title: const Text('Paired sensors'),
        children: [
          for (final item in devices.entries)
            SimpleDialogOption(onPressed: () => Navigator.pop(d, item.key), child: Text(item.value)),
          if (devices.isEmpty) const Padding(padding: EdgeInsets.all(16),
            child: Text('Turn on Bluetooth and pair a sensor in Android settings. Allow Nearby devices, then try again.')),
          SimpleDialogOption(onPressed: () => Navigator.pop(d, ''), child: const Text('Disconnect this reading')),
        ],
      ));
      if (!current() || address == null) return;
      _watchingDeviceChoice = true;
      final saved = await _channel.invokeMethod<bool>('chooseSensor', {'key': key, 'address': address, 'expected': previous});
      if (!current()) return;
      if (saved == true && previous != address) {
        ScaffoldMessenger.of(context).showSnackBar(SnackBar(
          content: Text(address.isEmpty ? 'Sensor disconnected' : 'Sensor selected'),
          action: SnackBarAction(label: 'Undo', onPressed: () async {
            if (HaleyExperience.locked) return;
            bool restored = false;
            try {
              restored = await _channel.invokeMethod<bool>('chooseSensor',
                {'key': key, 'address': previous, 'expected': address}) == true;
            } on Exception {
              // A pairing or permission may have gone away.
            }
            if (current()) setState(() => _deviceNote = restored
                ? 'Selection restored' : 'Choose the sensor again to reconnect.');
          }),
        ));
      }
      setState(() => _deviceNote = saved != true ? 'Turn on nearby radios and this reading, then try again.'
          : address.isEmpty ? 'Disconnected' : 'Selected '+devices[address]!+'. Waiting for a compatible reading.');
    } on Exception {
      if (current()) setState(() => _deviceNote = 'Bluetooth is unavailable. Check Nearby devices access.');
    } finally {
      _watchingDeviceChoice = false;
      _choosing = false;
    }
  }

  bool _restartingSensor = false;
  bool _exporting = false;
  bool _checkingExportVisibility = false;
  bool _exportLeft = false;

  Future<void> _export() async {
    if (_exporting || _restartingSensor) return;
    final route = ModalRoute.of(context);
    final query = _q, key = e.key, labelAtOpen = _label;
    _exportLeft = false;
    bool current() => mounted && !_exportLeft && e.key == key &&
        (route?.isCurrent ?? true) && !HaleyExperience.locked;
    if (!current()) return;
    _checkingExportVisibility = true;
    setState(() => _exporting = true);
    try {
      final source = await widget.desk.exportSource(key);
      if (!current()) return;
      if (source == null) {
        _say(context, SensorDesk.exportSourceUnavailable);
        return;
      }
      var range = query.times;
      const custom = SensorTimes('custom', 0);
      // The owner deliberately opened this dialog over the sensor.
      _checkingExportVisibility = false;
      final choice = await showDialog<SensorTimes>(
        context: context,
        builder: (c) => StatefulBuilder(builder: (c, update) => AlertDialog(
          title: Text('Export $labelAtOpen'),
          content: DropdownButtonFormField<SensorTimes>(
            initialValue: range,
            isExpanded: true,
            decoration: const InputDecoration(labelText: 'Date range'),
            items: [
              for (final (name, times) in _spans)
                DropdownMenuItem(value: times, child: Text(switch (name) {
                  '7 days' || '30 days' => 'Last $name',
                  'Year' => 'Last 365 days',
                  _ => name,
                })),
              const DropdownMenuItem(value: custom, child: Text('Custom dates…')),
            ],
            onChanged: (value) => update(() => range = value ?? range),
          ),
          actions: [
            TextButton(onPressed: () => Navigator.pop(c), child: const Text('Cancel')),
            FilledButton(onPressed: () => Navigator.pop(c, range),
                child: Text(range == custom ? 'Choose dates' : 'Save CSV')),
          ],
        )),
      );
      if (choice == null || !current()) return;
      final now = widget.desk.clock();
      ({DateTime from, DateTime to}) dates;
      if (choice == custom) {
        final picked = await showDateRangePicker(
          context: context,
          firstDate: DateTime(now.year - 10),
          lastDate: DateTime(now.year, now.month, now.day),
          currentDate: now,
          initialEntryMode: DatePickerEntryMode.calendarOnly,
          helpText: 'Dates to export',
          saveText: 'Save',
          builder: (c, child) {
            final theme = Theme.of(c);
            return Theme(data: theme.copyWith(datePickerTheme: theme.datePickerTheme.copyWith(
              headerHeadlineStyle: theme.textTheme.titleLarge?.copyWith(fontSize: 20),
            )), child: child!);
          },
        );
        if (picked == null || !current()) return;
        final end = DateTime(picked.end.year, picked.end.month, picked.end.day + 1);
        dates = (from: picked.start, to: end.isBefore(now) ? end : now);
      } else {
        dates = choice.at(now);
      }
      if (!current() || query.streams.singleOrNull != key) return;
      _checkingExportVisibility = true;
      final local = MaterialLocalizations.of(context);
      final label = '$_label · ${local.formatMediumDate(dates.from)} to '
          '${local.formatMediumDate(dates.to.subtract(const Duration(milliseconds: 1)))}';
      final note = await widget.desk.saveCsv(query, dates: dates, label: label,
          expectedSource: source, stillActive: current);
      if (current()) _say(context, note);
    } finally {
      _checkingExportVisibility = false;
      if (mounted) setState(() => _exporting = false);
    }
  }
  String? _restartNote;
  int _historyRevision = 0;
  bool _checkingRestartVisibility = false;
  bool _restartReviewLeft = false;
  bool _verifyingRestartOwner = false;
  ModalRoute<bool>? _restartDialog;

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    // An unconfirmed review cannot be reused after leaving Haley. The native
    // identity check may use a separate activity after an explicit choice.
    if (_sensorExportBackgrounded(state)) {
      if (_exporting) _exportLeft = true;
      if (_restartingSensor && !_verifyingRestartOwner) _restartReviewLeft = true;
    }
    final dialog = _restartDialog;
    if (state == AppLifecycleState.resumed && _restartReviewLeft && dialog != null) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (identical(_restartDialog, dialog) && dialog.isActive) {
          dialog.navigator?.removeRoute(dialog);
        }
      });
    }
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    if (ModalRoute.isCurrentOf(context) == false) {
      // Returning does not revive an old export or restart review.
      if (_checkingRestartVisibility) _restartReviewLeft = true;
      if (_checkingExportVisibility) _exportLeft = true;
      if (_watchingDeviceChoice) _deviceChoiceLeft = true;
    }
  }

  @override
  void didUpdateWidget(covariant SensorPage oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (_restartingSensor && oldWidget.entry.key != e.key) _restartReviewLeft = true;
    if (_exporting && oldWidget.entry.key != e.key) _exportLeft = true;
    if (_choosing && oldWidget.entry.key != e.key) _deviceChoiceLeft = true;
  }

  Future<void> _restartSensor() async {
    if (_restartingSensor || _exporting) return;
    final route = ModalRoute.of(context);
    final key = e.key, label = _label;
    _restartReviewLeft = false;
    bool current() =>
        mounted && !_restartReviewLeft && e.key == key && (route?.isCurrent ?? true);
    if (!current()) return;
    _checkingRestartVisibility = true;
    setState(() => _restartingSensor = true);
    try {
      final source = await HaleySensorRecord.restartSource(key);
      if (!current()) return;
      if (source == null) {
        setState(() => _restartNote = 'I could not identify the selected Bluetooth sensor.');
        return;
      }
      // The review dialog is the deliberate exception to page visibility.
      _checkingRestartVisibility = false;
      final erase = await showDialog<bool>(
        context: context,
        builder: (d) {
          _restartDialog = ModalRoute.of<bool>(d);
          return AlertDialog(
            title: Text('Restart $label?'),
            content: const Text('Keep the saved readings, or erase them permanently from Haley. Other sensors stay unchanged.'),
            actions: [
              TextButton(onPressed: () => Navigator.pop(d), child: const Text('Cancel')),
              TextButton(onPressed: () => Navigator.pop(d, false), child: const Text('Restart and keep history')),
              FilledButton(onPressed: () => Navigator.pop(d, true), child: const Text('Restart and erase history')),
            ],
          );
        },
      );
      _restartDialog = null;
      if (!current() || erase == null) return;
      _checkingRestartVisibility = true;
      if (erase) {
        String? why;
        _verifyingRestartOwner = true;
        try {
          why = await HaleyOwnerCheck.instance.stops('Erase the saved readings for $label');
        } finally {
          _verifyingRestartOwner = false;
        }
        if (!current()) return;
        if (why != null) {
          setState(() => _restartNote = why);
          return;
        }
      }
      final note = await HaleySensorRecord.restartReading(key, label, source, erase: erase);
      if (current()) setState(() => _restartNote = note);
    } finally {
      _checkingRestartVisibility = false;
      if (mounted) setState(() => _restartingSensor = false);
    }
  }
  @override
  Widget build(BuildContext context) {
    final group = SettingsService.instance.sensorAllowed(e.group);
    final part = widget.part;
    if (!e.shown) {
      return Scaffold(appBar: AppBar(title: Text(_label)),
        body: ListView(padding: const EdgeInsets.all(14), children: [
          HaleyRow(title: 'Restart this sensor', mark: Icons.restart_alt,
            detail: _restartNote ?? 'Choose whether to keep or erase its saved history.',
            onTap: _restartingSensor ? null : _restartSensor),
        ]),
      );
    }
    return Scaffold(
      appBar: AppBar(title: Text(e.label)),
      body: ListenableBuilder(
        listenable: widget.desk,
        builder: (context, _) => ListView(padding: const EdgeInsets.fromLTRB(14, 14, 14, 40), children: [
          HaleyRow(title: e.key == 'steps_total' ? 'Reset step counter' : 'Restart this sensor',
              mark: Icons.restart_alt, detail: _restartNote ?? 'Choose whether to keep or erase this sensor’s history.',
              onTap: _restartingSensor || _exporting ? null : _restartSensor),
          if (e.key == 'health_steps' || e.key == 'uwb_ready')
            HaleyRow(title: e.key == 'health_steps' ? 'Import steps' : 'Allow UWB checks',
              mark: Icons.sensors, detail: _deviceNote ?? (e.key == 'health_steps'
                ? 'Save the total so far today. Repeated snapshots are not added together.'
                : sensorAbout(e.key)),
              onTap: _connectedReading),
          if (e.key.startsWith('gatt_'))
            HaleyRow(title: 'Choose paired sensor', mark: Icons.bluetooth, detail: _deviceNote ??
                'History follows your selected device. Disconnect to see older unassigned readings. Turn on nearby radios and this reading to connect.', onTap: _exporting ? null : _pickDevice),
          Card(margin: const EdgeInsets.only(bottom: 20), child: Padding(padding: const EdgeInsets.all(16), child: e.key.startsWith('sound_') ? const Text('While wake listening runs, possible matches appear in History. Only the sound label and time are saved. Do not rely on this for safety.') : e.key == 'health_steps' || e.key == 'uwb_ready' ? const Text('Saved readings appear in History.') : e.key == 'camera_bpm' ? HaleyPulsePanel(key: ValueKey(_historyRevision)) : SensorNow(e.key, entry: e))),
          HaleyGroup(title: 'History', rows: [
            Padding(
              padding: const EdgeInsets.all(12),
              child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                Wrap(spacing: 6, children: [
                  for (final (name, times) in _spans)
                    ChoiceChip(label: Text(name), selected: _q.times == times, onSelected: (_) => setState(() => _q = _q.but(times: times))),
                ]),
                const SizedBox(height: 8),
                SensorChartView(_q, key: ValueKey((_deviceNote, _historyRevision)), desk: widget.desk),
              ]),
            ),
            HaleyRow(mark: Icons.download_outlined, title: 'Export CSV',
                onTap: _exporting || _restartingSensor ? null : _export),
            HaleyRow(mark: Icons.tune_outlined, title: 'Add other sensors, filter or group', onTap: () => openSensorPage(context, SensorChartScreen(desk: widget.desk, query: _q))),
          ]),
          if ([for (final f in widget.desk.toldFindings) if (f.keys.contains(e.key)) f] case final List<SensorInsight> about when about.isNotEmpty)
            HaleyGroup(title: 'What I noticed', rows: [for (final f in about.take(5)) SensorFindingRow(f, desk: widget.desk)]),
          if (e.key.startsWith('sound_') || SensorWords.canWatch(e)) SensorAlertGroup(desk: widget.desk, only: e),
          if (e.key == 'pressure_hpa')
            HaleyGroup(title: 'Height between two places', rows: [
              HaleyRow(
                mark: Icons.height_outlined,
                title: _markedHpa == null ? 'Mark this height' : 'Marked. Go to the other place, then compare.',
                detail: _markedHpa == null
                    ? 'Marks the air pressure here. At the other place, compare tells you how much higher or lower it is. Weather moves it too, so compare within minutes.'
                    : 'Marked at ${_markedHpa!.toStringAsFixed(1)} hPa.',
                onTap: _restartingSensor ? null : () async {
                  final r = SensorLive.instance.watch('pressure_hpa');
                  final v = r.value?.values.firstOrNull;
                  SensorLive.instance.release('pressure_hpa');
                  if (v == null) {
                    if (context.mounted) _say(context, 'No pressure reading just now.');
                    return;
                  }
                  if (_markedHpa == null) {
                    setState(() => _markedHpa = v);
                    if (context.mounted) _say(context, 'Marked here. Go to the other place and tap Compare.');
                  } else {
                    final d = _altitude(v) - _altitude(_markedHpa!);
                    setState(() => _markedHpa = null);
                    if (context.mounted) {
                      _say(context, d.abs() < 0.5
                          ? 'About the same height as where you marked (within half a metre).'
                          : 'This place is about ${d.abs().toStringAsFixed(1)} metres ${d > 0 ? 'higher' : 'lower'} than where you marked.');
                    }
                  }
                },
              ),
            ]),
          HaleyGroup(title: 'Recording', rows: [
            HaleyRow(
              mark: Icons.fiber_manual_record_outlined,
              title: 'Record ${e.label.toLowerCase()}',
              detail: group ? 'Detailed readings are kept ${e.keepDays} days, then only their summaries.' : 'This also turns on "${_groupTitle(e.group)}".',
              control: Semantics(label: 'Record ${e.label.toLowerCase()}', child: Switch(value: group && _kept, onChanged: _record)),
            ),
          ]),
          HaleyGroup(title: 'About', rows: [
            HaleyRow(quiet: true, title: [
              sensorAbout(e.key),
              if (widget.has?.note case final n?) n,
              if (part != null) 'The part: ${part['name']} by ${part['maker']}. Reads up to ${SensorQueries.number((part['range'] as num).toDouble())}, '
                  'in steps of ${_step((part['step'] as num).toDouble())}, and uses ${SensorQueries.number((part['powerMa'] as num).toDouble())} mA while it is on.',
            ].join(' ')),
          ]),
        ]),
      ),
    );
  }

  static String _step(double v) => v >= 0.01 || v == 0 ? SensorQueries.number(v) : v.toStringAsPrecision(1);

  Future<void> _record(bool on) async {
    if (on && !SettingsService.instance.sensorAllowed(e.group) && !await SensorDesk.setGroup(e.group, true)) {
      if (mounted) _say(context, 'Android did not give the permission that needs, so it stays off.');
      return;
    }
    await (await SharedPreferences.getInstance()).setBool(e.offKey, !on);
    if (mounted) setState(() => _kept = on);
  }
}

const _spans = <(String, SensorTimes)>[
  ('Today', SensorTimes.today), ('Yesterday', SensorTimes('calendar day', 1, back: 1)), ('7 days', SensorTimes.week), ('30 days', SensorTimes.month), ('Year', SensorTimes.year),
];

/// The live figure, big, with the last few seconds behind it; a needle for the compass.
class SensorNow extends StatefulWidget {
  const SensorNow(this.sensor, {super.key, this.entry});
  final String sensor;
  final SensorEntry? entry;

  @override
  State<SensorNow> createState() => _SensorNowState();
}

class _SensorNowState extends State<SensorNow> {
  final _trail = <double>[];
  SensorReading? _last;
  bool _calibrating = false;

  @override
  Widget build(BuildContext context) {
    final t = Theme.of(context), e = widget.entry;
    return LiveReading(widget.sensor, fast: true, foregroundOnly: widget.sensor == 'heading_deg', builder: (context, r) {
      if (r != null && !identical(r, _last) && r.values.isNotEmpty) {
        _last = r;
        if (widget.sensor == 'steps_total' && r.values.first == 0) _trail.clear();
        _trail.add(e?.key == 'movement_ms2' ? (r.values.first - 9.80665).abs() : r.values.first);
        if (_trail.length > 200) _trail.removeAt(0);
      }
      if (r == null) {
        _trail.clear();
        _last = null;
      }
      final none = r == null ? 'Reading…' : r.none ??
          (widget.sensor == 'heading_deg' && (r.values.isEmpty || r.accuracy < 2)
              ? 'Compass uncertain. Hold the phone flat, away from metal, or move it in a figure of eight.'
              : null);
      if (none != null) return Text(none, style: t.textTheme.titleMedium);
      final words = e != null ? liveWords(e, r!) : [for (final v in r!.values.take(6)) SensorQueries.number(v)].join('   ');
      return Column(children: [
        Semantics(liveRegion: false, child: Text(words, textAlign: TextAlign.center, style: e == null ? t.textTheme.titleLarge : t.textTheme.displaySmall)),
        if (widget.sensor == 'steps_total')
          Text('Live counter, separate from History', textAlign: TextAlign.center, style: t.textTheme.bodySmall),
        if (r.accuracy == 0 || r.accuracy == 1 && widget.sensor == 'heading_deg')
          Padding(padding: const EdgeInsets.only(top: 4), child: Text('The sensor says it is not sure of this.', style: t.textTheme.bodySmall)),
        if (widget.sensor == 'heading_deg') ...[
          const SizedBox(height: 8),
          const Text('Magnetic north'),
          if (_calibrating)
            Text(
              r.accuracy >= 2
                  ? 'That is settled now. The compass is reading steadily.'
                  : 'Move the phone slowly in a figure of eight, away from metal and magnets, until this settles.',
              textAlign: TextAlign.center,
              style: t.textTheme.bodyMedium,
            ),
          TextButton(
            onPressed: () => setState(() => _calibrating = !_calibrating),
            child: Text(_calibrating ? 'Done' : 'Calibrate the compass'),
          ),
        ],
        const SizedBox(height: 12),
        if (widget.sensor == 'heading_deg')
          Transform.rotate(angle: -r.values.first * math.pi / 180, child: Icon(Icons.navigation_outlined, size: 96, color: t.colorScheme.primary))
        else
          SizedBox(
            height: 72, width: double.infinity,
            child: LayoutBuilder(builder: (context, b) => FittedBox(fit: BoxFit.fill, child: SensorSpark([..._trail], color: t.colorScheme.primary))),
          ),
      ]);
    });
  }
}

/// A part the phone lists that Haley has no words for: what it says, as it says it.
class SensorPartScreen extends StatelessWidget {
  const SensorPartScreen(this.part, {super.key});
  final Map<Object?, Object?> part;

  @override
  Widget build(BuildContext context) => Scaffold(
        appBar: AppBar(title: Text('${part['name']}')),
        body: ListView(padding: const EdgeInsets.all(14), children: [
          Card(child: Padding(padding: const EdgeInsets.all(16), child: SensorNow('sensor:${part['type']}'))),
          HaleyRow(mark: Icons.restart_alt, title: 'Restart this sensor',
            detail: 'Haley does not save a history for this sensor.',
            onTap: () async {
              final note = await HaleySensorRecord.restartReading('sensor:${part['type']}', '${part['name']}', '', erase: false);
              if (context.mounted) _say(context, note);
            }),
          const SizedBox(height: 12),
          HaleySmall('Made by ${part['maker']}. Its own name for itself is ${part['kind']}. These are its raw numbers; the maker says what they mean. Haley does not record it.'),
        ]),
      );
}

/// A question to the record, drawn.
class SensorChartView extends StatefulWidget {
  const SensorChartView(this.query, {super.key, required this.desk, this.onView});
  final SensorQuery query;
  final SensorDesk desk;
  final ValueChanged<SensorView>? onView;

  @override
  State<SensorChartView> createState() => _SensorChartViewState();
}

class _SensorChartViewState extends State<SensorChartView> with WidgetsBindingObserver {
  int _revision = 0;
  StreamSubscription<String>? _nativeErases;

  void _listenForErases() {
    _nativeErases = widget.desk.erasedStreams.listen((key) {
      final query = widget.query;
      if (key == SensorDesk.allHistory || query.streams.contains(key) || query.filters.any((f) => f.key == key)) _invalidate();
    }, onError: (Object _) {});
  }

  void _deskChanged() {
    if (widget.desk.historyRevision(widget.query) != _revision) _invalidate();
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    // A background engine may have erased readings while the app was away.
    if (state == AppLifecycleState.resumed) _invalidate();
  }

  void _invalidate() {
    setState(() {
      _v = null;
      _failed = false;
    });
    unawaited(_load());
  }

  @override
  void dispose() {
    unawaited(_nativeErases?.cancel());
    widget.desk.removeListener(_deskChanged);
    WidgetsBinding.instance.removeObserver(this);
    super.dispose();
  }

  SensorView? _v;
  bool _failed = false;
  int _turn = 0;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    widget.desk.addListener(_deskChanged);
    _listenForErases();
    unawaited(_load());
  }

  @override
  void didUpdateWidget(SensorChartView old) {
    super.didUpdateWidget(old);
    if (old.desk != widget.desk) {
      old.desk.removeListener(_deskChanged);
      widget.desk.addListener(_deskChanged);
      unawaited(_nativeErases?.cancel());
      _listenForErases();
    }
    if (old.desk != widget.desk || !identical(old.query, widget.query)) _invalidate();
  }

  Future<void> _load() async {
    _revision = widget.desk.historyRevision(widget.query);
    final turn = ++_turn;
    SensorView? v;
    try {
      v = await widget.desk.view(widget.query);
    } on PlatformException {
      v = null;
    } on MissingPluginException {
      v = null;
    }
    if (!mounted || turn != _turn) return;
    setState(() {
      _v = v ?? _v;
      _failed = v == null;
    });
    if (v != null) widget.onView?.call(v);
  }

  @override
  Widget build(BuildContext context) {
    final v = _v;
    if (_failed) return const Padding(padding: EdgeInsets.all(16), child: Text('The sensor record did not answer. Try again in a moment.'));
    if (v == null) return const SizedBox(height: 168, child: HaleyLoading('Waiting for a reading'));
    return Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
      HaleySensorChart(v),
      const SizedBox(height: 8),
      HaleySmall(SensorQueries.describe(v)),
    ]);
  }
}

/// Any sensors together, changed by hand the same ways as by voice, then saved or kept as a table.
class SensorChartScreen extends StatefulWidget {
  const SensorChartScreen({super.key, required this.desk, this.query, this.name});
  final SensorDesk desk;
  final SensorQuery? query;
  final String? name;

  @override
  State<SensorChartScreen> createState() => _SensorChartScreenState();
}

class _SensorChartScreenState extends State<SensorChartScreen> with WidgetsBindingObserver {
  late SensorQuery _q = widget.query ?? const SensorQuery(['battery_pct'], times: SensorTimes.week);
  late String? _name = widget.name;
  bool _savingTable = false;
  bool _tableLeft = false;

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (_savingTable && _sensorExportBackgrounded(state)) _tableLeft = true;
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    if (_savingTable && ModalRoute.isCurrentOf(context) == false) _tableLeft = true;
  }

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    // "Add light" said while this is open means this chart.
    widget.desk.touch(_q);
    widget.desk.addListener(_spoken);
  }

  @override
  void dispose() {
    widget.desk.removeListener(_spoken);
    WidgetsBinding.instance.removeObserver(this);
    super.dispose();
  }

  void _spoken() {
    final live = widget.desk.live;
    if (mounted && live != null && !identical(live, _q)) setState(() => _q = live);
  }

  void _set(SensorQuery q) {
    setState(() => _q = q);
    widget.desk.touch(q);
  }

  Widget _pick<T>(String label, T now, List<(String, T)> all, ValueChanged<T> set) => MenuAnchor(
        menuChildren: [
          for (final (name, v) in all)
            MenuItemButton(leadingIcon: Icon(v == now ? Icons.check : null, size: 18), onPressed: () => set(v), child: Text(name)),
        ],
        builder: (context, menu, _) => ActionChip(
          label: Text('$label: ${all.where((x) => x.$2 == now).firstOrNull?.$1 ?? 'other'}'),
          avatar: const Icon(Icons.arrow_drop_down, size: 18),
          onPressed: () => menu.isOpen ? menu.close() : menu.open(),
        ),
      );

  static const _filters = <(String, SensorFilter?)>[
    ('all times', null),
    ('while charging', SensorFilter(key: 'charging', over: 0.5, said: 'while charging')),
    ('while not charging', SensorFilter(key: 'charging', under: 0.5, said: 'while not charging')),
    ('at night', SensorFilter(fromHour: 22, toHour: 6, said: 'at night')),
    ('during the day', SensorFilter(fromHour: 8, toHour: 20, said: 'during the day')),
    ('on weekdays', SensorFilter(days: 'weekdays', said: 'on weekdays')),
    ('on weekends', SensorFilter(days: 'weekends', said: 'on weekends')),
  ];

  @override
  Widget build(BuildContext context) {
    final shown = _q.filters.isEmpty ? null : _filters.where((f) => f.$2?.said == _q.filters.first.said).firstOrNull?.$2;
    final spoken = _q.filters.isNotEmpty && shown == null ? _q.filters.first : null;
    final spans = [..._spans, ('This week', const SensorTimes('calendar week', 1)), ('This month', const SensorTimes('calendar month', 1))];
    return Scaffold(
      appBar: AppBar(title: Text(_name ?? 'Chart'), actions: [
        IconButton(tooltip: 'Save as a spreadsheet', icon: const Icon(Icons.table_view_outlined), onPressed: _savingTable ? null : _table),
        IconButton(tooltip: 'Save this chart', icon: const Icon(Icons.bookmark_add_outlined), onPressed: _save),
        if (_name != null) IconButton(tooltip: 'Delete this saved chart', icon: const Icon(Icons.delete_outline), onPressed: _drop),
      ]),
      body: ListView(padding: const EdgeInsets.fromLTRB(14, 14, 14, 40), children: [
        Wrap(spacing: 6, runSpacing: 2, children: [
          for (final k in _q.streams)
            InputChip(
              label: Text(SensorCatalog.of(k)!.label),
              avatar: CircleAvatar(backgroundColor: SensorColors.of(_q.streams, Theme.of(context).brightness == Brightness.dark)[k], radius: 6),
              onDeleted: _q.streams.length == 1 ? null : () => _set(_q.but(
                  streams: [for (final s in _q.streams) if (s != k) s], form: _q.form == SensorForm.scatter && _q.streams.length == 2 ? SensorForm.line : null)),
            ),
          if (_q.streams.length < 8) ActionChip(avatar: const Icon(Icons.add, size: 18), label: const Text('Add a sensor'), onPressed: _add),
        ]),
        const SizedBox(height: 4),
        Wrap(spacing: 6, runSpacing: 2, children: [
          _pick('Time', _q.times, [...spans, if (!spans.any((s) => s.$2 == _q.times)) (_q.times.said, _q.times)], (v) => _set(_q.but(times: v, bucket: SensorBucket.auto))),
          _pick('Show as', _q.form, [
            ('line', SensorForm.line), ('bars', SensorForm.bars), if (_q.streams.length >= 2) ('one against the other', SensorForm.scatter),
            ('hour by weekday', SensorForm.heat), ('table', SensorForm.table),
          ], (v) => _set(_q.but(form: v, group: v == SensorForm.heat ? SensorGroupBy.none : null))),
          if (_q.form != SensorForm.heat)
            _pick('Group', _q.group, const [('by time', SensorGroupBy.none), ('by hour of day', SensorGroupBy.hourOfDay), ('by weekday', SensorGroupBy.weekday)], (v) => _set(_q.but(group: v))),
          if (_q.form != SensorForm.heat && _q.group == SensorGroupBy.none)
            _pick('Each', _q.bucket, const [
              ('automatic', SensorBucket.auto), ('15 minutes', SensorBucket.quarter), ('hour', SensorBucket.hour), ('day', SensorBucket.day), ('week', SensorBucket.week), ('month', SensorBucket.month),
            ], (v) => _set(_q.but(bucket: v))),
          _pick('Only', spoken ?? shown, [..._filters, if (spoken != null) (spoken.said, spoken)], (v) => _set(_q.but(filters: [if (v != null) v]))),
          _pick('Values', _q.shape, const [
            ('as read', SensorShape.plain), ('smoothed', SensorShape.smooth), ('change', SensorShape.change), ('running total', SensorShape.total), ('each on its own range', SensorShape.normal),
          ], (v) => _set(_q.but(shape: v))),
          if (_q.form != SensorForm.scatter && _q.form != SensorForm.heat)
            FilterChip(label: const Text('Against the time before'), selected: _q.against, onSelected: (v) => _set(_q.but(against: v))),
        ]),
        const SizedBox(height: 12),
        Text(_q.title, style: Theme.of(context).textTheme.titleMedium),
        const SizedBox(height: 8),
        SensorChartView(_q, desk: widget.desk),
        const SizedBox(height: 12),
        const HaleySmall('You can also say it: "add light", "only while charging", "by hour of day", "against last week", "save this as warm evenings".'),
      ]),
    );
  }

  Future<void> _add() async {
    final k = await showModalBottomSheet<String>(
      context: context,
      showDragHandle: true,
      builder: (c) => SafeArea(
        child: ListView(shrinkWrap: true, children: [
          for (final e in SensorCatalog.entries)
            if (e.shown && !_q.streams.contains(e.key)) ListTile(leading: Icon(sensorIcon(e.key)), title: Text(e.label), onTap: () => Navigator.pop(c, e.key)),
        ]),
      ),
    );
    if (k != null && mounted) _set(_q.but(streams: [..._q.streams, k], form: _q.form == SensorForm.heat ? SensorForm.line : null));
  }

  Future<void> _table() async {
    if (_savingTable) return;
    final route = ModalRoute.of(context);
    final desk = widget.desk, query = _q;
    _tableLeft = false;
    bool current() => mounted && !_tableLeft && identical(desk, widget.desk) &&
        identical(query, _q) && (route?.isCurrent ?? true) && !HaleyExperience.locked;
    if (!current()) return;
    setState(() => _savingTable = true);
    try {
      final note = await desk.saveCsv(query, stillActive: current);
      if (current()) _say(context, note);
    } finally {
      if (mounted) setState(() => _savingTable = false);
    }
  }

  Future<void> _save() async {
    final text = TextEditingController(text: _name ?? '');
    final name = await showDialog<String>(
      context: context,
      builder: (c) => AlertDialog(
        title: const Text('Save this chart'),
        content: TextField(controller: text, autofocus: true, decoration: const InputDecoration(labelText: 'Name'), onSubmitted: (t) => Navigator.pop(c, t.trim())),
        actions: [
          TextButton(onPressed: () => Navigator.pop(c), child: const Text('Cancel')),
          FilledButton(onPressed: () => Navigator.pop(c, text.text.trim()), child: const Text('Save')),
        ],
      ),
    );
    if (name == null || name.isEmpty || !mounted) return;
    final ok = await widget.desk.saveChart(name, _q);
    if (!mounted) return;
    if (ok) setState(() => _name = name);
    _say(context, ok ? 'Saved. It always opens with fresh readings.' : 'I could not save that just now.');
  }

  Future<void> _drop() async {
    final ok = await widget.desk.deleteChart(_name!);
    if (!mounted) return;
    _say(context, ok ? 'Deleted. Say "undo" to bring it back.' : 'I could not delete it just now.');
    if (ok) Navigator.pop(context);
  }
}
