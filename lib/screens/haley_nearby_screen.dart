import 'package:flutter/material.dart';
import 'package:permission_handler/permission_handler.dart';

import '../services/haley_cast.dart';
import '../services/haley_nearby.dart';
import '../services/haley_nearby_voice.dart';
import '../services/smart_home_service.dart';
import '../widgets/haley_rows.dart';
import '../widgets/network_audit_dialog.dart';

/// The owner's switch for looking on the home network. It asks Android for what that needs.
class HaleyNearbyTile extends StatefulWidget {
  const HaleyNearbyTile({super.key, this.nearby, this.changed});
  final HaleyNearby? nearby;
  final VoidCallback? changed;

  @override
  State<HaleyNearbyTile> createState() => _HaleyNearbyTileState();
}

class _HaleyNearbyTileState extends State<HaleyNearbyTile> {
  HaleyNearby get _nearby => widget.nearby ?? HaleyNearby.instance;
  bool _on = false;

  @override
  void initState() {
    super.initState();
    _load();
  }

  Future<void> _load() async {
    final on = await _nearby.on();
    if (mounted) setState(() => _on = on);
  }

  Future<void> _set(bool on) async {
    if (on) {
      await SmartHomeService.instance.checkLocalNetwork(ask: true);
      try {
        await Permission.bluetoothConnect.request();
      } on Object {
        // Paired devices are left out then; the home network still works.
      }
    }
    await _nearby.setOn(on);
    await _load();
    widget.changed?.call();
  }

  @override
  Widget build(BuildContext context) => SwitchListTile(
        title: const Text('Devices on my home network'),
        subtitle: const Text(
          'Off: Haley never looks around on your Wi-Fi. On: when you ask, she finds the TVs, speakers, printers and computers '
          'on it, plays your files on them and wakes your PC. Nothing leaves your network.',
        ),
        value: _on,
        onChanged: _set,
      );
}

/// Every device around the phone: on the home network, paired by Bluetooth, plugged in. Each can be
/// named, put in a room, and used, the same as by voice.
class HaleyNearbyScreen extends StatefulWidget {
  const HaleyNearbyScreen({super.key, this.voice});
  final HaleyNearbyVoice? voice;

  @override
  State<HaleyNearbyScreen> createState() => _HaleyNearbyScreenState();
}

class _HaleyNearbyScreenState extends State<HaleyNearbyScreen> {
  late final HaleyNearbyVoice _voice = widget.voice ?? HaleyNearbyVoice.instance;
  HaleyNearby get _nearby => _voice.nearby;
  String? _note;
  bool _busy = false;

  @override
  void initState() {
    super.initState();
    _nearby.load(again: true).then((_) => _nearby.look());
  }

  static IconData icon(NearbyKind k) => switch (k) {
        NearbyKind.tv => Icons.tv_outlined,
        NearbyKind.speaker => Icons.speaker_outlined,
        NearbyKind.printer => Icons.print_outlined,
        NearbyKind.computer => Icons.computer_outlined,
        NearbyKind.storage => Icons.storage_outlined,
        NearbyKind.router => Icons.router_outlined,
        NearbyKind.camera => Icons.videocam_outlined,
        NearbyKind.hub => Icons.hub_outlined,
        NearbyKind.light => Icons.lightbulb_outline,
        NearbyKind.phone => Icons.smartphone_outlined,
        NearbyKind.headphones => Icons.headphones_outlined,
        NearbyKind.car => Icons.directions_car_outlined,
        NearbyKind.watch => Icons.watch_outlined,
        NearbyKind.usb => Icons.usb_outlined,
        NearbyKind.other => Icons.devices_other_outlined,
      };

  Future<void> _do(Future<String?> Function() work) async {
    if (_busy) return;
    setState(() {
      _busy = true;
      _note = null;
    });
    try {
      final said = await work();
      if (mounted) setState(() => _note = said);
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _ask(NearbyOp op, NearbyDevice d, {String what = ''}) =>
      _do(() => _voice.run((op: op, device: d.name, what: what, steer: '', by: 0)));

  Future<void> _edit(NearbyDevice d) async {
    final name = TextEditingController(text: d.given), room = TextEditingController(text: d.room), mac = TextEditingController(text: d.mac);
    final ok = await showDialog<bool>(
      context: context,
      builder: (c) => AlertDialog(
        title: Text(d.found),
        content: SingleChildScrollView(
          child: Column(mainAxisSize: MainAxisSize.min, children: [
            TextField(controller: name, decoration: const InputDecoration(labelText: 'Your name for it')),
            TextField(controller: room, decoration: const InputDecoration(labelText: 'Room')),
            if (d.onNetwork)
              TextField(controller: mac, decoration: const InputDecoration(labelText: 'Hardware address, to wake it', hintText: 'aa:bb:cc:dd:ee:ff')),
          ]),
        ),
        actions: [
          TextButton(onPressed: () => Navigator.pop(c, false), child: const Text('Cancel')),
          FilledButton(onPressed: () => Navigator.pop(c, true), child: const Text('Save')),
        ],
      ),
    );
    final (n, r, m) = (name.text.trim(), room.text.trim(), mac.text.trim());
    if (ok != true || !mounted) return;
    if (m.isNotEmpty && HaleyNearby.mac(m).isEmpty) {
      setState(() => _note = 'That is not a hardware address. It looks like aa:bb:cc:dd:ee:ff.');
      return;
    }
    await _do(() async => await _nearby.note(d, name: n, room: r, wake: HaleyNearby.mac(m)) ? 'Saved.' : 'I could not save that.');
  }

  Widget _row(NearbyDevice d, bool now) {
    final sleeps = d.onNetwork && (d.kind == NearbyKind.computer || d.kind == NearbyKind.storage || d.mac.isNotEmpty);
    final about = [
      if (d.given.isNotEmpty && d.found != d.given) d.found,
      if (d.room.isNotEmpty) d.room,
      if (d.maker.isNotEmpty || d.model.isNotEmpty) '${d.maker} ${d.model}'.trim(),
      if (d.host.isNotEmpty) d.host,
    ].join(', ');
    return HaleyRow(
      key: ValueKey(d.ids.first),
      mark: icon(d.kind),
      title: d.name,
      detail: '${d.kind.label}, ${d.connected == true ? 'connected' : d.onNetwork ? (now ? 'here now' : 'not seen this time') : 'paired'}${about.isEmpty ? '' : '\n$about'}',
      more: [
        Wrap(spacing: 8, runSpacing: 4, children: [
          if (d.plays) ...[
            TextButton.icon(onPressed: _busy ? null : () => _ask(NearbyOp.cast, d, what: 'my last photo'), icon: const Icon(Icons.photo_outlined), label: const Text('Show my last photo')),
            TextButton.icon(onPressed: _busy ? null : () => _ask(NearbyOp.cast, d, what: 'my last video'), icon: const Icon(Icons.movie_outlined), label: const Text('Play my last video')),
            TextButton.icon(onPressed: _busy ? null : () => _ask(NearbyOp.cast, d, what: 'my last song'), icon: const Icon(Icons.music_note_outlined), label: const Text('Play my last song')),
          ],
          if (d.kind == NearbyKind.printer)
            TextButton.icon(onPressed: _busy ? null : () => _ask(NearbyOp.print, d, what: 'my last photo'), icon: const Icon(Icons.print_outlined), label: const Text('Print my last photo')),
          if (sleeps) ...[
            TextButton.icon(onPressed: _busy ? null : () => _ask(NearbyOp.wake, d), icon: const Icon(Icons.power_settings_new), label: const Text('Wake')),
            TextButton.icon(onPressed: _busy ? null : () => _ask(NearbyOp.awake, d, what: 'on'), icon: const Icon(Icons.help_outline), label: const Text('Is it on?')),
          ],
          if (d.service('bluetooth') != null) ...[
            TextButton.icon(
                onPressed: _busy ? null : () => _ask(NearbyOp.connect, d, what: d.connected == true ? 'disconnect' : 'connect'),
                icon: const Icon(Icons.bluetooth), label: Text(d.connected == true ? 'Disconnect' : 'Connect')),
            TextButton.icon(onPressed: _busy ? null : () => _ask(NearbyOp.find, d), icon: const Icon(Icons.radar), label: const Text('How close?')),
          ],
          if (d.service('drive') != null)
            TextButton.icon(onPressed: _busy ? null : () => _do(() => _voice.run((op: NearbyOp.drive, device: '', what: d.name, steer: '', by: 0))), icon: const Icon(Icons.folder_open), label: const Text('Open')),
          TextButton.icon(onPressed: _busy ? null : () => _edit(d), icon: const Icon(Icons.edit_outlined), label: const Text('Name and room')),
          TextButton.icon(onPressed: _busy ? null : () => _ask(NearbyOp.forget, d), icon: const Icon(Icons.close), label: const Text('Forget')),
        ]),
      ],
    );
  }

  Widget _playing() => Row(mainAxisAlignment: MainAxisAlignment.center, children: [
        for (final (icon, tip, op, by) in const [
          (Icons.pause, 'Pause', 'pause', 0.0),
          (Icons.play_arrow, 'Play', 'resume', 0.0),
          (Icons.volume_down, 'Quieter', 'louder', -0.1),
          (Icons.volume_up, 'Louder', 'louder', 0.1),
          (Icons.stop, 'Stop', 'stop', 0.0),
        ])
          IconButton(tooltip: tip, icon: Icon(icon), onPressed: () => _do(() => HaleyCast.instance.steer(op, by))),
      ]);

  @override
  Widget build(BuildContext context) => ListenableBuilder(
        listenable: _nearby,
        builder: (context, _) {
          final all = _nearby.devices, at = _nearby.lookedAt;
          bool now(NearbyDevice d) => at != null && d.seen == at;
          List<Widget> rows(bool Function(NearbyDevice d) which) => [for (final d in all) if (which(d)) _row(d, now(d))];
          final network = rows((d) => d.onNetwork), other = rows((d) => !d.onNetwork);
          return Scaffold(
            appBar: AppBar(title: const Text('Devices around me'), actions: [
              IconButton(tooltip: 'Look again', icon: const Icon(Icons.refresh), onPressed: _nearby.looking ? null : () => _nearby.look()),
            ]),
            body: ListView(padding: const EdgeInsets.fromLTRB(16, 12, 16, 36), children: [
              if (_nearby.looking || _busy) const Padding(padding: EdgeInsets.only(bottom: 12), child: LinearProgressIndicator()),
              if (_note != null) Padding(padding: const EdgeInsets.fromLTRB(4, 0, 4, 12), child: Text(_note!)),
              if (HaleyCast.instance.active) HaleyGroup(title: 'Playing now', rows: [_playing()]),
              HaleyGroup(title: 'On my home network', rows: [
                HaleyNearbyTile(nearby: _nearby, changed: _nearby.look),
                ...network,
              ]),
              if (other.isNotEmpty) HaleyGroup(title: 'Bluetooth and USB', rows: other),
              TextButton.icon(
                onPressed: () => showDialog<void>(context: context, builder: (_) => const NetworkAuditDialog()),
                icon: const Icon(Icons.security_outlined),
                label: const Text('Check my network for open doors'),
              ),
            ]),
          );
        },
      );
}
