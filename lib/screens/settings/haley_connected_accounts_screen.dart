import '../../widgets/haley_rows.dart';
import 'package:flutter/material.dart';

import '../../services/haley_connections.dart';
import 'haley_connections_section.dart';

/// Connected accounts, on a page of its own: opened from Settings, from Permissions, from a
/// shelf and by voice ("open connected accounts").
class HaleyConnectedAccountsScreen extends StatelessWidget {
  const HaleyConnectedAccountsScreen({super.key, this.connections, this.at = ''});
  final HaleyConnections? connections;

  /// The row to show first: the id of a [Connection].
  final String at;

  static Future<void> open(BuildContext context, {String at = ''}) => Navigator.of(context)
      .push<void>(MaterialPageRoute(builder: (_) => HaleyConnectedAccountsScreen(at: at)));

  @override
  Widget build(BuildContext context) => Scaffold(
        appBar: AppBar(title: const Text('Connected accounts')),
        body: SafeArea(
          child: SingleChildScrollView(
            padding: const EdgeInsets.fromLTRB(16, 12, 16, 36),
            child: HaleyConnectionsSection(connections: connections, at: at),
          ),
        ),
      );
}

/// The way there from another page, with how things stand.
class HaleyConnectedAccountsTile extends StatefulWidget {
  const HaleyConnectedAccountsTile({super.key, this.connections});
  final HaleyConnections? connections;

  @override
  State<HaleyConnectedAccountsTile> createState() => _HaleyConnectedAccountsTileState();
}

class _HaleyConnectedAccountsTileState extends State<HaleyConnectedAccountsTile> {
  String _state = 'Every outside service Haley uses, and your default for each job';

  @override
  void initState() {
    super.initState();
    _load();
  }

  Future<void> _load() async {
    try {
      final s = (await (widget.connections ?? HaleyConnections.instance).load()).standing;
      if (mounted) setState(() => _state = s);
    } on Object {
      // the plain description stays
    }
  }

  @override
  Widget build(BuildContext context) => HaleyRow(
        mark: Icons.hub_outlined,
        title: 'Connected accounts',
        detail: _state,
        onTap: () async {
          await HaleyConnectedAccountsScreen.open(context);
          await _load();
        },
      );
}
