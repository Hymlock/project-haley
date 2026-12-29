// Every screen can be read in the light look and in the dark one: each piece of text is drawn and
// its colour is held against what is really behind it (owner, Dec 11: light mode left text unreadable).
import 'dart:io';
import 'dart:math' as math;
import 'dart:ui' as ui;

import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:private_agent/screens/haley_app_pages.dart';
import 'package:private_agent/screens/haley_files_screen.dart';
import 'package:private_agent/screens/haley_shared_files_screen.dart';
import 'package:private_agent/screens/home/home_screen.dart';
import 'package:private_agent/screens/onboarding/onboarding_screen.dart';
import 'package:private_agent/screens/pipeline_studio/pipeline_studio_screen.dart';
import 'package:private_agent/screens/security/code_black_screen.dart';
import 'package:private_agent/screens/settings/haley_backup_screen.dart';
import 'package:private_agent/screens/settings/haley_knowledge_screen.dart';
import 'package:private_agent/screens/settings/haley_model_vault_screen.dart';
import 'package:private_agent/screens/settings/permission_setup_screen.dart';
import 'package:private_agent/services/haley_app_control.dart';
import 'package:private_agent/services/proactive_agent_service.dart';
import 'package:private_agent/services/settings_service.dart';
import 'package:private_agent/theme/app_theme.dart';
import 'package:private_agent/theme/haley_look.dart';
import 'package:private_agent/widgets/air_gestures_hud_widget.dart';
import 'package:private_agent/widgets/airspace_radar_dialog.dart';
import 'package:private_agent/widgets/network_audit_dialog.dart';
import 'package:private_agent/widgets/polyglot_diplomat_dialog.dart';
import 'package:shared_preferences/shared_preferences.dart';

var _n = 0;

double _light(Color c) {
  double f(double v) => v <= 0.04045 ? v / 12.92 : math.pow((v + 0.055) / 1.055, 2.4).toDouble();
  return 0.2126 * f(c.r) + 0.7152 * f(c.g) + 0.0722 * f(c.b);
}

double contrast(Color a, Color b) {
  final x = _light(a), y = _light(b);
  return (math.max(x, y) + 0.05) / (math.min(x, y) + 0.05);
}

/// What is wrong on the screen as drawn: the words, their colour, the colour behind them, the contrast.
Future<List<String>> unreadable(WidgetTester t) async {
  final edge = t.renderObject<RenderRepaintBoundary>(find.byKey(const ValueKey('shot')));
  late ui.Image image;
  late ByteData px;
  await t.runAsync(() async {
    image = await edge.toImage();
    px = (await image.toByteData(format: ui.ImageByteFormat.rawRgba))!;
    final keep = Platform.environment['HALEY_SHOTS']; // pictures of the pages, to look at
    if (keep != null) {
      File('$keep/${_n++}.png').writeAsBytesSync((await image.toByteData(format: ui.ImageByteFormat.png))!.buffer.asUint8List());
    }
  });
  final out = <String>{};
  void look(RenderObject o) {
    if (o is RenderParagraph && o.attached && o.hasSize) {
      final at = o.localToGlobal(Offset.zero) & o.size;
      final box = at.intersect(Offset.zero & edge.size);
      if (box.width > 2 && box.height > 2) {
        // The commonest colour just around and between the letters is what is behind them.
        final seen = <int, int>{};
        for (var y = math.max(0, box.top.floor() - 6); y < math.min(image.height, box.bottom.ceil() + 6); y++) {
          for (var x = math.max(0, box.left.floor() - 6); x < math.min(image.width, box.right.ceil() + 6); x++) {
            final inside = x >= box.left && x < box.right && y >= box.top && y < box.bottom;
            if (inside) continue;
            final i = (y * image.width + x) * 4;
            final c = (px.getUint8(i) >> 2) << 16 | (px.getUint8(i + 1) >> 2) << 8 | px.getUint8(i + 2) >> 2;
            seen[c] = (seen[c] ?? 0) + 1;
          }
        }
        if (seen.isNotEmpty) {
          final c = (seen.entries.toList()..sort((a, b) => b.value - a.value)).first.key;
          final back = Color.fromARGB(255, (c >> 16 & 63) * 255 ~/ 63, (c >> 8 & 63) * 255 ~/ 63, (c & 63) * 255 ~/ 63);
          void span(InlineSpan s, TextStyle? above) {
            final style = above?.merge(s.style) ?? s.style;
            if (s is! TextSpan) return;
            final words = s.text?.trim() ?? '';
            final ink = style?.foreground?.color ?? style?.color;
            // Flutter's own faintness for something switched off (38%) is meant.
            if (words.isNotEmpty && ink != null && ink.a > 0.02 && (ink.a - 0.38).abs() > 0.005) {
              final icon = words.runes.every((r) => r >= 0xE000);
              final got = contrast(Color.alphaBlend(ink, back), back);
              // Large letters, icons and things that are switched off may be fainter.
              if (got < (icon ? 1.9 : 3.0)) {
                String hex(Color c) => c.toARGB32().toRadixString(16);
                out.add('${got.toStringAsFixed(1)}  ${hex(ink)} on ${hex(back)}  ${icon ? 'icon ${words.runes.first.toRadixString(16)}' : words.substring(0, math.min(60, words.length)).replaceAll('\n', ' ')}');
              }
            }
            for (final c in s.children ?? const <InlineSpan>[]) {
              span(c, style);
            }
          }

          span(o.text, null);
        }
      }
    }
    o.visitChildrenForSemantics(look);
  }

  look(edge);
  image.dispose();
  return out.toList();
}

final _screens = <String, Widget Function()>{
  for (final p in AppPage.values)
    if (haleyAppPage(p) != null) p.name: () => haleyAppPage(p)!,
  'home': () => const HaleyDark(child: HomeScreen()),
  'onboarding': () => OnboardingScreen(onFinished: () {}),
  'studio': () => const PipelineStudioScreen(),
  'code black': () => const CodeBlackScreen(),
  'backup': () => const HaleyBackupScreen(),
  'knowledge': () => const HaleyKnowledgeScreen(),
  'vault': () => const HaleyModelVaultScreen(),
  'permission setup': () => const PermissionSetupScreen(),
  'files': () => const HaleyFilesScreen(),
  'shared files': () => const HaleySharedFilesScreen(),
  'air gestures': () => const AirGesturesHudWidget(),
  'radar': () => const AirspaceRadarDialog(),
  'network': () => const NetworkAuditDialog(),
  'translator': () => const PolyglotDiplomatDialog(),
};

void main() {
  for (final dark in [false, true]) {
    for (final MapEntry(key: name, value: make) in _screens.entries) {
      testWidgets('$name can be read in the ${dark ? 'dark' : 'light'} look', (t) async {
        SharedPreferences.setMockInitialValues({'onboarding_complete': true});
        final messenger = TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
        for (final name in ['haley/sensor_live', 'haley/sensor_resets', 'haley/spirit_level']) {
          final channel = EventChannel(name);
          messenger.setMockStreamHandler(channel, MockStreamHandler.inline(onListen: (_, _) {}));
          addTearDown(() => messenger.setMockStreamHandler(channel, null));
        }
        await SettingsService.instance.init();
        // Tall enough that a whole settings page is laid out and drawn at once.
        t.view.physicalSize = const Size(420, 7000);
        t.view.devicePixelRatio = 1;
        addTearDown(t.view.reset);
        final quiet = FlutterError.onError;
        FlutterError.onError = (d) {
          if (!d.exceptionAsString().contains('overflowed')) quiet?.call(d);
        };
        await t.pumpWidget(RepaintBoundary(
          key: const ValueKey('shot'),
          child: ColoredBox(
            color: dark ? AppTheme.slate950 : AppTheme.slate50,
            child: MaterialApp(
            debugShowCheckedModeBanner: false,
            theme: AppTheme.light(),
            darkTheme: AppTheme.dark(),
            themeMode: dark ? ThemeMode.dark : ThemeMode.light,
            home: make(),
          ),
          ),
        ));
        for (var i = 0; i < 6; i++) {
          await t.pump(const Duration(milliseconds: 300));
        }
        final bad = await unreadable(t);
        ProactiveAgentService.instance.stopProactiveMonitor();
        await t.pumpWidget(const SizedBox());
        await t.pump(const Duration(minutes: 3));
        FlutterError.onError = quiet;
        expect(bad, isEmpty, reason: bad.join('\n'));
      });
    }
  }
}
