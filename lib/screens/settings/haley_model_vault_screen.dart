import '../../widgets/haley_loading.dart';
// Model Vault screen: one tap puts Haley's offline model files in place.
// Download (only with Online features on) or bring in files already on the
// phone (only after the owner confirms). Every file is checked against its
// published size and SHA-256 before Haley uses it.
import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../../services/haley_interpreter_languages.dart';
import '../../services/haley_model_choices.dart';
import '../../services/haley_model_finder.dart';
import '../../services/haley_model_vault.dart';
import '../../services/haley_shell.dart';
import '../../widgets/haley_model_fixes.dart';
import '../../services/settings_service.dart';
import 'haley_model_choices_screen.dart';
import 'permissions_screen.dart';
import '../../widgets/haley_model_guide.dart';
import '../../widgets/haley_model_offer.dart';
import '../../widgets/haley_rows.dart';

class HaleyModelVaultScreen extends StatefulWidget {
  const HaleyModelVaultScreen({
    super.key,
    this.autoScan = false,
    this.vault,
    this.language,
  });

  /// Opens the Languages list at this interpreter language (from setup, voice or the interpreter).
  final String? language;

  /// Look for model files on the phone as soon as the screen opens.
  final bool autoScan;
  final ModelVaultService? vault;

  @override
  State<HaleyModelVaultScreen> createState() => _HaleyModelVaultScreenState();
}

class _HaleyModelVaultScreenState extends State<HaleyModelVaultScreen> with WidgetsBindingObserver {
  late final ModelVaultService _vault = widget.vault ?? ModelVaultService.instance;
  ModelVaultStatus? _s;
  Timer? _poll;
  bool _wifiOnly = true;
  Set<String> _chosen = {};
  List<ModelVaultFind>? _finds;
  bool _scanning = false;
  Set<String> _broken = const {};
  late final HaleyModelFinder _finder = HaleyModelFinder(vault: _vault);

  Future<void> _checkLinks() async {
    final s = _s;
    if (s == null || !s.available) return;
    final broken = await _finder.check(s);
    if (mounted) setState(() => _broken = broken);
  }
  String _note = '';
  // The model picker's order for this phone, per job (owner, Dec 8: setup shows what is
  // recommended as Primary, Secondary and Fallback, grouped by job, not one flat list).
  List<ModelChoice> _choices = const [];
  // The interpreter's languages, under Translation (owner, Dec 18).
  List<InterpreterLanguage> _languages = const [];
  late bool _languagesOpen = widget.language != null;

  int _languageRead = 0;
  String _onPhone = '';

  /// Reads the languages again from the choices on screen; only the newest read lands.
  Future<void> _readLanguages() async {
    final mine = ++_languageRead;
    final list = await InterpreterLanguages.read(_choices);
    if (mounted && mine == _languageRead) setState(() => _languages = list);
  }

  /// Choices and languages read together and shown as one snapshot; an older read that
  /// finishes later is dropped whole.
  Future<void> _readBoth() async {
    final mine = ++_languageRead;
    List<ModelChoice> choices;
    try {
      choices = await HaleyModelChoices.instance.list();
    } on Object {
      choices = const [];
    }
    if (!mounted || mine != _languageRead) return;
    final list = await InterpreterLanguages.read(choices);
    if (!mounted || mine != _languageRead) return;
    setState(() {
      _choices = choices;
      _languages = list;
    });
  }

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    _refresh(first: true);
    _poll = Timer.periodic(const Duration(seconds: 1), (_) => _refresh());
    if (widget.autoScan) _scan();
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    _poll?.cancel();
    super.dispose();
  }

  /// Wanted, but Haley was not allowed to look: she looks again when the owner comes back.
  bool _waiting = false;

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.resumed && _waiting) _scan();
    // Back from Android's voice settings: a new voice shows at once.
    if (state == AppLifecycleState.resumed && _languages.isNotEmpty) unawaited(_readBoth());
  }

  Future<void> _readChoices() async {
    try {
      _choices = await HaleyModelChoices.instance.list();
    } on Object {
      _choices = const [];
    }
    if (mounted) setState(() {});
  }

  Future<void> _refresh({bool first = false}) async {
    final s = await _vault.status();
    // A file arriving or leaving changes what each job and language can do: read both again then.
    final onPhone = ([for (final i in s.items) if (i.present) i.id]..sort()).join(',');
    final changed = !first && onPhone != _onPhone;
    _onPhone = onPhone;
    if (first) await _readChoices();
    if (first) unawaited(_readLanguages());
    if (changed) unawaited(_readBoth());
    if (!mounted) return;
    setState(() {
      _s = s;
      if (first) {
        final rec = _recommendedParts(s);
        _chosen = rec.where((id) => !(s.item(id)?.present ?? true)).toSet();
      }
    });
    // Every address is asked about during setup (owner, Dec 12).
    if (first) unawaited(_checkLinks());
    _tellBringing(s);
  }

  /// Minimum working set. Secondary and fallback remain opt-in.
  List<String> _recommendedParts(ModelVaultStatus s) {
    final primary = {
      for (final job in HaleyModelChoices.jobs.keys)
        if (HaleyModelGuide.start([for (final c in _choices) if (c.job == job) c]) case final c? when !c.online) ...modelParts(c, s),
    };
    return primary.isEmpty ? s.recommended : primary.toList();
  }

  /// Never suggest unticking a primary or an asset another choice shares.
  List<String> _lowestPicks(ModelVaultStatus s, Iterable<String> ids) {
    final pending = s.pendingDownloads(ids).map((i) => i.id).toSet();
    final uses = <String, int>{};
    for (final c in _choices.where((c) => !c.online)) {
      for (final id in modelParts(c, s)) {
        uses.update(id, (n) => n + 1, ifAbsent: () => 1);
      }
    }
    final protected = _recommendedParts(s).toSet();
    int rank(ModelChoice c) => switch (c.slot) {
      'fallback' => 0, '' => 1, 'secondary' => 2, _ => 9,
    };
    final candidates = [
      for (final c in _choices)
        if (!c.online && rank(c) < 9 &&
            modelParts(c, s).any(pending.contains) &&
            modelParts(c, s).where(pending.contains)
                .every((id) => uses[id] == 1 && !protected.contains(id))) c,
    ]..sort((a, b) => rank(a).compareTo(rank(b)));
    return {for (final c in candidates) c.name}.take(3).toList();
  }

  Future<bool> _roomFor(ModelVaultStatus s, Iterable<String> ids) async {
    final why = s.preflight(ids);
    if (why == null) return true;
    if (!mounted) return false;
    final drop = s.freeBytes == null ? const <String>[] : _lowestPicks(s, ids);
    await showDialog<void>(
      context: context,
      builder: (c) => AlertDialog(
        title: Text(s.freeBytes == null ? 'Free space unknown' : 'Not enough space'),
        content: Text(why + (drop.isEmpty ? '' :
          ' Optional models you can untick first: ${drop.join(', ')}.')),
        actions: [FilledButton(onPressed: () => Navigator.pop(c), child: const Text('OK'))],
      ),
    );
    return false;
  }

  /// One job: its models in the picker's order for this phone, each with one checkbox.
  List<Widget> _jobGroup(ModelVaultStatus s, String job, String title) {
    final models = [for (final c in _choices) if (c.job == job && !c.online && modelParts(c, s).isNotEmpty) c];
    if (models.isEmpty) return const [];
    int rank(ModelChoice c) => switch (c.slot) { 'primary' => 0, 'secondary' => 1, 'fallback' => 2, _ => 3 };
    models.sort((a, b) => rank(a).compareTo(rank(b)));
    return [
      HaleyGroup(title: title, rows: [for (final c in models) _modelRow(s, c)]),
      if (job == 'translate' && _languages.isNotEmpty) _languageGroup(s),
    ];
  }

  /// The interpreter's languages: closed to one line until opened, each row stating what it can do.
  Widget _languageGroup(ModelVaultStatus s) {
    final ready = _languages.where((l) => l.ready).length;
    void flip() => setState(() => _languagesOpen = !_languagesOpen);
    return HaleyGroup(title: 'Languages', rows: [
      HaleyRow(
        wide: true,
        mark: Icons.translate_rounded,
        title: '$ready of ${_languages.length} ready to speak',
        detail: 'What the interpreter can hear, translate and say in each language without the internet.',
        control: IconButton(
          tooltip: _languagesOpen ? 'Close the language list' : 'Open the language list',
          icon: Icon(_languagesOpen ? Icons.expand_less_rounded : Icons.expand_more_rounded),
          onPressed: flip,
        ),
        onTap: flip,
      ),
      if (_languagesOpen)
        for (final l in _languages) _languageRow(l, s),
    ]);
  }

  Widget _languageRow(InterpreterLanguage l, ModelVaultStatus s) {
    final colors = Theme.of(context).colorScheme;
    final limited = !l.translates || !l.hears;
    // Its language pack, both ways with English, chosen and downloaded like a model (owner, Dec 18).
    final parts = [for (final id in languagePackParts(l.name, s)) s.item(id)!];
    final missing = [for (final i in parts) if (!i.present && !i.busy) i.id];
    final busy = parts.where((i) => i.busy).toList();
    final choose = missing.isNotEmpty && busy.isEmpty;
    void tick() => setState(() => missing.every(_chosen.contains) ? _chosen.removeAll(missing) : _chosen.addAll(missing));
    double? progress;
    if (busy.isNotEmpty) {
      final size = parts.fold<int>(0, (t, i) => t + i.size);
      final done = parts.fold<int>(0, (t, i) => t + (i.present ? i.size : i.done));
      progress = size == 0 ? null : done / size;
    }
    final pack = parts.isEmpty
        ? ''
        : busy.isNotEmpty
            ? 'Downloading its language pack.'
            : missing.isEmpty
                ? 'Its language pack is on this phone.'
                : 'Language pack not downloaded (${vaultSize(missing.fold<int>(0, (t, id) => t + (s.item(id)?.size ?? 0)))}).';
    return Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
      HaleyRow(
        key: ValueKey('language-${l.name}'),
        wide: true,
        open: widget.language == l.name,
        mark: Icons.record_voice_over_rounded,
        tint: busy.isNotEmpty ? colors.primary : l.ready ? Colors.green : limited ? Colors.amber : colors.onSurfaceVariant,
        title: l.name,
        state: busy.isNotEmpty
            ? (Icons.downloading_rounded, 'Working on it')
            : (l.ready ? Icons.check_rounded : limited ? Icons.block_rounded : Icons.notes_rounded, l.state),
        detail: [l.detail, if (pack.isNotEmpty) pack].join(' '),
        control: choose
            ? Checkbox(semanticLabel: 'Choose the ${l.name} language pack', value: missing.every(_chosen.contains), onChanged: (_) => tick())
            : l.translates && l.hears && l.voice == LanguageVoice.none
                ? HaleyButton('Get voice', () async {
                    final opened = await InterpreterLanguages.getVoices();
                    _say(opened
                        ? 'Android\'s voice settings are open. Download the ${l.name} voice there, then come back.'
                        : 'This phone has no voice installer Haley can open.');
                  })
                : null,
        onTap: choose ? tick : null,
      ),
      if (progress != null) LinearProgressIndicator(value: progress, minHeight: 3, semanticsLabel: 'Downloading the ${l.name} pack'),
    ]);
  }

  Widget _modelRow(ModelVaultStatus s, ModelChoice c) {
    final colors = Theme.of(context).colorScheme;
    final parts = [for (final id in modelParts(c, s)) s.item(id)!];
    final missing = [for (final i in parts) if (!i.present && !i.busy) i.id];
    final blocked = c.blocked.isNotEmpty && missing.isNotEmpty;
    final busy = parts.where((i) => i.busy).toList();
    final size = parts.fold<int>(0, (t, i) => t + i.size);
    const gib = 1024 * 1024 * 1024;
    // Heavy: not what the picker chose for this phone, big, and a phone under 11 GB.
    final heavy = !blocked && !c.recommended && size > 1.5 * gib && s.ramBytes > 0 && s.ramBytes < 11 * gib;
    final state = busy.isNotEmpty
        ? 'Working on it'
        : missing.isEmpty
            ? 'On this phone'
            : 'Not downloaded (${vaultSize(missing.fold<int>(0, (t, id) => t + (s.item(id)?.size ?? 0)))})';
    double? progress;
    if (busy.isNotEmpty) {
      final done = parts.fold<int>(0, (t, i) => t + (i.present ? i.size : i.done));
      progress = size == 0 ? null : done / size;
    }
    void tick() => setState(() {
          if (!missing.every(_chosen.contains)) {
            _chosen.addAll(missing);
          } else {
            final primaryIds = c.slot == 'primary' ? const <String>[] : _recommendedParts(s);
            _chosen.removeAll(missing.where((id) => !primaryIds.contains(id)));
          }
        });
    final choose = missing.isNotEmpty && busy.isEmpty;
    return Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
      HaleyRow(
        wide: true,
        mark: Icons.memory_rounded,
        tint: busy.isNotEmpty ? colors.primary : missing.isEmpty ? Colors.green : colors.onSurfaceVariant,
        over: c.placeWords,
        title: c.name,
        state: (busy.isNotEmpty ? Icons.downloading_rounded : missing.isEmpty ? Icons.check_rounded : blocked ? Icons.block_rounded : Icons.download_rounded,
            blocked ? 'Does not run on this phone' : state),
        detail: [
          if (c.blocked.isNotEmpty) c.blocked,
          if (c.recommended) 'Suggested for this phone.',
          if (c.note.isNotEmpty) c.note,
          '${vaultSize(size)}.',
          if (heavy) 'Heavy for this phone: slower, and it can close other apps.',
        ].join(' '),
        control: choose ? Checkbox(semanticLabel: 'Choose ${c.name}', value: missing.every(_chosen.contains), onChanged: blocked ? null : (_) => tick()) : null,
        onTap: choose && !blocked ? tick : null,
      ),
      if (progress != null) LinearProgressIndicator(value: progress, minHeight: 3, semanticsLabel: 'Downloading ${c.name}'),
    ]);
  }

  void _say(String? text) {
    if (text == null || text.isEmpty || !mounted) return;
    setState(() => _note = text);
  }

  Future<void> _downloadAll() async {
    final ids = Set<String>.of(_chosen);
    final wifiOnly = _wifiOnly;
    final s = await _vault.status();
    if (!mounted || !await _roomFor(s, ids) || !mounted) return;
    final pending = s.pendingDownloads(ids);
    if (pending.isEmpty) {
      _say(s.available ? 'No new downloads needed.' : 'Model Vault status is unavailable.');
      return;
    }
    final size = vaultSize(s.bytesToFetch(ids));
    final ok = await showDialog<bool>(
      context: context,
      builder: (c) => AlertDialog(
        title: const Text('Download model files?'),
        content: Text('Haley will download $size from Hugging Face and Haley\'s model release on GitHub'
            '${wifiOnly ? ' over Wi-Fi only' : ', using mobile data if needed'}. '
            'Android keeps going in the background and shows its own progress notification. '
            'Each file is checked before Haley uses it.'),
        actions: [
          TextButton(onPressed: () => Navigator.pop(c, false), child: const Text('Not now')),
          FilledButton(onPressed: () => Navigator.pop(c, true), child: const Text('Download')),
        ],
      ),
    );
    if (ok != true || !mounted) return;
    final now = await _vault.status();
    if (!mounted || !await _roomFor(now, ids) || !mounted) return;
    if (now.pendingDownloads(ids).isEmpty) {
      _say(now.available ? 'No new downloads needed.' : 'Model Vault status is unavailable.');
      return;
    }
    _say(await _vault.downloadAll(ids, now, wifiOnly: wifiOnly) ?? 'Downloads started.');
    await _refresh();
  }

  Future<void> _scan() async {
    if (_scanning) return;
    setState(() {
      _scanning = true;
      _note = '';
    });
    var found = await _vault.scan();
    // Looking for models is the owner's tap: with Haley's own shell paired she allows
    // herself to read Download and Documents, then looks again (owner, Dec 8).
    // Looked at again either way: it may have been allowed by hand while the shell was tried.
    var allowed = false;
    if (found == null) {
      allowed = await _allowFilesByShell();
      found = await _vault.scan();
    }
    allowed = allowed && found != null;
    if (!mounted) return;
    setState(() {
      _scanning = false;
      _waiting = found == null;
      _finds = found;
      if (found == null) {
        _note = 'Haley needs "All files access" to look in Download and Documents. Or pick the file yourself.';
      } else if (found.isEmpty) {
        _note = 'No model files found in Download, Documents or the main folder.';
      }
      if (allowed) _note = '$_allowedHerself $_note'.trim();
    });
    if (found != null && _vault.lastTake.isNotEmpty) await _askOnce(allowed);
  }

  /// One yes for everything she found, then no more questions (owner, Dec 5 and 13: importing is
  /// automatic, never manual; Dec 29: "There should be one approval. And then that's it.").
  static const _allowedHerself = 'To look for her models, Haley turned on All files access for herself, '
      'through the shell you paired. You can turn it off in Android settings.';

  Future<void> _askOnce(bool allowed) async {
    final take = _vault.lastTake;
    final size = vaultSize(take.fold(0, (s, f) => s + f.size));
    final names = {for (final f in take) f.title}.toList()..sort();
    final files = take.length == 1 ? '1 model file' : '${take.length} model files';
    final yes = await showDialog<bool>(
      context: context,
      builder: (c) => AlertDialog(
        title: Text('Move ${take.length == 1 ? 'it' : 'them all'} into Haley?'),
        content: SingleChildScrollView(
          child: Text('Haley found $files on this phone ($size). She checks each one and moves it into her own '
              'folder. The original goes only after hers is in place and right.\n\n${names.join(', ')}'
              '${allowed ? '\n\n$_allowedHerself' : ''}'),
        ),
        actions: [
          TextButton(onPressed: () => Navigator.pop(c, false), child: const Text('Not now')),
          FilledButton(onPressed: () => Navigator.pop(c, true), child: Text(take.length == 1 ? 'Move it in' : 'Move them all')),
        ],
      ),
    );
    if (yes != true) return;
    final why = await _vault.takeIn([for (final f in take) f.path]);
    if (why != null) return _say(why);
    _bringing = true;
    if (mounted) setState(() => _finds = null);
    await _refresh();
  }

  bool _bringing = false;

  /// Says how far she is, also when this page was left and opened again.
  void _tellBringing(ModelVaultStatus s) {
    final b = s.bringing;
    if (b == null || (b.over && !_bringing)) return;
    _bringing = !b.over;
    _say(!b.over
        ? 'Checking and moving in file ${b.n} of ${b.of}. Haley can be left open while she works.'
        : b.left.isEmpty
            ? 'All ${b.of} files are in Haley and checked. Nothing was left behind.'
            : '${b.moved} of ${b.of} files are in Haley and checked. These stayed where they were:\n${b.left.join('\n')}');
  }

  Future<bool> _allowFilesByShell() async {
    try {
      final pkg = await const MethodChannel('com.local.haley/permission_setup').invokeMethod<String>('package');
      if (pkg == null || !RegExp(r'^[A-Za-z0-9_.]+$').hasMatch(pkg)) return false;
      final out = await HaleyShell.runForSetup('appops set $pkg MANAGE_EXTERNAL_STORAGE allow ; echo HALEY_OK');
      return out != null && out.contains('HALEY_OK');
    } on Object {
      return false;
    }
  }

  /// From the guide, where every file was named with its size: the owner's tap on Download,
  /// which also says it turns Online features on when they are off.
  Future<bool> _downloadPicked(GuideDownload order) async {
    final ids = order.ids;
    var s = await _vault.status();
    if (!mounted) return false;
    // The yes was for what the button named. More files, more bytes or going online needs a new one.
    if (s.bytesToFetch(ids) > order.bytes || (order.online && !s.online)) {
      _say('Something changed since you opened this page, so nothing was downloaded. Check the list and tap Download again.');
      await _refresh();
      return false;
    }
    if (!mounted || !await _roomFor(s, ids) || !mounted) return false;
    if (!s.online) {
      await SettingsService.instance.setOnlineAllowed(true);
      s = await _vault.status();
      if (!mounted) return false;
    }
    final why = await _vault.downloadAll(ids, s, wifiOnly: _wifiOnly);
    _say(why ?? 'Downloads started. Android keeps going in the background.');
    await _refresh();
    return why == null;
  }

  Future<void> _pick() async {
    final r = await _vault.pick();
    if (r.why != null) _say(r.why);
    if (r.find != null) await _confirmImport(r.find!);
  }

  Future<void> _confirmImport(ModelVaultFind f) async {
    final title = _s?.item(f.id)?.title ?? f.id;
    final canMove = f.path != null;
    final choice = await showDialog<String>(
      context: context,
      builder: (c) => AlertDialog(
        title: Text('Use this file for $title?'),
        content: Text('${f.name} (${vaultSize(f.size)}). Haley checks it against the published file first. '
            '${canMove ? 'Copy keeps the original; Move saves space by moving it into Haley\'s folder.' : 'It is copied; the original stays where it is.'}'),
        actions: [
          TextButton(onPressed: () => Navigator.pop(c), child: const Text('Cancel')),
          if (canMove) TextButton(onPressed: () => Navigator.pop(c, 'move'), child: const Text('Move')),
          FilledButton(onPressed: () => Navigator.pop(c, 'copy'), child: const Text('Copy')),
        ],
      ),
    );
    if (choice == null) return;
    _say(await _vault.import(f, move: choice == 'move') ?? 'Checking and bringing in $title.');
    setState(() => _finds?.remove(f));
    await _refresh();
  }

  @override
  Widget build(BuildContext context) {
    final s = _s;
    final theme = Theme.of(context);
    return Scaffold(
      appBar: AppBar(title: const Text('Model Vault')),
      body: s == null
          ? const HaleyLoading('Checking offline models')
          : !s.available
              ? const Center(child: Text('Model Vault is not in this build.'))
              : ListView(
                  padding: const EdgeInsets.all(16),
                  children: [
                    HaleyBrokenLinks(broken: _broken, status: s, onFixed: _checkLinks, finder: _finder, vault: _vault),
                    if (_choices.isEmpty) ...[
                      Text('Haley\'s skills come from models: files that let her think, listen, speak and make '
                          'pictures right on your phone, with nothing sent anywhere. Tick the ones you want.',
                          style: theme.textTheme.bodyMedium),
                      if (s.summary.isNotEmpty)
                        HaleyGroup(title: 'This phone', rows: [HaleyRow(mark: Icons.phone_android_rounded, title: s.summary, quiet: true)]),
                    ] else ...[
                      HaleyModelGuide(
                        choices: _choices,
                        status: s,
                        wifiOnly: _wifiOnly,
                        onWifiOnly: (v) => setState(() => _wifiOnly = v),
                        onDownload: _downloadPicked,
                        onProvider: _readChoices,
                        onPicked: (c, slot) => HaleyModelChoices.instance.place(c.job, slot, c.id, _choices),
                        onFirst: (c, settled) => offerForOtherJobs(context, HaleyModelChoices.instance, c, _choices, settled: settled, onUndone: _readChoices),
                      ),
                      const SizedBox(height: 16),
                      Text('Or choose file by file', style: theme.textTheme.titleMedium),
                    ],
                    const SizedBox(height: 4),
                    HaleySmall('Free space: ${s.freeSpaceLabel}'),
                    if (_note.isNotEmpty) ...[
                      const SizedBox(height: 12),
                      Card(margin: EdgeInsets.zero, child: HaleyRow(mark: Icons.info_outline_rounded, title: _note, quiet: true)),
                    ],
                    const SizedBox(height: 12),
                    // Owner, Dec 8: Select all and Download at the top, the list below.
                    _downloadGroup(s),
                    _importGroup(s),
                    if (_choices.isEmpty)
                      HaleyGroup(title: 'Files', rows: [for (final i in s.items) _itemRow(i)])
                    else ...[
                      for (final job in HaleyModelChoices.jobs.entries) ..._jobGroup(s, job.key, job.value),
                      // Files no job lists (none today) still show, one by one.
                      if ([for (final i in s.items) if (!i.id.startsWith('pack-') && !_choices.any((c) => modelParts(c, s).contains(i.id))) _itemRow(i)] case final rest when rest.isNotEmpty)
                        HaleyGroup(title: 'Other files', rows: rest),
                    ],
                  ],
                ),
    );
  }

  Widget _itemRow(ModelVaultItem i) {
    final colors = Theme.of(context).colorScheme;
    final state = switch (i.phase) {
      'ready' => i.verified ? 'Ready and checked' : 'In place (checked on first use)',
      'done' => 'Ready',
      'downloading' => 'Downloading ${_pct(i)}',
      'paused' => 'Paused ${_pct(i)}',
      'verifying' || 'checking' => 'Checking ${_pct(i)}',
      'copying' => 'Copying ${_pct(i)}',
      'failed' => 'Not in place',
      _ => 'Not downloaded (${vaultSize(i.size)})',
    };
    final choose = !i.present && !i.busy;
    void tick() => setState(() => _chosen.contains(i.id) ? _chosen.remove(i.id) : _chosen.add(i.id));
    return Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
      HaleyRow(
        wide: true,
        mark: Icons.memory_rounded,
        tint: i.busy ? colors.primary : i.present ? Colors.green : i.phase == 'failed' ? Colors.amber : colors.onSurfaceVariant,
        title: i.title,
        state: (i.busy ? Icons.downloading_rounded : i.present ? Icons.check_rounded : i.phase == 'failed' ? Icons.priority_high_rounded : Icons.download_rounded, state),
        detail: [i.blocked, i.message, i.purpose].where((t) => t.isNotEmpty).join(' '),
        control: choose
            ? Checkbox(semanticLabel: 'Choose ${i.title}', value: _chosen.contains(i.id), onChanged: i.blocked.isNotEmpty ? null : (_) => tick())
            : i.busy && i.phase != 'verifying'
                ? HaleyButton('Stop', () async {
                    await _vault.cancel(i.id);
                    await _refresh();
                  })
                : null,
        onTap: choose && i.blocked.isEmpty ? tick : null,
      ),
      if (i.busy) LinearProgressIndicator(value: i.progress, minHeight: 3, semanticsLabel: 'Downloading ${i.title}'),
    ]);
  }

  String _pct(ModelVaultItem i) {
    final p = i.progress;
    return p == null ? '' : '${(p * 100).floor()}% of ${vaultSize(i.size)}';
  }

  Widget _downloadGroup(ModelVaultStatus s) {
    final todo = _chosen.where((id) => !(s.item(id)?.present ?? true) && !(s.item(id)?.busy ?? true));
    final missing = [for (final i in s.missing) i.id];
    if (!s.online) {
      return HaleyGroup(title: 'Download', rows: [
        HaleyRow(
          wide: true,
          mark: Icons.cloud_off_rounded,
          title: 'Online features are off',
          detail: 'Haley will not download anything until you turn them on.',
          control: HaleyButton('Open Settings', () async {
            await Navigator.of(context).push<void>(MaterialPageRoute<void>(builder: (_) => const PermissionsScreen()));
            await _refresh();
          }),
        ),
      ]);
    }
    return HaleyGroup(title: 'Download', rows: [
      if (_choices.isNotEmpty && missing.isNotEmpty)
        HaleyRow(
          wide: true,
          mark: Icons.recommend_outlined,
          title: 'Suggested models',
          detail: 'Haley checked this phone and marked the best models for each job below.',
          control: HaleyButton('Select', () => setState(() => _chosen = _recommendedParts(s)
              .where((id) => !(s.item(id)?.present ?? true) && !(s.item(id)?.busy ?? true))
              .toSet()), key: const ValueKey('get-recommended')),
        ),
      if (missing.isNotEmpty)
        CheckboxListTile(
          title: Text('Select all missing (${missing.length})'),
          subtitle: Text('${s.missingWords}. Tick this, then tap Download below.'),
          value: missing.every(_chosen.contains),
          onChanged: (v) => setState(() => v == true ? _chosen.addAll(missing) : _chosen.removeAll(missing)),
        ),
      HaleySwitchRow('Wi-Fi only', _wifiOnly, (v) => setState(() => _wifiOnly = v), inset: HaleyGrid.edge),
      Padding(
        padding: const EdgeInsets.all(HaleyGrid.edge),
        child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
          HaleySmall('Selected: ${vaultSize(s.bytesToFetch(todo))}.${s.preflight(todo) != null ? ' Check storage before downloading.' : ''}'),
          const SizedBox(height: 8),
          FilledButton.icon(
            icon: const Icon(Icons.download),
            label: Text(todo.isEmpty ? 'Nothing to download' : 'Download all (${vaultSize(s.bytesToFetch(todo))})'),
            onPressed: todo.isEmpty ? null : _downloadAll,
          ),
        ]),
      ),
    ]);
  }

  Widget _importGroup(ModelVaultStatus s) => HaleyGroup(title: 'Already have the files?', rows: [
        HaleyRow(
          wide: true,
          mark: Icons.search_rounded,
          title: 'Find on this phone',
          detail: 'Looks in Download, Documents and the main folder.',
          control: _scanning ? const SizedBox(width: 20, height: 20, child: CircularProgressIndicator(strokeWidth: 2)) : HaleyButton('Find', _scan),
        ),
        HaleyRow(
          wide: true,
          mark: Icons.folder_open_rounded,
          title: 'Pick a file',
          detail: 'Choose one model file yourself.',
          control: HaleyButton('Pick', _pick),
        ),
        if (!s.allFilesAccess)
          HaleyRow(
            wide: true,
            mark: Icons.lock_open_rounded,
            title: 'All files access',
            detail: 'Lets Haley look for model files by herself.',
            control: HaleyButton('Allow', () {
              _waiting = true;
              unawaited(_vault.openAccess());
            }),
          ),
        for (final f in _finds ?? const <ModelVaultFind>[])
          HaleyRow(
            wide: true,
            mark: Icons.insert_drive_file_outlined,
            title: f.name,
            state: (s.item(f.id)?.present ?? false) ? (Icons.check_rounded, 'Already in place') : null,
            detail: '${s.item(f.id)?.title ?? f.id}. ${vaultSize(f.size)}.',
            control: (s.item(f.id)?.present ?? false) ? null : HaleyButton('Use', () => _confirmImport(f)),
          ),
      ]);
}
