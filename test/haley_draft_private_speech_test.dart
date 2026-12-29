import 'package:flutter_test/flutter_test.dart';
import 'package:path_provider_platform_interface/path_provider_platform_interface.dart';
import 'package:private_agent/services/haley_message_route.dart';
import 'package:private_agent/services/settings_service.dart';
import 'package:private_agent/services/system_control_service.dart';

import 'support/haley_both_ways.dart';

final class _RejectOnlineVoice extends PathProviderPlatform {
  int attempts = 0;
  @override
  Future<String?> getTemporaryPath() async {
    attempts++;
    throw StateError('Synthetic online voice blocked before any cache or connection.');
  }
}

void main() {
  final binding = TestWidgetsFlutterBinding.ensureInitialized();
  test('private message draft stays local and still waits for a separate confirmation', () async {
    final h = await HaleyBothWays.start(binding, standIn: false);
    final settings = SettingsService.instance;
    await settings.init();
    final priorPrivacy = settings.localFirstPrivacyMode;
    final priorVoice = settings.onlineVoiceSelected;
    await settings.setLocalFirstPrivacyMode(false);
    await settings.setOnlineVoiceSelected(true);
    final priorPaths = PathProviderPlatform.instance;
    final blocked = _RejectOnlineVoice();
    PathProviderPlatform.instance = blocked;
    const person = ContactHit(id: 'synthetic', name: 'Gabriel Stone', phone: '5550102222');
    final priorFind = HaleyMessageRoute.findForTest;
    final priorNames = HaleyMessageRoute.namesForTest;
    final priorSend = HaleyMessageRoute.sendForTest;
    var attemptedSend = 0;
    HaleyMessageRoute.findForTest = (_) async => [person];
    HaleyMessageRoute.namesForTest = () async => [person.name];
    HaleyMessageRoute.sendForTest = (_, _) async {
      attemptedSend++;
      return false;
    };
    addTearDown(() async {
      HaleyMessageRoute.clear();
      HaleyMessageRoute.findForTest = priorFind;
      HaleyMessageRoute.namesForTest = priorNames;
      HaleyMessageRoute.sendForTest = priorSend;
      PathProviderPlatform.instance = priorPaths;
      await settings.setOnlineVoiceSelected(priorVoice);
      await settings.setLocalFirstPrivacyMode(priorPrivacy);
    });

    await h.screen('text Gabriel saying synthetic draft details');
    expect(h.spoken.toLowerCase(), contains('synthetic draft details'));
    expect(h.spoken, contains('Send it?'));
    expect(HaleyMessageRoute.waiting, true);
    expect(attemptedSend, 0);
    expect(h.asked, isEmpty);
    expect(blocked.attempts, 0);
    expect(h.spokenLocally.toLowerCase(), contains('synthetic draft details'));
    var systemVoice = 0;
    h.answers['com.local.haley/local_voice.available'] = (_) => false;
    h.answers['flutter_tts.speak'] = (_) { systemVoice++; return 1; };
    await h.screen('text Gabriel saying synthetic draft details');
    expect(h.spoken.toLowerCase(), contains('synthetic draft details'));
    expect(h.spokenLocally, isEmpty);
    expect(HaleyMessageRoute.waiting, true);
    expect(attemptedSend, 0);
    expect(systemVoice, 0);
    expect(blocked.attempts, 0);
  });
}
