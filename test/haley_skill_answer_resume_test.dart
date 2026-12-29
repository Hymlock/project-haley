import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:private_agent/services/haley_skill_phone.dart';
import 'package:private_agent/services/haley_taught_skill.dart';
import 'package:shared_preferences/shared_preferences.dart';

// The real entry point (HaleySkillPhone.answer) with her shell down: the one-tap Restart
// brings it back and the skill carries on. It must carry on only from an act of which nothing
// was sent, and never repeat what was already done.
void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  final messenger = TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
  const adb = MethodChannel('haley/adb');
  const media = MethodChannel('haley/media');
  const screen = MethodChannel('com.privateagent/accessibility');
  const maps = 'com.maps';

  late List<String> did;
  late bool shellUp;
  late String? Function(String command) shellRun;
  String? front;

  setUp(() {
    SharedPreferences.setMockInitialValues({});
    HaleyTaughtSkills.instance.resetForTest();
    did = [];
    shellUp = false;
    front = 'com.launcher';
    shellRun = (c) => 'ok';
    messenger.setMockMethodCallHandler(adb, (call) async {
      switch (call.method) {
        case 'connect':
          return shellUp;
        case 'status':
          return {'paired': true, 'connected': shellUp};
        case 'tellOff':
          did.add('notice');
          shellUp = true; // the owner taps Restart
          return null;
        case 'run':
          final command = '${(call.arguments as Map)['command']}';
          did.add('shell ${command.split(' ').first}');
          return shellRun(command);
      }
      return null;
    });
    messenger.setMockMethodCallHandler(media, (call) async {
      if (call.method == 'launch') {
        did.add('launch');
        front = maps;
        return {'status': 'OK'};
      }
      return null;
    });
    messenger.setMockMethodCallHandler(screen, (call) async => switch (call.method) {
          'frontPackage' => front,
          'homePackages' => const ['com.launcher'],
          'isServiceEnabled' => false,
          _ => null,
        });
  });
  tearDown(() {
    for (final c in [adb, media, screen]) {
      messenger.setMockMethodCallHandler(c, null);
    }
  });

  Future<void> teach(List<SkillAct> acts) =>
      HaleyTaughtSkills.instance.keep(TaughtSkill(id: 'm', name: 'morning maps', acts: acts));

  test('shell down before the act that needs it: one notice, then only the unfinished act runs', () async {
    await teach([
      SkillAct('open_app', {'package': maps, 'label': 'Maps'}),
      SkillAct('shell', {'command': 'cmd statusbar expand-settings'}),
    ]);
    final said = await HaleySkillPhone.answer('morning maps');
    expect(said, 'Done: morning maps.');
    expect(did, ['launch', 'notice', 'shell cmd'], reason: 'Maps is not opened a second time');
    expect((HaleyTaughtSkills.instance.skills.single.runs, HaleyTaughtSkills.instance.skills.single.worked), (1, 1));
  });

  test('a command that was sent and never answered is not sent again when the shell comes back', () async {
    shellUp = true;
    shellRun = (c) {
      shellUp = false; // the link drops with the command in flight
      return null;
    };
    await teach([SkillAct('shell', {'command': 'cmd statusbar expand-settings'})]);
    final said = await HaleySkillPhone.answer('morning maps');
    expect(said, contains('never heard back'));
    expect(did, ['shell cmd'], reason: 'no Restart notice, no wait and no second send');
  });

  test('a run whose every act was done but whose end check failed is not started over', () async {
    final store = HaleyTaughtSkills.instance;
    await store.keep(TaughtSkill(
        id: 'm', name: 'morning maps', acts: [SkillAct('open_app', {'package': maps, 'label': 'Maps'})],
        outcome: {'media': {'package': maps, 'title': 'x'}}));
    final said = await HaleySkillPhone.answer('morning maps');
    expect(said, contains('nothing is playing'));
    expect(did, ['launch']);
  });
}
