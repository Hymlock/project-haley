// Devices around the phone, found without the internet (owner order, Dec 6: "local connections and
// smart discovery"). One look asks every source at once: mDNS through Android's own NsdManager, SSDP
// (TVs, speakers, routers), NetBIOS (Windows PCs, which also tells the address needed to wake one),
// the phone's paired Bluetooth devices and what is plugged in by USB. What belongs to one device is
// put together into one record. Nothing leaves the home network, and the network is not asked unless
// the owner's switch for it is on. The names the owner gives are kept apart from what was seen.
import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'haley_shell.dart';

enum NearbyKind {
  tv('TV', 'TVs'),
  speaker('speaker', 'speakers'),
  printer('printer', 'printers'),
  computer('computer', 'computers'),
  storage('storage drive', 'storage drives'),
  router('router', 'routers'),
  camera('camera', 'cameras'),
  hub('smart home hub', 'smart home hubs'),
  light('light', 'lights'),
  phone('phone or tablet', 'phones and tablets'),
  headphones('headphones', 'headphones'),
  car('car', 'cars'),
  watch('watch', 'watches'),
  usb('USB device', 'USB devices'),
  other('device', 'devices');

  const NearbyKind(this.label, this.many);
  final String label, many;
}

/// One way to reach a device: [type] is 'cast', 'renderer' (a DLNA player), 'printer', 'files', ...
@immutable
final class NearbyService {
  const NearbyService(this.type, {this.port = 0, this.control = '', this.volume = ''});
  final String type;
  final int port;

  /// Where a DLNA player takes its orders: playing, and the volume. For a USB drive, its folder.
  final String control, volume;

  Map<String, Object?> toJson() => {'t': type, if (port > 0) 'p': port, if (control.isNotEmpty) 'c': control, if (volume.isNotEmpty) 'v': volume};
  static NearbyService from(Map<Object?, Object?> m) =>
      NearbyService('${m['t']}', port: (m['p'] as num?)?.toInt() ?? 0, control: '${m['c'] ?? ''}', volume: '${m['v'] ?? ''}');
}

/// What one source said about one device. [rank]: how good its name is, higher is better.
final class Sighting {
  Sighting({
    this.ids = const {}, this.host = '', this.name = '', this.rank = 0, this.kind, this.maker = '', this.model = '', this.mac = '',
    this.services = const [], this.connected,
  });
  final Set<String> ids;
  final String host, name, maker, model, mac;
  final int rank;
  final NearbyKind? kind;
  final List<NearbyService> services;
  final bool? connected;
}

final class NearbyDevice {
  NearbyDevice({
    required this.ids, required this.found, required this.kind, required this.seen, this.host = '', this.maker = '', this.model = '', this.mac = '',
    this.services = const [], this.connected, this.given = '', this.room = '',
  });

  /// Lasting marks of this one device (cast id, UPnP id, hardware address); any one in common is the same device.
  final Set<String> ids;

  /// The name it gives itself, and the one the owner gave.
  final String found, given;
  final String host, maker, model, mac, room;
  final NearbyKind kind;
  final List<NearbyService> services;
  final bool? connected;
  final DateTime seen;

  String get name => given.isNotEmpty ? given : found;

  NearbyService? service(String type) => services.where((s) => s.type == type).firstOrNull;
  bool get plays => service('cast') != null || service('renderer') != null;
  bool get onNetwork => host.isNotEmpty;

  NearbyDevice changed({String? given, String? room, String? mac}) => NearbyDevice(
        ids: ids, found: found, kind: kind, maker: maker, model: model, services: services, connected: connected, host: host, seen: seen,
        mac: mac ?? this.mac, given: given ?? this.given, room: room ?? this.room);

  Map<String, Object?> toJson() => {
        'ids': ids.toList(), 'name': found, 'kind': kind.name, 'host': host, 'maker': maker, 'model': model, 'mac': mac,
        'services': [for (final s in services) s.toJson()], 'seen': seen.millisecondsSinceEpoch,
      };

  static NearbyDevice? from(Object? raw) {
    if (raw is! Map || raw['ids'] is! List) return null;
    return NearbyDevice(
      ids: {for (final i in raw['ids'] as List) '$i'}, found: '${raw['name'] ?? ''}',
      kind: NearbyKind.values.asNameMap()[raw['kind']] ?? NearbyKind.other,
      host: '${raw['host'] ?? ''}', maker: '${raw['maker'] ?? ''}', model: '${raw['model'] ?? ''}', mac: '${raw['mac'] ?? ''}',
      services: [for (final s in raw['services'] as List? ?? const []) if (s is Map) NearbyService.from(s)],
      seen: DateTime.fromMillisecondsSinceEpoch((raw['seen'] as num?)?.toInt() ?? 0),
    );
  }
}

/// What the owner said about a device: its name, its room, the address that wakes it.
final class NearbyNote {
  const NearbyNote({required this.ids, this.name = '', this.room = '', this.mac = ''});
  final Set<String> ids;
  final String name, room, mac;
  bool get empty => name.isEmpty && room.isEmpty && mac.isEmpty;
  Map<String, Object?> toJson() => {
        'ids': ids.toList(),
        if (name.isNotEmpty) 'name': name,
        if (room.isNotEmpty) 'room': room,
        if (mac.isNotEmpty) 'mac': mac,
      };
}

typedef NativeNearby = Future<Object?> Function(String method, [Object? args]);

class HaleyNearby extends ChangeNotifier {
  HaleyNearby({
    NativeNearby? native,
    Future<InternetAddress?> Function()? localAddress,
    Future<List<Sighting>> Function(InternetAddress me, Duration budget)? network,
    Future<bool> Function(String host, List<int> ports)? answers,
    Future<String?> Function(String command)? shell,
    DateTime Function()? clock,
  })  : _native = native ?? _channel.invokeMethod<Object?>,
        _localAddress = localAddress ?? homeAddress,
        _network = network ?? lookAtNetwork,
        _answers = answers ?? answersAt,
        _shell = shell ?? ((c) => HaleyShell.run(c)),
        _clock = clock ?? DateTime.now;

  static HaleyNearby instance = HaleyNearby();
  static const _channel = MethodChannel('haley/nearby');

  static const switchKey = 'haley_nearby_network';
  static const bookKey = 'haley_nearby_book_v1';
  static const seenKey = 'haley_nearby_seen_v1';
  static const keep = Duration(days: 60);

  final NativeNearby _native;
  final Future<InternetAddress?> Function() _localAddress;
  final Future<List<Sighting>> Function(InternetAddress me, Duration budget) _network;
  final Future<bool> Function(String host, List<int> ports) _answers;
  final Future<String?> Function(String command) _shell;
  final DateTime Function() _clock;

  List<NearbyDevice> _devices = const [];
  List<NearbyNote> _book = const [];
  bool _loaded = false, _looking = false;
  DateTime? _lookedAt;
  Future<List<NearbyDevice>>? _look;

  /// Every device known, seen lately or named by the owner; named ones first.
  List<NearbyDevice> get devices => _devices;
  bool get looking => _looking;
  DateTime? get lookedAt => _lookedAt;

  /// The phone's own address at home, or null when it is on no home network.
  Future<InternetAddress?> address() => _localAddress();

  Future<bool> on() async {
    try {
      final p = await SharedPreferences.getInstance();
      await p.reload(); // the screen or the card may have changed it
      return p.getBool(switchKey) ?? false;
    } on Object {
      return false;
    }
  }

  Future<void> setOn(bool value) async {
    await (await SharedPreferences.getInstance()).setBool(switchKey, value);
    notifyListeners();
  }

  /// The names kept from before, so "the living room TV" is known without looking first.
  Future<void> load({bool again = false}) async {
    if (_loaded && !again) return;
    try {
      final p = await SharedPreferences.getInstance();
      await p.reload();
      _book = [
        for (final m in _list(p.getString(bookKey)))
          if (m is Map && m['ids'] is List)
            NearbyNote(ids: {for (final i in m['ids'] as List) '$i'}, name: '${m['name'] ?? ''}', room: '${m['room'] ?? ''}', mac: '${m['mac'] ?? ''}'),
      ];
      final old = _clock().subtract(keep);
      final seen = [for (final m in _list(p.getString(seenKey))) ?NearbyDevice.from(m)];
      _devices = _withNotes([for (final d in seen) if (d.seen.isAfter(old) || _noteFor(d.ids) != null) d]);
      _loaded = true;
      notifyListeners();
    } on Object {
      // No store (a test without one): nothing is known yet.
    }
  }

  static List<Object?> _list(String? raw) {
    try {
      final j = raw == null ? null : jsonDecode(raw);
      return j is List ? j : const [];
    } on FormatException {
      return const [];
    }
  }

  NearbyNote? _noteFor(Set<String> ids) => _book.where((n) => n.ids.any(ids.contains)).firstOrNull;

  List<NearbyDevice> _withNotes(List<NearbyDevice> all) {
    NearbyDevice noted(NearbyDevice d) {
      final n = _noteFor(d.ids);
      return d.changed(given: n?.name ?? '', room: n?.room ?? '', mac: (n?.mac ?? '').isEmpty ? null : n!.mac);
    }

    return [for (final d in all) noted(d)]
      ..sort((a, b) {
        final named = (b.given.isNotEmpty ? 1 : 0) - (a.given.isNotEmpty ? 1 : 0);
        if (named != 0) return named;
        final kind = a.kind.index - b.kind.index;
        return kind != 0 ? kind : a.name.toLowerCase().compareTo(b.name.toLowerCase());
      });
  }

  Future<void> _keepSeen() async {
    try {
      await (await SharedPreferences.getInstance()).setString(seenKey, jsonEncode([for (final d in _devices.take(200)) d.toJson()]));
    } on Object {
      // Known until Haley closes.
    }
  }

  /// Looks at every source the owner allows and gives what is there now; two askers share one look.
  Future<List<NearbyDevice>> look({Duration budget = const Duration(seconds: 4)}) =>
      _look ??= _lookNow(budget).whenComplete(() => _look = null);

  Future<List<NearbyDevice>> _lookNow(Duration budget) async {
    _looking = true;
    notifyListeners();
    try {
      await load(again: true);
      final found = <Sighting>[];
      Future<void> from(Future<List<Sighting>> Function() source) async {
        try {
          found.addAll(await source());
        } on Object {
          // One silent source does not stop the others.
        }
      }

      final me = await on() ? await _localAddress() : null;
      await Future.wait([
        if (me != null) from(() => _network(me, budget)),
        if (me != null) from(() => _mdns(budget)),
        from(_attached),
      ]);
      final now = _clock();
      final before = _devices;
      final fresh = merge(found, now);
      _devices = _withNotes([
        for (final f in fresh)
          // The address that wakes it is learned once and kept; asleep it cannot be asked.
          f.mac.isNotEmpty ? f : f.changed(mac: before.where((d) => d.mac.isNotEmpty && d.ids.any(f.ids.contains)).firstOrNull?.mac),
        for (final d in before)
          if (!fresh.any((f) => f.ids.any(d.ids.contains))) d,
      ]);
      _lookedAt = now;
      await _keepSeen();
      return [for (final d in _devices) if (d.seen == now) d];
    } finally {
      _looking = false;
      notifyListeners();
    }
  }

  /// What NsdManager finds on the home network.
  Future<List<Sighting>> _mdns(Duration budget) async {
    final raw = await _native('services', {'types': mdnsTypes.keys.toList(), 'ms': budget.inMilliseconds});
    return [for (final m in raw as List? ?? const []) if (m is Map) ?mdnsSighting(m)];
  }

  /// Paired Bluetooth devices and USB. No radio scan: both are lists Android already has.
  Future<List<Sighting>> _attached() async {
    final raw = await _native('attached');
    return [for (final m in raw as List? ?? const []) if (m is Map) ?attachedSighting(m)];
  }

  // ------------------------------------------------------------------ putting one device together

  static const mdnsTypes = <String, (String, NearbyKind?)>{
    '_googlecast._tcp': ('cast', null),
    '_airplay._tcp': ('airplay', null),
    '_raop._tcp': ('airplay', null),
    '_spotify-connect._tcp': ('spotify', NearbyKind.speaker),
    '_sonos._tcp': ('sonos', NearbyKind.speaker),
    '_androidtvremote2._tcp': ('tvremote', NearbyKind.tv),
    '_ipp._tcp': ('printer', NearbyKind.printer),
    '_ipps._tcp': ('printer', NearbyKind.printer),
    '_pdl-datastream._tcp': ('printer', NearbyKind.printer),
    '_smb._tcp': ('files', NearbyKind.computer),
    '_workstation._tcp': ('computer', NearbyKind.computer),
    '_ssh._tcp': ('ssh', NearbyKind.computer),
    '_home-assistant._tcp': ('homeassistant', NearbyKind.hub),
    '_hap._tcp': ('homekit', NearbyKind.hub),
    '_matter._tcp': ('matter', null),
    '_matterc._udp': ('matter', null),
    '_mqtt._tcp': ('mqtt', NearbyKind.hub),
    '_rtsp._tcp': ('camera', NearbyKind.camera),
  };

  static Sighting? mdnsSighting(Map<Object?, Object?> m) {
    final type = '${m['type']}'.replaceAll(RegExp(r'^\.|\.$'), '');
    final known = mdnsTypes[type];
    final host = '${m['host'] ?? ''}';
    if (known == null || !private(host)) return null;
    final txt = {for (final e in (m['txt'] as Map? ?? const {}).entries) '${e.key}'.toLowerCase(): '${e.value ?? ''}'};
    String said(String key) => txt[key] ?? '';
    var name = '${m['name'] ?? ''}'.trim();
    final model = [said('md'), said('ty'), said('model'), said('am')].firstWhere((v) => v.isNotEmpty, orElse: () => '');
    final ids = <String>{};
    var kind = known.$2, rank = 3;
    switch (type) {
      case '_googlecast._tcp':
        if (said('id').isNotEmpty) ids.add('cast:${said('id')}');
        if (said('fn').isNotEmpty) name = said('fn');
        rank = 6;
        // Its own list of abilities: the first bit is a picture.
        final can = int.tryParse(said('ca'));
        kind = can == null ? kindFrom('$name $model') ?? NearbyKind.tv : can.isOdd ? NearbyKind.tv : NearbyKind.speaker;
      case '_raop._tcp':
        name = name.contains('@') ? name.substring(name.indexOf('@') + 1) : name; // "A1B2C3D4E5F6@Kitchen"
        kind = kindFrom('$name $model') ?? NearbyKind.speaker;
      case '_airplay._tcp':
        if (mac(said('deviceid')).isNotEmpty) ids.add('mac:${mac(said('deviceid'))}');
        kind = kindFrom('$name $model') ?? (model.startsWith('Mac') ? NearbyKind.computer : NearbyKind.tv);
      case '_ipp._tcp' || '_ipps._tcp':
        if (said('uuid').isNotEmpty) ids.add('uuid:${said('uuid').toLowerCase()}');
        rank = 5;
      case '_smb._tcp' || '_workstation._tcp' || '_ssh._tcp':
        name = name.replaceFirst(RegExp(r' \[[0-9a-fA-F:]{17}\]$'), '');
        kind = kindFrom('$name $model') ?? NearbyKind.computer;
      case '_hap._tcp':
        rank = 2;
        kind = kindFrom('$name $model') ?? kind;
      case '_spotify-connect._tcp' || '_matterc._udp' || '_matter._tcp':
        rank = 0; // codes, not names
        kind = kindFrom(model) ?? kind;
    }
    if (ids.isEmpty && rank > 0 && name.isNotEmpty) ids.add('mdns:${name.toLowerCase()}');
    return Sighting(
        ids: ids, host: host, name: rank == 0 ? '' : name, rank: rank, kind: kind, model: model,
        services: [NearbyService(known.$1, port: (m['port'] as num?)?.toInt() ?? 0)]);
  }

  static Sighting? attachedSighting(Map<Object?, Object?> m) {
    final name = '${m['name'] ?? ''}'.trim(), id = '${m['id'] ?? ''}';
    if (name.isEmpty || id.isEmpty) return null;
    if (m['kind'] == 'usb') {
      final drive = m['drive'] == true;
      return Sighting(
          ids: {'usb:$id'}, name: name, rank: 4, kind: drive ? NearbyKind.storage : NearbyKind.usb, maker: '${m['maker'] ?? ''}', connected: true,
          services: [if (drive) NearbyService('drive', control: '${m['path'] ?? ''}')]);
    }
    final made = (m['class'] as num?)?.toInt() ?? 0;
    // Android's device classes (BluetoothClass.Device).
    final kind = switch (made) {
      0x0420 || 0x0408 => NearbyKind.car,
      0x0404 || 0x0418 => NearbyKind.headphones,
      0x0414 || 0x041C || 0x0428 => NearbyKind.speaker,
      >= 0x0430 && < 0x0440 => NearbyKind.tv,
      >= 0x0700 && < 0x0800 => NearbyKind.watch,
      >= 0x0200 && < 0x0300 => NearbyKind.phone,
      >= 0x0100 && < 0x0200 => NearbyKind.computer,
      _ => kindFrom(name) ?? NearbyKind.other,
    };
    // Its Bluetooth address is not its network address, so it is no "mac:" mark.
    return Sighting(ids: {'bt:$id'}, name: name, rank: 4, kind: kind, connected: m['connected'] == true, services: const [NearbyService('bluetooth')]);
  }

  static final _kindWords = <(RegExp, NearbyKind)>[
    for (final (words, kind) in const [
      (r'printer|laserjet|officejet|deskjet|envy|pixma|ecotank|imageclass|mfc-|dcp-|hl-', NearbyKind.printer),
      (r'nas\b|synology|diskstation|qnap|my ?cloud|readynas|truenas|unraid', NearbyKind.storage),
      (r'ear ?buds?|headphones?|headset|airpods|buds\b|wh-|wf-|quietcomfort', NearbyKind.headphones),
      (r'watch|fitbit|garmin|band\b', NearbyKind.watch),
      (r'speaker|sound ?bar|sonos|home mini|nest mini|nest audio|homepod|echo\b|receiver|denon|bose|jbl|audio\b', NearbyKind.speaker),
      (r'tv\b|television|chromecast|roku|bravia|shield|fire ?stick|appletv|projector|hub max|nest hub|webos|tizen', NearbyKind.tv),
      (r'cam\b|camera|doorbell', NearbyKind.camera),
      (r'router|gateway|access point|mesh|orbi|eero|deco\b', NearbyKind.router),
      (r'bulb|light|lamp|hue|lifx|led strip', NearbyKind.light),
      (r'pc\b|laptop|desktop|macbook|imac|thinkpad|computer|server', NearbyKind.computer),
      (r'phone|iphone|ipad|tablet|galaxy|pixel \d', NearbyKind.phone),
    ])
      (RegExp('\\b(?:$words)', caseSensitive: false), kind),
  ];

  static NearbyKind? kindFrom(String words) => _kindWords.where((k) => k.$1.hasMatch(words)).firstOrNull?.$2;

  /// A hardware address as aa:bb:cc:dd:ee:ff, or '' when it is not one.
  static String mac(String s) {
    final hex = s.toLowerCase().replaceAll(RegExp(r'[\s:.\-]'), '');
    if (!RegExp(r'^[0-9a-f]{12}$').hasMatch(hex) || hex == '0' * 12 || hex == 'f' * 12) return '';
    return [for (var i = 0; i < 12; i += 2) hex.substring(i, i + 2)].join(':');
  }

  /// One record for each device: sightings with the same address on the network, or any mark in
  /// common, are one device. The best name wins, and the surest kind.
  static List<NearbyDevice> merge(List<Sighting> all, DateTime now) {
    final groups = <List<Sighting>>[];
    for (final s in all) {
      final same = [
        for (final g in groups)
          if (g.any((o) => (s.host.isNotEmpty && o.host == s.host) || o.ids.any(s.ids.contains))) g,
      ];
      final into = same.firstOrNull ?? <Sighting>[];
      if (same.isEmpty) groups.add(into);
      for (final g in same.skip(1)) {
        into.addAll(g);
        groups.remove(g);
      }
      into.add(s);
    }
    final out = <NearbyDevice>[];
    for (final g in groups) {
      final ranked = [...g]..sort((a, b) => b.rank.compareTo(a.rank));
      String first(String Function(Sighting) of) => ranked.map(of).firstWhere((v) => v.isNotEmpty, orElse: () => '');
      final hw = first((s) => s.mac), name = first((s) => s.name), model = first((s) => s.model), maker = first((s) => s.maker);
      final ids = {for (final s in g) ...s.ids, if (hw.isNotEmpty) 'mac:$hw'};
      // A thing that only answers with a code, with nothing lasting to know it by, is not listed.
      if (ids.isEmpty) continue;
      final services = <String, NearbyService>{};
      for (final v in ranked.expand((s) => s.services)) {
        final had = services[v.type];
        if (had == null || (had.control.isEmpty && v.control.isNotEmpty)) services[v.type] = v;
      }
      var kind = ranked.map((s) => s.kind).nonNulls.firstOrNull ?? NearbyKind.other;
      // What it does outweighs what one source calls it: a printer that also shares files is a printer.
      if (services.containsKey('printer')) kind = NearbyKind.printer;
      if (kind == NearbyKind.computer || kind == NearbyKind.other) kind = kindFrom('$name $model $maker') ?? kind;
      final host = first((s) => s.host);
      out.add(NearbyDevice(
        ids: ids, found: [name, model, host].firstWhere((v) => v.isNotEmpty, orElse: () => kind.label), kind: kind, host: host, maker: maker, model: model,
        mac: hw, services: services.values.toList(), connected: g.map((s) => s.connected).nonNulls.firstOrNull, seen: now,
      ));
    }
    return out;
  }

  // ------------------------------------------------------------------ the owner's own names

  /// Names, rooms and wake addresses are the owner's words. "Undo" puts the whole list back
  /// (HaleyPrefsDoor), so there is nothing to file here.
  Future<bool> note(NearbyDevice d, {String? name, String? room, String? wake}) async {
    await load(again: true);
    final before = _noteFor(d.ids);
    final now = NearbyNote(
        ids: {...?before?.ids, ...d.ids}, name: name ?? before?.name ?? '', room: room ?? before?.room ?? '', mac: wake ?? before?.mac ?? '');
    return _putNote(now.ids, now.empty ? null : now);
  }

  /// Forgets a device: its name, its room, and that it was seen. It is listed again when it is found again.
  Future<bool> forget(NearbyDevice d) async {
    await load(again: true);
    final ids = {...?_noteFor(d.ids)?.ids, ...d.ids};
    _devices = [for (final x in _devices) if (!x.ids.any(ids.contains)) x];
    await _keepSeen();
    return _putNote(ids, null);
  }

  Future<bool> _putNote(Set<String> ids, NearbyNote? now) async {
    _book = [for (final b in _book) if (!b.ids.any(ids.contains)) b, ?now];
    _devices = _withNotes(_devices);
    notifyListeners();
    try {
      return await (await SharedPreferences.getInstance()).setString(bookKey, jsonEncode([for (final b in _book) b.toJson()]));
    } on Object {
      return false;
    }
  }

  // ------------------------------------------------------------------ is it there, and waking it

  /// True when [d] answers now. "Nothing listens on that port" is an answer too: it came from the device.
  Future<bool> awake(NearbyDevice d) async {
    if (!d.onNetwork) return false;
    return _answers(d.host, {for (final s in d.services) if (s.port > 0) s.port, 445, 135, 80, 22, 8009, 62078}.toList());
  }

  /// The address that wakes [d], asking the phone's own list of neighbours when it was never told.
  Future<String> wakeAddress(NearbyDevice d) async {
    if (d.mac.isNotEmpty) return d.mac;
    if (!private(d.host)) return '';
    String? out;
    try {
      out = await _shell('ip neigh show ${d.host}');
    } on Object {
      return ''; // no shell: only the owner can tell it
    }
    final found = mac(RegExp(r'lladdr ([0-9a-f:]{17})', caseSensitive: false).firstMatch(out ?? '')?[1] ?? '');
    if (found.isNotEmpty) {
      _devices = [for (final x in _devices) x.ids.any(d.ids.contains) ? x.changed(mac: found) : x];
      await _keepSeen();
    }
    return found;
  }

  /// Six bytes of ones, then the address sixteen times, as every wakeable network card expects.
  static Uint8List wakePacket(String address) {
    final hw = [for (final b in mac(address).split(':')) int.parse(b, radix: 16)];
    return Uint8List.fromList([for (var i = 0; i < 6; i++) 0xff, for (var i = 0; i < 16; i++) ...hw]);
  }

  /// False when the phone is on no home network or nothing could be sent.
  Future<bool> wake(String address) async {
    if (mac(address).isEmpty) return false;
    final me = await _localAddress();
    if (me == null) return false;
    final packet = wakePacket(address);
    RawDatagramSocket? s;
    try {
      s = await RawDatagramSocket.bind(me, 0);
      s.broadcastEnabled = true;
      var sent = 0;
      for (var i = 0; i < 3; i++) {
        for (final to in ['255.255.255.255', '${_net(me.address)}255']) {
          for (final port in const [9, 7]) {
            try {
              sent += s.send(packet, InternetAddress(to), port);
            } on SocketException {
              // One of the ways is not allowed on this network; the other may be.
            }
          }
        }
        await Future<void>.delayed(const Duration(milliseconds: 100));
      }
      return sent > 0;
    } on SocketException {
      return false;
    } finally {
      s?.close();
    }
  }

  /// How strongly each paired device is heard by Bluetooth now (dBm, nearer is higher), by its mark.
  /// Null when Android or the phone's Bluetooth does not let her listen.
  Future<Map<String, int>?> heard() async {
    try {
      final m = await _native('near');
      return m is Map ? {for (final e in m.entries) 'bt:${e.key}': (e.value as num).toInt()} : null;
    } on Object {
      return null;
    }
  }

  // ------------------------------------------------------------------ Android's own pages

  /// Android's own page for 'bluetooth' or 'cast'. True when it came up.
  Future<bool> openPage(String page) async {
    try {
      return await _native('open', {'page': page}) == true;
    } on Object {
      return false;
    }
  }

  /// Hands [path] to Android's print window, which shows the pages and asks. 'OK' when it came up.
  Future<String> printFile(String path, String title, {bool temporary = false}) async {
    try {
      return '${await _native('print', {'path': path, 'title': title, 'temporary': temporary}) ?? 'FAILED'}';
    } on Object {
      return 'FAILED';
    }
  }

  // ------------------------------------------------------------------ the network, plain sockets

  static String _net(String ip) => ip.substring(0, ip.lastIndexOf('.') + 1);

  /// An address inside a home network, never one on the internet.
  static bool private(String host) {
    final a = InternetAddress.tryParse(host);
    if (a == null || a.type != InternetAddressType.IPv4) return false;
    final b = a.rawAddress;
    return b[0] == 10 || (b[0] == 192 && b[1] == 168) || (b[0] == 172 && b[1] >= 16 && b[1] <= 31) || (b[0] == 169 && b[1] == 254);
  }

  /// The phone's address on the home network: Wi-Fi or a cable, never the mobile network or a VPN.
  static Future<InternetAddress?> homeAddress() async {
    for (final n in await NetworkInterface.list(type: InternetAddressType.IPv4)) {
      if (!RegExp(r'^(?:wlan|swlan|eth|en|ap|wi-?fi)', caseSensitive: false).hasMatch(n.name)) continue;
      for (final a in n.addresses) {
        if (private(a.address)) return a;
      }
    }
    return null;
  }

  static Future<bool> answersAt(String host, List<int> ports, {Duration wait = const Duration(milliseconds: 1500)}) async {
    if (ports.isEmpty) return false;
    final done = Completer<bool>();
    var left = ports.length;
    for (final p in ports) {
      unawaited(Socket.connect(host, p, timeout: wait).then((s) {
        s.destroy();
        if (!done.isCompleted) done.complete(true);
      }, onError: (Object e) {
        // "Connection refused" (Linux, Mac, Windows) comes from the device itself.
        final no = e is SocketException ? e.osError?.errorCode : null;
        if (const {111, 61, 1225, 10061}.contains(no) && !done.isCompleted) done.complete(true);
        if (--left == 0 && !done.isCompleted) done.complete(false);
      }));
    }
    return done.future;
  }

  /// SSDP and NetBIOS in one look. Either may fail alone.
  static Future<List<Sighting>> lookAtNetwork(InternetAddress me, Duration budget) async {
    Future<List<Sighting>> safe(Future<List<Sighting>> f) => f.catchError((Object _) => <Sighting>[]);
    final r = await Future.wait([safe(_ssdp(me, budget)), safe(_netbios(me, budget))]);
    return [...r[0], ...r[1]];
  }

  static Future<List<Sighting>> _ssdp(InternetAddress me, Duration budget) async {
    final s = await RawDatagramSocket.bind(me, 0);
    final pages = <String, String>{}; // the description's address, and who sent it
    try {
      s.setRawOption(RawSocketOption(RawSocketOption.levelIPv4, RawSocketOption.IPv4MulticastInterface, me.rawAddress));
    } on Object {
      // The address it is bound to already picks the network on most phones.
    }
    s.multicastHops = 2;
    final heard = s.listen((e) {
      if (e != RawSocketEvent.read) return;
      final d = s.receive();
      if (d == null || pages.length >= 100) return;
      final where = RegExp(r'^location:\s*(\S+)', caseSensitive: false, multiLine: true).firstMatch(latin1.decode(d.data))?[1];
      if (where != null) pages[where] = d.address.address;
    });
    try {
      final group = InternetAddress('239.255.255.250');
      for (var i = 0; i < 2; i++) {
        for (final st in const ['ssdp:all', 'upnp:rootdevice', 'urn:schemas-upnp-org:device:MediaRenderer:1']) {
          s.send(ascii.encode('M-SEARCH * HTTP/1.1\r\nHOST: 239.255.255.250:1900\r\nMAN: "ssdp:discover"\r\nMX: 2\r\nST: $st\r\n\r\n'), group, 1900);
        }
        await Future<void>.delayed(const Duration(milliseconds: 200));
      }
      await Future<void>.delayed(budget - const Duration(milliseconds: 1400));
    } finally {
      await heard.cancel();
      s.close();
    }
    return (await Future.wait([for (final p in pages.entries) describe(p.key, p.value)])).nonNulls.toList();
  }

  /// The page a device points at, read only from that same device, and only a small one.
  static Future<Sighting?> describe(String page, String from, {bool Function(String host) home = private}) async {
    final uri = Uri.tryParse(page);
    if (uri == null || uri.scheme != 'http' || uri.host != from || !home(from)) return null;
    final c = HttpClient()..connectionTimeout = const Duration(seconds: 1);
    Future<Sighting?> read() async {
      final req = await c.getUrl(uri);
      req.followRedirects = false;
      final bytes = <int>[];
      await for (final part in await req.close()) {
        bytes.addAll(part);
        if (bytes.length > 256 * 1024) return null;
      }
      return descriptionSighting(utf8.decode(bytes, allowMalformed: true), uri);
    }

    try {
      return await read().timeout(const Duration(seconds: 2));
    } on Object {
      return null;
    } finally {
      c.close(force: true);
    }
  }

  static String _plain(String s) =>
      s.replaceAll('&lt;', '<').replaceAll('&gt;', '>').replaceAll('&quot;', '"').replaceAll('&apos;', "'").replaceAll('&amp;', '&').trim();

  /// The words inside the first <[name]> of a small XML page.
  static String tag(String xml, String name) =>
      _plain(RegExp('<(?:[\\w-]+:)?$name(?:\\s[^>]*)?>([^<]*)<', caseSensitive: false).firstMatch(xml)?[1] ?? '');

  static Sighting? descriptionSighting(String xml, Uri page) {
    final type = tag(xml, 'deviceType'), name = tag(xml, 'friendlyName');
    if (name.isEmpty) return null;
    final base = Uri.tryParse(tag(xml, 'URLBase'));
    // Orders go only to the device that described itself.
    String full(String path) {
      if (path.isEmpty) return '';
      final u = (base != null && base.host == page.host ? base : page).resolve(path);
      return u.host == page.host && u.scheme == 'http' ? '$u' : '';
    }

    var play = '', volume = '';
    for (final m in RegExp(r'<service>([\s\S]*?)</service>', caseSensitive: false).allMatches(xml)) {
      final s = tag(m[1]!, 'serviceType');
      if (s.contains(':AVTransport:')) play = full(tag(m[1]!, 'controlURL'));
      if (s.contains(':RenderingControl:')) volume = full(tag(m[1]!, 'controlURL'));
    }
    final model = [tag(xml, 'modelName'), tag(xml, 'modelNumber')].where((v) => v.isNotEmpty).join(' ');
    final maker = tag(xml, 'manufacturer');
    final udn = tag(xml, 'UDN').replaceFirst('uuid:', '').toLowerCase();
    final kind = type.contains('InternetGatewayDevice') || type.contains('WLANAccessPoint')
        ? NearbyKind.router
        : type.contains('Printer')
            ? NearbyKind.printer
            : kindFrom('$name $model $maker') ?? (play.isNotEmpty ? NearbyKind.tv : null);
    return Sighting(
      ids: {udn.isNotEmpty ? 'uuid:$udn' : 'upnp:${name.toLowerCase()}'}, host: page.host, name: name, rank: play.isNotEmpty ? 4 : 2, kind: kind,
      maker: maker, model: model, services: [if (play.isNotEmpty) NearbyService('renderer', port: page.port, control: play, volume: volume)],
    );
  }

  /// Asks each address on the home network for its Windows name; the answer also holds the address that wakes it.
  static Future<List<Sighting>> _netbios(InternetAddress me, Duration budget) async {
    final s = await RawDatagramSocket.bind(me, 0);
    final out = <String, Sighting>{};
    final heard = s.listen((e) {
      if (e != RawSocketEvent.read) return;
      final d = s.receive();
      final found = d == null ? null : netbiosSighting(d.data, d.address.address);
      if (found != null) out[found.host] = found;
    });
    final net = _net(me.address);
    try {
      for (var i = 1; i < 255; i++) {
        if ('$net$i' != me.address) {
          try {
            s.send(netbiosAsk, InternetAddress('$net$i'), 137);
          } on SocketException {
            // Nobody at that address.
          }
        }
        if (i % 32 == 0) await Future<void>.delayed(const Duration(milliseconds: 20));
      }
      await Future<void>.delayed(budget - const Duration(seconds: 2));
    } finally {
      await heard.cancel();
      s.close();
    }
    return out.values.toList();
  }

  static final netbiosAsk = Uint8List.fromList([
    0x48, 0x4c, 0, 0, 0, 1, 0, 0, 0, 0, 0, 0, // one question
    0x20, ...ascii.encode('CK${'A' * 30}'), 0, // "*", as NetBIOS writes it
    0, 0x21, 0, 1, // node status, internet
  ]);

  static Sighting? netbiosSighting(Uint8List d, String host) {
    // Header 12, name 34, type and class 4, time 4, length 2, then how many names.
    if (d.length < 57 || d[0] != 0x48 || d[1] != 0x4c || (d[2] & 0x80) == 0) return null;
    final n = d[56], end = 57 + n * 18;
    if (d.length < end + 6) return null;
    var name = '';
    for (var at = 57; at < end; at += 18) {
      final group = (d[at + 16] & 0x80) != 0;
      if (!group && d[at + 15] == 0 && name.isEmpty) name = latin1.decode(d.sublist(at, at + 15)).trim();
    }
    if (name.isEmpty) return null;
    final hw = mac([for (final b in d.sublist(end, end + 6)) b.toRadixString(16).padLeft(2, '0')].join());
    return Sighting(
        ids: {'netbios:${name.toLowerCase()}'}, host: host, name: name, rank: 3, kind: NearbyKind.computer, mac: hw,
        services: const [NearbyService('files', port: 445)]);
  }
}
