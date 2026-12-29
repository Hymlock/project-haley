import '../../theme/haley_look.dart';
import '../../theme/app_theme.dart';
import 'package:flutter/material.dart';

import '../../services/personality_service.dart';
import '../../services/settings_service.dart';
import '../../services/haley_move.dart';
import '../../widgets/glass_widgets.dart';
import '../../widgets/haley_tools_card.dart';
import '../../widgets/haley_about_card.dart';
import '../../widgets/haley_motion.dart';
import '../../widgets/haley_rows.dart';
import 'haley_settings_index.dart';
import 'haley_link_tile.dart';

/// Settings: one page, grouped by what the owner is looking for, and one search over every
/// setting Haley has (haley_settings_index.dart), whichever page it lives on.
class SettingsScreen extends StatefulWidget {
  const SettingsScreen({super.key, this.search = ''});
  final String search;

  @override
  State<SettingsScreen> createState() => _SettingsScreenState();
}

class _SettingsScreenState extends State<SettingsScreen> {
  final _settings = SettingsService.instance;
  final _page = GlobalKey();

  @override
  void initState() {
    super.initState();
    PersonalityService.instance.init().then((_) {
      if (mounted) setState(() {});
    });

    _settings.addListener(_onSettingsChanged);
    PersonalityService.instance.addListener(_onSettingsChanged);
  }

  @override
  void dispose() {
    _search.dispose();
    _settings.removeListener(_onSettingsChanged);
    PersonalityService.instance.removeListener(_onSettingsChanged);
    super.dispose();
  }

  void _onSettingsChanged() {
    if (mounted) setState(() {});
  }

  late final _search = TextEditingController(text: widget.search);

  Future<void> _open(HaleySetting setting) async {
    final screen = setting.open(context);
    if (screen != null) {
      await Navigator.of(context).push<void>(MaterialPageRoute(builder: (_) => screen));
      _onSettingsChanged();
      return;
    }
    // It is on this page: put the search away and go to it.
    FocusScope.of(context).unfocus();
    setState(_search.clear);
    await WidgetsBinding.instance.endOfFrame;
    final page = _page.currentContext;
    if (page != null && page.mounted) await bringSettingIntoView(page, setting.title);
  }

  /// A row that opens the page called [title] in the index.
  Widget _goes(String title, String detail, {(IconData, String)? state}) {
    final setting = haleySettings.firstWhere((s) => s.page && s.title == title);
    return HaleyRow(mark: setting.place.icon, title: title, detail: detail, state: state, onTap: () => _open(setting));
  }

  @override
  Widget build(BuildContext context) {
    final query = _search.text.trim();
    final found = findHaleySettings(query);
    return Scaffold(
      appBar: AppBar(title: const Text('Settings')),
      body: SafeArea(
        child: Column(
          children: [
            Padding(
              padding: const EdgeInsets.fromLTRB(HaleyDesign.gutter, 12, HaleyDesign.gutter, 8),
              child: TextField(
                key: const ValueKey('settings-search'),
                controller: _search,
                onChanged: (_) => setState(() {}),
                textInputAction: TextInputAction.search,
                decoration: InputDecoration(
                  hintText: 'Search every setting',
                  prefixIcon: const Icon(Icons.search),
                  suffixIcon: query.isEmpty ? null : IconButton(
                    tooltip: 'Clear search',
                    icon: const Icon(Icons.close),
                    onPressed: () => setState(_search.clear),
                  ),
                ),
              ),
            ),
            Expanded(
              child: ListView(
                key: query.isEmpty ? _page : const ValueKey('settings-found'),
                keyboardDismissBehavior: ScrollViewKeyboardDismissBehavior.onDrag,
                padding: const EdgeInsets.fromLTRB(HaleyDesign.gutter, 12, HaleyDesign.gutter, 40),
                children: query.isEmpty ? _groups() : [
                  Semantics(
                    liveRegion: true,
                    child: Padding(
                      padding: const EdgeInsets.fromLTRB(4, 0, 4, 12),
                      child: HaleySmall(found.isEmpty ? 'No matching settings. Try “voice” or “theme”.'
                          : found.length == 1 ? '1 setting' : '${found.length} settings'),
                    ),
                  ),
                  if (found.isNotEmpty)
                    HaleyGroup(title: 'Found', rows: [
                      for (final s in found)
                        HaleyArrives(
                          key: ValueKey('found-${s.title}-${s.place.name}'),
                          child: HaleyRow(mark: s.place.icon, title: s.title, detail: s.page ? '' : s.place.name, onTap: () => _open(s)),
                        ),
                    ]),
                ],
              ),
            ),
          ],
        ),
      ),
    );
  }

  List<Widget> _groups() {
    final s = _settings;
    final model = s.connected(s.provider) ? '${SettingsService.providers[s.provider]?.label ?? s.provider}, ${s.model}' : 'No online model is connected';
    Widget inset(Widget child) => Padding(padding: const EdgeInsets.symmetric(horizontal: HaleyGrid.edge, vertical: 6), child: child);
    return [
      HaleyGroup(title: 'Voice and hearing', rows: [
        _goes('Voice and models', 'The voice she speaks with, and how it sounds'),
        _goes('Wake phrase', 'Hearing her name, listening while locked, interrupting her'),
        _goes('Voice check', 'Is everything her voice needs in place'),
      ]),
      HaleyGroup(title: 'Models and answers', rows: [
        _goes('Model selection', 'Which model does each job, on the phone or online', state: (Icons.psychology_outlined, model)),
        _goes('Model Vault', 'Download or bring in offline models'),
        inset(Column(children: [
          GlassSliderRow(
            label: 'Creativity',
            value: s.temperature,
            min: 0,
            max: 2,
            divisions: 20,
            displayValue: s.temperature.toStringAsFixed(1),
            onChanged: s.setTemperature,
          ),
          GlassSliderRow(
            label: 'Reply limit (tokens)',
            value: s.maxTokens.toDouble(),
            min: 256,
            max: 4096,
            divisions: 15,
            displayValue: s.maxTokens.toString(),
            onChanged: (v) => s.setMaxTokens(v.round()),
          ),
        ])),
        HaleySwitchRow('Send system prompt', s.useSystemPrompt, s.setUseSystemPrompt, detail: 'Helps the model understand phone actions', inset: HaleyGrid.edge),
      ]),
      HaleyGroup(title: 'Who she is and what she knows', rows: [
        _goes('Personality', 'How she talks, and her own notes about you', state: (Icons.face_outlined, '${PersonalityService.instance.archetypeLabel} style')),
        _goes('What she remembers', 'See, correct or forget it'),
        _goes('Memory, privacy and backup', 'Privacy mode, asking first, search and clearing'),
        _goes('Speaking up on her own', 'Scheduled nudges and commute warnings'),
      ]),
      HaleyGroup(title: 'Accounts and permissions', rows: [
        const HaleyLinkTile(),
        _goes('Connected accounts', 'Email, Google, chat apps, AI services and your home'),
        _goes('Permissions and switches', 'Every Android permission and what she may do'),
      ]),
      HaleyGroup(title: 'Doing things', rows: [
        _goes('Workflows and taught skills', 'Routines she runs, and steps you teach her by showing'),
        _goes('Phone tools', 'Files, the floating bubble, anti-theft watch and extras'),
        _goes('Sensors', 'Readings, charts, patterns and alerts'),
        inset(Column(children: [
          GlassSliderRow(
            label: 'Most steps in one task',
            value: s.maxSteps.toDouble(),
            min: 3,
            max: 40,
            divisions: 37,
            displayValue: '${s.maxSteps} steps',
            onChanged: (v) => s.setMaxSteps(v.round()),
          ),
          GlassSliderRow(
            label: 'Longest pause between steps',
            value: s.stepDelayMs.toDouble(),
            min: 200,
            max: 5000,
            divisions: 24,
            displayValue: '${(s.stepDelayMs / 1000).toStringAsFixed(1)}s',
            onChanged: (v) => s.setStepDelayMs(v.round()),
          ),
        ])),
        HaleySwitchRow('Replay taught skills', s.skillsEnabled, s.setSkillsEnabled, detail: 'Runs a skill you taught her step by step, without the model', inset: HaleyGrid.edge),
        HaleySwitchRow('Speak task progress', s.voiceFeedback, s.setVoiceFeedback, detail: 'Haley says what each step did and the result', inset: HaleyGrid.edge),
      ]),
      const HaleyGroup(title: 'Haley tools', rows: [HaleyToolsCard()]),
      HaleyGroup(title: 'Appearance', rows: [
        inset(_lookChooser()),
        inset(Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            const Text('Light or dark', style: TextStyle(fontSize: HaleyDesign.label, fontWeight: FontWeight.w700)),
            const SizedBox(height: 4),
            const HaleySmall('System follows your phone. Light or Dark overrides it, whichever look is chosen above.'),
            const SizedBox(height: 12),
            Row(
              children: [
                Expanded(
                  child: _themeOption(
                    mode: ThemeMode.system,
                    label: 'System',
                    icon: Icons.brightness_auto_rounded,
                  ),
                ),
                const SizedBox(width: 8),
                Expanded(
                  child: _themeOption(
                    mode: ThemeMode.light,
                    label: 'Light',
                    icon: Icons.light_mode_rounded,
                  ),
                ),
                const SizedBox(width: 8),
                Expanded(
                  child: _themeOption(
                    mode: ThemeMode.dark,
                    label: 'Dark',
                    icon: Icons.dark_mode_rounded,
                  ),
                ),
              ],
            ),
          ],
        )),
      ]),
      HaleyGroup(title: 'Keep her safe', rows: [
        _goes('Backup and restore', 'Workflows, memory and settings in one locked file'),
        if (HaleyMove.ready) _goes('Bring my Haley over', 'Everything she knows, to or from another copy of Haley'),
      ]),
      const HaleyGroup(title: 'About Haley', rows: [HaleyAboutCard()]),
    ];
  }

  /// Haley classic or the phone's own theme (HaleyLook), plus learning from the home screen.
  Widget _lookChooser() {
    final look = HaleyLook.instance;
    return ListenableBuilder(
      listenable: look,
      builder: (context, _) => Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          const Text('Look', style: TextStyle(fontSize: HaleyDesign.label, fontWeight: FontWeight.w700)),
          const SizedBox(height: 8),
          RadioGroup<bool>(
            groupValue: look.matchPhone,
            onChanged: (v) => look.setMatchPhone(v ?? false),
            child: Column(
              children: [
                RadioListTile<bool>(
                  contentPadding: EdgeInsets.zero,
                  value: false,
                  title: const Text('Haley classic'),
                  subtitle: const Text('Haley’s cyan display and her own colours.'),
                  secondary: _swatch(HaleyLook.classicAccent),
                ),
                RadioListTile<bool>(
                  contentPadding: EdgeInsets.zero,
                  value: true,
                  title: const Text("Match my phone's theme"),
                  subtitle: Text(look.phoneHasPalette || look.hasLearned
                      ? 'Uses the colours your phone’s theme and wallpaper set.'
                      : 'This phone does not share its theme colours with apps. '
                          'Learn from the home screen below instead.'),
                  secondary: _swatch(look.matchPhone ? look.accent : HaleyLook.readableOnDark(look.seed)),
                ),
              ],
            ),
          ),
          Wrap(
            spacing: 8,
            children: [
              OutlinedButton.icon(
                icon: const Icon(Icons.wallpaper_rounded, size: 18),
                label: const Text('Learn from my home screen'),
                onPressed: _confirmLearnLook,
              ),
              if (look.hasLearned)
                TextButton(onPressed: look.clearLearned, child: const Text('Forget learned colours')),
            ],
          ),
        ],
      ),
    );
  }

  Widget _swatch(Color c) => Container(
        width: 22,
        height: 22,
        decoration: BoxDecoration(
          color: c,
          shape: BoxShape.circle,
          boxShadow: [BoxShadow(color: c.withValues(alpha: 0.6), blurRadius: 8)],
        ),
      );

  Future<void> _confirmLearnLook() async {
    final ok = await showDialog<bool>(
      context: context,
      builder: (d) => AlertDialog(
        title: const Text('Learn from my home screen?'),
        content: const Text('Haley goes to your home screen, takes one picture of it with screen control, '
            'and keeps only two colours from it. The picture is not saved. Then she uses '
            '"Match my phone’s theme" with those colours.'),
        actions: [
          TextButton(onPressed: () => Navigator.pop(d, false), child: const Text('Cancel')),
          FilledButton(onPressed: () => Navigator.pop(d, true), child: const Text('Go ahead')),
        ],
      ),
    );
    if (ok != true) return;
    final said = await HaleyLook.instance.learnFromHomeScreen();
    if (mounted) ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(said)));
  }

  Widget _themeOption({
    required ThemeMode mode,
    required String label,
    required IconData icon,
  }) {
    final isSelected = _settings.themeMode == mode;
    final theme = Theme.of(context);

    return Semantics(selected: isSelected, button: true, child: InkWell(
      borderRadius: BorderRadius.circular(HaleyDesign.radius),
      onTap: () => _settings.setThemeMode(mode),
      child: AnimatedContainer(
        duration: HaleyDesign.motion(context),
        padding: const EdgeInsets.symmetric(vertical: 12),
        decoration: BoxDecoration(
          // Fainter on a light page, where the name over it is drawn in the same colour.
          color: isSelected
              ? theme.colorScheme.primary.withValues(alpha: theme.brightness == Brightness.dark ? 0.20 : 0.12)
              : theme.colorScheme.onSurface.withValues(alpha: 0.04),
          borderRadius: BorderRadius.circular(HaleyDesign.radius),
          border: Border.all(
            color: isSelected
                ? theme.colorScheme.primary.withValues(alpha: 0.6)
                : theme.colorScheme.onSurface.withValues(alpha: 0.10),
            width: isSelected ? 1.4 : 1.0,
          ),
        ),
        child: Column(
          children: [
            Icon(
              icon,
              size: 20,
              color: isSelected ? theme.colorScheme.primary : theme.colorScheme.onSurfaceVariant,
            ),
            const SizedBox(height: 6),
            Text(
              label,
              style: TextStyle(
                fontSize: HaleyDesign.small,
                fontWeight: isSelected ? FontWeight.w700 : FontWeight.w500,
                color: isSelected ? theme.colorScheme.primary : theme.colorScheme.onSurface,
              ),
            ),
          ],
        ),
      ),
    ));
  }
}
