import '../../services/haley_online_audio.dart';
import '../../widgets/haley_loading.dart';
// Model selection: for each job, which model is Primary, Secondary and Fallback.
// Every model Haley can use is listed, with whether its files are on the phone.
import 'dart:async';

import 'package:flutter/material.dart' hide ConnectionState;
import 'package:flutter/services.dart';

import '../../services/haley_model_choices.dart';
import '../../services/haley_vision_provider.dart';
import '../../services/haley_connections.dart';
import '../../services/settings_service.dart';
import 'haley_ai_providers.dart';
import 'haley_service_sheet.dart';
import 'haley_model_vault_screen.dart';
import '../../services/haley_model_finder.dart';
import '../../services/haley_model_vault.dart';
import '../../widgets/haley_engine_group.dart';
import '../../widgets/haley_model_fixes.dart';
import '../../widgets/haley_model_offer.dart';
import '../../widgets/haley_rows.dart';

class HaleyModelChoicesScreen extends StatefulWidget {
  const HaleyModelChoicesScreen({super.key, this.choices, this.provider = ''});
  final HaleyModelChoices? choices;

  /// The online provider whose form opens first.
  final String provider;

  @override
  State<HaleyModelChoicesScreen> createState() => _HaleyModelChoicesScreenState();
}

class _HaleyModelChoicesScreenState extends State<HaleyModelChoicesScreen> {
  late final HaleyModelChoices _c = widget.choices ?? HaleyModelChoices.instance;
  List<ModelChoice>? _all;
  String? _problem;
  ModelVaultStatus _vaultNow = ModelVaultStatus.unavailable;
  Set<String> _broken = const {};
  Timer? _poll;

  @override
  void initState() {
    super.initState();
    _load();
    _watch(check: true);
  }

  @override
  void dispose() {
    _poll?.cancel();
    super.dispose();
  }

  /// Downloads move on while this page is open, and the addresses are checked once a day.
  Future<void> _watch({bool check = false}) async {
    _poll?.cancel();
    try {
      final was = _vaultNow.busy, now = await ModelVaultService.instance.status();
      if (!mounted) return;
      setState(() => _vaultNow = now);
      if (was && !now.busy) await _load();
      if (check && now.available) {
        final broken = await HaleyModelFinder.instance.check(now);
        if (mounted) setState(() => _broken = broken);
      }
    } on MissingPluginException {
      return;
    }
    _poll?.cancel();
    if (mounted && _vaultNow.busy) _poll = Timer(const Duration(seconds: 2), _watch);
  }

  Future<void> _chooseOnlineVision() async {
    if (_lookingForVision) return;
    setState(() => _lookingForVision = true);
    try {
      const source = HaleyVisionProvider();
      bool active() => mounted && (ModalRoute.of(context)?.isCurrent ?? false);
      final listing = await source.discover(active: active);
      if (!active()) return;
      if (listing.problem case final problem?) {
        _said(problem);
        return;
      }
      final model = await showDialog<String>(
        context: context,
        builder: (ctx) => SimpleDialog(
          title: Text('Picture readers from ${listing.providerLabel}'),
          children: [
            Padding(
              padding: const EdgeInsets.symmetric(horizontal: 24, vertical: 8),
              child: Text('${listing.destination}\nChoosing a model does not send a photo.'),
            ),
            for (final id in listing.models)
              SimpleDialogOption(
                key: ValueKey('online-vision-model-$id'),
                onPressed: () => Navigator.of(ctx).pop(id),
                child: Text(id),
              ),
            SimpleDialogOption(onPressed: () => Navigator.of(ctx).pop(), child: const Text('Cancel')),
          ],
        ),
      );
      if (model == null || !active()) return;
      final saved = await source.choose(listing, model, active: active);
      if (active()) _said(saved ? 'Saved $model as the online photo model. No photo was sent.' : 'The provider changed. No model was chosen.');
    } finally {
      if (mounted) setState(() => _lookingForVision = false);
    }
  }

  bool _lookingForVision = false;

  Future<void> _add() async {
    final said = await showHaleyAddModel(context, all: _all ?? const [], onListed: _download, onOnline: _connect);
    if (!mounted) return;
    if (said != null) _said(said);
    await _load();
    unawaited(_watch());
  }

  Future<void> _load() async {
    try {
      final all = await _c.list();
      if (mounted) setState(() => _all = all);
    } on PlatformException {
      if (mounted) setState(() => _problem = 'Haley could not read the model list.');
    } on MissingPluginException {
      if (mounted) setState(() => _problem = 'Model selection is not in this build.');
    }
  }

  ModelChoice? get _onlineNow => (_all ?? const <ModelChoice>[]).where((m) => m.job == 'chat' && m.online && m.present).firstOrNull;

  /// After the online model was connected or changed (owner, Dec 13: the online model chosen is first for
  /// everything it can do). The jobs left automatic follow by themselves; the others are offered.
  Future<void> _loadOnline() async {
    final was = _onlineNow?.name;
    await _load();
    final now = _onlineNow, all = _all ?? const <ModelChoice>[];
    if (now == null || now.name == was || !mounted) return;
    await offerForOtherJobs(context, _c, now, all, where: HaleyModelChoices.heldFromOnline(all), onUndone: _load);
    await _load();
  }

  /// Primary first, then Secondary and Fallback, then the rest as listed (the online entry was
  /// shown last even when it was Primary).
  static List<ModelChoice> _bySlot(List<ModelChoice> models) {
    int rank(ModelChoice m) {
      final i = HaleyModelChoices.slots.indexOf(m.slot);
      return i < 0 ? HaleyModelChoices.slots.length : i;
    }
    final at = {for (var i = 0; i < models.length; i++) models[i]: i};
    return models..sort((a, b) => rank(a) != rank(b) ? rank(a) - rank(b) : at[a]! - at[b]!);
  }

  void _say(String text) => ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(text)));

  /// Choose who stands in one of a job's three places (owner, Dec 12: "there's no way to swap out
  /// models at all"; "Primary, secondary, fallback. What happened to those selections?").
  Future<void> _change(String job, List<ModelChoice> models, [String slot = 'primary']) async {
    final place = HaleyModelChoices.slotNames[slot]!, first = slot == 'primary';
    final can = [for (final m in models) if (m.blocked.isEmpty) m], cannot = [for (final m in models) if (m.blocked.isNotEmpty) m];
    final picked = models.any((m) => m.slot.isNotEmpty && !m.auto);
    final online = first && !HaleyModelChoices.ownService.contains(job) && can.any((m) => m.online && m.present);
    String state(ModelChoice m) => [
          if (m.slot.isNotEmpty) '${HaleyModelChoices.slotNames[m.slot]} now.',
          if (m.recommended && !m.inUse) 'Suggested for this phone.',
          m.note,
          if (!m.present) m.online ? 'Connect a provider at the top of the page first.' : _parts(m).any((i) => i.busy) ? 'Downloading now.' : 'Not downloaded${m.size.isEmpty ? '' : ' (${m.size})'}. Tap to download it. Your choice stays as it is.',
        ].where((t) => t.isNotEmpty).join(' ');
    final id = await showModalBottomSheet<String>(
      context: context,
      showDragHandle: true,
      isScrollControlled: true,
      useSafeArea: true,
      builder: (c) => ListView(shrinkWrap: true, children: [
        ListTile(
          title: Text('${HaleyModelChoices.jobs[job] ?? job}: $place', style: Theme.of(c).textTheme.titleLarge),
          subtitle: Text(can.length < 2
              ? 'This is the only model this phone can run for this job.${cannot.isEmpty ? '' : ' The others need a stronger phone.'}'
              : first
                  ? 'Does this job first. Tap the one you want. Only this job changes, and the one used now stays next in line.'
                  : '${_places[slot]} Tap the one you want. Only this job changes.'),
        ),
        for (final m in can)
          ListTile(
            key: ValueKey('change-$job-${m.id}'),
            enabled: m.present || !m.online,
            selected: m.slot == slot,
            leading: Icon(m.slot == slot ? Icons.radio_button_checked : Icons.radio_button_off),
            title: Text(m.name),
            subtitle: Text(state(m)),
            trailing: m.present || m.online ? null : const Icon(Icons.download_outlined, semanticLabel: 'Download'),
            onTap: () => Navigator.pop(c, m.id),
          ),
        if (online)
          ListTile(
            key: ValueKey('change-$job-which-online'),
            leading: const Icon(Icons.swap_horiz_rounded),
            title: const Text('Use another online model'),
            subtitle: const Text('Another provider, or another model from the same one. Every job that uses the online model follows.'),
            onTap: () => Navigator.pop(c, '*online'),
          ),
        if (models.any((m) => m.slot == slot && !m.auto))
          ListTile(
            key: ValueKey('change-$job-$slot-automatic'),
            leading: const Icon(Icons.auto_fix_high_outlined),
            title: Text('Automatic $place'),
            subtitle: const Text('Haley fills this place with the best one left for this phone. Your other places stay.'),
            onTap: () => Navigator.pop(c, '*place'),
          ),
        if (picked)
          ListTile(
            key: ValueKey('change-$job-automatic'),
            leading: const Icon(Icons.auto_fix_high_outlined),
            title: const Text('Automatic for this whole job'),
            subtitle: const Text('Clears all three places of this job. Haley uses the best ones for this phone.'),
            onTap: () => Navigator.pop(c, '*automatic'),
          ),
        if (cannot.isNotEmpty)
          ExpansionTile(
            initiallyExpanded: can.length < 2,
            title: Text('Not for this phone (${cannot.length})'),
            children: [for (final m in cannot) ListTile(enabled: false, title: Text(m.name), subtitle: Text(m.blocked))],
          ),
      ]),
    );
    if (id == null || !mounted) return;
    if (id == '*online') return _whichOnline();
    if (id == '*automatic') {
      return _automatic(job);
    }
    if (id == '*place') {
      if (await _pick(job, slot, '') && mounted) _say('The $place for ${HaleyModelChoices.jobs[job]} is automatic again.');
      return;
    }
    final m = can.firstWhere((m) => m.id == id);
    if (_parts(m).any((i) => i.busy)) return;
    if (!m.present) return _download(m);
    if (m.slot == slot && !m.auto) return;
    await _use(job, m, slot);
  }

  /// "Use" on a model that has no place yet: which of the three it takes.
  Future<void> _useAs(String job, ModelChoice m, List<ModelChoice> models) async {
    if (models.every((o) => o.slot.isEmpty)) return _use(job, m, 'primary');
    final slot = await showModalBottomSheet<String>(
      context: context,
      showDragHandle: true,
      isScrollControlled: true,
      useSafeArea: true,
      builder: (c) => ListView(shrinkWrap: true, children: [
        ListTile(title: Text('Use ${m.name} for ${HaleyModelChoices.jobs[job] ?? job}', style: Theme.of(c).textTheme.titleLarge), subtitle: const Text('Choose its place.')),
        for (final s in HaleyModelChoices.slots)
          ListTile(
            key: ValueKey('use-as-$s'),
            leading: Icon(_marks[s]),
            title: Text(HaleyModelChoices.slotNames[s]!),
            subtitle: Text('${_places[s]} Now: ${models.where((o) => o.slot == s).firstOrNull?.name ?? 'nothing'}.'),
            onTap: () => Navigator.pop(c, s),
          ),
      ]),
    );
    if (slot != null && mounted) await _use(job, m, slot);
  }

  Future<bool> _pick(String job, String slot, String id) async {
    if (!await _c.place(job, slot, id, _all ?? const [])) {
      await _load();
      if (mounted) _say('The phone did not keep that choice. Try again.');
      return false;
    }
    final all = _all ?? const <ModelChoice>[];
    final chosen = all.where((m) => m.job == job && m.id == id).firstOrNull;
    if (slot == 'primary' && chosen != null && mounted) await offerForOtherJobs(context, _c, chosen, all, onUndone: _load);
    await _load();
    return true;
  }

  /// Owner, Dec 8: the picker runs by itself only until the owner picks; running it again
  /// replaces their choices, so it always asks first.
  Future<void> _rerunPicker() async {
    final what = await _c.rerunWords();
    if (!mounted) return;
    final yes = await showDialog<bool>(
      context: context,
      builder: (c) => AlertDialog(
        scrollable: true,
        title: const Text('Re-run the model picker?'),
        content: Text("Haley checks this phone's memory and graphics chip and picks the best model "
            'for each job again.\n\n${what.replaceAll('. ', '.\n')}'),
        actions: [
          TextButton(onPressed: () => Navigator.pop(c, false), child: const Text('Keep my choices')),
          FilledButton(onPressed: () => Navigator.pop(c, true), child: const Text('Re-run')),
        ],
      ),
    );
    if (yes != true) return;
    final ok = await _c.rerunPicker();
    await _load();
    if (mounted) {
      ScaffoldMessenger.of(context).showSnackBar(SnackBar(
          content: Text(ok ? 'Done. Each job now uses the best model for this phone.' : 'The picker could not run.')));
    }
  }

  Future<void> _putBack() async {
    final ok = await _c.putBackCleared();
    await _load();
    if (mounted) _say(ok ? 'Your model choices are back as they were.' : 'The phone could not put them back.');
  }

  /// Deleting always asks first, and says what else stops working.
  Future<void> _delete(ModelChoice m) async {
    final yes = await showDialog<bool>(
      context: context,
      builder: (context) => AlertDialog(
        title: Text('Delete ${m.name}?'),
        content: Text([
          'This frees ${ModelChoice.sized(m.ownBytes)} on this phone.',
          if (m.alsoLost.isNotEmpty) 'It also takes away: ${m.alsoLost.join(', ')}.',
          'The next model in the list takes over. You can put it back later.',
        ].join(' ')),
        actions: [
          TextButton(onPressed: () => Navigator.pop(context, false), child: const Text('Keep')),
          TextButton(
              key: const ValueKey('confirm-delete'),
              onPressed: () => Navigator.pop(context, true),
              child: const Text('Delete')),
        ],
      ),
    );
    if (yes != true) return;
    final freed = await _c.delete(m.job, m.id);
    if (!mounted) return;
    ScaffoldMessenger.of(context).showSnackBar(SnackBar(
        content: Text(freed > 0 ? 'Deleted ${m.name}. Freed ${ModelChoice.sized(freed)}.' : 'Nothing was deleted.')));
    await _load();
  }

  /// One tap: every missing file of the model starts downloading (checked against its
  /// publisher's hash when it lands). Anything that stops it is said; the vault shows the rest.
  /// It changes no pick (owner, Dec 12). One that cannot run here is fetched only after a yes.
  Future<void> _download(ModelChoice m) async {
    if (m.downloads.isEmpty) return _say('Haley has no address for ${m.name} in this version.');
    if (m.blocked.isNotEmpty) {
      final yes = await showDialog<bool>(
        context: context,
        builder: (c) => AlertDialog(
          title: Text('${m.name} does not run on this phone'),
          content: Text('${m.blocked} You can still download it${m.size.isEmpty ? '' : ' (${m.size})'}, but Haley cannot use it here.'),
          actions: [
            TextButton(onPressed: () => Navigator.pop(c, true), child: const Text('Download anyway')),
            FilledButton(onPressed: () => Navigator.pop(c, false), child: const Text('Do not download')),
          ],
        ),
      );
      if (yes != true || !mounted) return;
    }
    if (!await _goOnline(m)) return;
    final why = await _fetch(m);
    if (!mounted) return;
    _said(why ?? 'Downloading ${m.name} on Wi-Fi. Your choice stays as it is. Tap Use when it is here.');
    await _load();
  }

  /// Starts it; null when it started, else why not.
  Future<String?> _fetch(ModelChoice m) async {
    final vault = ModelVaultService.instance;
    try {
      final now = await vault.status();
      final why = m.blocked.isEmpty ? await vault.downloadAll(m.downloads, now) : await vault.downloadAnyway(m.downloads, now);
      unawaited(_watch());
      return why;
    } on Object {
      return 'The download could not start.';
    }
  }

  void _said(String text) => ScaffoldMessenger.of(context).showSnackBar(SnackBar(
      content: Text(text), action: SnackBarAction(label: 'Details', onPressed: _vault)));

  Future<void> _vault() async {
    await Navigator.of(context).push(MaterialPageRoute<void>(builder: (_) => const HaleyModelVaultScreen()));
    await _load();
  }

  /// Which connected provider's model is the online one. Every job that uses it follows.
  Future<void> _whichOnline() async {
    final all = [for (final c in await HaleyConnections.aiProviders()) if (c.state != ConnectionState.notConnected) c];
    if (!mounted) return;
    final s = SettingsService.instance;
    final id = await showModalBottomSheet<String>(
      context: context,
      showDragHandle: true,
      isScrollControlled: true,
      builder: (c) => SafeArea(
        child: SingleChildScrollView(
          child: RadioGroup<String>(
            groupValue: s.provider,
            onChanged: (v) => Navigator.pop(c, v),
            child: Column(mainAxisSize: MainAxisSize.min, children: [
              const ListTile(title: Text('Online model'), subtitle: Text('Used by every job that uses the online model. Connect more at the top of the page.')),
              for (final p in all) RadioListTile<String>(value: p.setup!, title: Text(p.name), subtitle: Text(p.detail)),
              if (all.any((p) => p.setup == s.provider))
                ListTile(
                  leading: const Icon(Icons.tune_rounded),
                  title: Text('A different model from ${SettingsService.providers[s.provider]?.label ?? s.provider}'),
                  onTap: () => Navigator.pop(c, '*model'),
                ),
            ]),
          ),
        ),
      ),
    );
    if (id == null || id == s.provider || !mounted) return;
    if (id == '*model') {
      await showHaleyServiceSheet(context, s.provider);
      return _loadOnline();
    }
    await s.setProvider(id);
    await _loadOnline();
  }

  @override
  Widget build(BuildContext context) {
    final all = _all;
    return Scaffold(
      appBar: AppBar(title: const Text('Model selection')),
      body: _problem != null
          ? Center(child: Text(_problem!))
          : all == null
              ? const HaleyLoading('Loading model choices')
              : ListView(
                  padding: const EdgeInsets.all(16),
                  children: [
                    HaleyAiProviders(at: widget.provider, onChanged: _loadOnline),
                    if (_c.summary.isNotEmpty)
                      HaleyGroup(title: 'This phone', rows: [
                        HaleyRow(key: const ValueKey('phone-summary'), mark: Icons.phone_android_rounded, title: _c.summary, quiet: true),
                      ]),
                    HaleyBrokenLinks(broken: _broken, status: _vaultNow, onFixed: () => _watch(check: true)),
                    const HaleySmall('Each job has three places. The Primary does it, the Secondary steps in when the Primary cannot, and the '
                        'Fallback is the last resort. Haley fills the places you leave automatic. Tap a name for more.'),
                    const SizedBox(height: 12),
                    FilledButton.icon(
                      key: const ValueKey('add-model'),
                      onPressed: _add,
                      icon: const Icon(Icons.add_rounded),
                      label: const Text('Add new model'),
                    ),
                    const SizedBox(height: 20),
                    for (final job in HaleyModelChoices.jobs.entries)
                      if (all.any((m) => m.job == job.key)) _job(job.key, job.value, _bySlot(all.where((m) => m.job == job.key).toList())),
                    HaleyGroup(title: 'Built-in feature models', rows: [
                      HaleyRow(
                        mark: Icons.record_voice_over_outlined,
                        title: 'Voice ID',
                        detail: "${_vaultNow.featureFiles(const ['voice-id'])} "
                            'Used by Know my voice. No model slot to choose; recognition requires enrollment.',
                        onTap: _vault,
                      ),
                    ]),
                    const HaleyEngineGroup(),
                    HaleyGroup(title: 'All models', rows: [
                      HaleyRow(
                        wide: true,
                        mark: Icons.auto_fix_high_outlined,
                        title: 'Pick every job again',
                        detail: 'Haley checks this phone and replaces your choices, after you say yes.',
                        control: HaleyButton('Re-run', _rerunPicker, key: const ValueKey('rerun-picker')),
                      ),
                      if (_c.cleared)
                        HaleyRow(
                          wide: true,
                          mark: Icons.undo_rounded,
                          title: 'Your choices from before',
                          detail: 'The re-run cleared them. Undo puts every one back.',
                          control: HaleyButton('Undo', _putBack, key: const ValueKey('rerun-undo')),
                        ),
                      HaleyRow(
                        mark: Icons.inventory_2_outlined,
                        title: 'Model Vault',
                        detail: 'Every model file, downloads, and files you already have.',
                        onTap: _vault,
                      ),
                      // A test aid, started by voice; here only while it is on, to turn it off.
                      if (_c.compare) HaleySwitchRow('Compare hearing models', _c.compare, (on) async {
                        await _c.setCompare(on);
                        await _load();
                      }, inset: HaleyGrid.edge, detail: 'For testing. Gemma hears each request too, and both readings go in the diagnostics log. Slows replies a little.'),
                    ]),
                  ],
                ),
    );
  }

  List<ModelVaultItem> _parts(ModelChoice m) => [for (final id in m.downloads) ?_vaultNow.item(id)];
  double? _progress(ModelChoice m) {
    final parts = _parts(m), size = parts.fold(0, (t, i) => t + i.size);
    return size == 0 ? null : (parts.fold(0, (t, i) => t + (i.present ? i.size : i.done)) / size).clamp(0.0, 1.0);
  }

  static const _places = {
    'primary': 'Does this job first.',
    'secondary': 'Steps in when the Primary cannot.',
    'fallback': 'The last resort.',
  };
  static const _marks = {'primary': Icons.looks_one_outlined, 'secondary': Icons.looks_two_outlined, 'fallback': Icons.looks_3_outlined};

  Widget _job(String job, String title, List<ModelChoice> models) {
    final picked = models.any((m) => m.slot.isNotEmpty && !m.auto), now = models.where((m) => m.inUse).firstOrNull;
    // Every model that could take a place has one, or there is none: the empty places say so in one line.
    final spare = models.any((m) => m.slot.isEmpty && m.blocked.isEmpty);
    ModelChoice? at(String slot) => models.where((m) => m.slot == slot).firstOrNull;
    final empty = [for (final s in HaleyModelChoices.slots.skip(1)) if (at(s) == null) s];
    return HaleyGroup(title: title, rows: [
      if (now == null)
        HaleyRow(
          mark: Icons.block_rounded,
          tint: Colors.amber,
          title: 'Nothing does this yet',
          detail: models.every((m) => m.blocked.isNotEmpty)
              ? 'This phone cannot run a model for it.'
              : 'Download a model below${models.any((m) => m.online) ? ', or connect an online one' : ''}.',
        ),
      for (final s in HaleyModelChoices.slots)
        if (at(s) case final m?)
          _model(job, m, models, picked)
        else if (now != null && s != 'primary' && spare)
          HaleyRow(
            key: ValueKey('empty-$job-$s'),
            mark: _marks[s],
            tint: Theme.of(context).colorScheme.onSurfaceVariant,
            over: HaleyModelChoices.slotNames[s]!,
            title: 'No model yet',
            control: HaleyButton('Choose', () => _change(job, models, s), key: ValueKey('change-$job-$s')),
          ),
      if (now != null && empty.isNotEmpty && !spare)
        HaleyRow(quiet: true, title: '${empty.map((s) => HaleyModelChoices.slotNames[s]).join(' and ')}: no other model can do this here yet.'),
      for (final m in models) if (m.slot.isEmpty) _model(job, m, models, picked),
      if (job == 'vision')
        HaleyRow(
          mark: Icons.cloud_outlined,
          title: 'Optional online picture reader',
          detail: 'Check the connected provider for compatible models. Nothing from the camera or photo library is sent.',
          control: HaleyButton(_lookingForVision ? 'Checking…' : 'Find online models',
              _chooseOnlineVision, key: const ValueKey('discover-online-vision')),
        ),
    ]);
  }

  /// Whether there is anything to choose between.
  static bool _several(List<ModelChoice> models) => models.where((m) => m.blocked.isEmpty).length > 1;

  /// One model of a job: what it is, how it stands, and the one thing to do next. The rest opens under it.
  Widget _model(String job, ModelChoice m, List<ModelChoice> models, bool picked) {
    final place = HaleyModelChoices.slotNames[m.slot] ?? '', several = _several(models);
    final theme = Theme.of(context), parts = _parts(m), busy = [for (final i in parts) if (i.busy) i];
    final done = _progress(m), why = m.present ? '' : ({for (final i in parts) if (i.message.isNotEmpty) i.message}.join(' '));
    final failed = busy.isEmpty && !m.present && parts.any((i) => i.phase == 'failed');
    final ready = m.present && m.blocked.isEmpty;
    final (Color tint, IconData icon, String words) = busy.isNotEmpty
        ? (theme.colorScheme.primary, Icons.downloading_rounded,
            busy.every((i) => i.phase == 'verifying' || i.phase == 'checking') ? 'Checking the file' : 'Downloading${done == null ? '' : ' ${(done * 100).floor()}%'}')
        : m.inUse
            ? (Colors.green, Icons.check_rounded, 'In use')
            : m.blocked.isNotEmpty
                ? (theme.colorScheme.onSurfaceVariant, Icons.block_rounded, 'Does not run on this phone')
                : failed
                    ? (Colors.amber, Icons.priority_high_rounded, 'The download stopped')
                    : ready
                        ? (theme.colorScheme.onSurfaceVariant, Icons.check_rounded, m.online ? 'Connected' : 'On this phone')
                        : m.online
                            ? (theme.colorScheme.onSurfaceVariant, Icons.cloud_off_rounded, 'Not connected')
                            : (theme.colorScheme.onSurfaceVariant, Icons.download_rounded, 'Not downloaded');
    final HaleyButton? control = busy.isNotEmpty
        ? HaleyButton('Stop', () async {
            for (final i in busy) {
              await ModelVaultService.instance.cancel(i.id);
            }
            await _watch();
          }, key: ValueKey('stop-$job-${m.id}'))
        : ready && place.isNotEmpty
            ? several || picked ? HaleyButton('Change', () => _change(job, models, m.slot), key: ValueKey(m.slot == 'primary' ? 'change-$job' : 'change-$job-${m.slot}')) : null
            : ready
                ? HaleyButton('Use', () => _useAs(job, m, models), key: ValueKey('use-$job-${m.id}'))
                : m.blocked.isNotEmpty
                    ? null
                    : m.online
                    ? HaleyButton('Connect', _connect)
                    : m.present ? null : HaleyButton(failed ? 'Try again' : 'Download', () => _download(m), key: ValueKey('download-$job-${m.id}'));
    return Column(key: ValueKey('model-$job-${m.id}'), crossAxisAlignment: CrossAxisAlignment.stretch, children: [
      HaleyRow(
        key: PageStorageKey('more-$job-${m.id}'),
        wide: true,
        mark: m.online ? Icons.cloud_outlined : Icons.memory_rounded,
        tint: tint,
        over: m.placeWords,
        title: m.name,
        state: (icon, words),
        detail: [
          if (m.blocked.isNotEmpty) m.blocked,
          if (why.isNotEmpty) why,
          if (m.recommended && !m.inUse) 'Suggested for this phone.',
          if (!m.online && m.size.isNotEmpty) '${m.size}.',
          if (m.fits && !m.online && !m.present && busy.isEmpty) 'Runs on this phone.',
          if (m.online && (job == 'song' || job == 'sound'))
            '${HaleyOnlineAudio.maker(job)}. ${HaleyOnlineAudio.rate(job)} '
            'Choosing Online as Primary lets generation use your connected key without asking each time.',
          m.note,
          if (m.slot != 'primary') _places[m.slot] ?? '',
        ].where((t) => t.isNotEmpty).join(' '),
        control: control,
        more: [
          if (place.isNotEmpty && several && control?.label != 'Change')
            _act(Icons.low_priority_rounded, 'Put another model in this place', () => _change(job, models, m.slot)),
          if (m.online && m.present && !HaleyModelChoices.ownService.contains(job)) _act(Icons.swap_horiz_rounded, 'Use another online model', _whichOnline),
          if (m.inUse && picked) _act(Icons.auto_fix_high_outlined, 'Automatic for this whole job', () => _automatic(job)),
          if (m.own && !m.present && busy.isEmpty)
            _act(Icons.playlist_remove_rounded, 'Take it off the list', () async {
              await ModelVaultService.instance.dropOwn(m.id);
              await _load();
            }),
          if (m.ownBytes > 0)
            _act(Icons.delete_outline_rounded, 'Delete from this phone (${ModelChoice.sized(m.ownBytes)})', () => _delete(m), key: ValueKey('delete-$job-${m.id}')),
        ],
      ),
      if (busy.isNotEmpty) LinearProgressIndicator(value: done, minHeight: 3, semanticsLabel: 'Downloading ${m.name}'),
    ]);
  }

  static Widget _act(IconData icon, String label, VoidCallback go, {Key? key}) => TextButton.icon(
      key: key, style: TextButton.styleFrom(padding: const EdgeInsets.symmetric(horizontal: 4)), onPressed: go, icon: Icon(icon, size: 18), label: Text(label));

  Future<void> _connect() async {
    final p = SettingsService.instance.provider;
    await showHaleyServiceSheet(context, SettingsService.instance.connected(p) ? p : 'openai');
    await _loadOnline();
  }

  Future<void> _automatic(String job) async {
    final ok = await _c.automatic(job);
    await _load();
    if (mounted) _say(ok ? '${HaleyModelChoices.jobs[job]} is automatic again.' : 'The phone did not keep that. Try again.');
  }

  Future<void> _use(String job, ModelChoice m, String slot) async {
    if (!await _pick(job, slot, m.id) || !mounted) return;
    _say(slot == 'primary' ? '${HaleyModelChoices.jobs[job]} now uses ${m.name}.' : '${m.name} is now the ${HaleyModelChoices.slotNames[slot]} for ${HaleyModelChoices.jobs[job]}.');
  }

  /// Downloads need Online features: offered here, so the owner is not sent looking for the switch.
  Future<bool> _goOnline(ModelChoice m) async {
    if (SettingsService.instance.onlineAllowed) return true;
    final yes = await showDialog<bool>(
      context: context,
      builder: (c) => AlertDialog(
        title: const Text('Turn on Online features?'),
        content: Text('Downloading ${m.name} needs the internet, and Online features are off.'),
        actions: [
          TextButton(onPressed: () => Navigator.pop(c, false), child: const Text('Stay offline')),
          FilledButton(onPressed: () => Navigator.pop(c, true), child: const Text('Turn on')),
        ],
      ),
    );
    if (yes == true) await SettingsService.instance.setOnlineAllowed(true);
    return yes == true && mounted;
  }
}
