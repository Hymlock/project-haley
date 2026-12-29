import 'package:flutter_test/flutter_test.dart';
import 'package:path_provider_platform_interface/path_provider_platform_interface.dart';
import 'package:private_agent/services/settings_service.dart';

import 'support/haley_both_ways.dart';

final class _RejectOnlineVoice extends PathProviderPlatform {
  int attempts = 0;

  @override
  Future<String?> getTemporaryPath() async {
    attempts++;
    throw StateError('Blocked at the first online voice step: synthetic test only.');
  }
}

void main() {
  final binding = TestWidgetsFlutterBinding.ensureInitialized();
  test('private local IP replies do not start the online voice selected for ordinary chat', () async {
    final h = await HaleyBothWays.start(binding, standIn: false);
    final settings = SettingsService.instance;
    await settings.init();
    final oldPrivacy = settings.localFirstPrivacyMode;
    final oldVoice = settings.onlineVoiceSelected;
    await settings.setLocalFirstPrivacyMode(false);
    await settings.setOnlineVoiceSelected(true);
    final oldPaths = PathProviderPlatform.instance;
    final denied = _RejectOnlineVoice();
    PathProviderPlatform.instance = denied;
    addTearDown(() async {
      PathProviderPlatform.instance = oldPaths;
      await settings.setOnlineVoiceSelected(oldVoice);
      await settings.setLocalFirstPrivacyMode(oldPrivacy);
    });
    h.answers['com.local.haley/device_facts.answer'] = (_) => 'Your local network address is 192.0.2.44.';
    await h.screen("what's my IP address");
    expect(h.spoken, contains('192.0.2.44'));
    expect(h.asked, isEmpty);
    expect(denied.attempts, 0, reason: 'private data must not enter online voice preparation');
    expect(h.spokenLocally, contains('local network address'));
  });
}
