import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../lib/services/hermes_evolution_service.dart';
import '../lib/services/personality_service.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  test('owner notes refresh the existing offline wake persona without restarting', () async {
    SharedPreferences.setMockInitialValues({});
    const channel = MethodChannel('com.local.haley/local_voice');
    final messenger = TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
    final profiles = <String>[];
    messenger.setMockMethodCallHandler(channel, (call) async {
      expect(call.method, 'setPersona');
      profiles.add(call.arguments as String);
      return null;
    });
    addTearDown(() => messenger.setMockMethodCallHandler(channel, null));

    final hermes = HermesEvolutionService.instance;
    await hermes.init();
    final personality = PersonalityService.instance;
    await personality.init();
    await personality.init();
    expect(profiles, hasLength(1));

    await hermes.updateSoul('Speak with calm clarity.');
    expect(profiles.last, contains('Speak with calm clarity.'));
    await hermes.updateUser('Use metric units.');
    expect(profiles.last, contains('Use metric units.'));
    await hermes.updateAgent('Show a short summary.');
    expect(profiles.last, personality.buildOfflinePersona());
    expect(profiles.last, contains('Show a short summary.'));
    expect(profiles, hasLength(4));

    await hermes.resetAll();
    expect(profiles, hasLength(5));
    expect(profiles.last, isNot(contains('Use metric units.')));
    expect(profiles.last, isNot(contains('Show a short summary.')));
  });
}