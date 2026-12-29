import 'dart:async';

import 'package:flutter/material.dart';

import '../../services/voice_readiness.dart';

/// Read-only voice readiness. Nothing here records, changes a setting, or runs
/// in the background. Buttons only open standard Android Settings screens
/// when the owner taps them; the status refreshes when Haley is shown again.
class HaleyVoiceReadinessScreen extends StatefulWidget {
  const HaleyVoiceReadinessScreen({super.key, this.port});

  /// Test seam; production uses the method channel.
  final VoiceReadinessPort? port;

  @override
  State<HaleyVoiceReadinessScreen> createState() => _HaleyVoiceReadinessScreenState();
}

class _HaleyVoiceReadinessScreenState extends State<HaleyVoiceReadinessScreen>
    with WidgetsBindingObserver {
  late final VoiceReadinessPort _port = widget.port ?? const ChannelVoiceReadinessPort();
  List<ReadinessItem>? _items;
  bool _locked = false;
  bool _hidden = false;
  // Rows (and the configured wake phrase) exist only while Haley is in front.
  bool _foreground = switch (WidgetsBinding.instance.lifecycleState) {
    null || AppLifecycleState.resumed => true,
    _ => false,
  };
  String? _note;
  int _request = 0;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    unawaited(_refresh());
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    _request++;
    super.dispose();
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.resumed) {
      // Back from Settings (or anywhere): read again.
      _foreground = true;
      unawaited(_refresh());
      return;
    }
    // Leaving the front (focus lost, hidden, paused): clear at once and drop any read in flight.
    _foreground = false;
    _request++;
    if (_items != null || _note != null || _locked || _hidden) {
      setState(() {
        _items = null;
        _note = null;
        _locked = false;
        _hidden = false;
      });
    }
  }

  Future<void> _refresh() async {
    final request = ++_request;
    Map<Object?, Object?>? raw;
    try {
      raw = await _port.status();
    } on Exception {
      raw = null;
    }
    if (!mounted || request != _request || !_foreground) return;
    final locked = VoiceReadiness.locked(raw);
    final hidden = !locked && VoiceReadiness.focusLost(raw);
    setState(() {
      _locked = locked;
      _hidden = hidden;
      _items = locked || hidden ? const [] : VoiceReadiness.fromStatus(raw);
    });
  }

  Future<void> _open(SettingsTarget target) async {
    final opened = await _port.openSettings(target);
    if (!mounted || !_foreground) return;
    setState(() => _note = opened ? null : 'Android did not open that screen. You can find it in Settings.');
  }

  static String _label(ReadinessState s) => switch (s) {
    ReadinessState.ready => 'Ready',
    ReadinessState.needsAction => 'Needs your action',
    ReadinessState.unknown => 'Can not tell',
    ReadinessState.unsupported => 'Not available',
    ReadinessState.notVerifiable => 'Can not be checked yet',
  };

  static IconData _icon(ReadinessState s) => switch (s) {
    ReadinessState.ready => Icons.check_circle_outline,
    ReadinessState.needsAction => Icons.error_outline,
    ReadinessState.unknown => Icons.help_outline,
    ReadinessState.unsupported => Icons.block,
    ReadinessState.notVerifiable => Icons.visibility_off_outlined,
  };

  @override
  Widget build(BuildContext context) {
    final items = _items;
    return Scaffold(
      appBar: AppBar(
        title: const Text('Voice readiness'),
        actions: [
          IconButton(
            key: const Key('readinessRefresh'),
            tooltip: 'Check again',
            icon: const Icon(Icons.refresh),
            onPressed: _refresh,
          ),
        ],
      ),
      body: SafeArea(
        child: ListView(
          padding: const EdgeInsets.all(16),
          children: [
            const Text(
              'What Android reports about Haley\'s voice. Checking does not record, change settings or run in the background.',
            ),
            if (_note case final String note)
              Padding(padding: const EdgeInsets.only(top: 12), child: Text(note, key: const Key('readinessNote'))),
            const SizedBox(height: 12),
            if (items == null)
              const Text('Checking...')
            else if (_locked)
              const Text('Unlock your phone to see voice readiness.', key: Key('readinessLocked'))
            else if (_hidden)
              const Text('Voice readiness shows only while Haley is in front. Tap refresh.', key: Key('readinessHidden'))
            else
              for (final item in items)
                Card(
                  key: Key('readiness-${item.id}'),
                  child: ListTile(
                    leading: Icon(_icon(item.state)),
                    title: Text(item.title),
                    subtitle: Text('${_label(item.state)}. ${item.detail}'),
                    trailing: item.settings == null || item.state != ReadinessState.needsAction
                        ? null
                        : TextButton(
                            key: Key('open-${item.id}'),
                            onPressed: () => _open(item.settings!),
                            child: const Text('Open settings'),
                          ),
                  ),
                ),
          ],
        ),
      ),
    );
  }
}
