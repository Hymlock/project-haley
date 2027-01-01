// Smart-home voice for Home Assistant: name a device or a room ("turn off the
// kitchen lights", "dim the bedroom to 30 percent"), scenes and scripts
// ("movie night scene", "run bedtime"), climate ("set the thermostat to 21",
// "make it warmer"), sensors ("what's the temperature in the office", "is the
// back door open"), locks, covers, fans and media players. Unlocking a lock and
// opening a garage door or gate wait for a spoken yes. Everything goes through
// SmartHomeService, behind its Smart Home and Online features switches.
import 'dart:async';

import 'haley_app_control.dart' show AppPage;
import 'haley_owner_check.dart';
import 'haley_experience.dart';
import 'haley_phone_night_light.dart';
import 'haley_intercepts.dart' show HaleyTurnResult;
import 'smart_home_service.dart';
import 'haley_internet_offer.dart';
import 'haley_questions.dart';
import 'haley_polite.dart';

enum HomeAction { on, off, brightness, scene, climateSet, climateStep, lock, unlock, open, close, stop, fanSpeed, mediaPlay, mediaPause, mediaNext, mediaVolume, query }

final class HomeIntent {
  const HomeIntent(this.action, this.target, {this.value, this.ask});
  final HomeAction action;
  final String target;
  final double? value;

  /// For [HomeAction.query]: on, off, open, closed, locked, unlocked, temperature, humidity, state.
  final String? ask;
}

class HaleyHomeVoice {
  HaleyHomeVoice({SmartHomeService? home, DateTime Function()? clock})
      : _home = home ?? SmartHomeService.instance,
        _clock = clock ?? DateTime.now;

  static final instance = HaleyHomeVoice();

  final SmartHomeService _home;
  final DateTime Function() _clock;

  /// True on the wake card (no Haley screen, maybe a locked phone): unlocking and opening a
  /// door, garage or gate are left to Haley's screen there.
  bool cardOnly = false;

  /// An unlock or garage/gate opening waiting for "yes".
  ({HomeIntent intent, List<SmartDeviceEntity> targets, String endpoint, DateTime at})? _pending;
  static const _hubChanged = 'The Home Assistant connection changed. Ask again on the current hub.';

  /// Wires the old Jarvis entry point to this grammar.
  void attach() {
    _home.voiceHandler ??= (s) async => (await answer(s, force: true))?.spoken;
    unawaited(_home.startLive());
  }

  static String clean(String t) => t
      .toLowerCase()
      .replaceAll('’', "'")
      .replaceAll(RegExp(r'[?!.,]+$'), '')
      .replaceFirst(RegExp(r'^(?:hey\s+)?(?:haley|jarvis)[\s,]+'), '')
      .replaceFirst(HaleyPolite.opener, '').replaceFirst(HaleyPolite.closer, '')
      .replaceAll(RegExp(r'\s+(?:please|for me)$'), '')
      .replaceAll(RegExp(r'\s+'), ' ')
      .trim();

  static final _indoorTemperature = RegExp(
    r"^(?:(?:what(?:'s|s| is) (?:the )?(?:temperature|indoor temperature)|how (?:warm|cold|hot) is it)"
    r" (?:in (?:my|our|the|this) (?:house|home)|inside|indoors|at home)"
    r"|what(?:'s|s| is) (?:the )?indoor temperature)$",
  );
  static bool asksIndoorTemperature(String text) => _indoorTemperature.hasMatch(clean(text));

  static double? _n(String? s) => s == null ? null : double.tryParse(s);

  /// The grammar, with no knowledge of the owner's devices.
  static HomeIntent? parse(String text) {
    final t = clean(text);
    if (HaleyPhoneNightLight.parse(t) != null) return null;
    if (asksIndoorTemperature(t)) return const HomeIntent(HomeAction.query, '', ask: 'indoor_temperature');
    RegExpMatch? m;
    String strip(String s) => s.replaceFirst(RegExp(r'^(?:the|my|all the|all)\s+'), '').trim();

    if ((m = RegExp(r'^(?:activate|run|start|trigger|set|play|turn on) (?:the )?(.+?) (?:scene|script|routine|mode)$').firstMatch(t)) != null ||
        (m = RegExp(r'^(?:activate|run|trigger) (?:the )?(.+)$').firstMatch(t)) != null ||
        (m = RegExp(r'^(?:scene|script) (.+)$').firstMatch(t)) != null ||
        (m = RegExp(r'^(?:the )?(.+?) scene$').firstMatch(t)) != null) {
      return HomeIntent(HomeAction.scene, strip(m!.group(1)!));
    }
    if ((m = RegExp(r'^(?:set|turn|put) (?:the )?(?:(.+?) )?(?:thermostat|heating|heat|temperature|ac|air conditioning|aircon|climate)(?: in (?:the )?(.+?))? (?:to|at) (\d+(?:\.\d)?)(?: degrees?)?$').firstMatch(t)) != null) {
      return HomeIntent(HomeAction.climateSet, strip(m!.group(1) ?? m.group(2) ?? ''), value: _n(m.group(3)));
    }
    if ((m = RegExp(r'^(?:make it|turn it|set it) (warmer|hotter|cooler|colder)(?: in (?:the )?(.+))?$|^(?:turn (?:up|down)) (?:the )?(?:heat|heating|thermostat)(?: in (?:the )?(.+))?$').firstMatch(t)) != null) {
      final up = RegExp(r'warmer|hotter|turn up').hasMatch(t);
      return HomeIntent(HomeAction.climateStep, strip(m!.group(2) ?? m.group(3) ?? ''), value: up ? 1 : -1);
    }
    if ((m = RegExp(r'^(?:what(?:.s|s| is) the |how (?:warm|hot|cold) is (?:it in )?(?:the )?)(temperature|humidity)?(?: (?:in|of|on) (?:the )?)?(.+?)?(?: temperature| humidity)?$').firstMatch(t)) != null &&
        RegExp(r'temperature|humidity|how (?:warm|hot|cold)').hasMatch(t)) {
      return HomeIntent(HomeAction.query, strip(m!.group(2) ?? ''), ask: t.contains('humidity') ? 'humidity' : 'temperature');
    }
    if ((m = RegExp(r'^(?:is|are) (?:the )?(.+?) (on|off|open|closed|shut|locked|unlocked|running|playing)$').firstMatch(t)) != null) {
      return HomeIntent(HomeAction.query, strip(m!.group(1)!), ask: m.group(2) == 'shut' ? 'closed' : m.group(2));
    }
    if ((m = RegExp(r'^(?:what(?:.s|s| is) the )(?:status|state) of (?:the )?(.+)$').firstMatch(t)) != null) {
      return HomeIntent(HomeAction.query, strip(m!.group(1)!), ask: 'state');
    }
    if ((m = RegExp(r'^(lock|unlock) (?:the )?(.+)$').firstMatch(t)) != null) {
      return HomeIntent(m!.group(1) == 'lock' ? HomeAction.lock : HomeAction.unlock, strip(m.group(2)!));
    }
    if ((m = RegExp(r'^set (?:the )?(.+?) (?:volume )?(?:to|at) (\d{1,3}) ?(?:%|percent)?(?: volume)?$').firstMatch(t)) != null && t.contains('volume')) {
      return HomeIntent(HomeAction.mediaVolume, strip(m!.group(1)!.replaceAll(RegExp(r'\s*volume$'), '')), value: _n(m.group(2)));
    }
    if ((m = RegExp(r'^set (?:the )?(.+?fan) (?:speed )?(?:to|at) (\d{1,3}) ?(?:%|percent)?$').firstMatch(t)) != null) {
      return HomeIntent(HomeAction.fanSpeed, strip(m!.group(1)!), value: _n(m.group(2)));
    }
    if ((m = RegExp(r'^(?:dim|set|turn|put) (?:the )?(.+?) (?:to|at) (\d{1,3}) ?(?:%|percent)(?: brightness)?$').firstMatch(t)) != null) {
      return HomeIntent(HomeAction.brightness, strip(m!.group(1)!), value: _n(m.group(2)));
    }
    if ((m = RegExp(r'^dim (?:the )?(.+)$').firstMatch(t)) != null) return HomeIntent(HomeAction.brightness, strip(m!.group(1)!), value: 30);
    if ((m = RegExp(r'^brighten (?:the )?(.+)$').firstMatch(t)) != null) return HomeIntent(HomeAction.brightness, strip(m!.group(1)!), value: 100);
    if ((m = RegExp(r'^(?:turn|switch|put) (on|off) (?:the )?(.+)$').firstMatch(t)) != null) {
      return HomeIntent(m!.group(1) == 'on' ? HomeAction.on : HomeAction.off, strip(m.group(2)!));
    }
    if ((m = RegExp(r'^(?:turn|switch) (?:the )?(.+) (on|off)$').firstMatch(t)) != null) {
      return HomeIntent(m!.group(2) == 'on' ? HomeAction.on : HomeAction.off, strip(m.group(1)!));
    }
    if ((m = RegExp(r'^(open|raise|close|shut|lower|stop) (?:the )?(.+)$').firstMatch(t)) != null) {
      final a = switch (m!.group(1)) { 'open' || 'raise' => HomeAction.open, 'stop' => HomeAction.stop, _ => HomeAction.close };
      return HomeIntent(a, strip(m.group(2)!));
    }
    // "Play a door knock sound effect" is a sound for Haley to make, not a home speaker (Dec 27).
    if ((m = RegExp(r'^(pause|play|resume|skip|next track on|next song on) (?:the |music on the |music in the )?(.+)$').firstMatch(t)) != null &&
        !RegExp(r'^play (?:me |us )?(?:an? |the |some ).+ (?:sound effects?|sounds?|noises?)$').hasMatch(t)) {
      final a = switch (m!.group(1)) { 'pause' => HomeAction.mediaPause, 'play' || 'resume' => HomeAction.mediaPlay, _ => HomeAction.mediaNext };
      return HomeIntent(a, strip(m.group(2)!));
    }
    return null;
  }

  static const _domainWords = <String, Set<String>>{
    'light': {'light', 'lights', 'lamp', 'lamps', 'bulb', 'bulbs', 'lighting'},
    'cover': {'blind', 'blinds', 'curtain', 'curtains', 'shade', 'shades', 'shutter', 'shutters', 'garage', 'garage door', 'gate', 'awning'},
    'fan': {'fan', 'fans'},
    'lock': {'lock', 'door', 'front door', 'back door'},
    'media_player': {'speaker', 'speakers', 'tv', 'television', 'sonos', 'stereo'},
    'climate': {'thermostat', 'heating', 'heat', 'ac', 'air conditioning', 'aircon'},
    'vacuum': {'vacuum', 'robot', 'hoover'},
  };

  static Set<String> _domainsFor(HomeAction a) => switch (a) {
        HomeAction.brightness => {'light'},
        HomeAction.scene => {'scene', 'script'},
        HomeAction.climateSet || HomeAction.climateStep => {'climate'},
        HomeAction.lock || HomeAction.unlock => {'lock'},
        HomeAction.open || HomeAction.close || HomeAction.stop => {'cover', 'lock'},
        HomeAction.fanSpeed => {'fan'},
        HomeAction.mediaPlay || HomeAction.mediaPause || HomeAction.mediaNext || HomeAction.mediaVolume => {'media_player'},
        HomeAction.on || HomeAction.off => {'light', 'switch', 'fan', 'input_boolean', 'media_player', 'climate', 'vacuum'},
        HomeAction.query => SmartHomeService.domains,
      };

  static String _norm(String s) => s.toLowerCase().replaceAll(RegExp(r'[_\-]'), ' ').replaceAll(RegExp(r'\s+'), ' ').trim();

  /// The owner's devices that this target names, best first.
  static List<SmartDeviceEntity> resolve(HomeIntent intent, List<SmartDeviceEntity> all) {
    var target = _norm(intent.target);
    final allowed = _domainsFor(intent.action);
    // A device word in the target narrows the domain: "kitchen lights" -> lights in the kitchen.
    String? domainWord;
    for (final e in _domainWords.entries) {
      for (final w in e.value) {
        if (RegExp('\\b${RegExp.escape(w)}\$').hasMatch(target) && allowed.contains(e.key)) {
          domainWord = e.key;
        }
      }
    }
    final pool = all.where((e) => allowed.contains(e.domain) && e.state != 'unavailable').toList();
    if (intent.ask == 'indoor_temperature') {
      return pool.where((e) => e.domain == 'climate' && e.state != 'unknown' &&
          !RegExp(r'\b(?:outside|outdoor|outdoors|pool|spa|hot tub)\b', caseSensitive: false)
              .hasMatch('${e.friendlyName} ${e.area ?? ""}')).toList();
    }
    if (target.isEmpty) {
      return intent.action == HomeAction.climateSet || intent.action == HomeAction.climateStep || intent.action == HomeAction.query
          ? pool.where((e) => e.domain == 'climate').take(1).toList()
          : const [];
    }
    // 1. A device named exactly.
    final exact = pool.where((e) => _norm(e.friendlyName) == target || e.entityId == target).toList();
    if (exact.isNotEmpty) return exact;
    // 2. A room, optionally with a device word: "the kitchen lights", "the bedroom".
    final roomWords = domainWord == null ? target : target.replaceFirst(RegExp(r'\s*\S+$'), '');
    final inRoom = pool.where((e) => e.area != null && _norm(e.area!) == roomWords && (domainWord == null || e.domain == domainWord)).toList();
    if (inRoom.isNotEmpty) return _preferPrimary(inRoom, intent);
    // 3. Every word of the target in the device name (or its room).
    final words = target.split(' ').where((w) => !const {'the', 'in', 'on', 'all', 'my'}.contains(w)).toList();
    final loose = pool.where((e) {
      final hay = '${_norm(e.friendlyName)} ${_norm(e.area ?? '')} ${e.domain == domainWord ? _domainWords[e.domain]!.join(' ') : ''}';
      return words.every((w) => hay.contains(w) || (w.endsWith('s') && hay.contains(w.substring(0, w.length - 1))));
    }).toList();
    if (domainWord != null) loose.removeWhere((e) => e.domain != domainWord);
    return _preferPrimary(loose, intent);
  }

  /// "Turn off the bedroom" means its lights and switches, not its sensors.
  static List<SmartDeviceEntity> _preferPrimary(List<SmartDeviceEntity> list, HomeIntent intent) {
    if (intent.action == HomeAction.query) {
      final want = switch (intent.ask) {
        'temperature' => (SmartDeviceEntity e) =>
            e.domain == 'climate' || (e.domain == 'sensor' && e.attributes['device_class'] == 'temperature'),
        'humidity' => (SmartDeviceEntity e) => e.domain == 'sensor' && e.attributes['device_class'] == 'humidity',
        _ => null,
      };
      if (want != null) return list.where(want).toList();
    }
    return list;
  }

  Set<String> get _verbs => {_pending?.intent.action == HomeAction.unlock ? 'unlock' : 'open'};

  /// Whether this turn is a smart-home command for a device Haley knows.
  bool wants(String text) {
    if (_pending != null && HaleyReply.read(text, verbs: _verbs) != null) return true;
    if (asksIndoorTemperature(text)) return true; // Never substitute an outdoor weather reading.
    final i = parse(text);
    if (i == null) return false;
    final all = _home.configured ? _home.entities : const <SmartDeviceEntity>[];
    // "Open the light check" names one of Haley's own pages, not a light in the house: only for
    // "open", and only when no device in the house has exactly that name.
    if (i.action == HomeAction.open) {
      final named = i.target.toLowerCase().replaceFirst(RegExp(r'^(?:the|my) '), '').trim();
      final page = AppPage.values.any((p) => p.words.contains(named) || p.title.toLowerCase() == named);
      if (page && !all.any((e) => e.friendlyName.toLowerCase() == named)) return false;
    }
    if (all.isEmpty) {
      // Not loaded yet: take only turns that name a home device word.
      final t = _norm(i.target);
      return i.action == HomeAction.scene && RegExp(r'\b(?:scene|script)\b').hasMatch(clean(text)) ||
          _domainWords.values.any((ws) => ws.any((w) => RegExp('\\b${RegExp.escape(w)}\\b').hasMatch(t))) ||
          i.action == HomeAction.climateSet || i.action == HomeAction.climateStep;
    }
    return resolve(i, all).isNotEmpty;
  }

  Future<HaleyTurnResult?> answer(String text, {bool force = false, bool Function()? stillActive}) async {
    final pending = _pending;
    if (pending != null) {
      final age = _clock().difference(pending.at);
      final fresh = !age.isNegative && age < const Duration(seconds: 30);
      final said = HaleyReply.read(text, verbs: _verbs);
      if (said != null && said != HaleyReply.no) {
        _pending = null;
        final checked = await HaleyOwnerCheck.instance.on();
        if (cardOnly && !checked) {
          return const HaleyTurnResult("I only unlock or open doors on Haley's screen. Nothing changed.");
        }
        if (!fresh) return const HaleyTurnResult('That request timed out. Ask again.');
        final blocked = _home.blockedReason();
        if (blocked != null) return HaleyTurnResult('$blocked Nothing changed.');
        if (await _home.currentEndpoint() != pending.endpoint) return const HaleyTurnResult(_hubChanged);
        final names = pending.targets.map((e) => e.friendlyName).join(' and ');
        if (await HaleyOwnerCheck.instance.stops('${pending.intent.action == HomeAction.unlock ? 'Unlock' : 'Open'} $names') case final why?) {
          return HaleyTurnResult('$why Nothing changed.');
        }
        // The hub may have been turned off or taken away while the question was up.
        if (_home.blockedReason() case final now?) return HaleyTurnResult('$now Nothing changed.');
        return HaleyTurnResult(await _run(pending.intent, pending.targets, pending.endpoint));
      }
      if (said == HaleyReply.no) {
        _pending = null;
        return const HaleyTurnResult('Okay, left it as it is.');
      }
      _pending = null; // an unrelated command handled here ends the earlier approval
    }
    if (HaleyPhoneNightLight.parse(text) != null) return null;
    if (asksIndoorTemperature(text)) return _readIndoorTemperature(stillActive);
    if (!force && !wants(text)) return null;
    final endpoint = await _home.currentEndpoint();
    final blocked = await _readPermission(endpoint);
    if (blocked == SmartHomeService.outsideNeedsOnline) {
      return HaleyTurnResult(HaleyInternetOffer.instance.offer(text,
          lead: 'Your Home Assistant is outside your home network, and my online features are off.'));
    }
    if (blocked != null) return HaleyTurnResult(blocked);
    final i = parse(text);
    if (i == null) return null;
    if (stillActive?.call() == false) return const HaleyTurnResult('That home request ended. Nothing changed.');
    final found = await _home.ensureEntities();
    if (await _home.currentEndpoint() != endpoint) return const HaleyTurnResult(_hubChanged);
    if (_home.blockedReason() case final now?) return HaleyTurnResult(now);
    final targets = resolve(i, found);
    if (targets.isEmpty) {
      return HaleyTurnResult(_home.entities.isEmpty
          ? 'I could not reach Home Assistant, so nothing changed.'
          : 'I did not find "${i.target}" in Home Assistant. Say its name or its room.');
    }
    final risky = i.action == HomeAction.unlock ||
        (i.action == HomeAction.open && targets.any((e) => e.domain == 'lock' || e.attributes['device_class'] == 'garage' || e.attributes['device_class'] == 'gate' || e.attributes['device_class'] == 'door'));
    if (risky && cardOnly && !await HaleyOwnerCheck.instance.on()) {
      return const HaleyTurnResult('For safety I unlock and open doors, garages and gates only on Haley\'s screen. Open Haley and ask there, or turn on "Check it\'s me" in Permissions to do it from here.');
    }
    if (risky) {
      if (await _home.currentEndpoint() != endpoint) return const HaleyTurnResult(_hubChanged);
      if (_home.blockedReason() case final now?) return HaleyTurnResult(now);
      _pending = (intent: i, targets: targets, endpoint: endpoint, at: _clock());
      final names = targets.map((e) => e.friendlyName).join(' and ');
      return HaleyTurnResult(HaleyQuestions.instance.ask('smart_home', '${i.action == HomeAction.unlock ? 'Unlock' : 'Open'} $names? Say yes to go ahead.',
          waiting: () => _pending != null && _clock().difference(_pending!.at) < const Duration(seconds: 30), drop: () => _pending = null,
          verbs: {i.action == HomeAction.unlock ? 'unlock' : 'open'}, always: 'home.open'));
    }
    return HaleyTurnResult(await _run(i, targets, endpoint));
  }

  Future<String?> _readPermission(String endpoint) async {
    final before = _home.blockedReason();
    if (SmartHomeService.isLocalAddress(endpoint) &&
        (before == null || before == SmartHomeService.localNeedsPermission)) {
      await _home.checkLocalNetwork(); // status only; a voice request never opens an Android grant dialog
    }
    return _home.blockedReason();
  }

  Future<HaleyTurnResult> _readIndoorTemperature(bool Function()? stillActive) async {
    bool active() => !HaleyExperience.locked && (stillActive?.call() ?? true);
    const locked = HaleyTurnResult('Unlock your phone to check the indoor temperature.');
    const notVerified = HaleyTurnResult('I could not verify a current indoor temperature from Home Assistant.');
    if (!active()) return locked;
    final endpoint = await _home.currentEndpoint();
    final blocked = await _readPermission(endpoint);
    if (!active()) return locked;
    if (blocked != null) return HaleyTurnResult(blocked);
    final found = await _home.ensureEntities();
    if (!active()) return locked;
    if (await _home.currentEndpoint() != endpoint) return const HaleyTurnResult(_hubChanged);
    if (_home.blockedReason() case final blocked?) return HaleyTurnResult(blocked);
    final choices = resolve(const HomeIntent(HomeAction.query, '', ask: 'indoor_temperature'), found);
    if (choices.isEmpty) return notVerified;
    if (choices.length > 1) {
      return const HaleyTurnResult('I found more than one thermostat. Ask for the temperature in a named room.');
    }
    final thermostat = choices.single;
    final fresh = await _home.readThermostatState(thermostat.entityId, expectedEndpoint: endpoint);
    if (!active()) return locked;
    if (await _home.currentEndpoint() != endpoint) return const HaleyTurnResult(_hubChanged);
    if (_home.blockedReason() case final blocked?) return HaleyTurnResult(blocked);
    if (!active()) return locked;
    if (fresh == null || const {'unavailable', 'unknown', 'null', ''}.contains(fresh.state)) return notVerified;
    final raw = fresh.attributes['current_temperature'];
    final current = raw is num ? raw.toDouble() : double.tryParse('${raw ?? ''}');
    if (current == null || !current.isFinite) return notVerified;
    final rawUnit = fresh.attributes['temperature_unit'] ?? fresh.attributes['unit_of_measurement'];
    final unit = switch ('${rawUnit ?? ''}'.trim().toLowerCase().replaceFirst('°', '')) {
      'c' || 'celsius' => 'degrees Celsius',
      'f' || 'fahrenheit' => 'degrees Fahrenheit',
      _ => '',
    };
    return HaleyTurnResult(
      unit.isEmpty
          ? '${thermostat.friendlyName} reports ${_fmt(current)} but did not report the temperature scale.'
          : '${thermostat.friendlyName} reports ${_fmt(current)} $unit.',
      result: const {'privateRead': true},
    );
  }

  String _names(List<SmartDeviceEntity> t) => t.length <= 3 ? t.map((e) => e.friendlyName).join(', ') : '${t.length} devices';

  Future<String> _run(HomeIntent i, List<SmartDeviceEntity> targets, String endpoint) async {
    if (await _home.currentEndpoint() != endpoint) return _hubChanged;
    if (_home.blockedReason() case final now?) return '$now Nothing changed.';
    final ids = [for (final e in targets) e.entityId];
    Future<bool> call(String domain, String service, [Map<String, dynamic> extra = const {}]) =>
        _home.callService(domain: domain, service: service, expectedEndpoint: endpoint,
          serviceData: {'entity_id': ids.length == 1 ? ids.single : ids, ...extra});
    const fail = 'Home Assistant did not confirm the change. Check the device before trying again.';
    switch (i.action) {
      case HomeAction.query:
        return _describe(i, targets);
      case HomeAction.scene:
        final first = targets.first;
        final ok = await _home.callService(domain: first.domain, service: 'turn_on',
          expectedEndpoint: endpoint, serviceData: {'entity_id': first.entityId});
        return ok ? 'Home Assistant started ${first.friendlyName}.' : fail;
      case HomeAction.on:
      case HomeAction.off:
        final on = i.action == HomeAction.on;
        return await call('homeassistant', on ? 'turn_on' : 'turn_off') ? '${_names(targets)} ${on ? 'on' : 'off'}.' : fail;
      case HomeAction.brightness:
        final pct = (i.value ?? 50).clamp(1, 100).round();
        return await call('light', 'turn_on', {'brightness_pct': pct}) ? '${_names(targets)} at $pct percent.' : fail;
      case HomeAction.climateSet:
        final v = i.value!;
        return await call('climate', 'set_temperature', {'temperature': v}) ? '${_names(targets)} set to ${_fmt(v)} degrees.' : fail;
      case HomeAction.climateStep:
        final c = targets.first;
        final now = (c.attributes['temperature'] as num?)?.toDouble();
        if (now == null) return '${c.friendlyName} has no set temperature I can change.';
        final step = c.attributes['temperature_unit'] == '°F' ? 2 : 1;
        final v = now + (i.value ?? 1) * step;
        return await call('climate', 'set_temperature', {'temperature': v}) ? '${c.friendlyName} set to ${_fmt(v)} degrees.' : fail;
      case HomeAction.lock:
        return await call('lock', 'lock') ? '${_names(targets)} locked.' : fail;
      case HomeAction.unlock:
        return await call('lock', 'unlock') ? 'Home Assistant accepted the request to unlock ${_names(targets)}.' : fail;
      case HomeAction.open:
        if (targets.first.domain == 'lock') {
          return await call('lock', 'open') ? 'Home Assistant accepted the request to open ${_names(targets)}.' : fail;
        }
        return await call('cover', 'open_cover') ? 'Opening ${_names(targets)}.' : fail;
      case HomeAction.close:
        if (targets.first.domain == 'lock') return await call('lock', 'lock') ? '${_names(targets)} locked.' : fail;
        return await call('cover', 'close_cover') ? 'Closing ${_names(targets)}.' : fail;
      case HomeAction.stop:
        return await call('cover', 'stop_cover') ? 'Stopped ${_names(targets)}.' : fail;
      case HomeAction.fanSpeed:
        final pct = (i.value ?? 50).clamp(0, 100).round();
        return await call('fan', 'set_percentage', {'percentage': pct}) ? '${_names(targets)} at $pct percent.' : fail;
      case HomeAction.mediaPlay:
        return await call('media_player', 'media_play') ? 'Playing on ${_names(targets)}.' : fail;
      case HomeAction.mediaPause:
        return await call('media_player', 'media_pause') ? 'Paused ${_names(targets)}.' : fail;
      case HomeAction.mediaNext:
        return await call('media_player', 'media_next_track') ? 'Next track on ${_names(targets)}.' : fail;
      case HomeAction.mediaVolume:
        final pct = (i.value ?? 30).clamp(0, 100);
        return await call('media_player', 'volume_set', {'volume_level': pct / 100}) ? '${_names(targets)} volume at ${pct.round()} percent.' : fail;
    }
  }

  static String _fmt(double v) => v == v.roundToDouble() ? v.round().toString() : v.toStringAsFixed(1);

  static String _describe(HomeIntent i, List<SmartDeviceEntity> targets) {
    String one(SmartDeviceEntity e) {
      final unit = e.attributes['unit_of_measurement'] ?? '';
      switch (i.ask) {
        case 'temperature':
          if (e.domain == 'climate') {
            final cur = e.attributes['current_temperature'], set = e.attributes['temperature'];
            return '${e.friendlyName} is at ${cur ?? 'an unknown temperature'}${set != null ? ', set to $set' : ''}.';
          }
          return '${e.friendlyName} reads ${e.state}$unit.';
        case 'humidity':
          return '${e.friendlyName} reads ${e.state}$unit.';
        case 'open' || 'closed':
          final open = const {'open', 'on', 'opening', 'unlocked'}.contains(e.state);
          return '${e.friendlyName} is ${open ? 'open' : 'closed'}.';
        case 'locked' || 'unlocked':
          return '${e.friendlyName} is ${e.state}.';
        default:
          return '${e.friendlyName} is ${e.state}$unit.';
      }
    }

    return targets.take(4).map(one).join(' ');
  }
}
