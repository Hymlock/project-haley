import 'package:flutter_test/flutter_test.dart';
import 'package:private_agent/services/ai_service.dart';
import 'package:private_agent/services/haley_live_camera.dart';
import 'package:private_agent/services/haley_translation.dart';
import 'package:private_agent/services/settings_service.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'support/haley_both_ways.dart';

void main() {
  final binding = TestWidgetsFlutterBinding.ensureInitialized();

  test('closed camera only claims an explicit sign, menu or label', () {
    final camera = HaleyLiveCamera();
    for (final words in ['translate this sign', 'translate this label to French', 'translate that menu into Spanish']) {
      expect(camera.takes(words), isTrue, reason: words);
    }
    expect(camera.parse('translate this sign to French')?.single.language, 'fr');
    expect(camera.parse('translate this label to Klingon')?.single.unknownLanguage, 'klingon');
    expect(camera.parse('take a picture of the sign and translate it to French')?.single.language, 'fr');
    for (final words in ['translate good morning to Spanish', 'translate this PDF to French', 'translate this sign into French and email it to me', 'translate this to French']) {
      expect(camera.wants(words), isFalse, reason: words);
    }
  });

  test('typed and wake turns use camera OCR and send only the text to the on-device translator', () async {
    final h = await HaleyBothWays.start(binding, standIn: false);
    final work = <Object?>[];
    h.answers['haley/memory.info'] = (_) => {'available': 8 << 30, 'low': false};
    h.answers['haley/live_camera.open'] = (args) {
      expect(args, {'mode': 'read', 'live': true});
      return const {'ok': true, 'fresh': false};
    };
    h.answers['haley/live_camera.readText'] = (_) =>
        const {'ok': true, 'text': 'Salida de emergencia. No fumar en el edificio.'};
    h.answers['haley/live_camera.caption'] = (_) => const {'ok': true};
    h.answers['haley/models.line'] = (_) => ['online', 'm2m100'];
    h.answers['haley/translate.translate'] = (args) {
      work.add(args);
      return {
        'ok': true,
        'result': (args as Map)['to'] == 'fr'
            ? 'Sortie de secours. Ne pas fumer dans le bâtiment.'
            : 'Emergency exit. No smoking in the building.',
      };
    };
    var online = 0;
    final settings = await SharedPreferences.getInstance();
    await settings.setBool('haley_online_allowed', true);
    await settings.setString('ai_provider', 'ollama');
    await SettingsService.instance.reloadFlags();
    AiService.instance.onlineForTest = (_) async {
      online++;
      return 'Not permitted for live camera translation.';
    };
    addTearDown(() {
      AiService.instance.onlineForTest = null;
      haleyLiveCameraForTest = null;
    });

    await h.screen('translate this sign');
    expect(h.spoken, contains('Emergency exit'), reason: h.trace.toString());
    expect(h.trace.where((s) => s.startsWith('haley/live_camera.') && s != 'haley/live_camera.status'),
        ['haley/live_camera.open', 'haley/live_camera.readText', 'haley/live_camera.caption']);
    haleyLiveCamera.open = false;

    await h.card('translate this sign to French');
    expect(h.spoken, contains('Sortie de secours'), reason: h.trace.toString());
    expect(h.result['privateRead'], true);
    expect((work[0] as Map)['to'], 'en');
    expect((work[1] as Map)['to'], 'fr');
    expect((work[1] as Map)['from'], 'es');
    expect(h.trace.where((s) => s.startsWith('haley/live_camera.') && s != 'haley/live_camera.status'),
        ['haley/live_camera.open', 'haley/live_camera.readText', 'haley/live_camera.caption']);

    haleyLiveCamera.open = false;
    await h.card('translate this sign to Klingon');
    expect(h.spoken, contains('klingon'));
    expect(h.trace.where((s) => s.startsWith('haley/live_camera.') && s != 'haley/live_camera.status'), isEmpty);
    await h.card('translate this sign', unlocked: false);
    expect(h.trace.where((s) => s.startsWith('haley/live_camera.') && s != 'haley/live_camera.status'), isEmpty);
    expect(online, 0);
    expect(work, hasLength(2));
  });

  test('ordinary camera reading uses the same private reply path as sign translation', () async {
    final h = await HaleyBothWays.start(binding, standIn: false);
    h.answers['haley/live_camera.open'] = (_) => const {'ok': true};
    h.answers['haley/live_camera.readText'] = (_) => const {'ok': true, 'text': 'Synthetic private camera words.'};
    h.answers['haley/live_camera.caption'] = (_) => const {'ok': true};
    addTearDown(() => haleyLiveCameraForTest = null);
    await h.screen('open my camera and read it');
    expect(h.spoken, contains('Synthetic private camera words'), reason: h.trace.toString());
    haleyLiveCamera.open = false;
    await h.card('open my camera and read it');
    expect(h.spoken, contains('Synthetic private camera words'), reason: h.trace.toString());
    expect(h.result['privateRead'], isTrue);
    haleyLiveCamera.open = false;
    await h.card('open my camera and read it', unlocked: false);
    expect(h.spoken, contains('Unlock'));
    expect(h.trace, isNot(contains('haley/live_camera.open')));
  });

  test('on-device translation failure does not use an enabled online translator', () async {
    final h = await HaleyBothWays.start(binding, standIn: false);
    h.answers['haley/memory.info'] = (_) => {'available': 8 << 30, 'low': false};
    h.answers['haley/translate.translate'] = (_) => const {'ok': false};
    h.answers['haley/models.line'] = (_) => ['online'];
    var online = 0;
    AiService.instance.onlineForTest = (_) async {
      online++;
      return 'Unapproved fallback';
    };
    final settings = await SharedPreferences.getInstance();
    await settings.setBool('haley_online_allowed', true);
    await settings.setString('ai_provider', 'ollama');
    await SettingsService.instance.reloadFlags();
    addTearDown(() => AiService.instance.onlineForTest = null);
    await expectLater(HaleyTranslation.translateCameraText('Good morning', 'en', 'fr'),
        throwsA(isA<StateError>().having((e) => e.message, 'message', contains('not sent online'))));
    expect(online, 0);
  });
}
