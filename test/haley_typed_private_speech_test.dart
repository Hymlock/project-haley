import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:path_provider_platform_interface/path_provider_platform_interface.dart';
import 'package:private_agent/services/haley_pictures.dart';
import 'package:private_agent/services/settings_service.dart';

import 'support/haley_both_ways.dart';

final class _RejectOnlineVoice extends PathProviderPlatform {
  int attempts = 0;

  @override
  Future<String?> getTemporaryPath() async {
    attempts++;
    throw StateError('Synthetic online voice blocked before any connection.');
  }
}

void main() {
  final binding = TestWidgetsFlutterBinding.ensureInitialized();
  test('a typed shared answer marked private is not handed to the online voice', () async {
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
      await settings.setLocalFirstPrivacyMode(oldPrivacy);
      await settings.setOnlineVoiceSelected(oldVoice);
      haleyPictureBoard.closeAll();
    });
    final selected = Uint8List.fromList([2, 5, 9]);
    haleyPictureBoard.closeAll();
    haleyPictureBoard.add([(bytes: selected, label: 'Synthetic picture')]);
    h.answers['haley/memory.info'] = (_) => {'available': 8 << 30, 'low': false};
    h.answers['com.local.haley/vision.available'] = (_) => 'ok';
    h.answers['com.local.haley/vision.describe'] = (args) {
      expect((args as Map)['image'], selected);
      return 'A synthetic private tabletop caption.';
    };
    await h.screen('describe this photo');
    expect(h.spoken, contains('synthetic private tabletop caption'));
    expect(h.asked, isEmpty);
    expect(blocked.attempts, 0);
    expect(h.spokenLocally, contains('synthetic private tabletop caption'));
    expect(settings.onlineVoiceSelected, true, reason: 'the chosen voice remains in place for public replies');

    var systemVoice = 0;
    h.answers['flutter_tts.speak'] = (_) { systemVoice++; return 1; };
    h.answers['com.local.haley/local_voice.available'] = (_) => false;
    await h.screen('describe this photo');
    expect(h.spoken, contains('synthetic private tabletop caption'));
    expect(h.spokenLocally, isEmpty);
    expect(systemVoice, 0);
    expect(blocked.attempts, 0);
  });
}
