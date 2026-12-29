import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:http/http.dart' as http;

import 'haley_undo.dart';
import 'settings_service.dart';

/// A Home Assistant entity Haley can name, control or read.
class SmartDeviceEntity {
  final String entityId;
  final String friendlyName;
  final String state; // 'on', 'off', 'unavailable', a number for sensors...
  final Map<String, dynamic> attributes;

  /// The Home Assistant area (room), when the hub has one for it.
  final String? area;

  const SmartDeviceEntity({
    required this.entityId,
    required this.friendlyName,
    required this.state,
    this.attributes = const {},
    this.area,
  });

  String get domain => entityId.split('.').first;
  bool get isOn => state.toLowerCase() == 'on';
  bool get isLight => domain == 'light';
  bool get isSwitch => domain == 'switch';
  bool get isScene => domain == 'scene';

  SmartDeviceEntity copyWith({String? state, Map<String, dynamic>? attributes, String? area}) => SmartDeviceEntity(
        entityId: entityId,
        friendlyName: (attributes?['friendly_name'] as String?) ?? friendlyName,
        state: state ?? this.state,
        attributes: attributes ?? this.attributes,
        area: area ?? this.area,
      );
}

/// Smart home through the owner's own Home Assistant on the home network.
///
/// Behind its own Smart Home switch and, on newer Android, the local-network
/// permission. A hub on the home network works with Online features off; only a
/// remote address (such as Nabu Casa) needs the Online features switch. The token is kept sealed
/// by an Android Keystore key (SettingsService / HaleySecrets). Lists lights,
/// switches, scenes, scripts, climate, sensors, locks, covers, fans and media
/// players with their rooms, and keeps their state live over Home Assistant's
/// WebSocket while the "Live updates" switch is on. No demo devices: an empty
/// list means the hub was not reached.
class SmartHomeService extends ChangeNotifier {
  SmartHomeService._() {
    SettingsService.instance.addListener(_connectionSettingsChanged);
  }
  static final SmartHomeService instance = SmartHomeService._();

  static const domains = {
    'light', 'switch', 'scene', 'script', 'climate', 'sensor', 'binary_sensor', 'lock', 'cover', 'fan',
    'media_player', 'input_boolean', 'vacuum',
  };

  final http.Client _normalClient = http.Client();
  @visibleForTesting
  http.Client? clientForTest;
  http.Client get _client => clientForTest ?? _normalClient;

  final Map<String, SmartDeviceEntity> _byId = {};
  String? _entityEndpoint;
  List<SmartDeviceEntity> get entities =>
      _entityEndpoint == _configuredEndpoint ? List.unmodifiable(_byId.values) : const [];

  bool _isConnecting = false;
  bool get isConnecting => _isConnecting;

  String? _lastError;
  String? get lastError => _lastError;

  DateTime? _refreshedAt;

  /// A hub on the home network works offline; only a remote address (such as
  /// Nabu Casa) needs the Online features switch.
  static bool isLocalAddress(String url) {
    final host = (Uri.tryParse(url.contains('://') ? url : 'http://$url')?.host ?? '').toLowerCase();
    if (host.isEmpty) return false;
    final address = InternetAddress.tryParse(host);
    if (address != null) {
      if (address.isLoopback || address.isLinkLocal) return true;
      final bytes = address.rawAddress;
      if (address.type == InternetAddressType.IPv6) {
        // Only unique-local IPv6 here; an arbitrary literal isn't a hostname.
        // Don't turn a public address into an offline exception through IPv4 mapping.
        return bytes.isNotEmpty && (bytes[0] & 0xfe) == 0xfc;
      }
      final a = bytes[0], b = bytes[1];
      return a == 10 || (a == 192 && b == 168) || (a == 172 && b >= 16 && b <= 31) ||
          (a == 100 && b >= 64 && b <= 127);
    }
    if (host.contains(':')) return false; // an unrecognized address is not a local hostname
    return !host.contains('.') || RegExp(r'\.(local|lan|home|internal|home\.arpa)$').hasMatch(host);
  }

  static const _localNet = MethodChannel('haley/local_network');

  /// Android's local-network permission (true on versions without it).
  bool _localGranted = true;

  Future<bool> checkLocalNetwork({bool ask = false}) async {
    try {
      _localGranted = await _localNet.invokeMethod<bool>(ask ? 'request' : 'granted') ?? !Platform.isAndroid;
    } catch (_) {
      // Android itself reports granted on old builds; a missing phone check is not a grant.
      _localGranted = !Platform.isAndroid;
    }
    return _localGranted;
  }

  /// Said when only the Online features switch stands in the way (a hub outside the home network).
  static const outsideNeedsOnline =
      'That Home Assistant address is outside your home network. Turn on Online features in Permissions to use it.';

  static const localNeedsPermission =
      'Android needs to allow Haley on your home network. Open Android app settings for Haley and allow Local network access.';

  /// Why Haley may not talk to the hub now, or null.
  String? blockedReason() {
    final s = SettingsService.instance;
    final url = s.homeAssistantUrl.trim();
    if (!s.smartHomeEnabled) return 'Smart home is off. Turn it on in Haley settings.';
    if (url.isEmpty) return 'Add your Home Assistant address in Haley settings.';
    if (isLocalAddress(url)) {
      if (!_localGranted) return localNeedsPermission;
    } else if (!s.onlineAllowed) {
      return outsideNeedsOnline;
    }
    return null;
  }

  bool get configured => blockedReason() == null;

  String get _configuredEndpoint =>
      SettingsService.cleanHomeAssistantBase(SettingsService.instance.homeAssistantUrl);

  /// Read the same owner-configured destination across the app and wake engines.
  Future<String> currentEndpoint() async {
    await SettingsService.instance.reread();
    return _configuredEndpoint;
  }

  Future<String> _token() => SettingsService.instance.loadHomeAssistantToken();

  Future<bool> _sameEndpoint(String base, int onlineTurn) async {
    if (await currentEndpoint() != base) return false;
    final local = isLocalAddress(base);
    final before = blockedReason();
    if (before != null && (!local || before != localNeedsPermission)) return false;
    if (local && !await checkLocalNetwork()) return false;
    return base == _configuredEndpoint && blockedReason() == null &&
        (local || SettingsService.instance.onlineTurn == onlineTurn);
  }

  /// Credentials and the final request stay on the exact selected hub. The
  /// awaited secret/read-back may outlive a settings change. A hub redirect
  /// cannot change the destination or carry over this request's credentials.
  Future<http.Response?> _request(
    String base, int onlineTurn, String path, {
    String method = 'GET',
    Map<String, dynamic>? body,
    Duration wait = const Duration(seconds: 6),
  }) async {
    if (!await _sameEndpoint(base, onlineTurn)) return null;
    final token = await _token();
    if (!await _sameEndpoint(base, onlineTurn) || token != await _token() ||
        base != _configuredEndpoint || blockedReason() != null) return null;
    final request = http.Request(method, Uri.parse('$base$path'))
      ..followRedirects = false
      ..headers.addAll({
        'Content-Type': 'application/json',
        if (token.isNotEmpty) 'Authorization': 'Bearer $token',
      });
    if (body != null) request.body = jsonEncode(body);
    final response = await _client.send(request).timeout(wait);
    final complete = await http.Response.fromStream(response).timeout(wait);
    if (!await _sameEndpoint(base, onlineTurn) || token != await _token() ||
        base != _configuredEndpoint || blockedReason() != null) return null;
    return complete;
  }

  /// Tests connectivity to the Home Assistant instance.
  Future<({bool success, String message})> checkConnection() async {
    final base = await currentEndpoint();
    final epoch = SettingsService.instance.onlineTurn;
    final before = blockedReason();
    if (isLocalAddress(base) && (before == null || before == localNeedsPermission)) {
      await checkLocalNetwork(ask: true); // the Settings button is an explicit permission context
    }
    final blocked = blockedReason();
    if (blocked != null) return (success: false, message: blocked);
    _isConnecting = true;
    _lastError = null;
    notifyListeners();
    try {
      final res = await _request(base, epoch, '/api/', wait: const Duration(seconds: 5));
      _isConnecting = false;
      if (res == null || !await _sameEndpoint(base, epoch)) {
        notifyListeners();
        return (success: false, message: 'The Home Assistant connection changed. Check the new connection.');
      }
      if (res.statusCode == 200) {
        notifyListeners();
        return (success: true, message: 'Connected to Home Assistant.');
      }
      final err = res.statusCode == 401
          ? 'Home Assistant refused the token. Paste a new long-lived token in Haley settings.'
          : 'Home Assistant answered with error ${res.statusCode}.';
      _lastError = err;
      notifyListeners();
      return (success: false, message: err);
    } catch (e) {
      _isConnecting = false;
      final err = 'Unable to reach Home Assistant at $base.';
      _lastError = err;
      notifyListeners();
      return (success: false, message: err);
    }
  }

  /// Reloads entities from `/api/states`, with rooms from the hub's registries.
  Future<List<SmartDeviceEntity>> refreshEntities() async {
    final base = await currentEndpoint();
    final epoch = SettingsService.instance.onlineTurn;
    if (blockedReason() != null) return const [];
    try {
      final res = await _request(base, epoch, '/api/states');
      if (res == null || !await _sameEndpoint(base, epoch)) return const [];
      if (res.statusCode == 200) {
        final decoded = jsonDecode(res.body);
        if (decoded is List) {
          final keepAreas = {for (final e in entities) e.entityId: e.area};
          _byId.clear();
          _entityEndpoint = base;
          for (final item in decoded) {
            final e = _entityFrom(item, area: item is Map ? keepAreas[item['entity_id']] : null);
            if (e != null) _byId[e.entityId] = e;
          }
          _refreshedAt = DateTime.now();
          notifyListeners();
        }
      } else {
        _lastError = 'Home Assistant answered with error ${res.statusCode}.';
      }
    } catch (e) {
      _lastError = 'Unable to reach Home Assistant.';
      debugPrint('[SmartHomeService] refresh failed');
    }
    if (!_loadingAreas && await _sameEndpoint(base, epoch)) unawaited(_loadAreas(base, epoch));
    return await _sameEndpoint(base, epoch) ? entities : const [];
  }

  /// Entities, refreshed when older than [maxAge] (voice commands call this).
  Future<List<SmartDeviceEntity>> ensureEntities({Duration maxAge = const Duration(minutes: 5)}) async {
    final base = await currentEndpoint();
    if (!await _sameEndpoint(base, SettingsService.instance.onlineTurn)) return const [];
    final at = _refreshedAt;
    if (entities.isEmpty || at == null || (!live && DateTime.now().difference(at) > maxAge)) {
      await refreshEntities();
    }
    return entities;
  }

  static SmartDeviceEntity? _entityFrom(Object? item, {String? area}) {
    if (item is! Map) return null;
    final id = item['entity_id']?.toString() ?? '';
    if (!domains.contains(id.split('.').first)) return null;
    final attrs = (item['attributes'] as Map?)?.cast<String, dynamic>() ?? <String, dynamic>{};
    return SmartDeviceEntity(
      entityId: id,
      friendlyName: attrs['friendly_name']?.toString() ?? id,
      state: item['state']?.toString() ?? 'unknown',
      attributes: attrs,
      area: area,
    );
  }

  /// For tests: replace the known entities.
  @visibleForTesting
  void setEntities(List<SmartDeviceEntity> list) {
    _entityEndpoint = _configuredEndpoint;
    _byId
      ..clear()
      ..addEntries(list.map((e) => MapEntry(e.entityId, e)));
    _refreshedAt = DateTime.now();
    notifyListeners();
  }

  /// Calls a Home Assistant service (e.g. `light.turn_on`).
  Future<bool> callService({
    required String domain,
    required String service,
    required Map<String, dynamic> serviceData,
    String? expectedEndpoint,
  }) async {
    final base = expectedEndpoint ?? _configuredEndpoint;
    final epoch = SettingsService.instance.onlineTurn;
    if (!await _sameEndpoint(base, epoch)) return false;
    final scope = UndoScope.current;
    final ids = switch (serviceData['entity_id']) { final List l => [for (final x in l) '$x'], null => const <String>[], final x => ['$x'] };
    // As they are now, for "undo".
    final before = scope == null ? null : await _statesOf(ids, base, epoch);
    try {
      final res = await _request(base, epoch, '/api/services/$domain/$service', method: 'POST', body: serviceData);
      final ok = res != null && (res.statusCode == 200 || res.statusCode == 201);
      if (!await _sameEndpoint(base, epoch)) return false;
      if (ok && scope != null) await _leaveWayBack(scope, ids, before, base, epoch);
      return ok;
    } catch (e) {
      debugPrint('[SmartHomeService] service call failed: $domain.$service');
      return false;
    }
  }

  /// A fresh, exact thermostat read. Never uses the catalog or an old
  /// websocket value as a fallback for the measured temperature.
  Future<SmartDeviceEntity?> readThermostatState(String id, {required String expectedEndpoint}) async {
    if (!id.startsWith('climate.') || await currentEndpoint() != expectedEndpoint || blockedReason() != null) {
      return null;
    }
    final epoch = SettingsService.instance.onlineTurn;
    final observed = await _statesOf([id], expectedEndpoint, epoch);
    if (!await _sameEndpoint(expectedEndpoint, epoch)) return null;
    return observed?[id];
  }

  Future<Map<String, SmartDeviceEntity>?> _statesOf(List<String> ids, String base, int epoch) async {
    if (ids.isEmpty || ids.length > 30 || ids.any((id) => !RegExp(r'^[a-z0-9_]+\.[a-z0-9_]+$').hasMatch(id))) return null;
    try {
      final got = await Future.wait([
        for (final id in ids) _request(base, epoch, '/api/states/$id', wait: const Duration(seconds: 3)),
      ]);
      if (!await _sameEndpoint(base, epoch)) return null;
      final out = <String, SmartDeviceEntity>{};
      for (final r in got) {
        if (r == null || r.statusCode != 200) return null;
        final m = jsonDecode(r.body);
        if (m is! Map || m['entity_id'] is! String || !ids.contains(m['entity_id']) || out.containsKey(m['entity_id'])) return null;
        out[m['entity_id'] as String] = SmartDeviceEntity(entityId: m['entity_id'] as String, friendlyName: '', state: '${m['state']}',
            attributes: (m['attributes'] as Map?)?.cast<String, dynamic>() ?? const {});
      }
      return out;
    } on Object {
      return null;
    }
  }

  /// What sets a device to how it was. Null when that cannot be done, or not without being asked
  /// (a lock, a door, a scene).
  static ({String domain, String service, Map<String, dynamic> data})? _restores(SmartDeviceEntity e) => switch ((e.domain, e.state)) {
        ('light', 'on') => (domain: 'light', service: 'turn_on', data: {'brightness': ?e.attributes['brightness']}),
        ('light' || 'switch' || 'fan' || 'input_boolean', 'on') => (domain: 'homeassistant', service: 'turn_on', data: const {}),
        ('light' || 'switch' || 'fan' || 'input_boolean', 'off') => (domain: 'homeassistant', service: 'turn_off', data: const {}),
        ('climate', _) when e.attributes['temperature'] is num =>
          (domain: 'climate', service: 'set_temperature', data: {'temperature': e.attributes['temperature']}),
        _ => null,
      };

  static bool _sameState(SmartDeviceEntity? a, SmartDeviceEntity? b) =>
      a?.state == b?.state && a?.attributes['brightness'] == b?.attributes['brightness'] && a?.attributes['temperature'] == b?.attributes['temperature'];

  Future<void> _leaveWayBack(UndoScope scope, List<String> ids, Map<String, SmartDeviceEntity>? before,
      String base, int epoch) async {
    if (before == null || ids.any((id) => before[id] == null || _restores(before[id]!) == null)) {
      return scope.changed('I cannot put that device back by myself. Tell me how you want it and I will set it.');
    }
    // The hub reports a lamp a moment after it is switched: how Haley left it is read then, so a
    // device the owner changed afterwards stays as the owner has it.
    Map<String, SmartDeviceEntity>? left;
    Timer(const Duration(seconds: 2), () => unawaited(_statesOf(ids, base, epoch).then((s) => left = s)));
    HaleyUndo.instance.file(scope, () => _devicesBack(before, left, base, epoch));
  }

  /// Devices to [to], only as far as they are still as the same hub left them.
  Future<Undone> _devicesBack(Map<String, SmartDeviceEntity> to, Map<String, SmartDeviceEntity>? from,
      String base, int epoch) async {
    if (!await _sameEndpoint(base, epoch)) return const Undone.gone('That Home Assistant connection changed. I left the devices alone.');
    if (from == null) return const Undone.failed("I haven't verified how that device was left, so I won't guess.");
    final now = await _statesOf([...to.keys], base, epoch);
    if (now == null) return const Undone.failed('I cannot verify Home Assistant right now.');
    final change = [for (final e in to.values)
      if (now[e.entityId] != null && from[e.entityId] != null &&
          !_sameState(now[e.entityId], e) && _sameState(now[e.entityId], from[e.entityId])) e];
    if (change.isEmpty) return const Undone.gone('That has been changed since, so I left it.');
    for (final e in change) {
      final r = _restores(e)!;
      if (!await callService(domain: r.domain, service: r.service,
          serviceData: {'entity_id': e.entityId, ...r.data}, expectedEndpoint: base)) {
        return const Undone.failed('Home Assistant did not take that.');
      }
    }
    final was = {for (final e in change) e.entityId: now[e.entityId]!};
    final confirmed = await _statesOf([...was.keys], base, epoch);
    if (confirmed == null || change.any((e) => !_sameState(e, confirmed[e.entityId]))) {
      return const Undone.failed('Home Assistant accepted that, but I cannot confirm the restored state.');
    }
    return Undone.done(change.length == 1 ? 'That device is back how it was.' : 'Those devices are back how they were.',
        redo: was.values.any((e) => _restores(e) == null) ? null : () => _devicesBack(was, confirmed, base, epoch));
  }

  static String _domainFor(String entityId) {
    final d = entityId.split('.').first;
    return const {'light', 'switch', 'fan', 'input_boolean', 'media_player', 'climate'}.contains(d) ? d : 'homeassistant';
  }

  /// Turns on a light or switch (the default entity when none is named).
  Future<bool> turnOn({String? entityId, int? brightnessPct}) async {
    final target = entityId ?? SettingsService.instance.smartHomeDefaultEntity;
    final isLight = target.startsWith('light.');
    return callService(domain: _domainFor(target), service: 'turn_on', serviceData: {
      'entity_id': target,
      if (isLight && brightnessPct != null) 'brightness_pct': brightnessPct,
    });
  }

  Future<bool> turnOff({String? entityId}) async {
    final target = entityId ?? SettingsService.instance.smartHomeDefaultEntity;
    return callService(domain: _domainFor(target), service: 'turn_off', serviceData: {'entity_id': target});
  }

  Future<bool> toggle({String? entityId}) async {
    final target = entityId ?? SettingsService.instance.smartHomeDefaultEntity;
    return callService(domain: 'homeassistant', service: 'toggle', serviceData: {'entity_id': target});
  }

  Future<bool> triggerScene(String sceneId) async =>
      callService(domain: sceneId.startsWith('script.') ? 'script' : 'scene', service: 'turn_on', serviceData: {'entity_id': sceneId});

  /// Set by HaleyHomeVoice so the old entry point uses the new grammar.
  Future<String?> Function(String speech)? voiceHandler;

  /// Voice commands (Jarvis smartHome intent and fast check).
  Future<String> handleVoiceCommand(String speech) async {
    final reply = await voiceHandler?.call(speech);
    return reply ?? "I didn't catch which device. Say its name or its room, like turn off the kitchen lights.";
  }

  // ---- live state over the Home Assistant WebSocket --------------------------

  @visibleForTesting
  Future<WebSocket> Function(String)? socketForTest;
  _HomeSocket? _session;
  bool _live = false;
  bool _loadingAreas = false;
  int _nextId = 1, _intentSerial = 0, _backoff = 2;
  Timer? _retry;

  bool _permitted(_HomeSocket link) => identical(_session, link) &&
      link.base == _configuredEndpoint && blockedReason() == null &&
      (_live && SettingsService.instance.smartHomeLive || link.forRooms) &&
      (isLocalAddress(link.base) || SettingsService.instance.onlineTurn == link.onlineTurn);

  bool get live {
    final link = _session;
    return _live && SettingsService.instance.smartHomeLive &&
        link != null && link.authenticated && _permitted(link);
  }

  Future<void> _closeSocket(WebSocket ws) async {
    try { await ws.close(); } on Object { /* already gone */ }
  }

  void _connectionSettingsChanged() {
    final link = _session;
    if (link != null && !_permitted(link)) _retire(link);
    if (!SettingsService.instance.smartHomeLive) _retry?.cancel();
  }

  Future<bool> _current(_HomeSocket link) async {
    if (!identical(_session, link)) return false;
    await currentEndpoint();
    if (_permitted(link) && (link.credential == null || await _token() == link.credential) &&
        _permitted(link)) return true;
    _retire(link);
    return false;
  }

  /// Starts live updates when the switch is on (app start and settings call this).
  Future<void> startLive() async {
    final intent = _intentSerial;
    final base = await currentEndpoint();
    final epoch = SettingsService.instance.onlineTurn;
    if (!SettingsService.instance.smartHomeLive || !await _sameEndpoint(base, epoch) ||
        intent != _intentSerial || !SettingsService.instance.smartHomeLive) return;
    _live = true;
    await _connect(base, epoch);
  }

  Future<void> stopLive() async {
    _intentSerial++;
    _live = false;
    _retry?.cancel();
    final link = _session;
    if (link != null) _retire(link);
  }

  Future<_HomeSocket?> _connect(String base, int epoch, {bool forRooms = false}) async {
    if (base != _configuredEndpoint || blockedReason() != null ||
        (!_live && !forRooms) || (!isLocalAddress(base) && SettingsService.instance.onlineTurn != epoch)) return null;
    final existing = _session;
    if (existing != null) {
      if (existing.base == base && existing.onlineTurn == epoch) {
        existing.forRooms |= forRooms;
        _subscribe(existing);
        return existing;
      }
      _retire(existing);
    }
    final link = _HomeSocket(base, epoch, forRooms: forRooms);
    _session = link;
    try {
      final socketUrl = '${base.replaceFirst(RegExp('^http'), 'ws')}/api/websocket';
      final dial = socketForTest?.call(socketUrl) ?? WebSocket.connect(socketUrl);
      // A timeout doesn't cancel Dart's handshake. Retire a socket that
      // finishes after a stop, timeout or connection change, without auth.
      unawaited(dial.then((ws) {
        if (!identical(_session, link)) unawaited(_closeSocket(ws));
      }, onError: (Object _) {}));
      final ws = await dial.timeout(const Duration(seconds: 6));
      if (!identical(_session, link)) return null;
      link.socket = ws;
      if (!await _current(link)) return null;
      ws.pingInterval = const Duration(seconds: 30);
      link.check = Timer.periodic(const Duration(seconds: 3), (_) => unawaited(_current(link)));
      ws.asyncMap((raw) => _onMessage(link, raw)).listen((_) {},
          onDone: () => _retire(link, retry: true),
          onError: (Object _) => _retire(link, retry: true), cancelOnError: true);
      return link;
    } on Object {
      _retire(link, retry: true);
      return null;
    }
  }

  Future<void> _onMessage(_HomeSocket link, Object? raw) async {
    if (!await _current(link) || raw is! String) return;
    final Object? data;
    try { data = jsonDecode(raw); } on FormatException { return; }
    if (data is! Map || !_permitted(link)) return;
    switch (data['type']) {
      case 'auth_required':
        if (link.authenticated || link.sentToken) return;
        final token = await _token();
        if (!await _current(link) || token != await _token() || !_permitted(link)) return;
        link.socket?.add(jsonEncode({'type': 'auth', 'access_token': token}));
        link.credential = token;
        link.sentToken = true;
      case 'auth_ok':
        link.authenticated = true;
        _backoff = 2;
        _subscribe(link);
        notifyListeners();
      case 'auth_invalid':
        _lastError = 'Home Assistant refused the token.';
        _retire(link);
      case 'result':
        if (link.authenticated) {
          link.waiting.remove(data['id'])?.complete(data['success'] == true ? data['result'] : null);
        }
      case 'event':
        if (!link.authenticated || !link.subscribed) return;
        final details = (data['event'] as Map?)?['data'];
        if (details is Map) {
          if (_entityEndpoint != link.base) {
            _byId.clear();
            _entityEndpoint = link.base;
            _refreshedAt = null;
          }
          applyStateChange(details);
        }
    }
  }

  void _subscribe(_HomeSocket link) {
    if (!_permitted(link) || !_live || !SettingsService.instance.smartHomeLive ||
        !link.authenticated || link.subscribed) return;
    link.subscribed = true;
    unawaited(_send(link, {'type': 'subscribe_events', 'event_type': 'state_changed'}));
  }

  /// One authenticated connection's state_changed event.
  @visibleForTesting
  void applyStateChange(Map data) {
    final next = data['new_state'];
    final id = data['entity_id']?.toString() ?? '';
    final old = _byId[id];
    if (next == null) {
      _byId.remove(id);
    } else if (old != null && next is Map) {
      final attrs = (next['attributes'] as Map?)?.cast<String, dynamic>();
      _byId[id] = old.copyWith(state: next['state']?.toString(), attributes: attrs);
    } else {
      final e = _entityFrom(next);
      if (e != null) _byId[e.entityId] = e;
    }
    notifyListeners();
  }

  Future<Object?> _send(_HomeSocket link, Map<String, Object?> body) async {
    if (!await _current(link) || !link.authenticated) return null;
    final ws = link.socket;
    if (ws == null) return null;
    final id = _nextId++;
    final c = Completer<Object?>();
    link.waiting[id] = c;
    try {
      ws.add(jsonEncode({...body, 'id': id}));
      return await c.future.timeout(const Duration(seconds: 8));
    } on Object {
      return null;
    } finally {
      link.waiting.remove(id);
    }
  }

  void _retire(_HomeSocket link, {bool retry = false}) {
    if (!identical(_session, link)) return;
    _session = null;
    link.check?.cancel();
    final ws = link.socket;
    if (ws != null) unawaited(_closeSocket(ws));
    for (final c in link.waiting.values) {
      if (!c.isCompleted) c.complete(null);
    }
    link.waiting.clear();
    notifyListeners();
    if (!retry || !_live || !SettingsService.instance.smartHomeLive || blockedReason() != null) return;
    _retry?.cancel();
    _retry = Timer(Duration(seconds: _backoff), () => unawaited(startLive()));
    _backoff = (_backoff * 2).clamp(2, 300);
  }

  /// Rooms come from the selected hub's registries, never an older live session.
  Future<void> _loadAreas(String base, int epoch) async {
    if (_loadingAreas) return;
    _loadingAreas = true;
    _HomeSocket? link;
    try {
      link = await _connect(base, epoch, forRooms: true);
      if (link == null) return;
      for (var i = 0; i < 20 && identical(_session, link) && !link.authenticated; i++) {
        await Future<void>.delayed(const Duration(milliseconds: 150));
      }
      if (!link.authenticated || !await _current(link)) return;
      final areas = await _send(link, {'type': 'config/area_registry/list'});
      final devices = await _send(link, {'type': 'config/device_registry/list'});
      final ents = await _send(link, {'type': 'config/entity_registry/list'});
      if (areas is! List || ents is! List || !await _current(link) || _entityEndpoint != base) return;
      final areaName = {for (final a in areas.whereType<Map>()) a['area_id']: '${a['name']}'};
      final deviceArea = {for (final d in (devices is List ? devices : const []).whereType<Map>()) d['id']: d['area_id']};
      for (final e in ents.whereType<Map>()) {
        final id = e['entity_id']?.toString() ?? '';
        final area = areaName[e['area_id'] ?? deviceArea[e['device_id']]];
        final known = _byId[id];
        if (id.isNotEmpty && known != null && area != null) _byId[id] = known.copyWith(area: area);
      }
      notifyListeners();
    } finally {
      _loadingAreas = false;
      if (link != null) {
        link.forRooms = false;
        if (!_live || !SettingsService.instance.smartHomeLive) _retire(link);
      }
    }
  }
}

final class _HomeSocket {
  _HomeSocket(this.base, this.onlineTurn, {required this.forRooms});
  final String base;
  final int onlineTurn;
  bool forRooms;
  WebSocket? socket;
  Timer? check;
  bool authenticated = false, sentToken = false, subscribed = false;
  String? credential;
  final waiting = <Object?, Completer<Object?>>{};
}
