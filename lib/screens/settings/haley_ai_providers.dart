import 'package:flutter/material.dart' hide ConnectionState;

import '../../services/haley_connections.dart';
import '../../services/settings_service.dart';
import '../../widgets/haley_rows.dart';
import 'haley_connection_look.dart';
import 'haley_service_sheet.dart';

/// The online AI providers, at the top of Model selection (owner, Dec 12: keys belong "in the
/// model location with the model picker"). Each with its state and one button for its key and
/// model; the main one is the online model the jobs below use.
class HaleyAiProviders extends StatefulWidget {
  const HaleyAiProviders({super.key, this.at = '', this.onChanged});

  /// A provider whose form opens at once ("change my OpenAI key").
  final String at;
  final VoidCallback? onChanged;

  @override
  State<HaleyAiProviders> createState() => _HaleyAiProvidersState();
}

class _HaleyAiProvidersState extends State<HaleyAiProviders> {
  List<Connection> _all = const [];
  bool _more = false;

  @override
  void initState() {
    super.initState();
    _load();
    if (widget.at.isNotEmpty) WidgetsBinding.instance.addPostFrameCallback((_) => _open(widget.at));
  }

  Future<void> _load() async {
    final all = await HaleyConnections.aiProviders();
    if (mounted) setState(() => _all = all);
  }

  Future<void> _open(String id) async {
    if (!mounted) return;
    await showHaleyServiceSheet(context, id);
    await _load();
    widget.onChanged?.call();
  }

  Widget _row(Connection c) => HaleyRow(
        mark: Icons.auto_awesome_outlined,
        tint: c.state.tint(Theme.of(context)),
        title: c.name,
        state: c.state.mark,
        detail: c.detail,
        control: HaleyButton(
            switch (c.state) { ConnectionState.notConnected => 'Connect', ConnectionState.needsKey => 'New key', _ => 'Change' }, () => _open(c.setup!)),
      );

  @override
  Widget build(BuildContext context) {
    final set = [for (final c in _all) if (c.state != ConnectionState.notConnected) c], more = [for (final c in _all) if (c.state == ConnectionState.notConnected) c];
    return HaleyGroup(
      title: 'Online AI providers',
      about: 'Optional. Haley answers on the phone without one. Your keys stay locked on this phone.',
      rows: [
        if (!SettingsService.instance.onlineAllowed)
          HaleyRow(
            mark: Icons.public_off_rounded,
            title: 'Online features are off',
            detail: 'No online model is used until they are on',
            control: HaleyButton('Turn on', () async {
              await SettingsService.instance.setOnlineAllowed(true);
              await _load();
              widget.onChanged?.call();
            }),
          ),
        for (final c in set) _row(c),
        if (more.isNotEmpty)
          HaleyRow(
            mark: Icons.add_rounded,
            title: _more ? 'Fewer providers' : 'Add a provider (${more.length})',
            control: Icon(_more ? Icons.expand_less_rounded : Icons.expand_more_rounded, color: Theme.of(context).colorScheme.onSurfaceVariant),
            onTap: () => setState(() => _more = !_more),
          ),
        if (_more) for (final c in more) _row(c),
      ],
    );
  }
}
