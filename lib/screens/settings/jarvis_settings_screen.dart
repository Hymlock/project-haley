import '../../theme/app_theme.dart';
import 'haley_connected_accounts_screen.dart';
import 'haley_writing_tools_tile.dart';
import '../haley_sensors_screen.dart';
import '../../theme/haley_look.dart';
import '../../services/haley_phrasing.dart';
import 'dart:async';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_markdown_plus/flutter_markdown_plus.dart';

import '../../services/app_usage_service.dart';
import '../../services/edge_tts_service.dart';
import '../../services/commute_traffic_service.dart';
import '../../services/conversational_memory_service.dart';
import '../../services/hermes_evolution_service.dart';
import '../../services/haley_skill_phone.dart';
import '../../services/macro_recorder_service.dart';
import '../../widgets/haley_rows.dart';
import '../../widgets/haley_symbol.dart';
import '../../widgets/haley_skills_card.dart';
import '../../services/personality_service.dart';
import '../../services/proactive_agent_service.dart';
import '../../services/sentry_service.dart';
import '../../services/code_black_service.dart';
import '../../services/haley_bubble.dart';
import '../../services/haley_memory.dart';
import '../../services/haley_personality_growth.dart';
import '../../services/settings_service.dart';
import '../../services/system_diagnostics_service.dart';
import '../../services/voice_service.dart';
import '../../services/haley_card_modes.dart';
import '../../services/workflow_service.dart';
import '../../widgets/polyglot_diplomat_dialog.dart';
import '../security/code_black_screen.dart';
import 'permissions_screen.dart';
import 'haley_backup_screen.dart';
import '../../services/haley_move.dart';
import 'haley_move_screen.dart';
import 'haley_knowledge_screen.dart';
import 'haley_memory_hub_sheet.dart';
import 'haley_model_choices_screen.dart';
import 'haley_model_vault_screen.dart';
import 'haley_starter_files_tile.dart';
import 'haley_wake_settings_screen.dart';
import 'jarvis_owner_memory_panel.dart';
import 'jarvis_text_pipelines_panel.dart';

/// Dedicated configuration suite for all J.A.R.V.I.S. autonomous capabilities:
/// - Voice and Wake Phrase
/// - Personality & Emotional Intelligence
/// - Self-Evolving Workflows (Hermes Engine)
/// - Conversational Memory & Data Governance
/// - Hermes Self-Evolving tri-partite context (SOUL.md, USER.md, AGENT.md)
class JarvisSettingsScreen extends StatefulWidget {
  const JarvisSettingsScreen({super.key, this.open});

  /// The one group to show open (the taught skills list when it is opened for them).
  final String? open;

  @override
  State<JarvisSettingsScreen> createState() => _JarvisSettingsScreenState();
}

class _JarvisSettingsScreenState extends State<JarvisSettingsScreen> {
  final _settings = SettingsService.instance;
  final _hermes = HermesEvolutionService.instance;
  final _growth = HaleyPersonalityGrowth.instance;

  @override
  void initState() {
    super.initState();
    unawaited(HaleyBubble.instance.look());
    _hermes.init().then((_) {
      if (mounted) setState(() {});
    });
    _hermes.addListener(_onHermesChanged);
    _growth.addListener(_onHermesChanged);
    unawaited(_growth.reload());
    SentryService.instance.addListener(_onHermesChanged);
  }

  @override
  void dispose() {
    _hermes.removeListener(_onHermesChanged);
    _growth.removeListener(_onHermesChanged);
    SentryService.instance.removeListener(_onHermesChanged);
    super.dispose();
  }

  void _onHermesChanged() {
    if (mounted) setState(() {});
  }

  @override
  Widget build(BuildContext context) {

    return Scaffold(
      appBar: AppBar(
        title: Row(
          children: [
            Container(
              padding: const EdgeInsets.all(6),
              decoration: BoxDecoration(
                color: haleyAccent.withValues(alpha: 0.15),
                shape: BoxShape.circle,
                border: Border.all(
                  color: haleyAccent.withValues(alpha: 0.6),
                  width: 1.2,
                ),
              ),
              child: Icon(
                Icons.shield_outlined,
                size: 16,
                color: haleyAccent.ink(context),
              ),
            ),
            const SizedBox(width: 10),
            Flexible(child: Text(
              widget.open == 'starter-files' ? 'Starter files' : 'Haley settings',
              style: TextStyle(
                fontWeight: FontWeight.w800,
              ),
            )),
          ],
        ),
      ),
      body: HaleyTiles(child: ListView(
        padding: const EdgeInsets.fromLTRB(16, 12, 16, 36),
        children: widget.open == 'starter-files' ? [
          _hermesEvolutionCard(Theme.of(context)),
        ] : [
          // Grouped by what the owner is looking for, most-used first. A group builds its
          // cards only while it is open, so the screen opens fast.
          _group('voice', Icons.record_voice_over_outlined, 'Voice and models',
              'Her voice, the wake phrase and her models', (theme) => [_voiceCard(theme)]),
          _group('personality', Icons.face_retouching_natural_outlined, 'Personality',
              'How she talks, and her own notes about you and her skills', (theme) => [
            _personalityCard(theme),
            _sectionTitle('Her own files: soul, owner and skills'),
            _hermesEvolutionCard(theme),
          ]),
          _group('memory', Icons.psychology_outlined, 'Memory, privacy and backup',
              'Everything she remembers, privacy mode, and a locked copy of it all', (theme) => [
            Card(
              child: ListTile(
                leading: const Icon(Icons.manage_search),
                title: const Text('Knowledge search'),
                subtitle: const Text('Search your notes, past conversations, scans and the Haley folder offline; each result shows its folder.'),
                trailing: const Icon(Icons.chevron_right),
                onTap: () => Navigator.of(context).push(
                  MaterialPageRoute<void>(builder: (_) => const HaleyKnowledgeScreen()),
                ),
              ),
            ),
            const SizedBox(height: 12),
            _privacyCard(theme),
            const SizedBox(height: 12),
            Card(child: Column(children: [
          ListTile(
            title: const Text('Backup and restore'),
            subtitle: const Text('Workflows, memory and settings in one locked file.'),
            trailing: const Icon(Icons.chevron_right),
            onTap: () => Navigator.of(context).push<void>(MaterialPageRoute<void>(
              builder: (_) => const HaleyBackupScreen(),
            )),
          ),
          if (HaleyMove.ready) ListTile(
            title: const Text('Bring my Haley over'),
            subtitle: const Text('Move everything she knows to another copy of Haley, or into this one.'),
            trailing: const Icon(Icons.chevron_right),
            onTap: () => HaleyMoveScreen.open(context),
          ),
            ])),
          ]),
          _group('proactive', Icons.campaign_outlined, 'Speaking up on her own',
              'Scheduled nudges and commute warnings', (theme) => [
            _proactiveVoiceCard(theme),
            _sectionTitle('Commute and traffic warnings'),
            _commuteCard(theme),
          ]),
          _group('workflows', Icons.account_tree_outlined, 'Workflows and taught skills',
              'Routines she runs, and steps you teach her by showing', (theme) => [
            _workflowsCard(theme),
            _sectionTitle('Teach by showing (macro recorder)'),
            _macroRecorderCard(theme),
          ]),
          Padding(
            padding: const EdgeInsets.only(bottom: 10),
            child: Card(
              margin: EdgeInsets.zero,
              child: ListTile(
                leading: Icon(Icons.hub_outlined, color: Theme.of(context).colorScheme.primary),
                title: const Text('Outside services', style: TextStyle(fontWeight: FontWeight.w700)),
                subtitle: const Text('Home Assistant, Telegram, search, weather, maps and online voices are in Connected accounts'),
                trailing: const Icon(Icons.chevron_right),
                onTap: () => HaleyConnectedAccountsScreen.open(context),
              ),
            ),
          ),
          _group('phone', Icons.phone_android_outlined, 'Phone tools',
              'Files, the floating bubble, anti-theft watch and extras', (theme) => [
            _sectionTitle('Files and phone readings'),
            _directToolsCard(theme),
            // "Camera look" merged into Haley's live camera (owner, Dec 9): say "open my camera".
            _sectionTitle('Floating bubble over other apps'),
            _bubbleCard(theme),
            _sectionTitle('Anti-theft watch'),
            _sentryCard(theme),
            _sectionTitle('Extras'),
            _starkSuperpowersCard(theme),
          ]),
        ],
      )),
    );
  }

  late final Set<String> _openGroups = {widget.open ?? 'voice'};

  /// One collapsible group of settings. Closed groups build nothing.
  Widget _group(String id, IconData icon, String title, String about, List<Widget> Function(ThemeData theme) cards) {
    final theme = Theme.of(context);
    final isOpen = _openGroups.contains(id);
    return Padding(
      padding: const EdgeInsets.only(bottom: 10),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Card(
            margin: EdgeInsets.zero,
            child: ListTile(
              key: ValueKey('haley-settings-group-$id'),
              leading: Icon(icon, color: theme.colorScheme.primary),
              title: Text(title, style: const TextStyle(fontWeight: FontWeight.w700)),
              subtitle: Text(about),
              trailing: Icon(isOpen ? Icons.expand_less : Icons.expand_more),
              onTap: () => setState(() => isOpen ? _openGroups.remove(id) : _openGroups.add(id)),
            ),
          ),
          if (isOpen) ...[
            const SizedBox(height: 10),
            ...cards(theme),
            const SizedBox(height: 10),
          ],
        ],
      ),
    );
  }

  Widget _sectionTitle(String text) => Padding(
        padding: const EdgeInsets.fromLTRB(4, 12, 4, 8),
        child: Text(
          text,
          style: TextStyle(
            fontSize: HaleyDesign.label,
            fontWeight: FontWeight.w800,
            color: Theme.of(context).colorScheme.primary,
          ),
        ),
      );

  // ---------------------------------------------------------------------------
  // 1. Voice & Speech Synthesis Card
  // ---------------------------------------------------------------------------
  Widget _voiceCard(ThemeData theme) {
    return Card(
      child: Column(
        children: [
          const ListTile(
            leading: Icon(Icons.record_voice_over_outlined),
            title: Text('Haley offline voice'),
            subtitle: Text('Pick the voice Haley speaks with. Everything runs on the phone.'),
          ),
          const _HaleyVoicePicker(),
          const Divider(height: 1),
          // "Start an offline conversation" merged into Home, where talking to her already starts
          // (owner, Dec 9). The voice page stays reachable by asking for it.
          ListTile(
            title: const Text('Model selection'),
            subtitle: const Text('Primary, Secondary and Fallback model for each job.'),
            trailing: const Icon(Icons.chevron_right),
            onTap: () => Navigator.of(context).push<void>(MaterialPageRoute<void>(
              builder: (_) => const HaleyModelChoicesScreen(),
            )),
          ),
          ListTile(
            title: const Text('Model Vault: offline brain files'),
            subtitle: const Text("Download or bring in Haley's large offline models."),
            trailing: const Icon(Icons.chevron_right),
            onTap: () => Navigator.of(context).push<void>(MaterialPageRoute<void>(
              builder: (_) => const HaleyModelVaultScreen(),
            )),
          ),
          ListTile(
            title: const Text('Wake phrase and background listening'),
            trailing: const Icon(Icons.chevron_right),
            onTap: () => Navigator.of(context).push<void>(MaterialPageRoute<void>(
              builder: (_) => const HaleyWakeSettingsScreen(),
            )),
          ),
        ],
      ),
    );
  }

  Widget _personalityCard(ThemeData theme) {
    final personality = PersonalityService.instance;

    return Card(
      child: Padding(
        padding: const EdgeInsets.all(16),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            const Text(
              'Personality style',
              style: TextStyle(fontSize: HaleyDesign.label, fontWeight: FontWeight.w600),
            ),
            const SizedBox(height: 4),
            Text(
              personality.archetypeDescription,
              style: theme.textTheme.bodySmall?.copyWith(
                color: theme.colorScheme.onSurfaceVariant,
              ),
            ),
            const SizedBox(height: 10),
            SegmentedButton<PersonalityArchetype>(
              showSelectedIcon: false,
              segments: const [
                ButtonSegment(
                  value: PersonalityArchetype.jarvis,
                  label: Text('Haley', style: TextStyle(fontSize: HaleyDesign.small)),
                ),
                ButtonSegment(
                  value: PersonalityArchetype.companion,
                  label: Text('Friend', style: TextStyle(fontSize: HaleyDesign.small)),
                ),
                ButtonSegment(
                  value: PersonalityArchetype.cyberpunk,
                  label: Text('Cyber', style: TextStyle(fontSize: HaleyDesign.small)),
                ),
                ButtonSegment(
                  value: PersonalityArchetype.executive,
                  label: Text('Exec', style: TextStyle(fontSize: HaleyDesign.small)),
                ),
              ],
              selected: {personality.archetype},
              onSelectionChanged: (val) async {
                await personality.setArchetype(val.first);
                setState(() {});
              },
            ),
            const SizedBox(height: 16),
            const Text(
              'Formality',
              style: TextStyle(fontSize: HaleyDesign.label, fontWeight: FontWeight.w600),
            ),
            const SizedBox(height: 6),
            SegmentedButton<FormalityLevel>(
              segments: const [
                ButtonSegment(
                  value: FormalityLevel.casual,
                  label: Text('Casual', style: TextStyle(fontSize: HaleyDesign.small)),
                ),
                ButtonSegment(
                  value: FormalityLevel.balanced,
                  label: Text('Balanced', style: TextStyle(fontSize: HaleyDesign.small)),
                ),
                ButtonSegment(
                  value: FormalityLevel.formal,
                  label: Text('Formal', style: TextStyle(fontSize: HaleyDesign.small)),
                ),
              ],
              selected: {personality.formality},
              onSelectionChanged: (val) async {
                await personality.setFormality(val.first);
                setState(() {});
              },
            ),
            const SizedBox(height: 16),
            const Text(
              'Humor',
              style: TextStyle(fontSize: HaleyDesign.label, fontWeight: FontWeight.w600),
            ),
            const SizedBox(height: 6),
            SegmentedButton<HumorLevel>(
              segments: const [
                ButtonSegment(
                  value: HumorLevel.none,
                  label: Text('None', style: TextStyle(fontSize: HaleyDesign.small)),
                ),
                ButtonSegment(
                  value: HumorLevel.subtle,
                  label: Text('Subtle', style: TextStyle(fontSize: HaleyDesign.small)),
                ),
                ButtonSegment(
                  value: HumorLevel.high,
                  label: Text('High', style: TextStyle(fontSize: HaleyDesign.small)),
                ),
              ],
              selected: {personality.humor},
              onSelectionChanged: (val) async {
                await personality.setHumor(val.first);
                setState(() {});
              },
            ),
            const Divider(height: 24),
            SwitchListTile(
              contentPadding: EdgeInsets.zero,
              title: const Text(
                'Notice how I feel',
                style: TextStyle(fontSize: HaleyDesign.label, fontWeight: FontWeight.w600),
              ),
              subtitle: const Text(
                'She notices when you sound rushed, stressed or tired, and answers to suit',
                style: TextStyle(fontSize: HaleyDesign.small),
              ),
              value: personality.emotionalAwarenessEnabled,
              onChanged: (val) async {
                await personality.setEmotionalAwarenessEnabled(val);
                setState(() {});
              },
            ),
          ],
        ),
      ),
    );
  }

  // ---------------------------------------------------------------------------
  // 3. Self-Evolving Workflows Card (Hermes Engine)
  // ---------------------------------------------------------------------------
  Widget _workflowsCard(ThemeData theme) {
    final workflows = WorkflowService.instance.workflows;

    return Card(
      child: Padding(
        padding: const EdgeInsets.all(16),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            SwitchListTile(
              contentPadding: EdgeInsets.zero,
              title: const Text(
                'Saved workflows',
                style: TextStyle(fontWeight: FontWeight.w600, fontSize: HaleyDesign.label),
              ),
              subtitle: const Text(
                'Runs one of your saved workflows when you say its trigger phrase.',
                style: TextStyle(fontSize: HaleyDesign.small),
              ),
              value: _settings.jarvisWorkflowsEnabled,
              onChanged: (val) async {
                await _settings.setJarvisWorkflowsEnabled(val);
                setState(() {});
              },
            ),
            if (_settings.jarvisWorkflowsEnabled) ...[
              const SizedBox(height: 8),
              const JarvisTextPipelinesPanel(),
              const Divider(height: 20),
              Text(
                'Routines',
                style: TextStyle(
                  fontSize: HaleyDesign.small,
                  fontWeight: FontWeight.w800,
                  color: theme.colorScheme.primary,
                ),
              ),
              const SizedBox(height: 8),
              for (final wf in workflows) ...[
                Container(
                  margin: const EdgeInsets.only(bottom: 8),
                  padding: const EdgeInsets.all(12),
                  decoration: BoxDecoration(
                    color: theme.colorScheme.surfaceContainerHighest
                        .withValues(alpha: 0.45),
                    borderRadius: BorderRadius.circular(8),
                    border: Border.all(
                      color: theme.colorScheme.outline.withValues(alpha: 0.25),
                      width: 0.8,
                    ),
                  ),
                  child: Row(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Icon(
                        wf.id == 'study'
                            ? Icons.school_outlined
                            : (wf.id == 'night'
                                ? Icons.bedtime_outlined
                                : (wf.id == 'cinema'
                                    ? Icons.movie_outlined
                                    : Icons.work_outline)),
                        size: 20,
                        color: theme.colorScheme.primary,
                      ),
                      const SizedBox(width: 10),
                      Expanded(
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Text(
                              wf.name,
                              style: const TextStyle(
                                fontSize: HaleyDesign.label,
                                fontWeight: FontWeight.w700,
                              ),
                            ),
                            const SizedBox(height: 2),
                            Text(
                              wf.description,
                              style: theme.textTheme.bodySmall?.copyWith(
                                color: theme.colorScheme.onSurfaceVariant,
                              ),
                            ),
                            const SizedBox(height: 4),
                            Text(
                              'Voice trigger: "${wf.triggerKeywords.take(3).join('", "')}"',
                              style: TextStyle(
                                fontSize: HaleyDesign.small,
                                fontStyle: FontStyle.italic,
                                color: theme.colorScheme.primary,
                              ),
                            ),
                          ],
                        ),
                      ),
                      const SizedBox(width: 6),
                      TextButton(
                        style: TextButton.styleFrom(
                          padding: const EdgeInsets.symmetric(
                              horizontal: 8, vertical: 4),
                          minimumSize: Size.zero,
                          tapTargetSize: MaterialTapTargetSize.shrinkWrap,
                        ),
                        onPressed: () async {
                          await VoiceService.instance
                              .speak(await HaleyCardModes.engage(wf));
                          if (mounted) {
                            ScaffoldMessenger.of(context).showSnackBar(
                              SnackBar(
                                content: Text('Triggered ${wf.name}'),
                                duration: const Duration(seconds: 2),
                                behavior: SnackBarBehavior.floating,
                              ),
                            );
                          }
                        },
                        child:
                            const Text('Test', style: TextStyle(fontSize: HaleyDesign.small)),
                      ),
                    ],
                  ),
                ),
              ],
            ],
          ],
        ),
      ),
    );
  }

  // ---------------------------------------------------------------------------
  // 3a-1. Sentry Mode (Tactical Anti-Theft Watchdog) Card
  // ---------------------------------------------------------------------------
  Widget _sentryCard(ThemeData theme) {
    final sentry = SentryService.instance;
    final isArmed = sentry.isArmed;
    final ownerChat = _settings.telegramOwnerChatId;
    final hasTelegram = ownerChat.isNotEmpty;

    return Card(
      elevation: 0,
      color: theme.colorScheme.surfaceContainerHighest.withValues(alpha: 0.35),
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(HaleyDesign.radius),
        side: BorderSide(
          color: isArmed
              ? const Color(0xFFFF5252).withValues(alpha: 0.7)
              : theme.colorScheme.outlineVariant.withValues(alpha: 0.5),
          width: isArmed ? 1.5 : 1,
        ),
      ),
      child: Padding(
        padding: const EdgeInsets.all(16),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Row(
              children: [
                Container(
                  padding: const EdgeInsets.all(8),
                  decoration: BoxDecoration(
                    color: isArmed
                        ? const Color(0xFFFF5252).withValues(alpha: 0.2)
                        : theme.colorScheme.primary.withValues(alpha: 0.12),
                    borderRadius: BorderRadius.circular(HaleyDesign.radius),
                  ),
                  child: Icon(
                    isArmed ? Icons.shield : Icons.shield_outlined,
                    color: isArmed ? Color(0xFFFF5252).ink(context) : theme.colorScheme.primary,
                    size: 22,
                  ),
                ),
                const SizedBox(width: 12),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        'Anti-theft watch',
                        style: theme.textTheme.titleMedium?.copyWith(
                          fontWeight: FontWeight.bold,
                        ),
                      ),
                      Text(
                        isArmed
                            ? 'On: watching for movement'
                            : 'Off',
                        style: TextStyle(
                          fontSize: HaleyDesign.small,
                          fontWeight: FontWeight.w600,
                          color: isArmed ? Color(0xFFFF5252).ink(context) : theme.colorScheme.onSurfaceVariant,
                        ),
                      ),
                    ],
                  ),
                ),
                Switch(
                  value: isArmed,
                  activeThumbColor: const Color(0xFFFF5252),
                  onChanged: (val) async {
                    if (val) {
                      await sentry.armSentry();
                    } else {
                      await sentry.disarmSentry();
                    }
                    if (mounted) setState(() {});
                  },
                ),
              ],
            ),
            const SizedBox(height: 12),
            Text(
              'When armed, Haley notices if the phone is picked up, locked or not, says a warning out loud and takes a front-camera photo. You have ten seconds to put the phone down. Every photo is kept in the Haley pictures on this phone: say "show the Sentry photos". It also goes to your Telegram chat while Online features are on.',
              style: theme.textTheme.bodySmall?.copyWith(
                color: theme.colorScheme.onSurfaceVariant,
                height: 1.4,
              ),
            ),
            const SizedBox(height: 12),
            Container(
              padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
              decoration: BoxDecoration(
                color: hasTelegram
                    ? Colors.green.withValues(alpha: 0.1)
                    : Colors.amber.withValues(alpha: 0.1),
                borderRadius: BorderRadius.circular(8),
                border: Border.all(
                  color: hasTelegram
                      ? Colors.green.withValues(alpha: 0.3)
                      : Colors.amber.withValues(alpha: 0.4),
                ),
              ),
              child: Row(
                children: [
                  Icon(
                    hasTelegram ? Icons.telegram : Icons.warning_amber_rounded,
                    color: hasTelegram ? Colors.greenAccent.ink(context) : Colors.amber.ink(context),
                    size: 16,
                  ),
                  const SizedBox(width: 8),
                  Expanded(
                    child: Text(
                      hasTelegram
                          ? 'Telegram is connected: photos also go to chat $ownerChat.'
                          : 'Telegram is not connected, so photos stay on this phone. Connect it in Connected accounts.',
                      style: TextStyle(
                        fontSize: HaleyDesign.small,
                        color: hasTelegram ? Colors.greenAccent.ink(context) : Colors.amber.ink(context),
                        fontWeight: FontWeight.w600,
                      ),
                    ),
                  ),
                ],
              ),
            ),
            if (sentry.lastBreachTime != null) ...[
              const SizedBox(height: 10),
              Text(
                'Last movement: ${sentry.lastBreachTime}. ${sentry.lastPhoto ?? ''}',
                style: TextStyle(fontSize: HaleyDesign.small, color: Color(0xFFFF5252).ink(context), fontStyle: FontStyle.italic),
              ),
            ],
          ],
        ),
      ),
    );
  }

  // ---------------------------------------------------------------------------
  // 3a-2. The floating bubble
  // ---------------------------------------------------------------------------
  Widget _bubbleCard(ThemeData theme) => ListenableBuilder(
        listenable: HaleyBubble.instance,
        builder: (context, _) => Card(
          margin: EdgeInsets.zero,
          child: SwitchListTile(
            secondary: const HaleySymbol(size: 36),
            title: const Text('Floating Haley bubble'),
            subtitle: const Text('Her symbol over your other apps. Tap it to talk, hold it to type, summarize the screen, stop her or hide it. Drag it anywhere.'),
            value: HaleyBubble.instance.on,
            onChanged: (v) async {
              final reply = await HaleyBubble.instance.change(v, ask: true);
              if (mounted) ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(reply)));
            },
          ),
        ),
      );

  // ---------------------------------------------------------------------------
  // 3a-3. Direct Storage & Telemetry (No UI Taps) Card
  // ---------------------------------------------------------------------------
  Widget _directToolsCard(ThemeData theme) {
    return Card(
      elevation: 0,
      color: theme.colorScheme.surfaceContainerHighest.withValues(alpha: 0.35),
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(HaleyDesign.radius),
        side: BorderSide(
          color: theme.colorScheme.outlineVariant.withValues(alpha: 0.5),
        ),
      ),
      child: Padding(
        padding: const EdgeInsets.all(16),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Row(
              children: [
                Container(
                  padding: const EdgeInsets.all(8),
                  decoration: BoxDecoration(
                    color: Colors.teal.withValues(alpha: 0.15),
                    borderRadius: BorderRadius.circular(HaleyDesign.radius),
                  ),
                  child: Icon(Icons.speed, color: Colors.tealAccent.ink(context), size: 22),
                ),
                const SizedBox(width: 12),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        'Files and phone readings',
                        style: theme.textTheme.titleMedium?.copyWith(
                          fontWeight: FontWeight.bold,
                        ),
                      ),
                      Text(
                        'Read directly from Android, without tapping through screens',
                        style: TextStyle(
                          fontSize: HaleyDesign.small,
                          fontWeight: FontWeight.w600,
                          color: Colors.tealAccent.ink(context),
                        ),
                      ),
                    ],
                  ),
                ),
              ],
            ),
            const SizedBox(height: 12),
            Text(
              'Phone details, top apps, screen time and new files come straight from Android, so she does not tap through screens for them.',
              style: theme.textTheme.bodySmall?.copyWith(
                color: theme.colorScheme.onSurfaceVariant,
                height: 1.4,
              ),
            ),
            const SizedBox(height: 14),
            Wrap(
              spacing: 8,
              runSpacing: 8,
              children: [
                OutlinedButton.icon(
                  icon: const Icon(Icons.memory, size: 14),
                  label: const Text('Phone details', style: TextStyle(fontSize: HaleyDesign.small)),
                  onPressed: () async {
                    final spoken = await SystemDiagnosticsService.instance.getDiagnosticsSpoken();
                    await VoiceService.instance.speak(spoken);
                    if (mounted) {
                      ScaffoldMessenger.of(context).showSnackBar(
                        SnackBar(content: Text(spoken), duration: const Duration(seconds: 4)),
                      );
                    }
                  },
                ),
                OutlinedButton.icon(
                  icon: const Icon(Icons.save_alt, size: 14),
                  label: const Text('Save diagnostics', style: TextStyle(fontSize: HaleyDesign.small)),
                  onPressed: () async {
                    final go = await showDialog<bool>(
                      context: context,
                      builder: (c) => AlertDialog(
                        title: const Text('Save diagnostics?'),
                        content: const Text(
                            'Haley saves her diagnostics log as a text file in Downloads, for you to look at or share. '
                            'It can name apps, routes and times from your recent requests, so read it before you share it. '
                            'Nothing is sent anywhere.'),
                        actions: [
                          TextButton(onPressed: () => Navigator.pop(c, false), child: const Text('Cancel')),
                          FilledButton(onPressed: () => Navigator.pop(c, true), child: const Text('Save')),
                        ],
                      ),
                    );
                    if (go != true) return;
                    String said;
                    try {
                      final name = await const MethodChannel('haley/diagnostics').invokeMethod<String>('save');
                      said = name == null ? 'There is no diagnostics log yet.' : 'Saved $name in Downloads.';
                    } on PlatformException catch (e) {
                      said = e.message ?? 'The diagnostics file could not be saved.';
                    } on MissingPluginException {
                      said = 'Diagnostics can be saved only on the phone.';
                    }
                    if (mounted) {
                      ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(said), duration: const Duration(seconds: 4)));
                    }
                  },
                ),
                OutlinedButton.icon(
                  icon: const Icon(Icons.apps, size: 14),
                  label: const Text('Top Apps', style: TextStyle(fontSize: HaleyDesign.small)),
                  onPressed: () async {
                    final spoken = await AppUsageService.instance.getInstalledAppsSpoken();
                    await VoiceService.instance.speak(spoken);
                    if (mounted) {
                      ScaffoldMessenger.of(context).showSnackBar(
                        SnackBar(content: Text(spoken), duration: const Duration(seconds: 3)),
                      );
                    }
                  },
                ),
                OutlinedButton.icon(
                  icon: const Icon(Icons.pie_chart_outline, size: 14),
                  label: const Text('Screen Time', style: TextStyle(fontSize: HaleyDesign.small)),
                  onPressed: () async {
                    final spoken = await AppUsageService.instance.getTopUsedAppsSpoken();
                    await VoiceService.instance.speak(spoken);
                    if (mounted) {
                      ScaffoldMessenger.of(context).showSnackBar(
                        SnackBar(content: Text(spoken), duration: const Duration(seconds: 4)),
                      );
                    }
                  },
                ),
              ],
            ),
          ],
        ),
      ),
    );
  }


  // ---------------------------------------------------------------------------
  // 3b-2. Stark Superpowers & Cyber Suite Card
  // ---------------------------------------------------------------------------
  Widget _starkSuperpowersCard(ThemeData theme) {
    final cyan = haleyAccent;

    return Card(
      child: Padding(
        padding: const EdgeInsets.all(16),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Row(
              children: [
                Icon(Icons.shield_outlined, color: cyan.ink(context), size: 22),
                const SizedBox(width: 8),
                Text(
                  'Extras',
                  style: theme.textTheme.titleMedium?.copyWith(
                    fontWeight: FontWeight.w700,
                  ),
                ),
              ],
            ),
            const SizedBox(height: 6),
            Text(
              'Writing tools, a live interpreter and a lockdown screen.',
              style: theme.textTheme.bodySmall?.copyWith(color: theme.colorScheme.onSurfaceVariant),
            ),
            const Divider(height: 24),

            const HaleyWritingToolsTile(),
            const SizedBox(height: 8),

            // 3. Polyglot Diplomat
            ListTile(
              contentPadding: EdgeInsets.zero,
              leading: Icon(Icons.translate, color: Color(0xFF64B5F6).ink(context)),
              title: const Text('Live interpreter'),
              subtitle: const Text('Two people, two languages: Haley says each side in the other language.'),
              trailing: ElevatedButton(
                style: ElevatedButton.styleFrom(
                  backgroundColor: const Color(0xFF64B5F6).withValues(alpha: 0.15),
                  foregroundColor: Color(0xFF64B5F6).ink(context),
                  side: const BorderSide(color: Color(0xFF64B5F6), width: 1.0),
                ),
                onPressed: () {
                  showDialog(
                    context: context,
                    barrierColor: Colors.black.withValues(alpha: 0.65),
                    builder: (_) => const PolyglotDiplomatDialog(),
                  );
                },
                child: const Text('Translate'),
              ),
            ),
            const SizedBox(height: 8),

            // 4. Code Black Deceptive Lockout
            ListTile(
              contentPadding: EdgeInsets.zero,
              leading: Icon(Icons.lock_person_outlined, color: Colors.redAccent.ink(context)),
              // What it shows, not a disguise it does not have (review Dec 30, #40).
              title: const Text('Code Black: lockdown screen'),
              subtitle: const Text('Covers the phone with Haley\'s CODE BLACK lockdown screen. Unlock: tap the top-right corner 4 times, or say "cancel lockdown".'),
              trailing: ElevatedButton(
                style: ElevatedButton.styleFrom(
                  backgroundColor: Colors.red.withValues(alpha: 0.18),
                  foregroundColor: Colors.redAccent.ink(context),
                  side: const BorderSide(color: Colors.redAccent, width: 1.0),
                ),
                onPressed: () {
                  CodeBlackService.instance.arm();
                  Navigator.of(context).push(
                    MaterialPageRoute(builder: (_) => const CodeBlackScreen()),
                  );
                },
                child: const Text('Arm Black'),
              ),
            ),
            const SizedBox(height: 8),

            ListTile(
              contentPadding: EdgeInsets.zero,
              leading: Icon(Icons.sensors_outlined, color: cyan.ink(context)),
              title: const Text('Sensors'),
              subtitle: const Text('Planes overhead, air gestures, the charging readout, the Wi-Fi check and every sensor have their own page.'),
              trailing: const Icon(Icons.chevron_right_rounded),
              onTap: () => Navigator.of(context).push(MaterialPageRoute<void>(builder: (_) => const HaleySensorsScreen())),
            ),
          ],
        ),
      ),
    );
  }

  // ---------------------------------------------------------------------------
  // 3c. Autonomous "Macro Recorder" (Hermes Skills) Card
  // ---------------------------------------------------------------------------
  Widget _macroRecorderCard(ThemeData theme) {
    final recorder = MacroRecorderService.instance;

    return Card(
      child: Padding(
        padding: const EdgeInsets.all(16),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            const Text(
              'Show Haley something once in any app. She keeps what it achieved (which app, what played, what changed) and does it the most direct way next time. Password and payment fields are never recorded.',
              style: TextStyle(fontSize: HaleyDesign.small),
            ),
            const SizedBox(height: 12),
            if (recorder.isRecording) ...[
              Container(
                width: double.infinity,
                padding: const EdgeInsets.all(12),
                decoration: BoxDecoration(
                  color: const Color(0xFFFF5252).withValues(alpha: 0.12),
                  borderRadius: BorderRadius.circular(8),
                  border: Border.all(
                    color: const Color(0xFFFF5252).withValues(alpha: 0.4),
                  ),
                ),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Row(
                      children: [
                        Icon(
                          Icons.fiber_manual_record,
                          size: 14,
                          color: Color(0xFFFF5252).ink(context),
                        ),
                        const SizedBox(width: 6),
                        Text(
                          'Recording: "${recorder.activeMacroGoal}"',
                          style: TextStyle(
                            fontSize: HaleyDesign.small,
                            fontWeight: FontWeight.w800,
                            color: Color(0xFFFF5252).ink(context),
                          ),
                        ),
                      ],
                    ),
                    const SizedBox(height: 4),
                    const Text(
                      'Show me the task in any app, then stop. Private fields are skipped.',
                      style: TextStyle(fontSize: HaleyDesign.small),
                    ),
                    const SizedBox(height: 8),
                    SizedBox(
                      width: double.infinity,
                      child: FilledButton.icon(
                        style: FilledButton.styleFrom(
                          backgroundColor: const Color(0xFFFF5252),
                        ),
                        icon: const Icon(Icons.stop, size: 16),
                        label: const Text('Stop and save the skill'),
                        onPressed: () async {
                          final skill = await recorder.stopRecording();
                          if (mounted) {
                            ScaffoldMessenger.of(context).showSnackBar(
                              SnackBar(
                                content: Text(skill == null ? 'I did not see anything to learn.' : HaleySkillPhone.learned(skill)),
                                behavior: SnackBarBehavior.floating,
                              ),
                            );
                            setState(() {});
                          }
                        },
                      ),
                    ),
                  ],
                ),
              ),
            ] else ...[
              SizedBox(
                width: double.infinity,
                child: OutlinedButton.icon(
                  icon: const Icon(Icons.fiber_manual_record_outlined, size: 16),
                  label: const Text('Teach a new skill'),
                  onPressed: () {
                    _showStartMacroDialog();
                  },
                ),
              ),
            ],
            const SizedBox(height: 14),
            const HaleySkillsCard(),
          ],
        ),
      ),
    );
  }

  void _showStartMacroDialog() {
    final controller = TextEditingController();
    showDialog(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('Teach a new skill'),
        content: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            const Text(
              'Name it the way you will ask for it. Then show me once in any app:',
              style: TextStyle(fontSize: HaleyDesign.small),
            ),
            const SizedBox(height: 12),
            TextField(
              controller: controller,
              decoration: const InputDecoration(
                labelText: 'Skill name',
                border: OutlineInputBorder(),
                hintText: 'e.g. play my workout mix in VLC',
              ),
            ),
          ],
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(ctx),
            child: const Text('Cancel'),
          ),
          FilledButton.icon(
            icon: const Icon(Icons.fiber_manual_record, size: 16),
            label: const Text('Start Recording'),
            onPressed: () async {
              final goal = controller.text.trim();
              Navigator.pop(ctx);
              if (goal.isNotEmpty) {
                await MacroRecorderService.instance.startRecording(goal);
                setState(() {});
              }
            },
          ),
        ],
      ),
    );
  }

  // ---------------------------------------------------------------------------
  // 3e. Proactive Commute & Real-Time Traffic Warnings Card
  // ---------------------------------------------------------------------------
  Widget _commuteCard(ThemeData theme) {
    final commute = CommuteTrafficService.instance;

    return Card(
      child: Padding(
        padding: const EdgeInsets.all(16),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            SwitchListTile(
              contentPadding: EdgeInsets.zero,
              title: const Text(
                'Commute and traffic warnings',
                style: TextStyle(fontSize: HaleyDesign.label, fontWeight: FontWeight.w600),
              ),
              subtitle: const Text(
                'She checks the traffic before your meetings and tells you when to leave',
                style: TextStyle(fontSize: HaleyDesign.small),
              ),
              value: _settings.proactiveCommuteEnabled,
              onChanged: (val) async {
                await _settings.setProactiveCommuteEnabled(val);
                setState(() {});
              },
            ),
            const SizedBox(height: 12),
            TextFormField(
              initialValue: _settings.commuteHomeAddress,
              decoration: const InputDecoration(
                labelText: 'Home / Origin Address',
                hintText: 'e.g. 10 Downing Street or Downtown',
                prefixIcon: Icon(Icons.home_outlined, size: 18),
                border: OutlineInputBorder(),
                isDense: true,
              ),
              style: const TextStyle(fontSize: HaleyDesign.label),
              onChanged: (val) async {
                await _settings.setCommuteHomeAddress(val);
              },
            ),
            const SizedBox(height: 10),
            TextFormField(
              initialValue: _settings.commuteWorkAddress,
              decoration: const InputDecoration(
                labelText: 'Work / Standard Destination',
                hintText: 'e.g. Tech Park or Main Street',
                prefixIcon: Icon(Icons.business_outlined, size: 18),
                border: OutlineInputBorder(),
                isDense: true,
              ),
              style: const TextStyle(fontSize: HaleyDesign.label),
              onChanged: (val) async {
                await _settings.setCommuteWorkAddress(val);
              },
            ),
            const SizedBox(height: 12),
            SizedBox(
              width: double.infinity,
              child: FilledButton.tonalIcon(
                icon: commute.isChecking
                    ? const SizedBox(
                        width: 14,
                        height: 14,
                        child: CircularProgressIndicator(strokeWidth: 2),
                      )
                    : const Icon(Icons.directions_car_outlined, size: 16),
                label: Text(commute.isChecking
                    ? 'Calculating Live Route...'
                    : 'Check Live Commute & Traffic'),
                onPressed: commute.isChecking
                    ? null
                    : () async {
                        final status = await commute.checkCommute();
                        if (mounted) {
                          ScaffoldMessenger.of(context).showSnackBar(
                            SnackBar(
                              content: Text(status.spokenSummary),
                              duration: const Duration(seconds: 4),
                              behavior: SnackBarBehavior.floating,
                            ),
                          );
                          setState(() {});
                        }
                      },
              ),
            ),
            if (commute.lastStatus != null) ...[
              const SizedBox(height: 12),
              Container(
                width: double.infinity,
                padding: const EdgeInsets.all(12),
                decoration: BoxDecoration(
                  color: theme.colorScheme.surfaceContainerHighest.withValues(alpha: 0.5),
                  borderRadius: BorderRadius.circular(8),
                  border: Border.all(
                    color: theme.colorScheme.outline.withValues(alpha: 0.2),
                  ),
                ),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Row(
                      children: [
                        Icon(
                          Icons.traffic_outlined,
                          size: 15,
                          color: commute.lastStatus!.trafficSeverity == TrafficSeverity.heavy
                              ? Color(0xFFFF5252).ink(context)
                              : (commute.lastStatus!.trafficSeverity == TrafficSeverity.moderate
                                  ? Color(0xFFFFB300).ink(context)
                                  : Color(0xFF00E676).ink(context)),
                        ),
                        const SizedBox(width: 6),
                        Text(
                          commute.lastStatus!.severityLabel.toUpperCase(),
                          style: TextStyle(
                            fontSize: HaleyDesign.small,
                            fontWeight: FontWeight.w800,
                            color: commute.lastStatus!.trafficSeverity == TrafficSeverity.heavy
                                ? Color(0xFFFF5252).ink(context)
                                : (commute.lastStatus!.trafficSeverity == TrafficSeverity.moderate
                                    ? Color(0xFFFFB300).ink(context)
                                    : Color(0xFF00E676).ink(context)),
                          ),
                        ),
                        const Spacer(),
                        Text(
                          '${commute.lastStatus!.distanceKm} km',
                          style: const TextStyle(fontSize: HaleyDesign.small, fontWeight: FontWeight.w600),
                        ),
                      ],
                    ),
                    const SizedBox(height: 6),
                    Text(
                      commute.lastStatus!.spokenSummary,
                      style: const TextStyle(fontSize: HaleyDesign.small, height: 1.3),
                    ),
                  ],
                ),
              ),
            ],
          ],
        ),
      ),
    );
  }

  // ---------------------------------------------------------------------------
  // 3f. Proactive Autonomous Voice & Scheduled Nudges Card
  // ---------------------------------------------------------------------------
  Widget _proactiveVoiceCard(ThemeData theme) {
    return Card(
      child: Padding(
        padding: const EdgeInsets.all(16),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            SwitchListTile(
              contentPadding: EdgeInsets.zero,
              title: const Text(
                'Speak up on her own',
                style: TextStyle(fontWeight: FontWeight.w600, fontSize: HaleyDesign.label),
              ),
              subtitle: const Text(
                'Nothing is said unless you choose it below. Works with Haley closed too; while the phone is locked you get a notification instead.',
                style: TextStyle(fontSize: HaleyDesign.small),
              ),
              value: _settings.jarvisAutoSpeakEnabled,
              onChanged: (val) async {
                await _settings.setJarvisAutoSpeakEnabled(val);
                setState(() {});
              },
            ),
            if (_settings.jarvisAutoSpeakEnabled) ...[
              const Divider(height: 20),
              SwitchListTile(
                contentPadding: EdgeInsets.zero,
                title: const Text(
                  'Answer her by voice',
                  style: TextStyle(fontWeight: FontWeight.w600, fontSize: HaleyDesign.label),
                ),
                subtitle: const Text(
                  'She listens after asking, so you can say "Yes" or "No" without touching the phone',
                  style: TextStyle(fontSize: HaleyDesign.small),
                ),
                value: _settings.proactiveVoiceConfirmationEnabled,
                onChanged: (val) async {
                  await _settings.setProactiveVoiceConfirmationEnabled(val);
                  setState(() {});
                },
              ),
              const Divider(height: 20),
              Text(
                'When she speaks up',
                style: TextStyle(
                  fontSize: HaleyDesign.small,
                  fontWeight: FontWeight.w800,
                  color: haleyAccent.ink(context),
                ),
              ),
              const SizedBox(height: 8),
              SwitchListTile(
                contentPadding: EdgeInsets.zero,
                title: const Text(
                  'Night mode question',
                  style: TextStyle(fontSize: HaleyDesign.label, fontWeight: FontWeight.w600),
                ),
                subtitle: const Text(
                  '"It\'s night time. Should I turn on the night mode?" (9:00 PM – 11:30 PM)',
                  style: TextStyle(fontSize: HaleyDesign.small),
                ),
                value: _settings.proactiveNightModePrompt,
                onChanged: (val) async {
                  await _settings.setProactiveNightModePrompt(val);
                  setState(() {});
                },
              ),
              SwitchListTile(
                contentPadding: EdgeInsets.zero,
                title: const Text(
                  'Study and focus question',
                  style: TextStyle(fontSize: HaleyDesign.label, fontWeight: FontWeight.w600),
                ),
                subtitle: const Text(
                  'Asks whether to start your study routine and quiet the phone in the afternoon (2:00 PM – 4:30 PM)',
                  style: TextStyle(fontSize: HaleyDesign.small),
                ),
                value: _settings.proactiveStudyPrompt,
                onChanged: (val) async {
                  await _settings.setProactiveStudyPrompt(val);
                  setState(() {});
                },
              ),
              SwitchListTile(
                contentPadding: EdgeInsets.zero,
                title: const Text(
                  'Meeting and calendar reminders',
                  style: TextStyle(fontSize: HaleyDesign.label, fontWeight: FontWeight.w600),
                ),
                subtitle: const Text(
                  'Warns 15–30m before scheduled calendar events with briefing & traffic check',
                  style: TextStyle(fontSize: HaleyDesign.small),
                ),
                value: _settings.proactiveMeetingReminders,
                onChanged: (val) async {
                  await _settings.setProactiveMeetingReminders(val);
                  setState(() {});
                },
              ),
              SwitchListTile(
                contentPadding: EdgeInsets.zero,
                title: const Text(
                  'Remaining tasks review',
                  style: TextStyle(fontSize: HaleyDesign.label, fontWeight: FontWeight.w600),
                ),
                subtitle: const Text(
                  'An evening look at the important things still to do (5:00 PM – 7:30 PM)',
                  style: TextStyle(fontSize: HaleyDesign.small),
                ),
                value: _settings.proactiveTaskReminderPrompt,
                onChanged: (val) async {
                  await _settings.setProactiveTaskReminderPrompt(val);
                  setState(() {});
                },
              ),
              SwitchListTile(
                contentPadding: EdgeInsets.zero,
                title: const Text(
                  'Morning briefing',
                  style: TextStyle(fontSize: HaleyDesign.label, fontWeight: FontWeight.w600),
                ),
                subtitle: const Text(
                  'Asks to deliver weather, calendar & top headlines upon waking (7:00 AM – 9:30 AM)',
                  style: TextStyle(fontSize: HaleyDesign.small),
                ),
                value: _settings.proactiveMorningBriefingPrompt,
                onChanged: (val) async {
                  await _settings.setProactiveMorningBriefingPrompt(val);
                  setState(() {});
                },
              ),
              SwitchListTile(
                contentPadding: EdgeInsets.zero,
                title: const Text(
                  'Low battery warning',
                  style: TextStyle(fontSize: HaleyDesign.label, fontWeight: FontWeight.w600),
                ),
                subtitle: const Text(
                  'Warns below 20% and offers to turn on Battery Saver',
                  style: TextStyle(fontSize: HaleyDesign.small),
                ),
                value: _settings.proactiveBatteryAlert,
                onChanged: (val) async {
                  await _settings.setProactiveBatteryAlert(val);
                  setState(() {});
                },
              ),
              SwitchListTile(
                contentPadding: EdgeInsets.zero,
                title: const Text(
                  'Charging announcement',
                  style: TextStyle(fontSize: HaleyDesign.label, fontWeight: FontWeight.w600),
                ),
                subtitle: const Text(
                  'Says the charge when the charger goes in or out, while Haley is open',
                  style: TextStyle(fontSize: HaleyDesign.small),
                ),
                value: _settings.proactiveCharging,
                onChanged: (val) async {
                  await _settings.setProactiveCharging(val);
                  setState(() {});
                },
              ),
              SwitchListTile(
                contentPadding: EdgeInsets.zero,
                title: const Text(
                  'Daily greeting',
                  style: TextStyle(fontSize: HaleyDesign.label, fontWeight: FontWeight.w600),
                ),
                subtitle: const Text(
                  'Says hello with your day, the first time you open Haley each day',
                  style: TextStyle(fontSize: HaleyDesign.small),
                ),
                value: _settings.proactiveGreeting,
                onChanged: (val) async {
                  await _settings.setProactiveGreeting(val);
                  setState(() {});
                },
              ),
              const Divider(height: 24),
              Text(
                'Try one now',
                style: TextStyle(
                  fontSize: HaleyDesign.small,
                  fontWeight: FontWeight.w800,
                  color: haleyAccent.ink(context),
                ),
              ),
              const SizedBox(height: 4),
              Text(
                'Tap one to hear her ask it, then answer "Yes" or "No":',
                style: TextStyle(fontSize: HaleyDesign.small, color: Colors.grey.ink(context)),
              ),
              const SizedBox(height: 10),
              Wrap(
                spacing: 8,
                runSpacing: 8,
                children: [
                  OutlinedButton.icon(
                    icon: const Icon(Icons.nightlight_round, size: 14),
                    label: const Text('Test Night Mode', style: TextStyle(fontSize: HaleyDesign.small)),
                    onPressed: () {
                      ProactiveAgentService.instance.testProactivePrompt('night');
                      ScaffoldMessenger.of(context).showSnackBar(
                        const SnackBar(
                          content: Text('Testing Night Mode auto-speak... Say "Yes" or "No" to Haley.'),
                          duration: Duration(seconds: 3),
                        ),
                      );
                    },
                  ),
                  OutlinedButton.icon(
                    icon: const Icon(Icons.menu_book, size: 14),
                    label: const Text('Test study reminder', style: TextStyle(fontSize: HaleyDesign.small)),
                    onPressed: () {
                      ProactiveAgentService.instance.testProactivePrompt('study');
                      ScaffoldMessenger.of(context).showSnackBar(
                        const SnackBar(
                          content: Text('Testing Study Protocol prompt... Say "Yes" or "No" to Haley.'),
                          duration: Duration(seconds: 3),
                        ),
                      );
                    },
                  ),
                  OutlinedButton.icon(
                    icon: const Icon(Icons.calendar_today, size: 14),
                    label: const Text('Test Meeting Alert', style: TextStyle(fontSize: HaleyDesign.small)),
                    onPressed: () {
                      ProactiveAgentService.instance.testProactivePrompt('meeting');
                      ScaffoldMessenger.of(context).showSnackBar(
                        const SnackBar(
                          content: Text('Testing Meeting Alert... Say "Yes" or "No" to Haley.'),
                          duration: Duration(seconds: 3),
                        ),
                      );
                    },
                  ),
                  OutlinedButton.icon(
                    icon: const Icon(Icons.check_circle_outline, size: 14),
                    label: const Text('Test Tasks Review', style: TextStyle(fontSize: HaleyDesign.small)),
                    onPressed: () {
                      ProactiveAgentService.instance.testProactivePrompt('todo');
                      ScaffoldMessenger.of(context).showSnackBar(
                        const SnackBar(
                          content: Text('Testing Tasks Review... Say "Yes" or "No" to Haley.'),
                          duration: Duration(seconds: 3),
                        ),
                      );
                    },
                  ),
                ],
              ),
            ],
          ],
        ),
      ),
    );
  }

  // ---------------------------------------------------------------------------
  // 4. Memory & Privacy Governance Card
  // ---------------------------------------------------------------------------
  Widget _privacyCard(ThemeData theme) {
    return Card(
      child: Padding(
        padding: const EdgeInsets.all(16),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            SwitchListTile(
              contentPadding: EdgeInsets.zero,
              title: const Text(
                'Privacy mode',
                style: TextStyle(fontSize: HaleyDesign.label, fontWeight: FontWeight.w600),
              ),
              subtitle: const Text(
                'No AI service, online voice or online hearing gets your words while this is on. Your choices stay as they are. Web lookups you ask for still work.',
                style: TextStyle(fontSize: HaleyDesign.small),
              ),
              value: _settings.localFirstPrivacyMode,
              onChanged: (val) async {
                await _settings.setLocalFirstPrivacyMode(val);
                setState(() {});
              },
            ),
            const Divider(height: 20),
            SwitchListTile(
              contentPadding: EdgeInsets.zero,
              title: const Text(
                'Ask before sensitive actions',
                style: TextStyle(fontSize: HaleyDesign.label, fontWeight: FontWeight.w600),
              ),
              subtitle: const Text(
                // Says what the switch does (review Dec 30, #24): it is read by tasks in other apps only.
                'She asks before a task in another app that could matter, like buying something or changing an account. Messages always ask before sending; calls follow "Place calls directly".',
                style: TextStyle(fontSize: HaleyDesign.small),
              ),
              value: _settings.confirmRiskyActions,
              onChanged: (val) async {
                await _settings.setConfirmRiskyActions(val);
                setState(() {});
              },
            ),
            const Divider(height: 20),
            const JarvisOwnerMemoryPanel(),
            const Divider(height: 20),
            ListTile(
              contentPadding: EdgeInsets.zero,
              leading: Container(
                padding: const EdgeInsets.all(8),
                decoration: BoxDecoration(
                  color: theme.colorScheme.primary.withValues(alpha: 0.12),
                  shape: BoxShape.circle,
                ),
                child: Icon(
                  Icons.verified_user_outlined,
                  color: theme.colorScheme.primary,
                  size: 20,
                ),
              ),
              title: const Text(
                'Permissions and switches',
                style: TextStyle(fontSize: HaleyDesign.label, fontWeight: FontWeight.w600),
              ),
              subtitle: const Text(
                'Texts, email, microphone and screen control',
                style: TextStyle(fontSize: HaleyDesign.small),
              ),
              trailing: const Icon(Icons.arrow_forward_ios_rounded, size: 14),
              onTap: () {
                Navigator.of(context).push(
                  MaterialPageRoute(builder: (_) => const PermissionsScreen()),
                );
              },
            ),
            const Divider(height: 20),
            Row(
              children: [
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      const Text(
                        'Her memory: facts, preferences, conversations and skills',
                        style: TextStyle(fontSize: HaleyDesign.label, fontWeight: FontWeight.w600),
                      ),
                      const SizedBox(height: 2),
                      Text(
                        'See, change and delete everything she remembers, and turn each part on or off',
                        style: theme.textTheme.bodySmall?.copyWith(
                          color: theme.colorScheme.onSurfaceVariant,
                        ),
                      ),
                    ],
                  ),
                ),
                OutlinedButton.icon(
                  icon: const Icon(Icons.manage_search_rounded, size: 18),
                  label: const Text('Open', style: TextStyle(fontSize: HaleyDesign.small)),
                  onPressed: () => HaleyMemoryHubSheet.open(context),
                ),
              ],
            ),
            const SizedBox(height: 12),
            SizedBox(
              width: double.infinity,
              child: FilledButton.tonalIcon(
                style: FilledButton.styleFrom(
                  foregroundColor: theme.colorScheme.error,
                ),
                icon: const Icon(Icons.delete_forever_outlined, size: 18),
                label: const Text('Clear everything she remembers'),
                onPressed: () => _confirmWipeMemory(),
              ),
            ),
          ],
        ),
      ),
    );
  }

  void _confirmWipeMemory() {
    showDialog(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('Clear everything she remembers?'),
        content: const Text(
          'Deletes all facts, preferences, personality lines, conversations and the older notes. '
          'Macros and workflows stay. This can not be undone.',
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.of(ctx).pop(),
            child: const Text('Cancel'),
          ),
          FilledButton(
            style: FilledButton.styleFrom(
              backgroundColor: Theme.of(context).colorScheme.error,
            ),
            onPressed: () async {
              Navigator.of(ctx).pop();
              final err = await HaleyMemory.instance.clearEverything();
              if (err == null) await ConversationalMemoryService.instance.wipeAll();
              if (mounted) {
                ScaffoldMessenger.of(context).showSnackBar(
                  SnackBar(content: Text(err ?? 'Her memory is empty.')),
                );
                setState(() {});
              }
            },
            child: const Text('Clear'),
          ),
        ],
      ),
    );
  }

  // ---------------------------------------------------------------------------
  // 5. Hermes Self-Evolving tri-partite context (SOUL.md, USER.md, AGENT.md)
  // ---------------------------------------------------------------------------
  Widget _hermesEvolutionCard(ThemeData theme) {
    final soulLines = _hermes.soulMd.trim().split('\n').length;
    final userLines = _hermes.userMd.trim().split('\n').length;
    final agentLines = _hermes.agentMd.trim().split('\n').length;


    return Card(
      child: Padding(
        padding: const EdgeInsets.all(16),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Row(
              children: [
                Container(
                  width: 40,
                  height: 40,
                  decoration: BoxDecoration(
                    gradient: LinearGradient(
                      colors: [
                        haleyAccent.withValues(alpha: 0.25),
                        const Color(0xFF7C4DFF).withValues(alpha: 0.25),
                      ],
                      begin: Alignment.topLeft,
                      end: Alignment.bottomRight,
                    ),
                    shape: BoxShape.circle,
                    border: Border.all(
                      color: haleyAccent.withValues(alpha: 0.6),
                      width: 1.2,
                    ),
                  ),
                  child: Icon(
                    Icons.auto_awesome_motion_rounded,
                    color: haleyAccent.ink(context),
                    size: 20,
                  ),
                ),
                const SizedBox(width: 12),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Wrap(
                        spacing: 6,
                        crossAxisAlignment: WrapCrossAlignment.center,
                        children: [
                          const Text(
                            'Personality notes',
                            style: TextStyle(
                              fontSize: HaleyDesign.label,
                              fontWeight: FontWeight.w700,
                            ),
                          ),
                          Container(
                            padding: const EdgeInsets.symmetric(horizontal: 5, vertical: 1.5),
                            decoration: BoxDecoration(
                              color: haleyAccent.withValues(alpha: 0.15),
                              borderRadius: BorderRadius.circular(4),
                              border: Border.all(
                                color: haleyAccent.withValues(alpha: 0.5),
                                width: 0.7,
                              ),
                            ),
                            child: Text(
                              'YOURS',
                              style: TextStyle(
                                fontSize: HaleyDesign.small,
                                fontWeight: FontWeight.w700,
                                color: haleyAccent.ink(context),
                              ),
                            ),
                          ),
                        ],
                      ),
                      const SizedBox(height: 2),
                      Text(
                        'Who she is, how you like to be spoken to, and her skills. You can edit each one; '
                        'self-evolve only adds lines you approve.',
                        style: theme.textTheme.bodySmall?.copyWith(
                          color: theme.colorScheme.onSurfaceVariant,
                          fontSize: HaleyDesign.small,
                        ),
                      ),
                    ],
                  ),
                ),
              ],
            ),
            const Divider(height: 20),

            // SOUL.md Card
            _hermesFileTile(
              theme: theme,
              fileName: 'SOUL.md',
              slotBadge: 'SLOT 1',
              badgeColor: haleyAccent,
              icon: Icons.shield_outlined,
              description:
                  'Who Haley is: her manner, her limits and what she will not do.',
              metrics: '$soulLines lines • ${_hermes.soulMd.length} chars',
              content: _hermes.soulMd,
              onTap: () => _openMarkdownEditor(
                fileName: 'SOUL.md',
                title: 'Who she is and how she behaves',
                slotBadge: 'SLOT 1',
                initialContent: _hermes.soulMd,
                onSave: (val) => _hermes.updateSoul(val),
                onReset: () => _hermes.resetSoul(),
              ),
            ),
            const SizedBox(height: 10),

            // USER.md Card
            _hermesFileTile(
              theme: theme,
              fileName: 'USER.md',
              slotBadge: 'SLOT 2',
              badgeColor: const Color(0xFFFFB300),
              icon: Icons.person_outline_rounded,
              description:
                  'How you like to be spoken to. Your remembered facts are not copied here.',
              metrics: '$userLines lines • ${_hermes.userMd.length} chars',
              content: _hermes.userMd,
              onTap: () => _openMarkdownEditor(
                fileName: 'USER.md',
                title: 'How you like to be spoken to',
                slotBadge: 'SLOT 2',
                initialContent: _hermes.userMd,
                onSave: (val) => _hermes.updateUser(val),
                onReset: () => _hermes.resetUser(),
              ),
            ),
            const SizedBox(height: 10),

            // AGENT.md Card
            _hermesFileTile(
              theme: theme,
              fileName: 'AGENT.md',
              slotBadge: 'SLOT 3',
              badgeColor: const Color(0xFF7C4DFF),
              icon: Icons.smart_toy_outlined,
              description:
                  'Her protocols, and the skills and macros you taught her.',
              metrics: '$agentLines lines • ${_hermes.agentMd.length} chars',
              content: _hermes.agentMd,
              onTap: () => _openMarkdownEditor(
                fileName: 'AGENT.md',
                title: 'Protocols and taught skills',
                slotBadge: 'SLOT 3',
                initialContent: _hermes.agentMd,
                onSave: (val) => _hermes.updateAgent(val),
                onReset: () => _hermes.resetAgent(),
              ),
            ),
            const SizedBox(height: 10),
            const HaleyStarterFilesTile(),
            const SizedBox(height: 16),

            _growthSection(theme),
            const SizedBox(height: 8),
            SizedBox(
              width: double.infinity,
              child: OutlinedButton.icon(
                icon: const Icon(Icons.restore_page_outlined, size: 18),
                label: const Text('Reset personality to default'),
                onPressed: () => _confirmResetHermesAll(),
              ),
            ),

            if (_hermes.evolutionLog.isNotEmpty) ...[
              const SizedBox(height: 14),
              const Divider(height: 16),
              Text(
                'Recent changes',
                style: TextStyle(
                  fontSize: HaleyDesign.small,
                  fontWeight: FontWeight.w800,
                  color: theme.colorScheme.primary,
                ),
              ),
              const SizedBox(height: 6),
              for (final entry in _hermes.evolutionLog.take(3))
                Padding(
                  padding: const EdgeInsets.symmetric(vertical: 2.5),
                  child: Row(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Icon(Icons.commit, size: 14, color: theme.colorScheme.primary),
                      const SizedBox(width: 6),
                      Expanded(
                        child: Text(
                          entry,
                          style: TextStyle(
                            fontSize: HaleyDesign.small,
                            fontFamily: 'monospace',
                            color: theme.colorScheme.onSurfaceVariant,
                          ),
                        ),
                      ),
                    ],
                  ),
                ),
            ],
          ],
        ),
      ),
    );
  }

  Widget _hermesFileTile({
    required ThemeData theme,
    required String fileName,
    required String slotBadge,
    required Color badgeColor,
    required IconData icon,
    required String description,
    required String metrics,
    required String content,
    required VoidCallback onTap,
  }) {
    final snippet = content
        .split('\n')
        .where((l) => l.trim().isNotEmpty && !l.startsWith('#'))
        .take(2)
        .join(' ')
        .trim();

    return InkWell(
      onTap: onTap,
      borderRadius: BorderRadius.circular(8),
      child: Container(
        padding: const EdgeInsets.all(12),
        decoration: BoxDecoration(
          color: theme.colorScheme.surfaceContainerHighest.withValues(alpha: 0.4),
          borderRadius: BorderRadius.circular(8),
          border: Border.all(
            color: badgeColor.withValues(alpha: 0.3),
            width: 0.8,
          ),
        ),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            // The name and its badge at the left, the size at the right; under them when large text needs the row.
            SizedBox(
              width: double.infinity,
              child: Wrap(
                alignment: WrapAlignment.spaceBetween,
                crossAxisAlignment: WrapCrossAlignment.center,
                spacing: 4,
                runSpacing: 4,
                children: [
                  Wrap(
                    spacing: 8,
                    crossAxisAlignment: WrapCrossAlignment.center,
                    children: [
                      Icon(icon, size: 18, color: badgeColor.ink(context)),
                      Text(
                        fileName,
                        style: const TextStyle(
                          fontFamily: 'monospace',
                          fontWeight: FontWeight.w800,
                          fontSize: HaleyDesign.label,
                        ),
                      ),
                      Container(
                        padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 1.5),
                        decoration: BoxDecoration(
                          color: badgeColor.withValues(alpha: 0.12),
                          borderRadius: BorderRadius.circular(4),
                          border: Border.all(color: badgeColor.withValues(alpha: 0.4), width: 0.6),
                        ),
                        child: Text(
                          slotBadge,
                          style: TextStyle(
                            fontSize: HaleyDesign.small,
                            fontWeight: FontWeight.w700,
                            color: badgeColor.ink(context),
                            letterSpacing: 0.5,
                          ),
                        ),
                      ),
                    ],
                  ),
                  Text(
                    metrics,
                    style: TextStyle(
                      fontSize: HaleyDesign.small,
                      color: theme.colorScheme.onSurfaceVariant,
                    ),
                  ),
                ],
              ),
            ),
            const SizedBox(height: 6),
            Text(
              description,
              style: theme.textTheme.bodySmall?.copyWith(
                color: theme.colorScheme.onSurfaceVariant,
                fontSize: HaleyDesign.small,
              ),
            ),
            if (snippet.isNotEmpty) ...[
              const SizedBox(height: 6),
              Container(
                width: double.infinity,
                padding: const EdgeInsets.all(8),
                decoration: BoxDecoration(
                  color: theme.colorScheme.surface.withValues(alpha: 0.6),
                  borderRadius: BorderRadius.circular(6),
                ),
                child: Text(
                  snippet,
                  maxLines: 2,
                  overflow: TextOverflow.ellipsis,
                  style: const TextStyle(
                    fontSize: HaleyDesign.small,
                    fontFamily: 'monospace',
                  ),
                ),
              ),
            ],
            const SizedBox(height: 8),
            Row(
              mainAxisAlignment: MainAxisAlignment.end,
              children: [
                Flexible(child: Text(
                  'View and edit',
                  style: TextStyle(
                    fontSize: HaleyDesign.small,
                    fontWeight: FontWeight.w600,
                    color: theme.colorScheme.primary,
                  ),
                )),
                const SizedBox(width: 4),
                Icon(
                  Icons.arrow_forward_ios_rounded,
                  size: 11,
                  color: theme.colorScheme.primary,
                ),
              ],
            ),
          ],
        ),
      ),
    );
  }

  void _openMarkdownEditor({
    required String fileName,
    required String title,
    required String slotBadge,
    required String initialContent,
    required Future<void> Function(String) onSave,
    required Future<void> Function() onReset,
  }) {
    showModalBottomSheet(
      context: context,
      isScrollControlled: true,
      useSafeArea: true,
      backgroundColor: Theme.of(context).colorScheme.surface,
      shape: const RoundedRectangleBorder(
        borderRadius: BorderRadius.vertical(top: Radius.circular(16)),
      ),
      builder: (ctx) => _HermesMarkdownEditorSheet(
        fileName: fileName,
        title: title,
        slotBadge: slotBadge,
        initialContent: initialContent,
        onSave: onSave,
        onReset: onReset,
      ),
    );
  }

  // Self-evolve that adds (HaleyPersonalityGrowth): learned lines, switches, grow, undo, clear.
  Widget _growthSection(ThemeData theme) {
    final lines = _growth.lines;
    final small = theme.textTheme.bodySmall?.copyWith(color: theme.colorScheme.onSurfaceVariant);
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Text('What she learned about you', style: theme.textTheme.titleSmall),
        const SizedBox(height: 4),
        Text(
          _growth.hasMemory
              ? '${lines.length} line${lines.length == 1 ? '' : 's'}, ${_growth.usedChars} of '
                  '${HaleyPersonalityGrowth.budgetChars} characters. Kept in her encrypted memory; '
                  'older lines are folded away to keep her prompt small.'
              : 'Her encrypted memory is not available here.',
          style: small,
        ),
        for (final l in lines)
          ListTile(
            dense: true,
            contentPadding: EdgeInsets.zero,
            title: Text(l.text, style: const TextStyle(fontSize: HaleyDesign.label)),
            trailing: IconButton(
              tooltip: 'Delete this line',
              icon: const Icon(Icons.delete_outline, size: 18),
              onPressed: () => _confirmGrowth(
                title: 'Delete this line?',
                body: '"${l.text}" will be removed from her personality notes. You can undo it.',
                action: 'Delete',
                run: () => _growth.remove(l),
                done: 'Line deleted.',
              ),
            ),
          ),
        SwitchListTile(
          contentPadding: EdgeInsets.zero,
          title: const Text('Learn from what you tell her'),
          subtitle: const Text('Notices requests like "shorter please" or "call me Sam" and suggests them at the next self-evolve.'),
          value: _growth.learnFromWhatYouTellMe,
          onChanged: (v) => _growth.setLearnFromWhatYouTellMe(v),
        ),
        SwitchListTile(
          contentPadding: EdgeInsets.zero,
          title: const Text('Learn from everyday conversation'),
          subtitle: const Text('Counts how long your requests are, which topics come up and what time of day. '
              'Keeps only the counts, never your words.'),
          value: _growth.learnFromPatterns,
          onChanged: (v) => _growth.setLearnFromPatterns(v),
        ),
        SwitchListTile(
          contentPadding: EdgeInsets.zero,
          title: const Text('Short answers'),
          subtitle: const Text('Off: everything is said in full, however long it is. On: one to three sentences, and long '
              'replies as a short summary; say "give me the details" for the rest.'),
          value: HaleyPhrasing.instance.shortAnswers,
          onChanged: (v) async {
            await HaleyPhrasing.instance.setShortAnswers(v);
            if (mounted) setState(() {});
          },
        ),
        SwitchListTile(
          contentPadding: EdgeInsets.zero,
          title: const Text('Say things in varied ways'),
          subtitle: const Text('Repeated lines are said another way, in her personality, from wordings her '
              'phone model prepares when it is idle. The screen always shows the exact text.'),
          value: HaleyPhrasing.instance.enabled,
          onChanged: (v) async {
            await HaleyPhrasing.instance.setEnabled(v);
            if (mounted) setState(() {});
          },
        ),
        const SizedBox(height: 6),
        SizedBox(
          width: double.infinity,
          child: FilledButton.icon(
            icon: const Icon(Icons.auto_mode_rounded, size: 18),
            label: const Text('Self-evolve: suggest new lines'),
            onPressed: _growth.hasMemory ? _askGrowth : null,
          ),
        ),
        Padding(
          padding: const EdgeInsets.only(top: 4),
          child: Text('Adds what Haley has learned about you to her personality, with your OK. '
              'Nothing is replaced, and every change can be undone.',
              style: TextStyle(fontSize: HaleyDesign.small, color: Theme.of(context).colorScheme.onSurfaceVariant)),
        ),
        const SizedBox(height: 6),
        Row(
          children: [
            Expanded(
              child: OutlinedButton.icon(
                icon: const Icon(Icons.undo, size: 18),
                label: const Text('Undo last evolve'),
                onPressed: _growth.canUndo
                    ? () async {
                        final said = await _growth.undo();
                        if (mounted) ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(said)));
                      }
                    : null,
              ),
            ),
            const SizedBox(width: 8),
            Expanded(
              child: OutlinedButton.icon(
                icon: const Icon(Icons.delete_sweep_outlined, size: 18),
                label: const Text('Clear learned lines'),
                onPressed: lines.isEmpty && !_growth.canUndo && _growth.archive.isEmpty
                    ? null
                    : () => _confirmGrowth(
                          title: 'Clear everything she learned?',
                          body: 'Deletes all ${lines.length} learned line${lines.length == 1 ? '' : 's'}, '
                              'their undo copies and archive, waiting suggestions and conversation counts. '
                              'Your own note edits and remembered facts are not touched. This can not be undone.',
                          action: 'Clear',
                          run: _growth.clearAll,
                          done: 'Learned lines cleared.',
                        ),
              ),
            ),
          ],
        ),
        SizedBox(
          width: double.infinity,
          child: TextButton.icon(
            icon: const Icon(Icons.history, size: 18),
            label: Text('Version history (${_growth.versions.length})'),
            onPressed: _growth.canUndo ? _showGrowthVersions : null,
          ),
        ),
      ],
    );
  }

  /// The last versions of the personality notes, newest first; any can be restored.
  Future<void> _showGrowthVersions() async {
    await showModalBottomSheet<void>(
      context: context,
      isScrollControlled: true,
      builder: (sheet) {
        final versions = _growth.versions;
        final now = DateTime.now();
        return SafeArea(
          child: ConstrainedBox(
            constraints: BoxConstraints(maxHeight: MediaQuery.of(sheet).size.height * 0.75),
            child: ListView(
              shrinkWrap: true,
              padding: const EdgeInsets.all(16),
              children: [
                const Text('Personality versions', style: TextStyle(fontSize: HaleyDesign.headline, fontWeight: FontWeight.bold)),
                const Text('Newest first. Going back saves a new version, so it can be undone too. '
                    'Things you told her to forget are gone from every version.',
                    style: TextStyle(fontSize: HaleyDesign.small)),
                const SizedBox(height: 8),
                for (var i = 0; i < versions.length; i++)
                  ListTile(
                    contentPadding: EdgeInsets.zero,
                    title: Text('${i == 0 ? 'Now' : '$i back'} · ${HaleyPersonalityGrowth.when(versions[i].at, now)}'),
                    subtitle: Text('${versions[i].change}\n${versions[i].lines.length} line'
                        '${versions[i].lines.length == 1 ? '' : 's'}'),
                    isThreeLine: true,
                    trailing: i == 0
                        ? null
                        : TextButton(
                            child: const Text('Restore'),
                            onPressed: () async {
                              final said = await _growth.restore(i);
                              if (sheet.mounted) Navigator.of(sheet).pop();
                              if (mounted) ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(said)));
                            },
                          ),
                  ),
              ],
            ),
          ),
        );
      },
    );
  }

  Future<void> _askGrowth() async {
    final p = await _growth.propose();
    if (!mounted) return;
    if (p.isEmpty) {
      ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(p.readBack)));
      return;
    }
    await showDialog<void>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('Add to her personality notes?'),
        content: SingleChildScrollView(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              if (p.added.isNotEmpty) const Text('New lines:'),
              for (final l in p.added) Text('+ ${l.text}'),
              if (p.folded.isNotEmpty) ...[
                const SizedBox(height: 8),
                const Text('Replaced or archived to keep the notes short:'),
                for (final l in p.folded) Text('- ${l.text}'),
              ],
              const SizedBox(height: 8),
              const Text('Your own edits stay. You can undo this.'),
            ],
          ),
        ),
        actions: [
          TextButton(onPressed: () => Navigator.of(ctx).pop(), child: const Text('Cancel')),
          FilledButton(
            onPressed: () async {
              Navigator.of(ctx).pop();
              final err = await _growth.apply(p);
              if (mounted) {
                ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(err ?? 'Saved.')));
              }
            },
            child: const Text('Save'),
          ),
        ],
      ),
    );
  }

  void _confirmGrowth({
    required String title,
    required String body,
    required String action,
    required Future<String?> Function() run,
    required String done,
  }) {
    showDialog<void>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: Text(title),
        content: Text(body),
        actions: [
          TextButton(onPressed: () => Navigator.of(ctx).pop(), child: const Text('Cancel')),
          FilledButton(
            style: FilledButton.styleFrom(backgroundColor: Theme.of(context).colorScheme.error),
            onPressed: () async {
              Navigator.of(ctx).pop();
              final err = await run();
              if (mounted) ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(err ?? done)));
            },
            child: Text(action),
          ),
        ],
      ),
    );
  }

  void _confirmResetHermesAll() {
    showDialog(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('Reset personality to default?'),
        content: const Text(
          'Her soul, owner and skills notes go back to the defaults, and every line she learned is '
          'deleted, including your own edits to these notes. Your remembered facts are not touched. '
          'This can not be undone.',
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.of(ctx).pop(),
            child: const Text('Cancel'),
          ),
          FilledButton(
            onPressed: () async {
              Navigator.of(ctx).pop();
              await _hermes.resetAll();
              final err = await _growth.clearAll();
              if (mounted) {
                ScaffoldMessenger.of(context).showSnackBar(
                  SnackBar(content: Text(err ?? 'Personality reset to default.')),
                );
                setState(() {});
              }
            },
            child: const Text('Reset'),
          ),
        ],
      ),
    );
  }
}

class _HermesMarkdownEditorSheet extends StatefulWidget {
  final String fileName;
  final String title;
  final String slotBadge;
  final String initialContent;
  final Future<void> Function(String) onSave;
  final Future<void> Function() onReset;

  const _HermesMarkdownEditorSheet({
    required this.fileName,
    required this.title,
    required this.slotBadge,
    required this.initialContent,
    required this.onSave,
    required this.onReset,
  });

  @override
  State<_HermesMarkdownEditorSheet> createState() =>
      _HermesMarkdownEditorSheetState();
}

class _HermesMarkdownEditorSheetState
    extends State<_HermesMarkdownEditorSheet> {
  late final TextEditingController _controller;
  bool _saving = false;

  @override
  void initState() {
    super.initState();
    _controller = TextEditingController(text: widget.initialContent);
    _controller.addListener(() => setState(() {}));
  }

  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final text = _controller.text;
    final lines = text.split('\n').length;
    final chars = text.length;

    return DefaultTabController(
      length: 2,
      child: Scaffold(
        appBar: AppBar(
          leading: IconButton(
            tooltip: 'Close',
            icon: const Icon(Icons.close),
            onPressed: () => Navigator.of(context).pop(),
          ),
          title: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Row(
                children: [
                  Text(
                    widget.fileName,
                    style: const TextStyle(
                      fontFamily: 'monospace',
                      fontWeight: FontWeight.w800,
                      fontSize: HaleyDesign.title,
                    ),
                  ),
                  const SizedBox(width: 8),
                  Container(
                    padding: const EdgeInsets.symmetric(
                        horizontal: 6, vertical: 2),
                    decoration: BoxDecoration(
                      color: theme.colorScheme.primary.withValues(alpha: 0.15),
                      borderRadius: BorderRadius.circular(4),
                    ),
                    child: Text(
                      widget.slotBadge,
                      style: TextStyle(
                        fontSize: HaleyDesign.small,
                        fontWeight: FontWeight.w700,
                        color: theme.colorScheme.primary,
                      ),
                    ),
                  ),
                ],
              ),
              Text(
                widget.title,
                style: theme.textTheme.bodySmall?.copyWith(fontSize: HaleyDesign.small),
              ),
            ],
          ),
          bottom: const TabBar(
            tabs: [
              Tab(icon: Icon(Icons.edit_note, size: 18), text: 'Edit Markdown'),
              Tab(icon: Icon(Icons.preview_outlined, size: 18), text: 'Rendered Preview'),
            ],
          ),
        ),
        body: Column(
          children: [
            Padding(
              padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 6),
              child: Row(
                children: [
                  Text(
                    '$lines lines • $chars chars',
                    style: TextStyle(
                      fontSize: HaleyDesign.small,
                      fontFamily: 'monospace',
                      color: theme.colorScheme.onSurfaceVariant,
                    ),
                  ),
                  const Spacer(),
                  TextButton.icon(
                    style: TextButton.styleFrom(
                      padding: const EdgeInsets.symmetric(horizontal: 8),
                      minimumSize: Size.zero,
                      tapTargetSize: MaterialTapTargetSize.shrinkWrap,
                    ),
                    icon: const Icon(Icons.restore, size: 14),
                    label: const Text('Reset File', style: TextStyle(fontSize: HaleyDesign.small)),
                    onPressed: () async {
                      await widget.onReset();
                      if (context.mounted) {
                        Navigator.of(context).pop();
                        ScaffoldMessenger.of(context).showSnackBar(
                          SnackBar(content: Text('Reset ${widget.fileName} to default template')),
                        );
                      }
                    },
                  ),
                ],
              ),
            ),
            const Divider(height: 1),
            Expanded(
              child: TabBarView(
                children: [
                  // Tab 1: Edit
                  Padding(
                    padding: const EdgeInsets.all(12),
                    child: TextField(
                      controller: _controller,
                      maxLines: null,
                      expands: true,
                      style: const TextStyle(
                        fontFamily: 'monospace',
                        fontSize: HaleyDesign.label,
                        height: 1.4,
                      ),
                      decoration: const InputDecoration(
                        border: InputBorder.none,
                        hintText: 'Enter markdown content...',
                      ),
                    ),
                  ),
                  // Tab 2: Rendered Preview
                  SingleChildScrollView(
                    padding: const EdgeInsets.all(16),
                    child: MarkdownBody(
                      data: text,
                      selectable: true,
                      styleSheet: MarkdownStyleSheet.fromTheme(theme).copyWith(
                        code: const TextStyle(fontFamily: 'monospace'),
                      ),
                    ),
                  ),
                ],
              ),
            ),
            const Divider(height: 1),
            SafeArea(
              child: Padding(
                padding: const EdgeInsets.all(12),
                child: SizedBox(
                  width: double.infinity,
                  child: FilledButton.icon(
                    icon: _saving
                        ? const SizedBox(
                            width: 16,
                            height: 16,
                            child: CircularProgressIndicator(strokeWidth: 2),
                          )
                        : const Icon(Icons.save_outlined),
                    label: Text(_saving ? 'Saving...' : 'Save Changes to ${widget.fileName}'),
                    onPressed: _saving
                        ? null
                        : () async {
                            setState(() => _saving = true);
                            await widget.onSave(_controller.text);
                            if (context.mounted) {
                              Navigator.of(context).pop();
                              ScaffoldMessenger.of(context).showSnackBar(
                                SnackBar(
                                  content: Text('Saved changes to ${widget.fileName}'),
                                  duration: const Duration(seconds: 2),
                                ),
                              );
                            }
                          },
                  ),
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }
}



/// One voice picker for every voice Haley can speak with. Offline voices run on the phone;
/// the Haley studio voices are marked "online only" and can be picked only when the app is
/// allowed online. If an online voice cannot play, Haley speaks with the offline voice.
class _HaleyVoicePicker extends StatefulWidget {
  const _HaleyVoicePicker();
  @override
  State<_HaleyVoicePicker> createState() => _HaleyVoicePickerState();
}

class _HaleyVoicePickerState extends State<_HaleyVoicePicker> {
  static const _native = MethodChannel('com.local.haley/local_voice');
  List<Map<Object?, Object?>> _offline = const [];
  String? _selected, _onlineName;

  @override
  void initState() {
    super.initState();
    _load();
  }

  Future<void> _load() async {
    try {
      final raw = await _native.invokeListMethod<Object?>('voices') ?? const [];
      final voices = raw.whereType<Map<Object?, Object?>>().toList();
      if (!mounted) return;
      final settings = SettingsService.instance;
      final offlinePick = voices.firstWhere((v) => v['selected'] == true,
          orElse: () => const {})['id'] as String?;
      setState(() {
        _offline = voices;
        _onlineName = settings.onlineAllowed && settings.onlineVoiceSelected ? EdgeTtsService.nameOf(settings.jarvisNeuralVoice) : null;
        _selected = _onlineName == null ? offlinePick : null;
      });
    } on MissingPluginException {
      // Builds without the local voice keep the static description.
    } on PlatformException {
      // Leave the picker empty rather than break settings.
    }
  }

  Future<void> _pick(String? id) async {
    if (id == null) return;
    final settings = SettingsService.instance;
    final ok = await _native.invokeMethod<bool>('setVoice', id) ?? false;
    if (!ok) return;
    await settings.setOnlineVoiceSelected(false);
    if (mounted) {
      setState(() {
        _selected = id;
        _onlineName = null;
      });
    }
  }

  Future<void> _test() async {
    await VoiceService.instance.speak(
        "Hello, I'm Haley. I opened your workbook and set cell B7 to 125.");
  }

  @override
  Widget build(BuildContext context) {
    if (_offline.isEmpty) return const SizedBox.shrink();
    final theme = Theme.of(context);
    final kokoroMissing = _offline.any((v) => v['available'] != true);
    final muted = theme.colorScheme.onSurfaceVariant;
    return Padding(
      padding: const EdgeInsets.fromLTRB(16, 0, 16, 12),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Expanded(
                child: DropdownButtonFormField<String>(
                  key: ValueKey(_onlineName),
                  initialValue: _selected,
                  isExpanded: true,
                  hint: Text('${_onlineName ?? 'An online voice'}, online', overflow: TextOverflow.ellipsis),
                  items: [
                    for (final v in _offline)
                      DropdownMenuItem<String>(
                        value: v['id'] as String,
                        enabled: v['available'] == true,
                        child: Text(v['label'] as String, overflow: TextOverflow.ellipsis),
                      ),
                  ],
                  onChanged: _pick,
                ),
              ),
              const SizedBox(width: 10),
              IconButton.filledTonal(
                tooltip: 'Test voice',
                icon: const Icon(Icons.volume_up_rounded),
                onPressed: _test,
              ),
            ],
          ),
          ListTile(
            contentPadding: EdgeInsets.zero,
            dense: true,
            leading: const Icon(Icons.hub_outlined),
            title: const Text('Online voices'),
            subtitle: Text(_onlineName == null ? 'Choose one in Connected accounts' : '$_onlineName is speaking. Pick a voice above to go back to the phone'),
            trailing: const Icon(Icons.chevron_right),
            onTap: () async {
              await HaleyConnectedAccountsScreen.open(context, at: 'extra:voice');
              await _load();
            },
          ),
          if (kokoroMissing)
            Padding(
              padding: const EdgeInsets.only(top: 4),
              child: Text(
                'The richer offline voices need the Kokoro voice files in the Haley models folder.',
                style: theme.textTheme.bodySmall?.copyWith(color: muted),
              ),
            ),
        ],
      ),
    );
  }
}
