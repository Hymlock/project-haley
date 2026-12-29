import 'package:flutter_test/flutter_test.dart';
import 'package:path_provider_platform_interface/path_provider_platform_interface.dart';
import 'package:private_agent/services/jarvis_service.dart';
import 'package:private_agent/services/haley_continuation.dart';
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
  test('typed memory readback stays local and still needs its visible confirmation', () async {
    final h = await HaleyBothWays.start(binding, standIn: false);
    final settings = SettingsService.instance;
    await settings.init();
    final oldPrivacy = settings.localFirstPrivacyMode, oldVoice = settings.onlineVoiceSelected;
    await settings.setLocalFirstPrivacyMode(false);
    await settings.setOnlineVoiceSelected(true);
    final oldPaths = PathProviderPlatform.instance;
    final blocked = _RejectOnlineVoice();
    PathProviderPlatform.instance = blocked;
    addTearDown(() async {
      JarvisService.instance.expireTypedMemoryReadBack(reason: 'fixture ended');
      PathProviderPlatform.instance = oldPaths;
      await settings.setOnlineVoiceSelected(oldVoice);
      await settings.setLocalFirstPrivacyMode(oldPrivacy);
    });
    final stamp = List.filled(64, 'a').join();
    var commits = 0;
    h.answers['haley/owner_memory.load'] = (_) => {'status': 'EMPTY', 'version': 0};
    h.answers['haley/owner_memory.loadChecked'] = (_) => {'status': 'EMPTY', 'version': 0, 'stamp': stamp};
    for (final method in ['commit', 'commitChecked', 'reset']) {
      h.answers['haley/owner_memory.$method'] = (_) {
        commits++;
        return {'status': 'WRITE_FAILED', 'version': 0};
      };
    }
    await h.screen('remember that my QA binder is silver meadow', before: () async {
      await HaleyOpenTurn.write(request: 'Earlier synthetic topic', reply: 'Which one?', by: HaleyOpenTurn.card);
    });
    expect(h.spoken.toLowerCase(), contains('silver meadow'));
    expect(JarvisService.instance.typedMemoryReadBack?.armed, false);
    expect(h.asked, isEmpty);
    expect(commits, 0);
    expect(blocked.attempts, 0);
    expect(h.spokenLocally.toLowerCase(), contains('silver meadow'));
    expect(await HaleyOpenTurn.read(), isNull, reason: 'an unconfirmed memory proposal is not a shared public follow-up');

    var systemVoice = 0;
    h.answers['com.local.haley/local_voice.available'] = (_) => false;
    h.answers['flutter_tts.speak'] = (_) { systemVoice++; return 1; };
    await h.screen('remember that my QA binder is silver meadow', before: () async {
      await HaleyOpenTurn.write(request: 'Earlier synthetic topic', reply: 'Which one?', by: HaleyOpenTurn.card);
    });
    expect(h.spoken.toLowerCase(), contains('silver meadow'));
    expect(JarvisService.instance.typedMemoryReadBack?.armed, false);
    expect(h.spokenLocally, isEmpty);
    expect(commits, 0);
    await h.screen('no', fresh: false);
    expect(JarvisService.instance.typedMemoryReadBack, isNull);
    expect(commits, 0);
    expect(systemVoice, 0);
    expect(blocked.attempts, 0);

    await h.screen('tell me about a blue train', fresh: false);
    expect((await HaleyOpenTurn.read())?.request, 'tell me about a blue train');
  });
}
