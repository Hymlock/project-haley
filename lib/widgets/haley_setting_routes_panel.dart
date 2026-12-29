import '../theme/app_theme.dart';
import 'package:flutter/material.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../services/haley_learned_settings.dart';
import '../services/haley_setting_bridge.dart';
import '../services/haley_setting_routes.dart';
import '../services/haley_skill_phone.dart';

/// The two switches are one decision: learning needs direct routes, so turning learning on turns
/// them on, and turning them off turns learning off. Both are on unless the owner turned them off.
class HaleyRouteSwitches {
  const HaleyRouteSwitches._();

  static final changed = ValueNotifier<int>(0);

  static Future<void> direct(bool on) => _keep({HaleySettingBridge.gateKey: on, if (!on) HaleyLearnedSettings.switchKey: false});
  static Future<void> learning(bool on) => _keep({HaleyLearnedSettings.switchKey: on, if (on) HaleySettingBridge.gateKey: true});

  static Future<void> _keep(Map<String, bool> values) async {
    final prefs = await SharedPreferences.getInstance();
    for (final e in values.entries) {
      await prefs.setBool(e.key, e.value);
    }
    changed.value++;
  }
}

class _RouteSwitch extends StatefulWidget {
  const _RouteSwitch({required this.id, required this.title, required this.words, required this.read, required this.write});
  final String id, title, words;
  final Future<bool> Function() read;
  final Future<void> Function(bool on) write;

  @override
  State<_RouteSwitch> createState() => _RouteSwitchState();
}

class _RouteSwitchState extends State<_RouteSwitch> {
  bool _on = false;

  @override
  void initState() {
    super.initState();
    HaleyRouteSwitches.changed.addListener(_read);
    _read();
  }

  @override
  void dispose() {
    HaleyRouteSwitches.changed.removeListener(_read);
    super.dispose();
  }

  Future<void> _read() async {
    final v = await widget.read();
    if (mounted) setState(() => _on = v);
  }

  @override
  Widget build(BuildContext context) => SwitchListTile(
        key: ValueKey(widget.id),
        contentPadding: EdgeInsets.zero,
        title: Text(widget.title),
        subtitle: Text(widget.words),
        value: _on,
        onChanged: widget.write,
      );
}

/// The gate in front of all direct setting routes. With it off Haley sets every switch the usual
/// way and nothing of this feature is sent.
class HaleyDirectRoutesSwitch extends StatelessWidget {
  const HaleyDirectRoutesSwitch({super.key});

  @override
  Widget build(BuildContext context) => const _RouteSwitch(
        id: 'haley-direct-routes',
        title: 'Direct setting routes',
        words: 'On: Haley sets the switches she knows by one command through her shell and checks the phone\'s own reading, '
            'with the screen as backup. Off: she changes settings on the screen only, and learns no faster ways.',
        read: HaleySettingBridge.open,
        write: HaleyRouteSwitches.direct,
      );
}

/// The owner's switch for learning faster setting routes on the phone, by itself.
class HaleyLearnRoutesSwitch extends StatelessWidget {
  const HaleyLearnRoutesSwitch({super.key});

  @override
  Widget build(BuildContext context) => const _RouteSwitch(
        id: 'haley-learn-routes',
        title: 'Learn faster routes for new settings',
        words: HaleyLearnedSettings.warning,
        read: HaleyLearnedSettings.on,
        write: HaleyRouteSwitches.learning,
      );
}

/// The direct setting routes in use on this phone, for the Skills page: the ones from the
/// built-in list that were tested here, and the ones learned here, each with what its state
/// really means and a button to remove it.
class HaleySettingRoutesList extends StatefulWidget {
  const HaleySettingRoutesList({super.key});

  @override
  State<HaleySettingRoutesList> createState() => _HaleySettingRoutesListState();
}

class _HaleySettingRoutesListState extends State<HaleySettingRoutesList> {
  List<({String id, String label, String state, bool learned})> _rows = const [];

  @override
  void initState() {
    super.initState();
    _read();
  }

  Future<void> _read() async {
    final bridge = HaleySkillPhone.settingBridge;
    final rows = <({String id, String label, String state, bool learned})>[];
    for (final e in (await bridge.routes.proofs()).entries) {
      final row = HaleySettingRoutes.row(e.key);
      if (row == null) continue;
      rows.add((
        id: e.key,
        label: row.label,
        state: 'Built-in list. Tested on this phone: the phone itself reported the change${e.value.watched ? ', and you saw it' : ''}.',
        learned: false,
      ));
    }
    final seen = <String>{};
    for (final s in (await bridge.learned.all())..sort((a, b) => (b.proven ? 1 : 0) - (a.proven ? 1 : 0))) {
      // One line for one stored value: Remove takes all of it.
      if (!seen.add(s.id)) continue;
      rows.add((
        id: s.id,
        label: s.label,
        state: s.screenOnly
            ? 'Tried here, but the switch did not follow. The screen is used for it.'
            : s.proven
                ? 'Learned here. The switch followed it, so Haley uses it.'
                : 'Noticed here. Haley tries it the next time she flips this switch.',
        learned: true,
      ));
    }
    if (mounted) setState(() => _rows = rows);
  }

  Future<void> _remove(({String id, String label, String state, bool learned}) r) async {
    final bridge = HaleySkillPhone.settingBridge;
    if (r.learned) {
      final gone = await bridge.learned.forget(r.id);
      if (!gone && mounted) {
        ScaffoldMessenger.of(context).showSnackBar(const SnackBar(content: Text('That could not be removed just now. Nothing changed.')));
      }
    } else {
      await bridge.routes.forget(r.id);
    }
    await _read();
  }

  @override
  Widget build(BuildContext context) {
    final small = Theme.of(context).textTheme.bodySmall?.copyWith(fontSize: HaleyDesign.small);
    return Column(
      key: const ValueKey('haley-setting-routes'),
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        SizedBox(
          width: double.infinity,
          child: Wrap(alignment: WrapAlignment.spaceBetween, crossAxisAlignment: WrapCrossAlignment.center, spacing: 8, children: [
            const Text('Direct setting routes', style: TextStyle(fontSize: HaleyDesign.small, fontWeight: FontWeight.w800)),
            Row(mainAxisSize: MainAxisSize.min, children: [
              Flexible(child: Text('${_rows.length} on this phone', style: small)),
              IconButton(
                tooltip: 'Read again',
                icon: const Icon(Icons.refresh, size: 16),
                onPressed: _read,
              ),
            ]),
          ]),
        ),
        if (_rows.isEmpty)
          Text('None yet. Haley finds faster ways by herself while she changes settings for you.',
              style: small?.copyWith(fontStyle: FontStyle.italic)),
        for (final r in _rows)
          ListTile(
            key: ValueKey('haley-setting-route-${r.id}'),
            dense: true,
            contentPadding: EdgeInsets.zero,
            title: Text(r.label, style: const TextStyle(fontSize: HaleyDesign.label, fontWeight: FontWeight.w600)),
            subtitle: Text(r.state, style: small),
            trailing: TextButton(
              key: ValueKey('haley-setting-route-remove-${r.id}'),
              onPressed: () => _remove(r),
              child: const Text('Remove'),
            ),
          ),
        const SizedBox(height: 8),
      ],
    );
  }
}
