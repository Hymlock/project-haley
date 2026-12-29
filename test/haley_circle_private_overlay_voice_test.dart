import 'package:flutter_test/flutter_test.dart';
import 'package:path_provider_platform_interface/path_provider_platform_interface.dart';
import 'package:private_agent/main.dart' show wireForegroundCircleSpeech;
import 'package:private_agent/services/haley_circle.dart';
import 'package:private_agent/services/haley_knowledge.dart';
import 'package:private_agent/services/haley_live_camera.dart';
import 'package:private_agent/services/settings_service.dart';
import 'package:private_agent/services/voice_service.dart';

import 'support/haley_both_ways.dart';

final class _RejectOnlineVoice extends PathProviderPlatform {
  int attempts = 0;
  @override
  Future<String?> getTemporaryPath() async {
    attempts++;
    throw StateError('Synthetic online voice stopped before cache or connection.');
  }
}

final class _Overlay implements LiveCameraEngine {
  @override
  Future<Map<String, Object?>> call(String method, [Map<String, Object?> args = const {}]) async =>
      method == 'readText' ? {'ok': true, 'status': 'OK', 'text': 'Azure Finch ledger'} :
          {'ok': true, 'status': 'OK'};
}

Future<void> _until(bool Function() ready) async {
  for (var i = 0; i < 100 && !ready(); i++) {
    await Future<void>.delayed(const Duration(milliseconds: 20));
  }
}

void main() {
  final binding = TestWidgetsFlutterBinding.ensureInitialized();
  test('foreground Circle overlay uses bundled speech, not the ordinary online voice', () async {
    final h = await HaleyBothWays.start(binding, standIn: false);
    final settings = SettingsService.instance;
    await settings.init();
    final oldPrivacy = settings.localFirstPrivacyMode;
    final oldVoice = settings.onlineVoiceSelected;
    final oldPaths = PathProviderPlatform.instance;
    await settings.setLocalFirstPrivacyMode(false);
    await settings.setOnlineVoiceSelected(true);
    final blocked = _RejectOnlineVoice();
    PathProviderPlatform.instance = blocked;
    addTearDown(() async {
      haleyCircleForTest = null;
      PathProviderPlatform.instance = oldPaths;
      await settings.setOnlineVoiceSelected(oldVoice);
      await settings.setLocalFirstPrivacyMode(oldPrivacy);
    });
    const title = 'Azure Finch ledger';
    final circle = HaleyCircle(
      engine: _Overlay(),
      local: (_) async => const [KnowledgeHit(title, 'Synthetic shelf', 'document', 'Fixture.', null)],
      online: () => true,
    )..open = true;
    haleyCircleForTest = circle;
    wireForegroundCircleSpeech();
    expect(await circle.tapped('lookup'), contains(title));
    await _until(() => blocked.attempts > 0 || h.spokenLocally.contains(title));
    expect(blocked.attempts, 0);
    expect(h.spokenLocally, contains(title));
    await _until(() => !VoiceService.instance.saying);

    var bundledChecks = 0;
    var systemSpeech = 0;
    h.answers['com.local.haley/local_voice.available'] = (_) { bundledChecks++; return false; };
    h.answers['flutter_tts.speak'] = (_) { systemSpeech++; return 1; };
    expect(await circle.tapped('lookup'), contains(title));
    await _until(() => bundledChecks > 0);
    await _until(() => !VoiceService.instance.saying);
    expect(bundledChecks, greaterThan(0));
    expect(systemSpeech, 0);
    expect(blocked.attempts, 0);
    expect(settings.onlineVoiceSelected, isTrue);
  });
}

