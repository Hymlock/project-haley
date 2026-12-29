import 'package:flutter_test/flutter_test.dart';
import 'package:path_provider_platform_interface/path_provider_platform_interface.dart';
import 'package:private_agent/services/haley_memory.dart';
import 'package:private_agent/services/owner_memory.dart';
import 'package:private_agent/services/settings_service.dart';

import 'support/haley_both_ways.dart';

final class _RejectOnlineVoice extends PathProviderPlatform {
  int attempts = 0;
  @override
  Future<String?> getTemporaryPath() async {
    attempts++;
    throw StateError('Synthetic online voice blocked before cache or connection.');
  }
}

void main() {
  final binding = TestWidgetsFlutterBinding.ensureInitialized();
  test('an exact fact learned and corrected in conversation uses on-device speech', () async {
    final h = await HaleyBothWays.start(binding, standIn: false);
    final hub = HaleyMemory.instance;
    final memory = await OwnerMemory.openBackend(FakeMemoryBackend());
    hub.useForTest(() async => memory);
    final oldExtract = HaleyMemory.extractAfter;
    HaleyMemory.extractAfter = const Duration(hours: 1);
    addTearDown(() {
      hub.useForTest(() async => null);
      HaleyMemory.extractAfter = oldExtract;
    });
    await hub.init();
    await hub.afterTurn('My QA violet juniper binder is copper orchard', 'Okay.');
    await hub.afterTurn('Actually my QA violet juniper binder is silver meadow', 'Okay.');
    expect(memory.live.singleWhere((entry) => entry.subject == 'qa violet juniper binder').source, 'noticed');

    final settings = SettingsService.instance;
    await settings.init();
    final oldVoice = settings.onlineVoiceSelected, oldPrivacy = settings.localFirstPrivacyMode;
    await settings.setLocalFirstPrivacyMode(false);
    await settings.setOnlineVoiceSelected(true);
    final priorPaths = PathProviderPlatform.instance;
    final blocked = _RejectOnlineVoice();
    PathProviderPlatform.instance = blocked;
    addTearDown(() async {
      PathProviderPlatform.instance = priorPaths;
      await settings.setOnlineVoiceSelected(oldVoice);
      await settings.setLocalFirstPrivacyMode(oldPrivacy);
    });

    const query = 'what is my qa violet juniper binder';
    await h.screen(query);
    expect(h.spoken, contains('silver meadow'));
    expect(h.spoken, isNot(contains('copper orchard')));
    expect(h.asked, isEmpty);
    expect(blocked.attempts, 0, reason: 'an exact owner fact never goes to the online voice');
    expect(h.spokenLocally, contains('silver meadow'));
    var systemVoice = 0;
    h.answers['com.local.haley/local_voice.available'] = (_) => false;
    h.answers['flutter_tts.speak'] = (_) { systemVoice++; return 1; };
    await h.screen(query);
    expect(h.spoken, contains('silver meadow'));
    expect(h.spokenLocally, isEmpty);
    expect(h.asked, isEmpty);
    expect(systemVoice, 0);
    expect(blocked.attempts, 0);
  });
}
