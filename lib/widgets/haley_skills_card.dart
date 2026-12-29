import '../theme/app_theme.dart';
import 'package:flutter/material.dart';

import '../services/haley_skill_phone.dart';
import '../services/haley_setting_bridge.dart';
import '../services/haley_taught_skill.dart';
import 'haley_setting_routes_panel.dart';

/// The skills the owner taught: each with its name, what it does in plain words, the other
/// ways to ask for it, a test run and delete. Also the owner's switch for the shell route.
class HaleySkillsCard extends StatefulWidget {
  const HaleySkillsCard({super.key});

  @override
  State<HaleySkillsCard> createState() => _HaleySkillsCardState();
}

class _HaleySkillsCardState extends State<HaleySkillsCard> {
  final _store = HaleyTaughtSkills.instance;
  String? _open;
  String? _busy;
  final Map<String, String> _last = {};
  @override
  void initState() {
    super.initState();
    _store.load(again: true);
  }

  Future<String?> _ask(String title, String label, String start) {
    final text = TextEditingController(text: start);
    return showDialog<String>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: Text(title),
        content: TextField(controller: text, autofocus: true, decoration: InputDecoration(labelText: label)),
        actions: [
          TextButton(onPressed: () => Navigator.pop(ctx), child: const Text('Cancel')),
          FilledButton(onPressed: () => Navigator.pop(ctx, text.text.trim()), child: const Text('Save')),
        ],
      ),
    );
  }

  Future<void> _test(TaughtSkill s) async {
    var said = s.name;
    for (final b in s.blanks.entries) {
      said = said.replaceAll('{${b.key}}', b.value);
    }
    setState(() => _busy = s.id);
    final reply = await HaleySkillPhone.answer(said);
    if (!mounted) return;
    setState(() {
      _busy = null;
      _last[s.id] = reply ?? 'I could not match that skill by its own name.';
    });
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final small = theme.textTheme.bodySmall?.copyWith(fontSize: HaleyDesign.small);
    return ListenableBuilder(
      listenable: _store,
      builder: (context, _) => Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text("The shell route (starting home-screen shortcuts by name) is switched and connected in Permissions.", style: small),
          const SizedBox(height: 8),
          if (HaleySettingBridge.built) const HaleySettingRoutesList(),
          SizedBox(
            width: double.infinity,
            child: Wrap(alignment: WrapAlignment.spaceBetween, crossAxisAlignment: WrapCrossAlignment.center, spacing: 8, children: [
              const Text('Taught skills', style: TextStyle(fontSize: HaleyDesign.small, fontWeight: FontWeight.w800)),
              Text('${_store.skills.length} saved', style: small),
            ]),
          ),
          const SizedBox(height: 6),
          if (_store.skills.isEmpty)
            Text('Nothing taught yet. Say "record macro" and a name, show me once, then say "save macro".',
                style: small?.copyWith(fontStyle: FontStyle.italic)),
          for (final s in _store.skills)
            Container(
              key: ValueKey('haley-skill-${s.id}'),
              margin: const EdgeInsets.only(bottom: 6),
              decoration: BoxDecoration(
                color: theme.colorScheme.surfaceContainerHighest.withValues(alpha: 0.4),
                borderRadius: BorderRadius.circular(HaleyDesign.radius),
              ),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  ListTile(
                    dense: true,
                    title: Text(s.name, style: const TextStyle(fontSize: HaleyDesign.label, fontWeight: FontWeight.w600)),
                    subtitle: Text(
                      '${s.acts.length} ${s.acts.length == 1 ? 'step' : 'steps'}${s.runs > 0 ? ' · worked ${s.worked} of ${s.runs} times' : ''}',
                      style: small,
                    ),
                    trailing: Icon(_open == s.id ? Icons.expand_less : Icons.expand_more, size: 18),
                    onTap: () => setState(() => _open = _open == s.id ? null : s.id),
                  ),
                  if (_open == s.id)
                    Padding(
                      padding: const EdgeInsets.fromLTRB(16, 0, 12, 10),
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          for (final (i, a) in s.acts.indexed)
                            Text(
                              '${i + 1}. ${a.words}${a.lastWay == null ? '' : '  (last worked by ${switch (a.lastWay!) { SkillWay.direct => 'Android action', SkillWay.shell => 'shell', SkillWay.screen => 'screen control' }})'}',
                              style: const TextStyle(fontSize: HaleyDesign.small),
                            ),
                          if (s.blanks.isNotEmpty)
                            Padding(
                              padding: const EdgeInsets.only(top: 6),
                              child: Text(
                                'You can change: ${s.blanks.entries.map((b) => '{${b.key}} (shown as "${b.value}")').join(', ')}',
                                style: small,
                              ),
                            ),
                          if (s.sayings.isNotEmpty)
                            Padding(
                              padding: const EdgeInsets.only(top: 6),
                              child: Text('Also: ${s.sayings.map((x) => '"$x"').join(', ')}', style: small),
                            ),
                          if (_last[s.id] != null)
                            Padding(
                              padding: const EdgeInsets.only(top: 6),
                              child: Text(_last[s.id]!, style: const TextStyle(fontSize: HaleyDesign.small)),
                            ),
                          Wrap(spacing: 4, children: [
                            TextButton(
                              key: ValueKey('haley-skill-test-${s.id}'),
                              onPressed: _busy != null ? null : () => _test(s),
                              child: Text(_busy == s.id ? 'Running' : 'Test run'),
                            ),
                            TextButton(
                              onPressed: () async {
                                final to = await _ask('Rename skill', 'Name (keep the {blanks})', s.name);
                                if (to == null || to.isEmpty) return;
                                final ok = await _store.rename(s.id, to);
                                if (!ok && context.mounted) {
                                  ScaffoldMessenger.of(context).showSnackBar(
                                      const SnackBar(content: Text('The new name must keep every {blank} of the skill.')));
                                }
                              },
                              child: const Text('Rename'),
                            ),
                            TextButton(
                              onPressed: () async {
                                final to = await _ask('Another way to say it', 'Saying', '');
                                if (to != null && to.isNotEmpty) await _store.addSaying(s.id, to);
                              },
                              child: const Text('Add saying'),
                            ),
                            TextButton(
                              key: ValueKey('haley-skill-delete-${s.id}'),
                              onPressed: () => _store.remove(s.id),
                              child: const Text('Delete'),
                            ),
                          ]),
                        ],
                      ),
                    ),
                ],
              ),
            ),
        ],
      ),
    );
  }
}
