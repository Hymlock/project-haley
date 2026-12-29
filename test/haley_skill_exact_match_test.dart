import 'package:flutter_test/flutter_test.dart';
import 'package:private_agent/models/skill.dart';
import 'package:private_agent/models/task_step.dart';
import 'package:private_agent/services/skill_memory_service.dart';
import 'package:shared_preferences/shared_preferences.dart';

// A saved planner skill is replayed only for the very same request. A request that is merely
// similar is a different request: replaying the other one would silently do the wrong thing.
void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  final store = SkillMemoryService.instance;
  const step = TaskStep(action: TaskStep.actionPressHome);

  Future<void> only(String goal) async {
    SharedPreferences.setMockInitialValues({});
    await store.clear();
    await store.saveOrUpdate(goal, const [step]);
  }

  test('the same words match whatever the case, spacing or sentence punctuation', () async {
    await only('Turn on the wifi in settings');
    for (final said in ['turn on the wifi in settings', 'Turn on the WiFi in Settings.', '  turn on the wifi in settings! ', 'TURN ON THE WIFI IN SETTINGS?']) {
      expect(await store.findMatch(said), isNotNull, reason: said);
    }
  });

  // Each pair differs in a way that changes what is asked. Under the old word-overlap rule
  // most of these scored 0.75 or more and replayed the other skill.
  const unlike = [
    ('turn on the wifi in settings', 'turn off the wifi in settings'),
    ('set the screen timeout to 10 minutes', 'set the screen timeout to 30 minutes'),
    ('set the screen timeout to 10 minutes', 'set the screen timeout to 10 seconds'),
    ('set an alarm for 07 30', 'set an alarm for 7 30'),
    ('text mom that I am on my way now', 'text mom that I am on my way'),
    ('send the photo to anna in whatsapp', 'send the photo to hanna in whatsapp'),
    ('do not turn on the wifi in settings', 'turn on the wifi in settings'),
    ('open the notes app and search for the plan', 'open notes and search for a plan'),
    ('turn the brightness up in display settings', 'turn the brightness up to 50 in display settings'),
    ('raise the media volume in sound settings', 'lower the media volume in sound settings'),
    ('open youtube app and search for funny cats', 'open youtube app and search for funny dogs'),
    ('play "the wall" in the music app', 'play "wall" in the music app'),
    ('öffne die einstellungen und schalte wlan ein', 'öffne die einstellungen und schalte wlan aus'),
    ('打开设置并打开蓝牙', '打开设置并关闭蓝牙'),
    ('turn the wifi on in settings', 'turn on the wifi in settings'),
    // Punctuation and spacing inside a request can be part of a name.
    ('play the song "Mr. Brightside" in the music app', 'play the song "Mr Brightside" in the music app'),
    ('open the file Budget, Final in the docs app', 'open the file Budget Final in the docs app'),
    ('open the note called a  b in keep', 'open the note called a b in keep'),
    ('set the timer app to 1.5 minutes', 'set the timer app to 15 minutes'),
    ('set the thermostat app to -5', 'set the thermostat app to 5'),
    ('search the shop app for wi-fi', 'search the shop app for wifi'),
  ];

  test('a request that differs in any word is never answered with the other skill', () async {
    for (final (saved, asked) in unlike) {
      await only(saved);
      expect(await store.findMatch(asked), isNull, reason: '"$asked" must not replay "$saved"');
      await only(asked);
      expect(await store.findMatch(saved), isNull, reason: '"$saved" must not replay "$asked"');
    }
  });

  test('two skills an earlier build saved under what is now one key are never settled by taking the first', () async {
    SharedPreferences.setMockInitialValues({
      'skill_memory_v1': '[{"id":"a","goal":"open the list","steps":[]},{"id":"b","goal":"Open the list.","steps":[]},{"id":"c","goal":"open the other list","steps":[]}]',
    });
    store.forgetCacheForTest();
    expect((await store.all()).length, 3, reason: 'both are kept and listed');
    expect(Skill.keyFor('open the list'), Skill.keyFor('Open the list.'));
    expect(await store.findMatch('open the list'), isNull);
    expect((await store.findMatch('open the other list'))?.id, 'c');
    await store.clear();
  });

  test('with both saved, each request gets its own skill', () async {
    SharedPreferences.setMockInitialValues({});
    await store.clear();
    final on = await store.saveOrUpdate('turn on the wifi in settings', const [step]);
    final off = await store.saveOrUpdate('turn off the wifi in settings', const [step, step]);
    expect((await store.findMatch('Turn off the wifi in settings.'))?.id, off.id);
    expect((await store.findMatch('Turn on the wifi in settings.'))?.id, on.id);
    await store.clear();
  });
}
