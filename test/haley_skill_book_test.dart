import 'package:flutter_test/flutter_test.dart';
import 'package:private_agent/models/task_step.dart';
import 'package:private_agent/services/ai_service.dart';
import 'package:private_agent/services/explicit_media_route.dart';
import 'package:private_agent/services/haley_app_control.dart';
import 'package:private_agent/services/haley_document_voice.dart';
import 'package:private_agent/services/haley_live_camera.dart';
import 'package:private_agent/services/haley_dictionary.dart';
import 'package:private_agent/services/haley_model_vault_voice.dart';
import 'package:private_agent/services/haley_read_aloud.dart';
import 'package:private_agent/services/haley_picture_board.dart';
import 'package:private_agent/services/haley_document_tools.dart';
import 'package:private_agent/services/haley_media_tools.dart';
import 'package:private_agent/services/haley_owner_tools.dart';
import 'package:private_agent/services/haley_picture_tools.dart';
import 'package:private_agent/services/haley_skill_book.dart';
import 'package:private_agent/services/haley_standard_commands.dart';
import 'package:private_agent/services/haley_owner_actions.dart';

void main() {
  const book = HaleySkillBook.all;

  test('ids are unique and every entry is complete', () {
    expect(book.map((s) => s.id).toSet().length, book.length);
    for (final s in book) {
      expect(s.say, isNotEmpty, reason: s.id);
      expect(s.cues, isNotEmpty, reason: s.id);
      if (s.status == SkillStatus.notBuilt || s.status == SkillStatus.partial) {
        expect(s.gap, isNotEmpty, reason: '${s.id} must say what is missing');
      }
      if (s.route != SkillRoute.direct && s.status != SkillStatus.notBuilt) {
        expect(s.recipe, isNotEmpty, reason: s.id);
        expect(s.actions, isNotEmpty, reason: s.id);
      }
      if (s.route == SkillRoute.direct && s.status != SkillStatus.notBuilt) {
        expect(s.via, isNotEmpty, reason: s.id);
      }
    }
  });

  test('recent spoken help points to the matching skills and shows only wired copy commands', () async {
    final help = HaleyStandardCommands.help();
    expect((await HaleyStandardCommands().answer('what can you do'))?.spoken, help);
    final byId = {for (final skill in book) skill.id: skill};
    for (final (id, label, words) in HaleySkillBook.recentHelp) {
      expect(byId[id]?.say, contains(words), reason: label);
      expect(HaleySkillBook.match(words)?.id, id, reason: words);
      expect(help, contains(words), reason: label);
    }
    for (final (id, _, words) in HaleySkillBook.recentCopyHelp) {
      expect(HaleySkillBook.match(words)?.id, id, reason: words);
      expect(help.contains(words), HaleyOwnerActions.wants(words), reason: words);
    }
  });

  test('recipes only use real goal-loop actions and fit the planner budget', () {
    for (final s in book) {
      for (final a in s.actions) {
        expect(TaskStep.supportedActions, contains(a), reason: '${s.id} uses $a');
      }
      expect('SKILL ${s.title}: ${s.recipe}'.length, lessThanOrEqualTo(HaleySkillBook.maxHint), reason: s.id);
    }
  });

  test('every way of asking finds its own skill', () {
    final wrong = <String>[
      for (final s in book)
        for (final phrase in s.say)
          if (HaleySkillBook.match(phrase)?.id != s.id)
            '"$phrase" -> ${HaleySkillBook.match(phrase)?.id}, wanted ${s.id}',
    ];
    expect(wrong, isEmpty, reason: wrong.join(' | '));
  });

  test('all registered planner actions have an exact book entry or are control markers', () {
    final byId = {for (final entry in book) entry.id: entry};
    final recipes = {for (final entry in book) ...entry.actions};
    // The direct owner routes are real skills without tool recipes. Screen
    // coordinates and swipes are alternate primitives for the same screen skill.
    const directOrAlias = {
      'click_at': 'phone.do_on_screen',
      'swipe': 'phone.navigate',
      'memory_search': 'memory.recall',
      'memory_save': 'memory.save',
      'memory_forget': 'memory.forget',
      'workflow_list': 'workflow.list',
      'workflow_run': 'workflow.run',
      'code_open_scratchpad': 'code.scratchpad',
    };
    const controlOnly = {'wait', 'done'};
    const implemented = {
      ...HaleyDocumentTools.actions,
      ...HaleyMediaTools.actions,
      ...HaleyOwnerTools.actions,
      ...HaleyAppControl.actions,
      ...HaleyPictureTools.actions,
    };
    expect(implemented.difference(TaskStep.supportedActions), isEmpty,
        reason: 'Register all production tool group actions in TaskStep.');

    expect(directOrAlias.keys.toSet().difference(TaskStep.supportedActions), isEmpty);
    expect(controlOnly.difference(TaskStep.supportedActions), isEmpty);
    for (final mapping in directOrAlias.entries) {
      expect(byId[mapping.value], isNotNull, reason: '${mapping.key} -> ${mapping.value}');
      expect(byId[mapping.value]?.status, isNot(SkillStatus.notBuilt), reason: mapping.key);
    }
    expect(
      TaskStep.supportedActions.difference({ ...recipes, ...directOrAlias.keys, ...controlOnly }),
      isEmpty,
      reason: 'Add a skill for each user-facing tool, not just a route name.',
    );
  });

  // Read from the production enums, not a second list of known routes. An
  // enum addition fails here even when the route has no example phrase yet.
  test('registered intents and direct routes resolve to exact skill ids', () {
    final byId = {for (final entry in book) entry.id: entry};
    void expectCovered<T extends Enum>(List<T> routes, Map<T, String> map, String registry) {
      expect(routes.toSet().difference(map.keys.toSet()), isEmpty, reason: registry);
      for (final route in routes) {
        final entry = byId[map[route]];
        expect(entry, isNotNull, reason: '$registry.${route.name} -> ${map[route]}');
        expect(entry?.status, isNot(SkillStatus.notBuilt), reason: '$registry.${route.name}');
      }
    }

    expectCovered<JarvisIntentType>(JarvisIntentType.values, const {
      JarvisIntentType.chat: 'talk.chat',
      JarvisIntentType.action: 'phone.do_on_screen',
      JarvisIntentType.system: 'phone.settings',
      JarvisIntentType.webSearch: 'online.search',
      JarvisIntentType.news: 'online.search',
      JarvisIntentType.weather: 'online.search',
      JarvisIntentType.battery: 'phone.status',
      JarvisIntentType.datetime: 'phone.status',
      JarvisIntentType.torch: 'phone.torch',
      JarvisIntentType.workflow: 'workflow.run',
      JarvisIntentType.routine: 'workflow.teach',
      JarvisIntentType.finance: 'plan.finance',
      JarvisIntentType.sports: 'online.search',
      JarvisIntentType.todo: 'plan.todo',
      JarvisIntentType.notes: 'plan.notes',
      JarvisIntentType.calendar: 'plan.calendar',
      JarvisIntentType.email: 'phone.email',
      JarvisIntentType.message: 'phone.messages',
      JarvisIntentType.vision: 'media.describe',
      JarvisIntentType.multistep: 'talk.multi',
      JarvisIntentType.smartHome: 'online.home',
      JarvisIntentType.commute: 'online.home',
      JarvisIntentType.macro: 'workflow.teach',
      JarvisIntentType.airGestures: 'phone.gestures',
      JarvisIntentType.chargingTelemetry: 'phone.gestures',
      JarvisIntentType.polyglotDiplomat: 'talk.translate',
      JarvisIntentType.codeBlack: 'phone.security',
      JarvisIntentType.floatingCopilot: 'phone.bubble',
      JarvisIntentType.airspaceRadar: 'online.radar',
      JarvisIntentType.multiTaskDump: 'plan.braindump',
      JarvisIntentType.opticalSolver: 'phone.solver',
      JarvisIntentType.networkAudit: 'phone.security',
    }, 'JarvisIntentType');

    expectCovered<ExplicitMediaRoute>(ExplicitMediaRoute.values, const {
      ExplicitMediaRoute.openPandora: 'phone.open_app',
      ExplicitMediaRoute.openYouTube: 'phone.open_app',
      ExplicitMediaRoute.pandoraStation: 'phone.media_in_app',
    }, 'ExplicitMediaRoute');

    expectCovered<AppPage>(AppPage.values, const {
      AppPage.tasks: 'plan.todo',
      AppPage.calendar: 'plan.calendar',
      AppPage.notes: 'plan.notes',
      AppPage.history: 'app.open_page',
      AppPage.newChat: 'app.open_page',
      AppPage.conversation: 'app.open_page',
      AppPage.settings: 'app.open_page',
      AppPage.jarvis: 'app.open_page',
      AppPage.starterFiles: 'memory.starter_files',
      AppPage.smartHome: 'online.home',
      AppPage.skills: 'workflow.teach',
      AppPage.permissions: 'phone.permission',
      AppPage.accounts: 'app.open_page',
      AppPage.models: 'models.selection',
      AppPage.wake: 'talk.voice',
      AppPage.voice: 'talk.voice',
      AppPage.readiness: 'voice.readiness',
      AppPage.memory: 'app.open_page',
      AppPage.workflows: 'workflow.list',
      AppPage.documents: 'doc.list',
      AppPage.pictures: 'media.viewer',
      AppPage.audio: 'media.list',
      AppPage.move: 'backup.move',
      AppPage.sensors: 'phone.sensor_record',
      AppPage.spiritLevel: 'sensor.spirit_level',
      AppPage.compass: 'sensor.compass_display',
      AppPage.sensorUses: 'phone.sensor_record',
      AppPage.lightCheck: 'phone.sensors',
      AppPage.metalSweep: 'phone.sensors',
      AppPage.altimeter: 'phone.sensors',
      AppPage.chargingPower: 'phone.sensors',
      AppPage.stepCounter: 'phone.sensors',
      AppPage.backup: 'backup.make',
    }, 'AppPage');

    expectCovered<HaleyDocumentAction>(HaleyDocumentAction.values, const {
      HaleyDocumentAction.camera: 'doc.capture',
      HaleyDocumentAction.pick: 'doc.open',
      HaleyDocumentAction.saved: 'doc.list',
    }, 'HaleyDocumentAction');

    expectCovered<CameraAsk>(CameraAsk.values, const {
      CameraAsk.open: 'camera.live_look',
      CameraAsk.describe: 'camera.live_look',
      CameraAsk.solve: 'phone.solver',
      CameraAsk.translate: 'camera.live_translate',
      CameraAsk.read: 'camera.live_look',
      CameraAsk.photo: 'camera.live_capture',
      CameraAsk.startVideo: 'camera.live_capture',
      CameraAsk.stopVideo: 'camera.live_capture',
      CameraAsk.light: 'camera.live_capture',
      CameraAsk.zoom: 'camera.live_capture',
      CameraAsk.turn: 'camera.live_look',
      CameraAsk.close: 'camera.live_look',
    }, 'CameraAsk');

    expectCovered<DictionaryAsk>(DictionaryAsk.values, const {
      DictionaryAsk.define: 'talk.dictionary',
      DictionaryAsk.synonyms: 'talk.dictionary',
      DictionaryAsk.opposites: 'talk.dictionary',
    }, 'DictionaryAsk');

    expectCovered<ModelVaultAsk>(ModelVaultAsk.values, const {
      ModelVaultAsk.open: 'online.models',
      ModelVaultAsk.find: 'online.models',
      ModelVaultAsk.status: 'models.status',
      ModelVaultAsk.languages: 'talk.translate',
    }, 'ModelVaultAsk');

    expectCovered<ReadAsk>(ReadAsk.values, const {
      ReadAsk.start: 'media.read_aloud',
      ReadAsk.pause: 'media.read_aloud',
      ReadAsk.resume: 'media.read_aloud',
      ReadAsk.stop: 'media.read_aloud',
      ReadAsk.back: 'media.read_aloud',
      ReadAsk.skip: 'media.read_aloud',
      ReadAsk.restart: 'media.read_aloud',
      ReadAsk.where: 'media.read_aloud',
    }, 'ReadAsk');

    expectCovered<AllCards>(AllCards.values, const {
      AllCards.close: 'media.all_cards',
      AllCards.dock: 'media.all_cards',
      AllCards.undock: 'media.all_cards',
      AllCards.organize: 'media.all_cards',
    }, 'AllCards');
  });
  test('newly indexed shortcuts reach the existing routes', () {
    expect(ExplicitMediaRoute.parse('open Pandora'), ExplicitMediaRoute.openPandora);
    expect(HaleySkillBook.match('open Pandora')?.id, 'phone.open_app');
    final voice = HaleyAppControl.match('open voice check');
    expect(voice, isA<OpenPage>().having((open) => open.page, 'page', AppPage.readiness));
    expect(HaleySkillBook.match('open voice check')?.id, 'voice.readiness');
  });
  test('hints: tool skills get a recipe, direct and unbuilt ones do not', () {
    expect(HaleySkillBook.hintFor('please set B7 to 125 in the spreadsheet'), contains('doc_set_cell'));
    expect(HaleySkillBook.hintFor('make a picture of a green rabbit'), contains('media_image_generate'));
    expect(HaleySkillBook.hintFor('remember that my keys are on the hook'), isNull);
    expect(HaleySkillBook.hintFor('create a blank workbook'), contains('sheet_create'));
    expect(HaleySkillBook.hintFor('launch YouTube'), isNull);
    expect(HaleySkillBook.hintFor('launch YouTube', screenControl: true), contains('open_app'));
    expect(HaleySkillBook.match('sync with my PC')?.id, 'pc.link');
    expect(HaleySkillBook.match('sync with my PC')?.status, SkillStatus.needsDeviceTest);
    expect(HaleySkillBook.notBuiltReply('sync with my PC'), isNull);
    expect(HaleySkillBook.match('download the link I copied')?.id, 'online.download');
    expect(HaleySkillBook.notBuiltReply('make a picture of a fox'), isNull);
  });
}
