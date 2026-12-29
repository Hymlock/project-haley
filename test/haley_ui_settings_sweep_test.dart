// The settings pages and their cards on a small phone with the largest letters: 360 by 640, text at
// 200%, in the dark look and the light one. Each page is walked from top to bottom and held to
// Flutter's own rules for touch size, spoken names and contrast; nothing may overflow or throw.
import 'dart:io';
import 'dart:math' as math;

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:private_agent/screens/haley_app_pages.dart';
import 'package:private_agent/screens/haley_nearby_screen.dart';
import 'package:private_agent/screens/haley_sensors_screen.dart';
import 'package:private_agent/screens/settings/haley_knowledge_screen.dart';
import 'package:private_agent/screens/settings/haley_memory_hub_sheet.dart';
import 'package:private_agent/screens/settings/haley_model_choices_screen.dart';
import 'package:private_agent/screens/settings/haley_model_vault_screen.dart';
import 'package:private_agent/screens/settings/haley_workflow_draft_screen.dart';
import 'package:private_agent/screens/settings/jarvis_settings_screen.dart';
import 'package:private_agent/screens/settings/permission_setup_screen.dart';
import 'package:private_agent/services/haley_app_control.dart';
import 'package:private_agent/services/haley_nearby.dart';
import 'package:private_agent/services/haley_nearby_voice.dart';
import 'package:private_agent/services/haley_sensor_catalog.dart';
import 'package:private_agent/services/haley_sensor_desk.dart';
import 'package:private_agent/services/haley_sensor_insight.dart';
import 'package:private_agent/services/haley_sensor_live.dart';
import 'package:private_agent/services/haley_sensor_query.dart';
import 'package:private_agent/services/proactive_agent_service.dart';
import 'package:private_agent/services/settings_service.dart';
import 'package:private_agent/services/wake_image_tool.dart';
import 'package:private_agent/theme/app_theme.dart';
import 'package:private_agent/widgets/haley_about_card.dart';
import 'package:private_agent/widgets/haley_follow_up_section.dart';
import 'package:private_agent/widgets/haley_setting_routes_panel.dart';
import 'package:private_agent/widgets/haley_shell_status.dart';
import 'package:private_agent/widgets/haley_skills_card.dart';
import 'package:private_agent/widgets/haley_tools_card.dart';
import 'package:private_agent/widgets/haley_wake_image_panel.dart';
import 'package:shared_preferences/shared_preferences.dart';

const _follow = MethodChannel('test/follow');
const _models = MethodChannel('haley/models');

class _NoDraft implements HaleyWorkflowDraftStore {
  String? value = HaleyWorkflowDraft([HaleyDraftStep.reviewImage]).encode();
  @override
  Future<String?> load() async => value;
  @override
  Future<void> save(String snapshot) async => value = snapshot;
}

SensorDesk _desk() => SensorDesk(
    fetch: (keys, from, to, width) async => {
          for (final k in keys)
            k: [for (var t = from; t.isBefore(to); t = t.add(width)) SensorBin(t, n: 1, mean: 100.0 + t.hour, min: 99, max: 130, inc: 5)],
        },
    mine: (h, at) async => const SensorFindings([
          SensorInsight(InsightKind.together, 'a', 'Light goes with battery temperature.', ['light_lux', 'battery_c'], 0.9, SensorQuery(['light_lux', 'battery_c'], times: SensorTimes.week)),
        ], days: 9, tested: 12));

/// Devices that were found, with no network and no radio behind them.
HaleyNearbyVoice _nearby() => HaleyNearbyVoice(
    mayListen: () async => true,
    nearby: HaleyNearby(
      native: (m, [a]) async => switch (m) {
        'attached' => const [
            {'kind': 'bluetooth', 'id': 'h1', 'name': 'Galaxy Buds', 'class': 0x0404, 'connected': true},
            {'kind': 'usb', 'drive': true, 'id': '12AB-34CD', 'name': 'SanDisk USB drive', 'path': '12AB-34CD'},
          ],
        'services' => const <Object?>[],
        _ => null,
      },
      localAddress: () async => InternetAddress('192.168.1.5'),
      network: (me, _) async => [
        HaleyNearby.mdnsSighting(const {'type': '_googlecast._tcp.', 'name': 'Chromecast-abc', 'host': '192.168.1.20', 'port': 8009, 'txt': {'id': 'abc', 'fn': 'Living Room TV', 'md': 'Chromecast', 'ca': '4101'}})!,
        HaleyNearby.mdnsSighting(const {'type': '_ipp._tcp', 'name': 'HP ENVY 6000', 'host': '192.168.1.30', 'port': 631, 'txt': {'UUID': 'P1', 'ty': 'HP ENVY 6000 series'}})!,
      ],
      answers: (h, p) async => true,
      shell: (_) async => null,
    ));

Widget _part(Widget child) => Scaffold(body: SafeArea(child: SingleChildScrollView(padding: const EdgeInsets.all(HaleyDesign.gutter), child: child)));

final _screens = <String, Widget Function()>{
  for (final p in AppPage.values)
    if (p != AppPage.history && haleyAppPage(p) != null) p.name: () => haleyAppPage(p)!,
  for (final g in ['personality', 'memory', 'proactive', 'phone']) 'haley settings, $g': () => JarvisSettingsScreen(open: g),
  'models, with some to choose': () {
    Map<String, Object?> m(String job, String id, String name, String slot, {bool online = false}) => {
          'job': job, 'id': id, 'name': name, 'note': '', 'present': true, 'wired': true, 'bytes': 0,
          'folder': '', 'slot': slot, 'inUse': slot == 'primary', 'online': online,
        };
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger.setMockMethodCallHandler(_models, (c) async => c.method != 'list' ? null : [
          {'job': '', 'root': '', 'compare': false},
          m('chat', 'gemma', 'Gemma 4 E4B', 'secondary'),
          m('chat', 'online', 'Online model', 'primary', online: true),
          m('route', 'nemotron', 'Nemotron 3.5 Bolt E4B', 'secondary'),
          m('route', 'online', 'Online model', 'primary', online: true),
        ]);
    return const HaleyModelChoicesScreen();
  },
  'knowledge': () => const HaleyKnowledgeScreen(),
  'vault': () => const HaleyModelVaultScreen(),
  'permission setup': () => const PermissionSetupScreen(),
  'memory hub': () => const Scaffold(body: HaleyMemoryHubSheet()),
  'workflow draft': () => HaleyWorkflowDraftScreen(store: _NoDraft()),
  'nearby': () => HaleyNearbyScreen(voice: _nearby()),
  'sensors with readings': () => HaleySensorsScreen(desk: _desk()),
  'one sensor': () => SensorPage(SensorCatalog.of('light_lux')!, desk: _desk()),
  'sensor uses': () => SensorUsesScreen(desk: _desk()),
  'sensor chart': () => SensorChartScreen(desk: _desk(), query: const SensorQuery(['light_lux', 'battery_c'], times: SensorTimes.week)),
  'sensor table': () => SensorChartScreen(desk: _desk(), query: const SensorQuery(['light_lux'], times: SensorTimes.week, form: SensorForm.table)),
  'about card': () => _part(const HaleyAboutCard()),
  'skills card': () => _part(const HaleySkillsCard()),
  'tools card': () => _part(const HaleyToolsCard()),
  'shell status': () => _part(const HaleyShellStatus()),
  'setting routes': () => _part(const Column(children: [HaleyDirectRoutesSwitch(), HaleyLearnRoutesSwitch(), HaleySettingRoutesList()])),
  'follow-up': () => _part(const HaleyFollowUpSection(channel: _follow)),
  'wake image panel': () => Scaffold(
      body: Stack(fit: StackFit.expand, children: [
        HaleyWakeImagePanel(tool: WakeImageTool()..presentation.value = const WakeImagePresentation(labels: ['A red kite', 'A harbour at dusk'])),
      ])),
};

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  final bus = TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;

  setUp(() {
    SharedPreferences.setMockInitialValues({'onboarding_complete': true, HaleyNearby.switchKey: true});
    for (final name in ['haley/sensor_live', 'haley/sensor_resets', 'haley/spirit_level']) {
      final channel = EventChannel(name);
      bus.setMockStreamHandler(channel, MockStreamHandler.inline(onListen: (_, _) {}));
      addTearDown(() => bus.setMockStreamHandler(channel, null));
    }
    bus.setMockMethodCallHandler(const MethodChannel('haley/secrets'), (c) async => c.method == 'get' ? null : true);
    bus.setMockMethodCallHandler(_models, null);
    bus.setMockMethodCallHandler(_follow, (c) async => <String, Object>{
          'mode': 'AUTOMATIC', 'seconds': 8, 'unlocked': true, 'quiet': true, 'working': true, 'plainLearned': 5.0, 'workingLearned': 8.0,
        });
    SensorLive.instance = SensorLive(
        open: (args) => Stream.fromIterable([
              {'k': 'light_lux', 'v': [321.0], 'a': 3},
              {'k': 'speed_ms', 'none': 'Needs the precise Location permission.'},
            ]));
  });

  for (final dark in [true, false]) {
    for (final MapEntry(key: name, value: make) in _screens.entries) {
      testWidgets('$name: small phone, largest text, ${dark ? 'dark' : 'light'}', (t) async {
        await SettingsService.instance.init();
        t.view.physicalSize = const Size(360, 640);
        t.view.devicePixelRatio = 1;
        addTearDown(t.view.reset);
        final spoken = t.ensureSemantics();
        final wrong = <String>{};
        final before = FlutterError.onError;
        FlutterError.onError = (d) {
          // With the place in the code that drew it, when Flutter knows it.
          wrong.add('threw: ${d.exceptionAsString().split('\n').take(3).join(' ')} '
              '${RegExp(r'lib/[\w/]+\.dart:\d+').firstMatch('$d'.replaceAll(RegExp(r'\n\s*'), ''))?.group(0) ?? ''}');
        };

        await t.pumpWidget(MaterialApp(
          debugShowCheckedModeBanner: false,
          theme: dark ? AppTheme.dark() : AppTheme.light(),
          builder: (c, app) => MediaQuery(data: MediaQuery.of(c).copyWith(disableAnimations: true, textScaler: const TextScaler.linear(2)), child: app!),
          home: make(),
        ));
        for (var i = 0; i < 6; i++) {
          await t.pump(const Duration(milliseconds: 300));
        }

        // The page's own list, walked a screen at a time so every row is drawn and held to the rules.
        ScrollPosition? list() {
          ScrollPosition? best;
          for (final s in t.stateList<ScrollableState>(find.byType(Scrollable))) {
            final p = s.position;
            if (p.axis == Axis.vertical && p.hasContentDimensions && p.maxScrollExtent > (best?.maxScrollExtent ?? 0)) best = p;
          }
          return best;
        }

        for (var step = 0; step < 80; step++) {
          for (final (rule, what) in [
            (androidTapTargetGuideline, 'touch size'),
            (labeledTapTargetGuideline, 'spoken name'),
            (textContrastGuideline, 'contrast'),
          ]) {
            var found = await rule.evaluate(t);
            final here = list();
            if (!found.passed && what == 'touch size' && here != null && here.maxScrollExtent > 0) {
              // A switch cut off by the edge of the list is not a small target. Forgive it only when
              // every named target in the report is whole and big enough with the list moved a
              // little; anything else still counts.
              final names = [for (final m in RegExp(r'label: "([^"]+)"').allMatches(found.reason ?? '')) m.group(1)!];
              final at = here.pixels;
              final screen = Offset.zero & (t.view.physicalSize / t.view.devicePixelRatio);
              for (final by in [-160.0, 160.0]) {
                if (names.isEmpty) break;
                here.jumpTo((at + by).clamp(0.0, here.maxScrollExtent));
                await t.pump();
                await t.pump(const Duration(milliseconds: 300));
                // The control itself (a switch, button or box under that name), never its title text.
                bool whole(String name) => find
                    .descendant(
                        of: find.bySemanticsLabel(name),
                        matching: find.byWidgetPredicate((w) => w is Switch || w is Checkbox || w is Radio || w is ButtonStyleButton || w is IconButton),
                        matchRoot: true)
                    .evaluate()
                    .any((e) {
                      final r = t.getRect(find.byWidget(e.widget));
                      return r.width >= 48 && r.height >= 48 && screen.contains(r.topLeft) && screen.contains(r.bottomRight - const Offset(1, 1));
                    });
                if (names.every(whole)) {
                  found = const Evaluation.pass();
                  break;
                }
              }
              here.jumpTo(at);
              await t.pump();
            }
            if (!found.passed) wrong.add('$what: ${found.reason}');
          }
          final p = list();
          if (p == null || p.pixels >= p.maxScrollExtent - 1) break;
          p.jumpTo(math.min(p.pixels + 520, p.maxScrollExtent));
          await t.pump();
          await t.pump(const Duration(milliseconds: 300));
        }

        ProactiveAgentService.instance.stopProactiveMonitor();
        await t.pumpWidget(const SizedBox());
        await t.pump(const Duration(minutes: 3));
        FlutterError.onError = before;
        spoken.dispose();
        expect(wrong, isEmpty, reason: wrong.join('\n'));
      });
    }
  }
}
