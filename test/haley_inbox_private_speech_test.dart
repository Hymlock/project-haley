import 'package:flutter_test/flutter_test.dart';
import 'package:path_provider_platform_interface/path_provider_platform_interface.dart';
import 'package:private_agent/services/settings_service.dart';
import 'package:private_agent/services/haley_ask.dart';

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
  for (final (words, method, row, expected) in [
    ('read my last text', 'recentMessages',
      {'sender': 'Synthetic contact', 'body': 'Synthetic SMS detail', 'date': 1000}, 'Synthetic SMS detail'),
    ('check my email', 'recent',
      {'title': 'Synthetic alert', 'text': 'Synthetic email detail', 'timestamp': 1000}, 'Synthetic email detail'),
  ]) {
    test('private inbox reply stays on device with online voice selected: $words', () async {
      final h = await HaleyBothWays.start(binding, standIn: false);
      final settings = SettingsService.instance;
      await settings.init();
      final oldPrivacy = settings.localFirstPrivacyMode;
      final oldVoice = settings.onlineVoiceSelected;
      await settings.setLocalFirstPrivacyMode(false);
      await settings.setOnlineVoiceSelected(true);
      final oldPaths = PathProviderPlatform.instance;
      final blocked = _RejectOnlineVoice();
      PathProviderPlatform.instance = blocked;
      addTearDown(() async {
        PathProviderPlatform.instance = oldPaths;
        await settings.setOnlineVoiceSelected(oldVoice);
        await settings.setLocalFirstPrivacyMode(oldPrivacy);
      });
      h.answers['haley/headless_inbox.unlocked'] = (_) => true;
      h.answers['haley/headless_inbox.$method'] = (_) => {
        'status': 'ready', 'source': method == 'recentMessages' ? 'inbox' : 'alerts',
        'rows': [row],
      };
      await h.screen(words);
      expect(h.spoken, contains(expected));
      expect(h.asked, isEmpty);
      expect(blocked.attempts, 0, reason: 'content must stay out of online voice preparation');
      expect(h.spokenLocally, contains(expected));

      var systemVoice = 0;
      h.answers['flutter_tts.speak'] = (_) { systemVoice++; return 1; };
      h.answers['com.local.haley/local_voice.available'] = (_) => false;
      await h.screen(words);
      expect(h.spoken, contains(expected));
      expect(h.spokenLocally, isEmpty, reason: 'the absent bundled voice leaves text visible');
      expect(systemVoice, 0);
      expect(blocked.attempts, 0);
      expect(h.asked, isEmpty);

      await HaleyAsk.nativeCard(words, source: AskSource.ownerTyped, locked: false,
          nativeTurnId: null).take(() => h.card(words, dispatchFromHome: true));
      expect(h.result['spoken'], contains(expected));
      expect(h.result['privateRead'], true, reason: 'wake passes a private reply to native local delivery');
      expect(systemVoice, 0);
      expect(blocked.attempts, 0);
      expect(h.asked, isEmpty);
    });
  }
}
