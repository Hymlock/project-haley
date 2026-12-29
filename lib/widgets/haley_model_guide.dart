import 'package:flutter/material.dart';

import '../screens/settings/haley_ai_providers.dart';
import '../services/haley_model_choices.dart';
import '../services/haley_model_vault.dart';
import '../services/haley_translation.dart';
import '../theme/app_theme.dart';
import 'haley_rows.dart';

/// The vault files that make up one model of the picker's list.
List<String> modelParts(ModelChoice c, ModelVaultStatus s) {
  if (c.downloads.isNotEmpty) {
    return [for (final id in c.downloads.toSet()) if (s.item(id) != null) id];
  }
  // Older Android builds did not include explicit dependency IDs.
  bool Function(String) match = switch ('${c.job}:${c.id}') {
    'chat:gemma' || 'agent:gemma' || 'translate:gemma' => (id) => id == 'gemma' || id == 'gemma-vision',
    // Hearing directly needs Gemma's sidecar (the picture and sound reader) too.
    'speech:gemma' => (id) => id == 'gemma' || id == 'gemma-vision',
    'chat:nemotron' || 'agent:nemotron' || 'translate:nemotron' => (id) => id == 'nemotron',
    'speech:nemotron' => (id) => id == 'speech' || id.startsWith('speech-'),
    'speech:small' => (id) => id.startsWith('small-'),
    'picture:flux2-klein' => (id) => id == 'flux' || id.startsWith('flux-'),
    'picture:sdxs' => (id) => id == 'sdxs',
    'song:ace-step-4b' => (id) => id.startsWith('song-') && id != 'song-planner-1.7b',
    'song:ace-step-1.7b' => (id) => id.startsWith('song-') && id != 'song-planner-4b',
    'translate:m2m100' => (id) => id.startsWith('translate-'),
    'wake:zipformer-kws' => (id) => id.startsWith('wake-'),
    'voice:kokoro' => (id) => false,
    'languages:whisper-turbo' => (id) => id.startsWith('languages-turbo'),
    'languages:whisper-base' => (id) => id.startsWith('languages-base'),
    'search:minilm' => (id) => id == 'search',
    _ => c.job == 'sound' ? (id) => id.startsWith('sound-') : (id) => false,
  };
  return [for (final i in s.items) if (match(i.id)) i.id];
}

/// The vault files of [language]'s pack, both ways with English ("pack-en-es-*", "pack-es-en-*").
List<String> languagePackParts(String language, ModelVaultStatus s) {
  final code = HaleyTranslation.languages[language.toLowerCase()];
  if (code == null || code == 'en') return const [];
  return [for (final i in s.items) if (i.id.startsWith('pack-en-$code-') || i.id.startsWith('pack-$code-en-')) i.id];
}

/// What a download button named when it was tapped: exactly these files, this much, and whether
/// Online features were on.
typedef GuideDownload = ({Set<String> ids, int bytes, bool online});

/// Model Vault's setup (owner, Dec 12: "It should walk you through understanding and picking
/// your models", on every version, and no pop-up "before anything is even looked at").
/// It names each suggested model with what it does, its size and why it suits this phone, then
/// goes job by job for an owner who wants to choose. Nothing downloads without a tap on a
/// button that says how much.
class HaleyModelGuide extends StatefulWidget {
  const HaleyModelGuide({
    super.key,
    required this.choices,
    required this.status,
    required this.wifiOnly,
    required this.onWifiOnly,
    required this.onDownload,
    this.onPicked,
    this.onFirst,
    this.onProvider,
  });

  final List<ModelChoice> choices;
  final ModelVaultStatus status;
  final bool wifiOnly;
  final ValueChanged<bool> onWifiOnly;

  /// The owner's tap: these vault files, over the internet. False when nothing was started.
  final Future<bool> Function(GuideDownload order) onDownload;

  /// The owner put a model in a slot of its job. False when the phone did not take it.
  final Future<bool> Function(ModelChoice c, String slot)? onPicked;

  /// A model the owner made first: offered for the other jobs it does, but not those they just chose for.
  final Future<void> Function(ModelChoice c, Set<String> settled)? onFirst;

  /// A provider was connected or changed: the choices are to be read again.
  final VoidCallback? onProvider;

  /// What each job is, for someone who has never heard of a model.
  static const explains = {
    'speech': 'Turns what you say into words.',
    'chat': 'Answers questions and talks with you.',
    'agent': 'Plans and carries out jobs that take several steps.',
    'picture': 'Makes pictures from a description.',
    'sound': 'Makes sound effects and short clips.',
    'song': 'Writes and sings songs.',
    'translate': 'Translates between languages.',
    'languages': 'Lets the interpreter hear the other person in their own language.',
    'voice': 'The voice Haley speaks with.',
    'wake': 'Waits for you to say her name.',
    'search': 'Finds the right memory when you ask about something.',
  };

  /// The model a job starts with: what it uses here now, or what suits this phone best.
  static ModelChoice? start(List<ModelChoice> options) =>
      options.where((c) => c.slot == 'primary' && c.blocked.isEmpty && (!c.auto || c.online)).firstOrNull ??
      options.where((c) => c.recommended && c.blocked.isEmpty).firstOrNull ??
      options.where((c) => c.slot == 'primary' && c.blocked.isEmpty).firstOrNull;

  /// Why [c] is the suggestion, in plain words, from what is known about this phone.
  static String why(ModelChoice c, List<ModelChoice> options, ModelVaultStatus s) {
    final local = [for (final o in options) if (!o.online) o];
    final cannot = [for (final o in local) if (o.blocked.isNotEmpty && o.id != c.id) o];
    if (c.online && c.job == 'speech') return 'It understands you much better than the small recogniser. What you say after her name is sent to that service.';
    if (c.online) {
      return cannot.isNotEmpty && cannot.length == local.length
          ? 'No model for this can run on this phone (${_bare(cannot.first.blocked)}), so your online provider does it.'
          : 'You connected an online provider, so it does this first. The phone can still do it offline if you add a model here.';
    }
    if (!c.recommended) return c.auto ? 'Haley uses this one now.' : 'This is your own choice.';
    if (cannot.isNotEmpty) {
      return 'The best one that runs on this phone. ${cannot.map((o) => '${o.name}: ${_bare(o.blocked)}').join('. ')}.';
    }
    if (local.length == 1) return 'It runs on this phone, and it is the one Haley has for this.';
    final gb = (s.ramBytes / (1 << 30)).ceil();
    return s.ramBytes > 0
        ? 'The best match for this phone, with its $gb GB of memory.'
        : 'The best match for this phone.';
  }

  static String _bare(String reason) => reason.endsWith('.') ? reason.substring(0, reason.length - 1) : reason;

  @override
  State<HaleyModelGuide> createState() => _HaleyModelGuideState();
}

class _HaleyModelGuideState extends State<HaleyModelGuide> {
  /// -1 is the list of suggestions, then the online model, one step per job, and the review.
  int _step = -1;
  bool _busy = false;

  /// What happened to the last save, in words.
  String _said = '';

  /// Jobs an online model does first that also keep this phone's own model for offline use.
  final Set<String> _backup = {};

  /// What the owner chose per job; '' is none. A job not here keeps its suggestion.
  final Map<String, String> _picked = {};

  List<ModelChoice> _options(String job) => [for (final c in widget.choices) if (c.job == job) c];

  /// Requests are read by the conversation models, so the router is not a separate question.
  late final List<String> _jobs = [
    for (final job in HaleyModelChoices.jobs.keys)
      if (job != 'route' && _options(job).isNotEmpty) job,
  ];

  static const _online = 'online';
  late final List<String> _steps = [if (widget.choices.any((c) => c.online)) _online, ..._jobs];

  /// The connected online model, when there is one.
  ModelChoice? get _provider => widget.choices.where((c) => c.online && c.present && !HaleyModelChoices.ownService.contains(c.job)).firstOrNull;

  /// Jobs this phone can only do online, in the words of the list.
  List<String> get _onlyOnline => [
        for (final job in _jobs)
          if (_options(job).any((c) => c.online) && _options(job).every((c) => c.online || c.blocked.isNotEmpty))
            HaleyModelChoices.jobs[job]!.toLowerCase(),
      ];

  ModelChoice? _choice(String job, {bool suggested = false}) {
    final options = _options(job);
    final id = suggested ? null : _picked[job];
    if (id == null) return HaleyModelGuide.start(options);
    return options.where((c) => c.id == id).firstOrNull;
  }

  Set<String> _files({required bool suggested}) => {
        for (final job in _jobs)
          ...[
            if (_choice(job, suggested: suggested) case final c? when !c.online) ...modelParts(c, widget.status),
            // The small translator comes along: it answers while the phone is locked or the big model is busy.
            if (job == 'translate' && suggested && _choice(job, suggested: true)?.online == false)
              if (_options(job).where((c) => c.id == 'm2m100').firstOrNull case final small?) ...modelParts(small, widget.status),
            if (!suggested && _backup.contains(job) && (_choice(job)?.online ?? false))
              if (_phoneModel(job) case final c?) ...modelParts(c, widget.status),
          ],
      };

  /// The model on the phone that suits a job best, for when an online one leads.
  ModelChoice? _phoneModel(String job) {
    final can = [for (final c in _options(job)) if (!c.online && c.blocked.isEmpty && modelParts(c, widget.status).isNotEmpty) c];
    return can.where((c) => c.recommended).firstOrNull ?? can.firstOrNull;
  }

  /// The jobs whose model the owner changed.
  List<ModelChoice> get _changes => [
        for (final job in _jobs)
          if (_choice(job) case final c? when c.id != _choice(job, suggested: true)?.id) c,
      ];

  /// Only the dedicated Save button may change model choices.
  Future<bool> _save() async {
    final refused = <String>[];
    final changes = _step < 0 ? const <ModelChoice>[] : _changes;
    for (final c in changes) {
      var ok = false;
      try {
        ok = await widget.onPicked?.call(c, 'primary') ?? false;
      } on Object {
        ok = false;
      }
      if (!ok) refused.add('${HaleyModelChoices.jobs[c.job]}: ${c.name}');
      if (ok && mounted) await widget.onFirst?.call(c, _picked.keys.toSet());
    }
    if (!mounted) return refused.isEmpty;
    setState(() => _said = refused.isNotEmpty
        ? 'The phone did not keep this choice: ${refused.join(', ')}. Try again, or set it in Model selection.'
        : changes.isEmpty ? '' : 'Saved. Haley uses these from now on.');
    widget.onProvider?.call();
    return refused.isEmpty;
  }

  /// One line of facts: the size and whether anything has to be fetched.
  String _state(ModelChoice c) {
    if (c.online) return c.present ? 'Online. Nothing to download.' : 'Online, once you connect a provider. Nothing to download.';
    final items = [for (final id in modelParts(c, widget.status)) widget.status.item(id)!];
    if (items.isEmpty) return 'Nothing to download.';
    final size = vaultSize(items.fold<int>(0, (t, i) => t + i.size));
    if (items.every((i) => i.present)) return '$size, on this phone.';
    return items.any((i) => i.busy) ? '$size, on its way.' : '$size to download.';
  }

  Future<void> _run(Future<void> Function() job) async {
    setState(() => _busy = true);
    try {
      await job();
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  /// One line of the list, in the same order as Haley's rows: the name, how it stands, then the rest.
  Widget _line(String title, {(IconData, String)? state, List<String> more = const [], Widget? button}) => Padding(
        padding: const EdgeInsets.only(top: 10),
        child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
          const Divider(height: 1),
          const SizedBox(height: 10),
          Text(title, style: const TextStyle(fontSize: HaleyDesign.label, fontWeight: FontWeight.w700)),
          if (state case (final icon, final words))
            Padding(
              padding: const EdgeInsets.symmetric(vertical: 3),
              child: Row(children: [
                Icon(icon, size: 13, color: Theme.of(context).colorScheme.primary),
                const SizedBox(width: 4),
                Flexible(child: Text(words, style: TextStyle(fontSize: HaleyDesign.small, fontWeight: FontWeight.w700, color: Theme.of(context).colorScheme.primary))),
              ]),
            ),
          for (final m in more) if (m.isNotEmpty) HaleySmall(m),
          ?button,
        ]),
      );

  Widget _model(ThemeData theme, String job, ModelChoice? c) {
    final own = c != null && c.online && _step >= 0 && _backup.contains(job) ? _phoneModel(job) : null;
    return _line(
      '${HaleyModelChoices.jobs[job]}: ${c?.name ?? 'none for now'}',
      state: c == null ? null : (c.online ? Icons.cloud_outlined : c.present ? Icons.check_rounded : Icons.download_rounded, _state(c)),
      more: [
        HaleyModelGuide.explains[job] ?? '',
        if (c != null) HaleyModelGuide.why(c, _options(job), widget.status)
        else if (!_picked.containsKey(job))
          _options(job).map((o) => o.blocked).where((b) => b.isNotEmpty).firstOrNull ?? 'You can add one later.',
        if (own != null) 'Also on this phone for offline: ${own.name}. ${_state(own)}',
      ],
    );
  }

  List<Widget> _fetch(ThemeData theme, {required bool suggested}) {
    final ids = _files(suggested: suggested);
    final size = widget.status.bytesToFetch(ids);
    final busy = ids.any((id) => widget.status.item(id)?.busy ?? false);
    final save = !suggested && _changes.isNotEmpty;
    if (size == 0) {
      return [
        const SizedBox(height: 12),
        Text(busy ? 'These models are downloading now.' : 'Nothing to download: everything listed here is ready.'),
        if (save) _saveButton(),
        if (!suggested && _said.isNotEmpty) Text(_said),
      ];
    }
    final order = (ids: {for (final i in widget.status.pendingDownloads(ids)) i.id}, bytes: size, online: widget.status.online);
    final short = widget.status.preflight(ids);
    return [
      SwitchListTile(
        contentPadding: EdgeInsets.zero,
        title: const Text('Wi-Fi only'),
        value: widget.wifiOnly,
        onChanged: widget.onWifiOnly,
      ),
      Text(
        'Free on this phone: ${widget.status.freeSpaceLabel}. The files come from Hugging Face and Haley\'s model release on GitHub, and are checked before Haley uses them.'
        '${widget.status.online ? '' : ' Downloading turns on Online features, which you can turn off again in Permissions.'}',
        style: theme.textTheme.bodySmall,
      ),
      if (short != null) Text(short, style: theme.textTheme.bodySmall?.copyWith(color: theme.colorScheme.error)),
      // Without all-files access a backup in Downloads is out of her sight, and she would fetch
      // again what is already here (owner's phone, Dec 13).
      if (!widget.status.allFilesAccess)
        const Text('Have a copy of the models in this phone\'s Downloads? Allow "All files access" first, and Haley moves it in instead of downloading.'),
      const SizedBox(height: 8),
      FilledButton.icon(
        key: ValueKey(suggested ? 'guide-download-suggested' : 'guide-download-picked'),
        icon: const Icon(Icons.download),
        label: Text('${suggested ? 'Download all suggested models' : 'Download my models'} (${vaultSize(size)})'),
        onPressed: _busy
            ? null
            : () => _run(() async {
                  if (!await widget.onDownload(order) || !mounted) return;
                  if (_changes.isNotEmpty && !suggested) {
                    setState(() => _said = 'Download started. Model choices stay as they are until you save them.');
                  }
                }),
      ),
      if (save) _saveButton(),
      if (_said.isNotEmpty) Text(_said),
    ];
  }

  Widget _saveButton() => TextButton.icon(
        key: const ValueKey('guide-save'),
        icon: const Icon(Icons.check, size: 18),
        label: const Text('Save model choices, no download'),
        onPressed: _busy ? null : () => _run(_save),
      );

  List<Widget> _overview(ThemeData theme) => [
        Text('Models for this phone', style: theme.textTheme.titleMedium),
        const SizedBox(height: 4),
        Text('A model is a file that gives Haley one ability. She checked this phone and suggests these. '
            'Nothing downloads until you say so.', style: theme.textTheme.bodyMedium),
        if (widget.status.summary.isNotEmpty)
          Padding(padding: const EdgeInsets.only(top: 8), child: Text(widget.status.summary)),
        if (_steps.first == _online) _onlineLine(),
        for (final job in _jobs) _model(theme, job, _choice(job, suggested: true)),
        const SizedBox(height: 12),
        OutlinedButton.icon(
          key: const ValueKey('guide-walk'),
          icon: const Icon(Icons.signpost_outlined),
          label: const Text('Walk me through it'),
          onPressed: () => setState(() => _step = 0),
        ),
        ..._fetch(theme, suggested: true),
      ];

  Widget _onlineLine() {
    final only = _onlyOnline;
    return _line(
      _provider?.name ?? 'Online model: not connected',
      more: [
        only.isEmpty
            ? 'Optional. A large model from a provider you choose, with your own key. Haley still works offline without it.'
            : 'A large model from a provider you choose, with your own key. This phone needs one for: ${only.join(', ')}.',
      ],
      button: TextButton.icon(
        key: const ValueKey('guide-connect'),
        style: TextButton.styleFrom(padding: const EdgeInsets.only(right: 8)),
        icon: const Icon(Icons.cloud_outlined, size: 18),
        label: Text(_provider == null ? 'Connect an online model' : 'Change the online model'),
        onPressed: () => setState(() => _step = 0),
      ),
    );
  }

  List<Widget> _connect(ThemeData theme) => [
        Text('Step 1 of ${_steps.length}', style: theme.textTheme.bodySmall),
        Text('Online model', style: theme.textTheme.titleMedium),
        Text('This is a much larger model, run by a company you choose. Haley can use it for conversation, '
            'planning and translation. ${_onlyOnline.isEmpty ? 'You can skip this and stay offline.' : 'This phone needs one for: ${_onlyOnline.join(', ')}.'}'),
        const SizedBox(height: 8),
        const Text('1. Turn on Online features below if they are off.\n'
            '2. Tap Add a provider, then Connect beside the one you want.\n'
            "3. Paste your own key from that provider's website. Haley checks it when you save.\n"
            'What you ask the online model is sent to that provider, and it may charge you.'),
        const SizedBox(height: 8),
        HaleyAiProviders(onChanged: widget.onProvider),
        const SizedBox(height: 8),
        _moves(_provider == null ? 'Not now' : 'Next'),
      ];

  List<Widget> _job(ThemeData theme, String job) {
    final options = _options(job);
    final now = _picked[job] ?? HaleyModelGuide.start(options)?.id ?? '';
    final small = theme.textTheme.bodySmall;
    Widget option({required String id, required String name, required List<String> lines, bool best = false, bool can = true}) =>
        ListTile(
          key: ValueKey('guide-$job-${id.isEmpty ? 'none' : id}'),
          contentPadding: EdgeInsets.zero,
          enabled: can,
          selected: now == id,
          leading: Icon(now == id ? Icons.radio_button_checked : Icons.radio_button_off),
          title: Text(name),
          subtitle: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
            if (best) Text('Suggested for this phone', style: small?.copyWith(color: theme.colorScheme.primary, fontWeight: FontWeight.w600)),
            for (final line in lines) if (line.isNotEmpty) Text(line, style: small),
          ]),
          onTap: can ? () => setState(() => _picked[job] = id) : null,
        );
    return [
      Text('Step ${_step + 1} of ${_steps.length}', style: small),
      Text(HaleyModelChoices.jobs[job]!, style: theme.textTheme.titleMedium),
      Text(HaleyModelGuide.explains[job] ?? ''),
      for (final c in options)
        option(
          id: c.id,
          name: c.name,
          best: c.recommended && c.blocked.isEmpty,
          can: c.blocked.isEmpty,
          lines: [
            c.note,
            c.blocked.isEmpty ? _state(c) : c.blocked,
            if (c.recommended && c.blocked.isEmpty) HaleyModelGuide.why(c, options, widget.status),
          ],
        ),
      if (options.any((c) => c.id == now && c.online))
        if (_phoneModel(job) case final c?)
          CheckboxListTile(
            key: ValueKey('guide-$job-backup'),
            contentPadding: EdgeInsets.zero,
            title: Text('Also keep ${c.name} for when you are offline'),
            subtitle: Text(_state(c)),
            value: _backup.contains(job),
            onChanged: (on) => setState(() => on == true ? _backup.add(job) : _backup.remove(job)),
          ),
      option(id: '', name: 'Nothing new for now', lines: const ['Haley keeps what she already has. You can come back any time.']),
      if (_provider == null && options.any((c) => c.online))
        TextButton.icon(
          icon: const Icon(Icons.cloud_outlined, size: 18),
          label: const Text('Connect an online model'),
          onPressed: () => setState(() => _step = 0),
        ),
      const SizedBox(height: 8),
      _moves(_step == _steps.length - 1 ? 'See my list' : 'Next'),
    ];
  }

  List<Widget> _review(ThemeData theme) => [
        Text('Your models', style: theme.textTheme.titleMedium),
        for (final job in _jobs) _model(theme, job, _choice(job)),
        ..._fetch(theme, suggested: false),
        const SizedBox(height: 8),
        _moves(null),
      ];

  Widget _moves(String? next) => OverflowBar(spacing: 8, children: [
        TextButton(key: const ValueKey('guide-back'), onPressed: () => setState(() => _step--), child: const Text('Back')),
        if (next != null)
          FilledButton(key: const ValueKey('guide-next'), onPressed: () => setState(() => _step++), child: Text(next))
        else
          TextButton(onPressed: () => setState(() => _step = -1), child: const Text('Start over')),
      ]);

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return Card(
      key: const ValueKey('haley-model-guide'),
      child: Padding(
        padding: const EdgeInsets.all(12),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: _step < 0
              ? _overview(theme)
              : _step < _steps.length
                  ? (_steps[_step] == _online ? _connect(theme) : _job(theme, _steps[_step]))
                  : _review(theme),
        ),
      ),
    );
  }
}
