import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:private_agent/services/settings_service.dart';
import 'package:private_agent/services/smart_home_service.dart';
import 'package:shared_preferences/shared_preferences.dart';

class FakeHubSocket extends Stream<Object?> implements WebSocket {
  final incoming = StreamController<Object?>();
  final sent = <Object?>[];
  int closes = 0;

  void feed(Map<String, Object?> event) => incoming.add(jsonEncode(event));

  @override
  Duration? pingInterval;

  @override
  void add(Object? data) => sent.add(data is String ? jsonDecode(data) : data);

  @override
  Future<void> close([int? code, String? reason]) async {
    closes++;
    if (!incoming.isClosed) unawaited(incoming.close());
  }

  @override
  StreamSubscription<Object?> listen(void Function(Object?)? onData,
      {Function? onError, void Function()? onDone, bool? cancelOnError}) =>
      incoming.stream.listen(onData, onError: onError, onDone: onDone, cancelOnError: cancelOnError);

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

SmartHomeService get home => SmartHomeService.instance;

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  final s = SettingsService.instance;
  Future<void> fixture() async {
    SharedPreferences.setMockInitialValues({
      'smart_home_enabled': true, 'smart_home_live': true, 'smart_home_ha_url': 'http://192.168.30.10:8123',
    });
    await s.init();
    await s.reread();
    await home.stopLive();
    addTearDown(() async {
      await home.stopLive();
      home.socketForTest = null;
    });
  }

  test('a handshake admitted before stop cannot send auth or become live afterwards', () async {
    await fixture();
    final dialed = Completer<void>();
    final ready = Completer<WebSocket>();
    final socket = FakeHubSocket();
    home.socketForTest = (_) {
      dialed.complete();
      return ready.future;
    };
    final startup = home.startLive();
    await dialed.future.timeout(const Duration(seconds: 3));
    await home.stopLive();
    ready.complete(socket);
    await startup;
    if (!socket.incoming.isClosed) socket.feed({'type': 'auth_required'});
    await Future<void>.delayed(const Duration(milliseconds: 30));
    expect(socket.sent, isEmpty);
    expect(socket.closes, 1);
    expect(home.live, isFalse);
  });

  test('the original hub cannot supply live facts for a different configured hub', () async {
    await fixture();
    final socket = FakeHubSocket();
    home.socketForTest = (_) async => socket;
    await home.startLive();
    socket.feed({'type': 'auth_ok'});
    await Future<void>.delayed(const Duration(milliseconds: 30));
    expect(home.live, isTrue);
    expect(socket.sent, contains(containsPair('type', 'subscribe_events')));
    await s.setHomeAssistantUrl('http://192.168.30.11:8123');
    home.setEntities([const SmartDeviceEntity(entityId: 'light.fixture', friendlyName: 'New Hub Lamp', state: 'off')]);
    if (!socket.incoming.isClosed) {
      socket.feed({
        'type': 'event', 'event': {'data': {'entity_id': 'light.fixture', 'new_state': {'state': 'on'}}}
      });
    }
    await Future<void>.delayed(const Duration(milliseconds: 50));
    expect(home.entities.single.state, 'off');
    expect(home.entities.single.friendlyName, 'New Hub Lamp');
  });
}
