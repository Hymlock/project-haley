import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../../services/haley_sensor_desk.dart';
import '../../services/haley_sensor_gate.dart';
import '../../services/settings_service.dart';
import '../haley_sensors_screen.dart';

/// Permissions: the sensor record (Stage 5, owner Dec 9). Each group is its own switch, off by
/// default; while one is on, the phone writes a reading every 15 minutes, sealed on this phone
/// only, and Haley can chart, compare and look for patterns in it by voice.
class HaleySensorRecordTile extends StatefulWidget {
  const HaleySensorRecordTile({super.key});

  @override
  State<HaleySensorRecordTile> createState() => _HaleySensorRecordTileState();
}

class _HaleySensorRecordTileState extends State<HaleySensorRecordTile> {
  static const _channel = MethodChannel('haley/sensor_record');
  static const _groups = <(HaleySensorGroup, String, String)>[
    (HaleySensorGroup.environment, 'Light, air pressure and temperature', 'The light, pressure, room temperature and humidity sensors this phone has, and its heat level.'),
    (HaleySensorGroup.battery, 'Battery', 'Charge, battery temperature, current and charging.'),
    (HaleySensorGroup.motion, 'Movement and heading', 'Two seconds of the motion sensors each round: how much the phone moves, which way it faces, and whether it is covered.'),
    (HaleySensorGroup.stepTracking, 'Steps', 'The step counter. Needs Physical activity permission.'),
    (HaleySensorGroup.nearbyRadios, 'Nearby Wi-Fi and Bluetooth', 'How many networks and devices are near and how strong they are, and distance to routers that support Wi-Fi RTT. Lets you name rooms and places ("this room is the kitchen"). Addresses are kept only as private codes. Needs Nearby devices and precise Location, all the time.'),
    (HaleySensorGroup.soundEvents, 'Sound recognition', 'Only while background wake listening runs. Needs notifications. Saves possible matches and times, never audio. Do not rely on this for safety.'),
    (HaleySensorGroup.healthConnect, 'Health Connect steps', 'Save the daily step count only when you tap Import on the sensor page. Requires read access.'),
    (HaleySensorGroup.uwbRanging, 'UWB', 'This version checks UWB readiness only. Measuring distance requires a second device that shares its UWB address.'),
    (HaleySensorGroup.phoneState, 'Screen and storage', 'Whether the screen is on at each reading, and how much storage is free.'),
    (HaleySensorGroup.preciseLocation, 'Place and speed', 'A location fix each round. Needs precise Location; choose "Allow all the time" so it works while Haley is in the background.'),
  ];
  int _days = 0;
  bool _gestures = false;

  @override
  void initState() {
    super.initState();
    _load();
  }

  bool _listening = false;
  Future<void> _load() async {
    try {
      final p = await SharedPreferences.getInstance();
      if (mounted) setState(() => _gestures = p.getBool('haley_timer_gestures') ?? false);
    } on Object {
      // Host tests without preferences.
    }
    try {
      final s = await _channel.invokeMapMethod<String, Object?>('status');
      if (mounted) setState(() {
        _days = (s?['days'] as num?)?.toInt() ?? 0;
        _listening = s?['soundListening'] == true;
      });
    } on Object {
      // The card's engine or a host test: no native record.
    }
  }

  Future<void> _set(HaleySensorGroup g, bool on) async {
    final changed = await SensorDesk.setGroup(g, on);
    if (!changed && mounted && g == HaleySensorGroup.soundEvents) {
      ScaffoldMessenger.of(context).showSnackBar(const SnackBar(content: Text(
        'Sound recognition needs its model and notifications. Check both before trying again.')));
    }
    if (mounted) setState(() {});
    await _load();
  }

  @override
  Widget build(BuildContext context) {
    final settings = SettingsService.instance;
    return ExpansionTile(
      key: const PageStorageKey('haley-sensor-record'),
      onExpansionChanged: (open) { if (open) _load(); },
      title: const Text('Sensor record'),
      subtitle: Text('Off until you turn a group on. Every 15 minutes the phone saves a reading, sealed on this phone '
          'only, so you can say "chart my light levels today" or "what patterns do you see in my sensor data".'
          '${_days > 0 ? ' $_days days recorded.' : ''}'),
      children: [
        for (final (g, title, what) in _groups)
          SwitchListTile(
            title: Text(title),
            subtitle: Text(g != HaleySensorGroup.soundEvents || !settings.sensorAllowed(g) ? what :
                (_listening ? 'Listening for sounds. ' : 'Not listening now. Check wake listening and notifications. ') + what),
            value: settings.sensorAllowed(g),
            onChanged: (on) => _set(g, on),
          ),
        SwitchListTile(
          title: const Text('Shake or flip to stop a timer'),
          subtitle: const Text('When one of Haley\'s timers rings, shake the phone or turn it face down to stop it. '
              'The motion sensor is watched only while a timer rings, for up to two and a half minutes.'),
          value: _gestures,
          onChanged: (on) async {
            final p = await SharedPreferences.getInstance();
            await p.setBool('haley_timer_gestures', on);
            if (mounted) setState(() => _gestures = on);
          },
        ),
        if (_days > 0)
          TextButton(
            onPressed: () async {
              await Navigator.of(context).push(
                MaterialPageRoute<void>(builder: (_) => const HaleySensorsScreen()),
              );
              if (mounted) await _load();
            },
            child: const Text('Open Sensors to manage history'),
          ),
      ],
    );
  }
}
