import 'dart:async';

import 'package:flutter/material.dart';

import '../../services/voice_readiness.dart';
import 'haley_wake_settings_screen.dart';

/// Voice readiness, read from the phone. Nothing here records or changes a setting by itself.
/// Buttons open the screen where the owner fixes a row (Android's, or Haley's Wake settings);
/// the rows are read again every few seconds while the page is in front and on return.
class HaleyVoiceReadinessScreen extends StatefulWidget {
  const HaleyVoiceReadinessScreen({super.key, this.port});

  /// Test seam; production uses the method channel.
  final VoiceReadinessPort? port;

  /// How often the rows are read again while the page is in front.
  static const liveEvery = Duration(seconds: 3);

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
  Timer? _live;
  bool _reading = false;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    unawaited(_refresh());
    _live = Timer.periodic(HaleyVoiceReadinessScreen.liveEvery, (_) {
      // Only while this page is the one shown (not under Wake settings) and no read is still out.
      if (_foreground && mounted && !_reading && (ModalRoute.of(context)?.isCurrent ?? true)) unawaited(_refresh());
    });
  }

  @override
  void dispose() {
    _live?.cancel();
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
    _reading = true;
    try {
      raw = await _port.status();
    } on Exception {
      raw = null;
    } finally {
      _reading = false;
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
    if (target == SettingsTarget.wake) {
      await Navigator.of(context).push(MaterialPageRoute<void>(builder: (_) => const HaleyWakeSettingsScreen()));
      if (mounted && _foreground) unawaited(_refresh());
      return;
    }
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
                            child: Text(item.settings == SettingsTarget.wake ? 'Wake settings' : 'Open settings'),
                          ),
                  ),
                ),
          ],
        ),
      ),
    );
  }
}
