// Every setting Haley has, by the name it wears on its own page, so one search reaches all of
// them wherever they live. test/haley_settings_index_test.dart reads the pages and fails when a
// switch is added without a line here.
import 'dart:async';

import 'package:flutter/material.dart';

import '../../services/haley_app_control.dart';
import '../../services/haley_move.dart';
import '../../theme/app_theme.dart';
import '../haley_app_pages.dart';
import '../pipeline_studio/pipeline_studio_screen.dart';
import 'haley_connected_accounts_screen.dart';
import 'haley_knowledge_screen.dart';
import 'haley_model_vault_screen.dart';
import 'jarvis_settings_screen.dart';
import 'permission_setup_screen.dart';

/// Where a setting lives. [screen] is null for the Settings page itself.
class HaleySettingPlace {
  const HaleySettingPlace(this.name, this.icon, [this.screen]);
  final String name;
  final IconData icon;
  final WidgetBuilder? screen;
}

class HaleySetting {
  const HaleySetting(this.title, this.words, this.place, {this.page = false});

  /// As it is written on its page: the page opens with it in view.
  final String title;

  /// Other words the owner may look for it by.
  final String words;
  final HaleySettingPlace place;

  /// The page itself, not one line on it.
  final bool page;

  Widget? open(BuildContext context) {
    final screen = place.screen?.call(context);
    return screen == null || page ? screen : HaleySettingInView(title: title, child: screen);
  }
}

Widget _page(AppPage page) => haleyAppPage(page)!;

abstract final class _At {
  static const here = HaleySettingPlace('Settings', Icons.settings_outlined);
  static final voice = HaleySettingPlace('Voice and models', Icons.record_voice_over_outlined, (_) => const JarvisSettingsScreen(open: 'voice'));
  static final personality = HaleySettingPlace('Personality', Icons.face_retouching_natural_outlined, (_) => const JarvisSettingsScreen(open: 'personality'));
  static final memory = HaleySettingPlace('Memory, privacy and backup', Icons.psychology_outlined, (_) => const JarvisSettingsScreen(open: 'memory'));
  static final proactive = HaleySettingPlace('Speaking up on her own', Icons.campaign_outlined, (_) => const JarvisSettingsScreen(open: 'proactive'));
  static final workflows = HaleySettingPlace('Workflows and taught skills', Icons.account_tree_outlined, (_) => const JarvisSettingsScreen(open: 'workflows'));
  static final studio = HaleySettingPlace('Pipeline Studio', Icons.account_tree_outlined, (_) => const PipelineStudioScreen());
  static final phone = HaleySettingPlace('Phone tools', Icons.phone_android_outlined, (_) => const JarvisSettingsScreen(open: 'phone'));
  static final wake = HaleySettingPlace('Wake phrase', Icons.hearing_outlined, (_) => _page(AppPage.wake));
  static final permissions = HaleySettingPlace('Permissions and switches', Icons.verified_user_outlined, (_) => _page(AppPage.permissions));
  static final setup = HaleySettingPlace('Guided setup', Icons.checklist_rounded, (_) => const PermissionSetupScreen());
  static final models = HaleySettingPlace('Model selection', Icons.memory_outlined, (_) => _page(AppPage.models));
  static final vault = HaleySettingPlace('Model Vault', Icons.inventory_2_outlined, (_) => const HaleyModelVaultScreen());
  static final accounts = HaleySettingPlace('Connected accounts', Icons.hub_outlined, (_) => _page(AppPage.accounts));
  static final home = HaleySettingPlace('Connected accounts', Icons.home_outlined, (_) => const HaleyConnectedAccountsScreen(at: 'service:home'));
  static final telegram = HaleySettingPlace('Connected accounts', Icons.send_outlined, (_) => const HaleyConnectedAccountsScreen(at: 'service:telegram'));
  static final voices = HaleySettingPlace('Connected accounts', Icons.record_voice_over_outlined, (_) => const HaleyConnectedAccountsScreen(at: 'extra:voice'));
  static final sensors = HaleySettingPlace('Sensors', Icons.sensors_outlined, (_) => _page(AppPage.sensors));
  static final readiness = HaleySettingPlace('Voice check', Icons.fact_check_outlined, (_) => _page(AppPage.readiness));
  static final knows = HaleySettingPlace('Memory', Icons.psychology_outlined, (_) => _page(AppPage.memory));
  static final backup = HaleySettingPlace('Backup and restore', Icons.backup_outlined, (_) => _page(AppPage.backup));
  static final move = HaleySettingPlace('Bring my Haley over', Icons.move_up_rounded, (_) => _page(AppPage.move));
  static final search = HaleySettingPlace('Knowledge search', Icons.manage_search, (_) => const HaleyKnowledgeScreen());
}

final haleySettings = <HaleySetting>[
  const HaleySetting('Sync with my PC', 'pair computer chosen networks Wi-Fi mobile data roaming charging revoke', _At.here),
  // Pages.
  HaleySetting('Voice and models', 'haley offline voice speak sound speech tts local', _At.voice, page: true),
  HaleySetting('Wake phrase', 'hey haley word listening background microphone', _At.wake, page: true),
  HaleySetting('Voice check', 'readiness microphone hearing test working', _At.readiness, page: true),
  HaleySetting('Speed of the offline model', 'tokens per second processor cores threads graphics chip memory temperature offline context engine', _At.models),
  HaleySetting('Thinking on the processor only', 'graphics chip cpu gpu offline model', _At.models),
  HaleySetting('Model selection', 'ai brain provider primary secondary fallback online offline', _At.models, page: true),
  HaleySetting('Model Vault', 'download brain files offline storage', _At.vault, page: true),
  HaleySetting('Personality', 'names style archetype tone character', _At.personality, page: true),
  HaleySetting('Memory, privacy and backup', 'remember forget', _At.memory, page: true),
  HaleySetting('What she remembers', 'memory facts correct forget preferences', _At.knows, page: true),
  HaleySetting('Knowledge search', 'find notes conversations scans index', _At.search, page: true),
  HaleySetting('Backup and restore', 'save copy passphrase export import', _At.backup, page: true),
  if (HaleyMove.ready) HaleySetting('Bring my Haley over', 'transfer move new phone another copy', _At.move, page: true),
  HaleySetting('Speaking up on her own', 'proactive nudges reminders announcements', _At.proactive, page: true),
  HaleySetting('Workflows and taught skills', 'routines protocols macros automation', _At.workflows, page: true),
  HaleySetting('Phone tools', 'files bubble anti-theft extras', _At.phone, page: true),
  HaleySetting('Connected accounts', 'sign in email google microsoft gmail outlook calendar slack discord messenger api key', _At.accounts, page: true),
  HaleySetting('Permissions and switches', 'access allow android grant', _At.permissions, page: true),
  HaleySetting('Guided setup', 'permissions walkthrough steps pairing wireless debugging', _At.setup, page: true),
  HaleySetting('Sensors', 'readings charts patterns alerts steps motion', _At.sensors, page: true),

  // On this page.
  const HaleySetting('Send system prompt', 'online model instructions', _At.here),
  const HaleySetting('Creativity', 'temperature random answers', _At.here),
  const HaleySetting('Reply limit (tokens)', 'length long short answers maximum', _At.here),
  const HaleySetting('Translate', 'language translation tools', _At.here),
  const HaleySetting('Saved workflows', 'run routine tools', _At.here),
  const HaleySetting('Most steps in one task', 'agent limit automation', _At.here),
  const HaleySetting('Longest pause between steps', 'agent delay speed slow fast', _At.here),
  const HaleySetting('Replay taught skills', 'agent macro step by step', _At.here),
  const HaleySetting('Speak task progress', 'agent voice feedback announce', _At.here),
  const HaleySetting('Look', 'theme appearance colour color classic match phone wallpaper', _At.here),
  const HaleySetting('Learn from my home screen', 'theme colours wallpaper look', _At.here),
  const HaleySetting('Light or dark', 'theme mode night system appearance', _At.here),
  const HaleySetting('Open-source licences', 'about version gpl license', _At.here),
  const HaleySetting('Privacy', 'about policy data online', _At.here),
  const HaleySetting('Erase everything', 'delete reset wipe data factory', _At.here),

  // Voice, hearing and wake.
  HaleySetting('Haley offline voice', 'speaker sound pick voice', _At.voice),
  HaleySetting('Online voices', 'elevenlabs cloud speech', _At.voices, page: true),
  HaleySetting('Listen while locked', 'screen off lock background hearing', _At.wake),
  HaleySetting('Edge glow while Haley listens or works', 'light border animation', _At.wake),
  HaleySetting('Keep listening after a reply', 'automatic listening follow up seconds set time', _At.wake),
  HaleySetting('Wake is paused', 'resume listening', _At.wake, page: true),
  HaleySetting('Really close apps when I say "close"', 'force stop quit', _At.wake),
  HaleySetting('Let me interrupt Haley by talking', 'barge in stop speaking', _At.wake),
  HaleySetting('Clean my voice in software', 'noise microphone hearing', _At.wake),
  HaleySetting('Remove what the phone is playing', 'echo music noise hearing', _At.wake),
  HaleySetting('Use my tools without opening Haley', 'headless background card', _At.wake),
  HaleySetting('Learn my wake word from use', 'training improve hearing recordings clips kept', _At.wake),
  HaleySetting('Delete recorded clips', 'wake recordings voice clips space used storage clear training statistics', _At.wake),

  // Personality.
  HaleySetting('Personality style', 'friend executive style character', _At.personality),
  HaleySetting('Formality', 'casual formal tone', _At.personality),
  HaleySetting('Humor', 'jokes funny', _At.personality),
  HaleySetting('Personality notes', 'soul file edit', _At.personality),
  HaleySetting('Learn from what you tell her', 'growth evolve', _At.personality),
  HaleySetting('Learn from everyday conversation', 'growth evolve', _At.personality),
  HaleySetting('Notice how I feel', 'emotion mood', _At.personality),
  HaleySetting('Short answers', 'brief summary full length long verbose details', _At.personality),
  HaleySetting('Say things in varied ways', 'wording repeat different', _At.personality),
  HaleySetting('Self-evolve: suggest new lines', 'growth undo version history', _At.personality),
  HaleySetting('Reset personality to default', 'restore original', _At.personality),

  // Memory and privacy.
  HaleySetting('Privacy mode', 'local first offline no ai service', _At.memory),
  HaleySetting('Ask before sensitive actions', 'ask before sending calling confirm risky', _At.memory),
  HaleySetting('Clear everything she remembers', 'delete forget history erase', _At.memory),
  HaleySetting('Learn my choices', 'always allow preferences yes automatic', _At.knows),

  // Speaking up.
  HaleySetting('Commute and traffic warnings', 'drive work travel time', _At.proactive),
  HaleySetting('Speak up on her own', 'proactive announcements', _At.proactive),
  HaleySetting('Answer her by voice', 'hands free yes no confirmation', _At.proactive),
  HaleySetting('Night mode question', 'sleep evening bedtime proactive', _At.proactive),
  HaleySetting('Study and focus question', 'proactive exam', _At.proactive),
  HaleySetting('Meeting and calendar reminders', 'proactive upcoming events', _At.proactive),
  HaleySetting('Remaining tasks review', 'proactive to-do evening', _At.proactive),
  HaleySetting('Morning briefing', 'proactive news weather day', _At.proactive),
  HaleySetting('Low battery warning', 'proactive charge', _At.proactive),
  HaleySetting('Charging announcement', 'proactive charger power connected', _At.proactive),
  HaleySetting('Daily greeting', 'proactive hello open welcome', _At.proactive),

  // Workflows and phone tools.
  HaleySetting('Pipeline Studio', 'build workflows steps triggers', _At.studio, page: true),
  HaleySetting('Model steps per run', 'studio limit workflow', _At.studio, page: true),
  HaleySetting('Most node runs per workflow', 'studio limit loop', _At.studio, page: true),
  HaleySetting('Teach a new skill', 'macro record show', _At.workflows),
  HaleySetting('Floating Haley bubble', 'overlay other apps symbol', _At.phone),
  HaleySetting('Anti-theft watch', 'sentry alarm breach guard', _At.phone),
  HaleySetting('Writing tools in other apps', 'rewrite proofread selected text', _At.phone),
  HaleySetting('Live interpreter', 'translate two people languages', _At.phone),
  HaleySetting('Code Black: lockdown screen', 'lock down hide panic fake crash', _At.phone),
  HaleySetting('Phone details', 'battery storage top apps screen time readings', _At.phone),

  // Switches for what she may do.
  HaleySetting('Online features', 'internet web offline connection', _At.permissions),
  HaleySetting('Place calls directly', 'phone dial', _At.permissions),
  HaleySetting('Notification digest', 'summary missed inbox', _At.permissions),
  HaleySetting('2FA auto-type', 'codes otp verification sms', _At.permissions),
  HaleySetting('Type codes automatically', '2fa otp verification', _At.permissions, page: true),
  HaleySetting('Photo search', 'pictures find gallery', _At.permissions),
  HaleySetting('Recording notes', 'transcribe summarize audio memo', _At.permissions),
  HaleySetting('Share our conversation with the online model', 'earlier turns online model context follow-up', _At.permissions),
  HaleySetting('Ringtone and alarm sounds', 'notification sound set', _At.permissions),
  HaleySetting('Devices on my home network', 'nearby wifi tv speaker printer', _At.permissions),
  HaleySetting('Buy by saying it twice', 'purchase pay check me owner', _At.permissions),
  HaleySetting('Know my voice', 'voice id speaker recognise owner who is talking', _At.permissions),
  HaleySetting("Check it's me", 'purchase pay pin fingerprint owner', _At.permissions),
  HaleySetting('Tap Allow for me', 'permission question owner', _At.permissions),
  HaleySetting('Sensor record', 'recording history every 15 minutes', _At.permissions),
  HaleySetting('Shake or flip to stop a timer', 'gesture alarm turn over', _At.permissions),
  HaleySetting('Shell route', 'faster control wireless debugging pairing adb', _At.permissions),
  HaleySetting('Keep the shell without Wi-Fi', 'wireless debugging usb offline', _At.permissions, page: true),
  HaleySetting('Direct setting routes', 'faster switches shell', _At.permissions, page: true),
  HaleySetting('Learn faster routes for new settings', 'shell automatic', _At.permissions, page: true),

  // Android permissions.
  HaleySetting('Selected Phone Folder', 'files storage access', _At.permissions),
  HaleySetting('All Files Access', 'storage manage', _At.permissions),
  HaleySetting('Phone calls', 'permission dial answer', _At.permissions),
  HaleySetting('Music and videos', 'permission audio media', _At.permissions),
  HaleySetting('Calendar', 'permission events schedule', _At.permissions),
  HaleySetting('Photos', 'permission pictures gallery', _At.permissions),
  HaleySetting('Camera', 'permission pictures', _At.permissions),
  HaleySetting('Precise Location', 'permission gps nearest', _At.permissions),
  HaleySetting('Default Assistant', 'android power button google assistant', _At.permissions),
  HaleySetting('Usage Access', 'permission screen time front app', _At.permissions),
  HaleySetting('Change System Settings', 'permission brightness modify', _At.permissions),
  HaleySetting('Secure Settings (one tap)', 'permission shell', _At.permissions),
  HaleySetting('Do Not Disturb Access', 'permission silence quiet dnd', _At.permissions),
  HaleySetting('Sideload Lock Lifted', 'restricted settings permission', _At.permissions),
  HaleySetting('Microphone & Voice Input', 'permission hearing', _At.permissions),
  HaleySetting('SMS Inbox & Messaging', 'permission texts messages', _At.permissions),
  HaleySetting('Contacts Access', 'permission people names', _At.permissions),
  HaleySetting('Email & Notification Access', 'permission inbox read', _At.permissions),
  HaleySetting('Accessibility Service', 'permission screen control tap', _At.permissions),
  HaleySetting('Display Over Other Apps', 'permission overlay bubble card', _At.permissions),
  HaleySetting('System Notifications', 'permission show', _At.permissions),
  HaleySetting('Unrestricted Background Battery', 'permission optimization run', _At.permissions),
  HaleySetting('Open Android settings for Haley', 'app info force stop', _At.permissions),

  // Accounts and models.
  HaleySetting('Home Assistant', 'smart home lights climate scenes', _At.home, page: true),
  HaleySetting('Telegram', 'remote bot message', _At.telegram, page: true),
  HaleySetting('Let online models work on my Google content', 'gmail drive privacy allow', _At.accounts, page: true),
  HaleySetting('Default services', 'which account email calendar music maps', _At.accounts),
  HaleySetting('Connect another service', 'mcp connector add', _At.accounts),
  HaleySetting('Online AI providers', 'openai gemini xai grok deepseek openrouter nvidia ollama api key', _At.accounts),
  HaleySetting('Pick every job again', 'model picker automatic rerun', _At.models),
  HaleySetting('Wi-Fi only', 'download data mobile models', _At.vault, page: true),
  HaleySetting('Compare hearing models', 'speech recognition test', _At.models, page: true),
];

/// Only a unique exact title can go straight to its control. An alias, an
/// ambiguous title, or a typo stays in the ordinary search view.
HaleySetting? exactHaleySetting(String query) {
  String key(String s) => s.toLowerCase().replaceAll(RegExp(r'[^a-z0-9]+'), ' ').trim();
  final wanted = key(query);
  if (wanted.isEmpty) return null;
  final matches = haleySettings.where((s) => key(s.title) == wanted).take(2).toList();
  return matches.length == 1 ? matches.single : null;
}

/// The settings that fit every word of [query], the closest name first.
List<HaleySetting> findHaleySettings(String query) {
  final words = query.toLowerCase().split(RegExp(r'[^a-z0-9]+')).where((w) => w.isNotEmpty).toList();
  if (words.isEmpty) return const [];
  int score(HaleySetting s) {
    final title = s.title.toLowerCase(), other = '${s.words} ${s.place.name}'.toLowerCase();
    var sum = s.page ? 1 : 0;
    for (final w in words) {
      final start = RegExp('\\b${RegExp.escape(w)}');
      if (title.startsWith(w)) {
        sum += 8;
      } else if (start.hasMatch(title)) {
        sum += 6;
      } else if (start.hasMatch(other)) {
        sum += 2;
      } else if (w.length > 2 && title.contains(w)) {
        sum += 1;
      } else {
        return 0;
      }
    }
    return sum;
  }

  final found = [for (final (i, s) in haleySettings.indexed) (s, score(s), i)].where((f) => f.$2 > 0).toList()
    ..sort((a, b) => a.$2 != b.$2 ? b.$2 - a.$2 : a.$3 - b.$3);
  return [for (final f in found) f.$1];
}

/// Brings the line called [title] into view under [root], going down the page as it is built.
/// Leaves off as soon as [mayGoOn] says no.
Future<bool> bringSettingIntoView(BuildContext root, String title, {bool Function()? mayGoOn}) async {
  final want = title.toLowerCase();
  bool on() => root.mounted && (mayGoOn?.call() ?? true);

  Element? line() {
    Element? found;
    void look(Element e) {
      if (found != null) return;
      final w = e.widget;
      if (w is AppBar) return;
      if (w is Text && (w.data ?? w.textSpan?.toPlainText() ?? '').toLowerCase().startsWith(want)) {
        found = e;
        return;
      }
      e.visitChildElements(look);
    }

    root.visitChildElements(look);
    return found;
  }

  ScrollableState? page() {
    ScrollableState? found;
    void look(Element e) {
      if (found != null) return;
      if (e is StatefulElement && e.state is ScrollableState) {
        final s = e.state as ScrollableState;
        if (axisDirectionToAxis(s.axisDirection) == Axis.vertical && s.widget.physics is! NeverScrollableScrollPhysics) {
          found = s;
          return;
        }
      }
      e.visitChildElements(look);
    }

    root.visitChildElements(look);
    return found;
  }

  // Twice: a page that reads its state first has nothing on it the first time.
  for (var go = 0; go < 2; go++) {
    for (var step = 0; step < 60 && on(); step++) {
      final there = line();
      if (there != null) {
        await Scrollable.ensureVisible(there, alignment: 0.15, duration: HaleyDesign.motion(there), curve: Curves.easeOutCubic);
        return true;
      }
      final at = page()?.position;
      if (at == null || !at.hasContentDimensions || at.pixels >= at.maxScrollExtent) break;
      at.jumpTo((at.pixels + at.viewportDimension * 0.8).clamp(0, at.maxScrollExtent));
      await WidgetsBinding.instance.endOfFrame;
    }
    if (!on()) return false;
    final at = page()?.position;
    if (at != null && at.hasContentDimensions) at.jumpTo(0);
    if (go == 0) await Future<void>.delayed(const Duration(milliseconds: 400));
  }
  return false;
}

/// A page opened for one of its lines. The first touch ends the looking.
class HaleySettingInView extends StatefulWidget {
  const HaleySettingInView({super.key, required this.title, required this.child});
  final String title;
  final Widget child;

  @override
  State<HaleySettingInView> createState() => _HaleySettingInViewState();
}

class _HaleySettingInViewState extends State<HaleySettingInView> {
  bool _touched = false;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted) unawaited(bringSettingIntoView(context, widget.title, mayGoOn: () => !_touched));
    });
  }

  @override
  Widget build(BuildContext context) => Listener(
        onPointerDown: (_) => _touched = true,
        child: widget.child,
      );
}
