import 'dart:io';
import 'link_settings.dart';
import 'package:flutter/material.dart';

import 'local_text_preview.dart';
import 'local_text_session.dart';
import 'windows_model_selection.dart';
import 'windows_model_setup_channel.dart';
import 'windows_model_setup_panel.dart';
import 'windows_text_preview_launcher.dart';

void main(List<String> args) => runApp(
  createHaleyLaunchApp(
    args,
    enableWindowsSetup: const bool.fromEnvironment('HALEY_WINDOWS_MODEL_SETUP'),
    windowsSetup: _createInstalledWindowsSetup,
    developmentPreview: configureWindowsTextPreview,
  ),
);

/// Compose exactly one launch mode. Normal startup does not open capture or
/// invoke the voice backend; the installed adapter may elect not to supply either.
HaleyApp createHaleyLaunchApp(
  List<String> args, {
  required bool enableWindowsSetup,
  required WindowsSetupLaunch? Function() windowsSetup,
  required LocalTextBackend? Function(List<String>) developmentPreview,
}) {
  if (enableWindowsSetup && args.isEmpty) {
    final setup = windowsSetup();
    if (setup != null) {
      return HaleyApp(
        setup: WindowsModelSetupPanel(
          selection: setup.selection,
          pick: setup.pick,
          backendFor: setup.backendFor,
          speech: setup.speech,
          dictate: setup.dictate,
        ),
      );
    }
  }
  return HaleyApp(localText: developmentPreview(args));
}

final class WindowsSetupLaunch {
  const WindowsSetupLaunch({
    required this.selection,
    required this.pick,
    required this.backendFor,
    this.speech,
    this.dictate,
  });

  final WindowsModelSelection selection;
  final Future<String?> Function() pick;
  final LocalTextBackend Function(String) backendFor;
  final LocalTextBackend? speech;
  final LocalTextJob Function()? dictate;
}

WindowsSetupLaunch? _createInstalledWindowsSetup() {
  final runtime = WindowsLocalModelRuntime.forCurrentApp();
  if (runtime == null) return null;
  // Only local chat is installed today. Supply verified offline adapters here
  // after their Windows runtime and permission reviews, never from CLI paths.
  return WindowsSetupLaunch(
    selection: createWindowsModelSelection(runtime),
    pick: pickWindowsModel,
    backendFor: runtime.backendFor,
  );
}

class HaleyApp extends StatelessWidget {
  const HaleyApp({super.key, this.localText, this.setup});
  final LocalTextBackend? localText;
  final Widget? setup;

  @override
  Widget build(BuildContext context) {
    return MaterialApp(
      title: 'Haley',
      theme: ThemeData(
        colorScheme: ColorScheme.fromSeed(
          seedColor: const Color(0xFF59D1C5),
          brightness: Brightness.dark,
        ),
      ),
      home: _HaleyHome(localText: localText, setup: setup),
    );
  }
}

class _HaleyHome extends StatelessWidget {
  const _HaleyHome({this.localText, this.setup});
  final LocalTextBackend? localText;
  final Widget? setup;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return Scaffold(
      appBar: AppBar(title: const Text('Haley')),
      body: SafeArea(
        child: Center(
          child: SingleChildScrollView(
            padding: const EdgeInsets.all(24),
            child: ConstrainedBox(
              constraints: const BoxConstraints(maxWidth: 560),
              child: Card(
                child: Padding(
                  padding: const EdgeInsets.all(24),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      Text(
                        'Haley on Windows',
                        style: theme.textTheme.headlineSmall,
                      ),
                      const SizedBox(height: 8),
                      const Text('Development preview'),
                      if (Platform.isWindows) const LinkSettings(),
                      const SizedBox(height: 16),
                      if (localText case final backend?)
                        LocalTextPreview(backend: backend)
                      else if (setup case final panel?)
                        panel
                      else
                        const Text(
                          'Local text model unavailable.',
                        ),
                    ],
                  ),
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }
}
