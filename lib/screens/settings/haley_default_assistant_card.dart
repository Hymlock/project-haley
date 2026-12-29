import 'package:flutter/material.dart';

import '../../widgets/haley_rows.dart';
import 'package:flutter/services.dart';

class HaleyDefaultAssistantCard extends StatefulWidget {
  const HaleyDefaultAssistantCard({super.key});

  @override
  State<HaleyDefaultAssistantCard> createState() =>
      _HaleyDefaultAssistantCardState();
}

class _HaleyDefaultAssistantCardState extends State<HaleyDefaultAssistantCard>
    with WidgetsBindingObserver {
  static const _role = MethodChannel('com.local.haley/assistant_role');
  static const _manual =
      'Open Android Settings → Apps → Default apps → Digital assistant app.';
  String _state = 'loading';
  int _request = 0;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    _refresh();
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    _request++;
    super.dispose();
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.resumed) _refresh();
  }

  Future<void> _refresh() async {
    final request = ++_request;
    String? value;
    try {
      value = await _role.invokeMethod<String>('status');
    } on MissingPluginException {
      value = 'unknown';
    } on PlatformException {
      value = 'unknown';
    }
    if (!mounted || request != _request) return;
    setState(
      () => _state = switch (value) {
        'active' => 'active',
        'inactive' => 'inactive',
        _ => 'unknown',
      },
    );
  }

  Future<void> _open() async {
    var opened = false;
    try {
      opened = await _role.invokeMethod<bool>('openSettings') ?? false;
    } on MissingPluginException {
      // A non-Android build has no system assistant picker.
    } on PlatformException {
      // Leave Android's selection unchanged on failure.
    }
    if (!mounted || opened) return;
    ScaffoldMessenger.of(
      context,
    ).showSnackBar(const SnackBar(content: Text(_manual)));
  }

  @override
  Widget build(BuildContext context) {
    final status = switch (_state) {
      'active' => 'Haley is selected as your default assistant.',
      'inactive' => 'Haley is not selected as your default assistant.',
      'loading' => 'Checking Android’s assistant choice…',
      _ => 'Could not verify Android’s assistant choice.',
    };
    return Semantics(
      liveRegion: true,
      child: HaleyRow(
        mark: Icons.assistant_outlined,
        tint: _state == 'active' ? Colors.green : null,
        title: 'Android default assistant',
        state: (_state == 'active' ? Icons.check_circle_rounded : Icons.info_outline_rounded, status),
        detail: 'Choose Haley in Android Settings. If the microphone is allowed, she then starts listening for her name. You can turn that off in Wake settings.',
        control: HaleyButton(_state == 'active' ? 'Change' : 'Open', _open),
      ),
    );
  }
}
