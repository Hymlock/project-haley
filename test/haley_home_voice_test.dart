import 'package:flutter_test/flutter_test.dart';
import 'package:private_agent/services/haley_home_voice.dart';
import 'package:private_agent/services/haley_skill_book.dart';
import 'package:private_agent/services/smart_home_service.dart';

import 'support/haley_both_ways.dart';

const devices = [
  SmartDeviceEntity(entityId: 'light.kitchen_ceiling', friendlyName: 'Kitchen Ceiling', state: 'off', area: 'Kitchen'),
  SmartDeviceEntity(entityId: 'light.kitchen_strip', friendlyName: 'Under Cabinet', state: 'on', area: 'Kitchen'),
  SmartDeviceEntity(entityId: 'switch.kettle', friendlyName: 'Kettle', state: 'off', area: 'Kitchen'),
  SmartDeviceEntity(entityId: 'light.hall_night_light', friendlyName: 'Night Light', state: 'off', area: 'Hall'),
  SmartDeviceEntity(entityId: 'light.desk_lamp', friendlyName: 'Desk Lamp', state: 'off', area: 'Office'),
  SmartDeviceEntity(entityId: 'sensor.office_temp', friendlyName: 'Office Temperature', state: '21.5', area: 'Office',
      attributes: {'device_class': 'temperature', 'unit_of_measurement': '°C'}),
  SmartDeviceEntity(entityId: 'climate.hall', friendlyName: 'Hall Thermostat', state: 'heat',
      attributes: {'temperature': 20, 'current_temperature': 19.5}),
  SmartDeviceEntity(entityId: 'lock.front_door', friendlyName: 'Front Door', state: 'locked'),
  SmartDeviceEntity(entityId: 'cover.garage', friendlyName: 'Garage Door', state: 'closed', attributes: {'device_class': 'garage'}),
  SmartDeviceEntity(entityId: 'cover.bedroom_blinds', friendlyName: 'Bedroom Blinds', state: 'open', area: 'Bedroom'),
  SmartDeviceEntity(entityId: 'scene.movie_night', friendlyName: 'Movie Night', state: 'scening'),
  SmartDeviceEntity(entityId: 'media_player.lounge', friendlyName: 'Lounge Speaker', state: 'playing', area: 'Lounge'),
];

List<String> ids(String text) => HaleyHomeVoice.resolve(HaleyHomeVoice.parse(text)!, devices).map((e) => e.entityId).toList();

void main() {
  final binding = TestWidgetsFlutterBinding.ensureInitialized();
  test('parses the grammar', () {
    expect(HaleyHomeVoice.parse('turn off the kitchen lights')!.action, HomeAction.off);
    expect(HaleyHomeVoice.parse('dim the desk lamp to 30 percent')!.value, 30);
    expect(HaleyHomeVoice.parse('set the thermostat to 21')!.action, HomeAction.climateSet);
    expect(HaleyHomeVoice.parse('make it warmer')!.value, 1);
    expect(HaleyHomeVoice.parse("what's the temperature in the office")!.ask, 'temperature');
    expect(HaleyHomeVoice.parse('is the garage door open')!.ask, 'open');
    expect(HaleyHomeVoice.parse('activate the movie night scene')!.action, HomeAction.scene);
    expect(HaleyHomeVoice.parse('set the lounge speaker volume to 40')!.action, HomeAction.mediaVolume);
    expect(HaleyHomeVoice.parse('what is the weather'), isNull);
  });

  test('picks devices by name or room', () {
    expect(ids('turn off the kitchen lights'), ['light.kitchen_ceiling', 'light.kitchen_strip']);
    expect(ids('turn on the kitchen'), containsAll(['light.kitchen_ceiling', 'switch.kettle']));
    expect(ids('turn on the kettle'), ['switch.kettle']);
    expect(ids('dim the desk lamp'), ['light.desk_lamp']);
    expect(ids("what's the temperature in the office"), ['sensor.office_temp']);
    expect(ids('set the thermostat to 21'), ['climate.hall']);
    expect(ids('close the bedroom blinds'), ['cover.bedroom_blinds']);
    expect(ids('movie night scene'), ['scene.movie_night']);
    expect(ids('lock the front door'), ['lock.front_door']);
    expect(ids('turn on the flashlight'), isEmpty);
    expect(ids('open youtube'), isEmpty);
    expect(ids('play some music'), isEmpty);
  });

  test('an indoor temperature request belongs to the home, not outdoor weather', () async {
    final home = _FakeHub()..catalog = [...devices,
      const SmartDeviceEntity(entityId: 'climate.pool', friendlyName: 'Pool Heater', state: 'heat')];
    final voice = HaleyHomeVoice(home: home);
    const ask = "what's the temperature in the house";
    expect(voice.wants(ask), isTrue);
    final response = await voice.answer(ask);
    expect(response?.spoken, 'Hall Thermostat reports 22.4 degrees Celsius.');
    expect(response?.result?['privateRead'], true);
    expect(home.reads, 1);
    expect(home.writes, 0);

    home.fresh = null;
    final older = await voice.answer(ask);
    expect(older?.spoken, contains('could not verify'));
    expect(older?.spoken, isNot(contains('19.5')), reason: 'Old catalog values are not current readings.');

    home.fresh = devices.firstWhere((e) => e.entityId == 'climate.hall');
    home.afterRead = () => home.hub = 'http://replacement-hub.test:8123';
    expect((await voice.answer(ask))?.spoken, contains('connection changed'));
    expect(home.writes, 0);
  });

  test('an unspecified room does not pick a thermostat arbitrarily', () async {
    final home = _FakeHub()..catalog = [...devices,
      const SmartDeviceEntity(entityId: 'climate.attic', friendlyName: 'Attic Thermostat', state: 'heat')];
    final voice = HaleyHomeVoice(home: home);
    expect((await voice.answer("what's the indoor temperature"))?.spoken, contains('more than one thermostat'));
    expect(home.reads, 0);
    expect(home.writes, 0);
  });

  test('app and wake never substitute outdoor weather for indoor temperature', () async {
    final h = await HaleyBothWays.start(binding, standIn: false);
    const ask = "what's the temperature in the house";
    for (final run in [h.screen, h.card]) {
      await run(ask);
      expect(h.spoken, contains('current indoor temperature from Home Assistant'));
      expect(h.asked, isEmpty);
    }
    await h.card(ask, unlocked: false);
    expect(h.spoken, contains('Unlock'));
    expect(h.asked, isEmpty);
  });

  test('phone Night Light never falls through to a home light with that name', () async {
    final home = _FakeHub();
    final voice = HaleyHomeVoice(home: home);
    for (final card in [false, true]) {
      voice.cardOnly = card;
      expect(voice.wants('turn on night light'), isFalse);
      expect(await voice.answer('turn on night light'), isNull);
      // The legacy smart-home caller can bypass wants; it must still refuse.
      expect(await voice.answer('turn off the night light', force: true), isNull);
    }
    expect(home.writes, 0);
    expect(voice.wants('turn on the hall night light'), isTrue);
    expect(await voice.answer('turn on the hall night light'), isNotNull);
    expect(home.writes, 1);
  });

  test('live state updates the device list', () {
    final home = SmartHomeService.instance..setEntities(devices);
    home.applyStateChange({'entity_id': 'lock.front_door', 'new_state': {'state': 'unlocked', 'attributes': {'friendly_name': 'Front Door'}}});
    expect(home.entities.firstWhere((e) => e.entityId == 'lock.front_door').state, 'unlocked');
    expect(home.entities.firstWhere((e) => e.entityId == 'lock.front_door').friendlyName, 'Front Door');
    home.applyStateChange({'entity_id': 'cover.garage', 'new_state': null});
    expect(home.entities.any((e) => e.entityId == 'cover.garage'), isFalse);
  });

  test('a hub on the home network needs no Online switch', () {
    for (final u in ['http://192.168.1.20:8123', 'homeassistant.local:8123', 'http://10.0.0.5', 'http://ha:8123', 'http://172.20.1.1']) {
      expect(SmartHomeService.isLocalAddress(u), isTrue, reason: u);
    }
    for (final u in ['https://abc123.ui.nabu.casa', 'https://home.example.com', 'http://8.8.8.8']) {
      expect(SmartHomeService.isLocalAddress(u), isFalse, reason: u);
    }
  });

  test('the offline hub exception recognizes local IPv6, not public IPv6', () {
    expect(SmartHomeService.isLocalAddress('http://[fd12::20]:8123'), isTrue);
    expect(SmartHomeService.isLocalAddress('http://[fe80::1]:8123'), isTrue);
    expect(SmartHomeService.isLocalAddress('http://[::1]:8123'), isTrue);
    expect(SmartHomeService.isLocalAddress('https://[2001:4860::20]'), isFalse);
    expect(SmartHomeService.isLocalAddress('http://[::ffff:8.8.8.8]:8123'), isFalse);
  });

  test('smart-home approval cannot move to the wake card or survive revocation', () async {
    final home = _FakeHub();
    final voice = HaleyHomeVoice(home: home);
    expect((await voice.answer('unlock the front door'))?.spoken, contains('Say yes'));
    voice.cardOnly = true;
    expect((await voice.answer('yes'))?.spoken, contains("on Haley's screen. Nothing changed."));
    expect(home.writes, 0);
    voice.cardOnly = false;
    expect((await voice.answer('unlock the front door'))?.spoken, contains('Say yes'));
    home.blocked = 'Smart home is off. Turn it on in Haley settings.';
    expect((await voice.answer('yes'))?.spoken, contains('Smart home is off'));
    expect(home.writes, 0);
    home.blocked = null;
    expect(await voice.answer('yes'), isNull);
    expect(home.writes, 0);
  });

  test('home approval is for the exact hub that named the selected device', () async {
    final home = _FakeHub();
    final voice = HaleyHomeVoice(home: home);
    expect((await voice.answer('unlock the front door'))?.spoken, contains('Say yes'));
    home.hub = 'http://second-hub.test:8123';
    expect((await voice.answer('yes'))?.spoken, contains('Home Assistant connection changed'));
    expect(home.writes, 0, reason: 'no command for a first-hub device may dispatch to the second hub');
    expect(await voice.answer('yes'), isNull);
  });

  test('skill book', () {
    expect(HaleySkillBook.match('set the thermostat to 21')?.id, 'online.home');
  });
}

class _FakeHub implements SmartHomeService {
  String? blocked;
  int writes = 0;
  int reads = 0;
  List<SmartDeviceEntity> catalog = devices;
  SmartDeviceEntity? fresh = const SmartDeviceEntity(entityId: 'climate.hall',
      friendlyName: 'Hall Thermostat', state: 'heat',
      attributes: {'current_temperature': 22.4, 'temperature': 20, 'temperature_unit': 'C'});
  void Function()? afterRead;
  String hub = 'http://first-hub.test:8123';
  @override Future<String> currentEndpoint() async => hub;
  @override bool get configured => blocked == null;
  @override List<SmartDeviceEntity> get entities => catalog;
  @override String? blockedReason() => blocked;
  @override Future<List<SmartDeviceEntity>> ensureEntities({Duration maxAge = const Duration(minutes: 5)}) async => catalog;
  @override Future<SmartDeviceEntity?> readThermostatState(String id, {required String expectedEndpoint}) async {
    expect(id, 'climate.hall');
    expect(expectedEndpoint, hub);
    reads++;
    afterRead?.call();
    return fresh;
  }
  @override Future<bool> callService({
    required String domain, required String service, required Map<String, dynamic> serviceData,
    String? expectedEndpoint,
  }) async {
    writes++;
    return true;
  }
  @override dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}
