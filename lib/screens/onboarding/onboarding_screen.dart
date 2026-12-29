import 'package:flutter/material.dart';

import '../../widgets/haley_symbol.dart';
import '../settings/haley_model_vault_screen.dart';
import '../../services/haley_move.dart';
import '../settings/haley_move_screen.dart';
import '../settings/haley_service_sheet.dart';
import '../settings/permission_setup_screen.dart';

import '../../services/screen_automation_service.dart';
import '../../services/haley_service_setup.dart';
import '../../services/settings_service.dart';
import '../../theme/app_theme.dart';
import '../../theme/haley_look.dart';

/// Multi-page first-run guide: welcome, accessibility setup, AI provider
/// setup and runtime permissions.
class OnboardingScreen extends StatefulWidget {
  final VoidCallback onFinished;
  const OnboardingScreen({super.key, required this.onFinished});

  @override
  State<OnboardingScreen> createState() => _OnboardingScreenState();
}

class _OnboardingScreenState extends State<OnboardingScreen>
    with WidgetsBindingObserver {
  final _pageController = PageController();
  final _automation = ScreenAutomationService.instance;
  final _settings = SettingsService.instance;

  static const _connectedSetup = bool.fromEnvironment('HALEY_CONNECTED_SETUP');
  // The permission page that was here is the setup walkthrough's job, opened right after
  // (UI audit, Dec 9: the same switches were asked twice).
  int get _lastPage => _connectedSetup ? 2 : 0;

  int _page = 0;
  bool _serviceEnabled = false;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    if (_connectedSetup) _refreshServiceState();
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    _pageController.dispose();
    super.dispose();
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (_connectedSetup && state == AppLifecycleState.resumed) {
      _refreshServiceState();
    }
  }

  Future<void> _refreshServiceState() async {
    final enabled = await _automation.isServiceEnabled();
    if (mounted) setState(() => _serviceEnabled = enabled);
  }

  void _next() {
    if (_page < _lastPage) {
      if (MediaQuery.disableAnimationsOf(context)) {
        _pageController.jumpToPage(_page + 1);
        return;
      }
      _pageController.nextPage(
        duration: const Duration(milliseconds: 300),
        curve: Curves.easeOutCubic,
      );
    } else {
      _finish();
    }
  }

  bool _finishing = false;

  Future<void> _finish() async {
    if (_finishing) return;
    _finishing = true;
    try {
      await _guideSetup();
    } finally {
      _finishing = false;
    }
  }

  Future<void> _guideSetup() async {
    // First run walks straight on: permissions (Haley turns most on herself once her shell is
    // paired), then her models, found on the phone or downloaded (owner, Dec 8).
    await Navigator.of(context).push<void>(MaterialPageRoute<void>(builder: (_) => const PermissionSetupScreen()));
    if (!mounted) return;
    await Navigator.of(context).push<void>(MaterialPageRoute<void>(builder: (_) => const HaleyModelVaultScreen(autoScan: true)));
    if (!mounted) return;
    await _settings.setOnboardingComplete(true);
    if (mounted) widget.onFinished();
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return Scaffold(
      body: SafeArea(
        child: Column(
          children: [
            Padding(
              padding: const EdgeInsets.fromLTRB(24, 20, 24, 0),
              child: Row(
                children: [
                  ...List.generate(
                    _lastPage + 1,
                    (i) => Expanded(
                      child: AnimatedContainer(
                        duration: HaleyDesign.motion(context),
                        height: 4,
                        margin: const EdgeInsets.symmetric(horizontal: 3),
                        decoration: BoxDecoration(
                          color: i <= _page
                              ? theme.colorScheme.primary
                              : theme.colorScheme.outline.withValues(
                                  alpha: 0.4,
                                ),
                          borderRadius: BorderRadius.circular(2),
                        ),
                      ),
                    ),
                  ),
                ],
              ),
            ),
            Expanded(
              child: PageView(
                controller: _pageController,
                physics: const NeverScrollableScrollPhysics(),
                onPageChanged: (i) => setState(() => _page = i),
                children: [
                  _welcomePage(theme),
                  if (_connectedSetup) _accessibilityPage(theme),
                  if (_connectedSetup) _aiPage(theme),
                ],
              ),
            ),
            Padding(
              padding: const EdgeInsets.all(24),
              child: OverflowBar(
                alignment: MainAxisAlignment.spaceBetween,
                children: [
                  if (_page > 0)
                    TextButton(
                      onPressed: () => MediaQuery.disableAnimationsOf(context)
                          ? _pageController.jumpToPage(_page - 1)
                          : _pageController.previousPage(
                        duration: const Duration(milliseconds: 300),
                        curve: Curves.easeOutCubic,
                      ),
                      child: const Text('Back'),
                    ),
                  if (_page == 0) const SizedBox.shrink(),
                  FilledButton(
                    onPressed: _next,
                    child: Text(
                      _page == _lastPage ? 'Get Started' : 'Continue',
                    ),
                  ),
                ],
              ),
            ),
          ],
        ),
      ),
    );
  }

  Widget _pageShell(
    ThemeData theme, {
    required IconData icon,
    Widget? mark,
    required String title,
    required String subtitle,
    required List<Widget> children,
  }) {
    return SingleChildScrollView(
      padding: const EdgeInsets.fromLTRB(24, 16, 24, 12),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          mark ?? Container(
            width: 64,
            height: 64,
            decoration: BoxDecoration(
              color: theme.colorScheme.primary.withValues(alpha: 0.14),
              borderRadius: BorderRadius.circular(HaleyDesign.radius),
            ),
            child: Icon(icon, size: 32, color: theme.colorScheme.primary),
          ),
          const SizedBox(height: 20),
          Text(
            title,
            style: theme.textTheme.headlineSmall?.copyWith(
              fontWeight: FontWeight.w800,
              letterSpacing: -0.5,
            ),
          ),
          const SizedBox(height: 8),
          Text(
            subtitle,
            style: theme.textTheme.bodyMedium?.copyWith(
              color: theme.colorScheme.onSurfaceVariant,
              height: 1.5,
            ),
          ),
          const SizedBox(height: 24),
          ...children,
        ],
      ),
    );
  }

  Widget _welcomePage(ThemeData theme) => _pageShell(
    theme,
    icon: Icons.record_voice_over_rounded,
    mark: ClipRRect(
      borderRadius: BorderRadius.circular(HaleyDesign.radius),
      child: AspectRatio(
        aspectRatio: 2.1,
        child: Image.asset(
          'assets/images/haley_welcome.png',
          fit: BoxFit.cover,
          cacheWidth: 900,
          alignment: const Alignment(0.2, -0.45),
          excludeFromSemantics: true,
          errorBuilder: (_, _, _) => const Center(child: HaleySymbol(size: 84)),
        ),
      ),
    ),
    title: 'Meet Haley',
    subtitle:
        'Your voice assistant. Once her voice and models are set up, she works offline. No account needed.',
    children: [
      _featureRow(
        theme,
        Icons.mic_none,
        'Say "Haley"',
        'Choose when Haley can listen, even with the screen off.',
      ),
      _featureRow(
        theme,
        Icons.image_outlined,
        'Local images',
        'Create pictures on your phone and choose where to save a copy.',
      ),
      _featureRow(
        theme,
        Icons.lock_outline,
        'Private memory',
        'Haley asks before saving or forgetting a personal fact.',
      ),
      if (HaleyMove.ready) Align(
        alignment: Alignment.centerLeft,
        child: TextButton.icon(
          icon: const Icon(Icons.move_up_rounded),
          label: const Text('Transfer Haley from another phone'),
          onPressed: () => HaleyMoveScreen.open(context, arriving: true),
        ),
      ),
    ],
  );

  Widget _featureRow(
    ThemeData theme,
    IconData icon,
    String title,
    String body,
  ) {
    final isDark = theme.brightness == Brightness.dark;
    return Container(
      margin: const EdgeInsets.only(bottom: 12),
      padding: const EdgeInsets.all(12),
      decoration: BoxDecoration(
        color: isDark
            ? Colors.white.withValues(alpha: 0.05)
            : Colors.black.withValues(alpha: 0.03),
        borderRadius: BorderRadius.circular(HaleyDesign.radius),
        border: Border.all(
          color: theme.colorScheme.primary.withValues(alpha: 0.20),
          width: 1.0,
        ),
      ),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Container(
            padding: const EdgeInsets.all(8),
            decoration: BoxDecoration(
              color: theme.colorScheme.primary.withValues(alpha: 0.14),
              borderRadius: BorderRadius.circular(HaleyDesign.radius),
            ),
            child: Icon(icon, size: 20, color: theme.colorScheme.primary),
          ),
          const SizedBox(width: 12),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  title,
                  style: theme.textTheme.titleSmall?.copyWith(
                    fontWeight: FontWeight.w700,
                    letterSpacing: 0.2,
                  ),
                ),
                const SizedBox(height: 3),
                Text(
                  body,
                  style: theme.textTheme.bodySmall?.copyWith(
                    color: theme.colorScheme.onSurfaceVariant,
                    height: 1.35,
                  ),
                ),
              ],
            ),
          ),
        ],
      ),
    );
  }

  Widget _accessibilityPage(ThemeData theme) => FutureBuilder<bool>(
    future: _automation.isAccessibilityPackaged(),
    builder: (context, snapshot) {
      if (snapshot.data == true) return _packagedAccessibilityPage(theme);
      return _pageShell(
        theme,
        icon: Icons.accessibility_new_outlined,
        title: 'Screen control',
        subtitle: 'This build does not offer screen control. Android settings cannot add it.',
        children: const [],
      );
    },
  );

  Widget _packagedAccessibilityPage(ThemeData theme) {
    return _pageShell(
      theme,
      icon: Icons.accessibility_new_outlined,
      title: 'Enable screen control',
      subtitle:
          'Haley uses the Android accessibility service. '
          'This is what lets it read the screen and tap buttons for you.',
      children: [
        Card(
          child: Padding(
            padding: const EdgeInsets.all(16),
            child: Row(
              children: [
                Icon(
                  _serviceEnabled
                      ? Icons.check_circle
                      : Icons.radio_button_unchecked,
                  color: _serviceEnabled ? AppTheme.success.ink(context) : AppTheme.danger.ink(context),
                ),
                const SizedBox(width: 12),
                Expanded(
                  child: Text(
                    _serviceEnabled
                        ? 'Haley Screen Control is enabled'
                        : 'Haley Screen Control is OFF',
                    style: theme.textTheme.titleSmall?.copyWith(
                      fontWeight: FontWeight.w600,
                    ),
                  ),
                ),
                IconButton(
                  tooltip: 'Re-check',
                  onPressed: _refreshServiceState,
                  icon: const Icon(Icons.refresh),
                ),
              ],
            ),
          ),
        ),
        const SizedBox(height: 16),
        FilledButton.icon(
          onPressed: () => _automation.openAccessibilitySettings(),
          icon: const Icon(Icons.settings_accessibility),
          label: const Text('Open Accessibility Settings'),
        ),
        const SizedBox(height: 10),
      ],
    );
  }

  Widget _aiPage(ThemeData theme) {
    return _pageShell(
      theme,
      icon: Icons.key_outlined,
      title: 'Online model (optional)',
      subtitle:
          'Haley answers on the phone without one. '
          'You can add or change these any time under Model selection.',
      children: [
        for (final entry in SettingsService.providers.entries)
          ListTile(
            contentPadding: EdgeInsets.zero,
            leading: const Icon(Icons.auto_awesome_outlined),
            title: Text(HaleyServiceSetup.instance.label(entry.key)),
            trailing: Text(HaleyServiceSetup.instance.isSet(entry.key) ? 'Change' : 'Connect'),
            onTap: () async {
              await showHaleyServiceSheet(context, entry.key);
              if (mounted) setState(() {});
            },
          ),
      ],
    );
  }

}
