import '../../theme/app_theme.dart';
import 'dart:async';

import 'package:flutter/material.dart';

import '../../services/haley_move.dart';
import '../../services/haley_move_words.dart';
import '../../services/haley_work.dart';
import '../../services/permission_manager_service.dart';
import '../../widgets/haley_rows.dart';
import 'haley_connected_accounts_screen.dart';
import 'haley_model_vault_screen.dart';

/// "Bring my Haley over": make the file in one copy of Haley, open it in another, and then what
/// only the owner can switch on again there, with a button for each.
class HaleyMoveScreen extends StatefulWidget {
  const HaleyMoveScreen({super.key, this.move, this.permissions, this.arriving = false});
  final HaleyMove? move;
  final PermissionManagerService? permissions;

  /// Opened from the first run, where only bringing one in makes sense.
  final bool arriving;

  static Future<void> open(BuildContext context, {bool arriving = false}) =>
      Navigator.of(context).push<void>(MaterialPageRoute(builder: (_) => HaleyMoveScreen(arriving: arriving)));

  /// The first start after a move opens here, once.
  static Future<void> afterMove(BuildContext context) async {
    if (await HaleyMove.justArrived() && context.mounted) await open(context);
  }

  @override
  State<HaleyMoveScreen> createState() => _HaleyMoveScreenState();
}

class _HaleyMoveScreenState extends State<HaleyMoveScreen> with WidgetsBindingObserver {
  late final _move = widget.move ?? HaleyMove.instance;
  late final _permissions = widget.permissions ?? PermissionManagerService.instance;
  ({int files, int bytes, int keys, bool telegram, bool ready})? _about;
  MovedHaley? _moved;
  bool _keys = true, _telegram = false, _busy = false, _old = false, _good = true;
  ({String part, int done, int total}) _at = (part: '', done: 0, total: 0);
  String _note = '';

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    _permissions.addListener(_changed);
    unawaited(_load());
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    _permissions.removeListener(_changed);
    super.dispose();
  }

  void _changed() {
    if (mounted) setState(() {});
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.resumed && !_busy) unawaited(_load());
  }

  Future<void> _load() async {
    final about = await _move.about();
    final moved = await HaleyMove.moved();
    final old = moved != null && await _move.oldStillHere(moved.from);
    if (!mounted) return;
    setState(() {
      _about = about;
      _moved = moved;
      _old = old;
    });
    if (moved != null) await _permissions.refresh();
  }

  static String _size(int bytes) =>
      bytes >= 1 << 30 ? '${(bytes / (1 << 30)).toStringAsFixed(1)} GB' : '${(bytes / (1 << 20)).ceil()} MB';

  Future<({bool ok, String said})> _working(String title, Future<({bool ok, String said})> Function() job) async {
    setState(() {
      _busy = true;
      _note = '';
    });
    return HaleyWork.run(title, (step) async {
      final look = Timer.periodic(const Duration(milliseconds: 500), (_) async {
        final p = await _move.progress();
        if (p.part.isEmpty || !mounted) return;
        setState(() => _at = p);
        step(p.total == 0 ? 0 : (p.done * 100 ~/ p.total).clamp(0, 100), p.total == 0 ? 0 : 100, p.part);
      });
      try {
        return await job();
      } finally {
        look.cancel();
      }
    });
  }

  void _end(({bool ok, String said}) r) {
    if (!mounted) return;
    setState(() {
      _busy = false;
      _at = (part: '', done: 0, total: 0);
      _note = r.said;
      _good = r.ok;
    });
  }

  Future<void> _out() async {
    final why = await _move.owner('Make a file with everything Haley knows');
    if (!mounted) return;
    if (why != null) return _end((ok: false, said: why));
    final words = haleySixWords();
    final go = await showDialog<bool>(
      context: context,
      barrierDismissible: false,
      builder: (c) => AlertDialog(
        title: const Text('Write these six words down'),
        content: Column(mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.start, children: [
          SelectableText(words, style: const TextStyle(fontSize: HaleyDesign.headline, height: 1.6, fontWeight: FontWeight.w700)),
          const SizedBox(height: 12),
          const Text('They lock the file. The other Haley asks for them, and I keep no copy: without them nobody can open it, me included.'),
        ]),
        actions: [
          TextButton(onPressed: () => Navigator.pop(c, false), child: const Text('Cancel')),
          FilledButton(onPressed: () => Navigator.pop(c, true), child: const Text('I have them')),
        ],
      ),
    );
    if (go != true) return;
    final uri = await _move.pick(create: true);
    if (uri == null || !mounted) return;
    _end(await _working('Packing up your Haley', () => _move.pack(uri, words, keys: _keys, telegram: _telegram)));
  }

  Future<void> _in() async {
    final uri = await _move.pick(create: false);
    if (uri == null || !mounted) return;
    var last = '';
    String? wrong;
    while (true) {
      final words = await _askWords(last, wrong);
      if (words == null || !mounted) return;
      last = words;
      wrong = haleyWordsWrong(words);
      if (wrong != null) continue;
      final r = await _working('Reading your Haley', () => _move.unpack(uri, words));
      _end(r);
      if (!mounted) return;
      if (!r.ok && r.said.startsWith('Those six words')) {
        wrong = r.said;
        continue;
      }
      if (r.ok) await _place();
      return;
    }
  }

  Future<String?> _askWords(String last, String? wrong) async {
    final text = TextEditingController(text: last);
    final out = await showDialog<String>(
      context: context,
      builder: (c) => AlertDialog(
        title: const Text('The six words'),
        content: TextField(
          controller: text,
          autofocus: true,
          autocorrect: false,
          enableSuggestions: false,
          maxLines: 2,
          minLines: 1,
          textInputAction: TextInputAction.done,
          onSubmitted: (v) => Navigator.pop(c, v),
          decoration: InputDecoration(hintText: 'With a space between them', errorText: wrong, errorMaxLines: 3),
        ),
        actions: [
          TextButton(onPressed: () => Navigator.pop(c), child: const Text('Cancel')),
          FilledButton(onPressed: () => Navigator.pop(c, text.text), child: const Text('Open')),
        ],
      ),
    );
    // The box is still fading out and reads this; let go of it after that.
    Future<void>.delayed(const Duration(seconds: 1), text.dispose);
    return out;
  }

  Future<void> _place() async {
    final go = await showDialog<bool>(
      context: context,
      builder: (c) => AlertDialog(
        title: const Text('Put it in place?'),
        content: const Text('Every part of the file is checked. My memory, settings, skills and work here are replaced with the ones in it, '
            'and Haley starts again.'),
        actions: [
          TextButton(onPressed: () => Navigator.pop(c, false), child: const Text('Not now')),
          FilledButton(onPressed: () => Navigator.pop(c, true), child: const Text('Put it in place')),
        ],
      ),
    );
    if (go == true) {
      await _move.restart();
    } else {
      await _load();
    }
  }

  Future<void> _drop() async {
    await _move.discard();
    _end((ok: true, said: 'Dropped. This Haley stays as she is.'));
    await _load();
  }

  @override
  Widget build(BuildContext context) {
    if (!HaleyMove.ready && widget.move == null) {
      return Scaffold(
        appBar: AppBar(title: const Text('Bring my Haley over')),
        body: const Padding(padding: EdgeInsets.all(20), child: Text('This comes with the next version of Haley. Nothing needs to be moved today.')),
      );
    }
    final a = _about, m = _moved;
    final t = Theme.of(context);
    final left = [
      if (m != null)
        for (final p in _permissions.permissions)
          if (m.had.contains(p.type.name)) p,
    ]..sort((x, y) => (x.isGranted ? 1 : 0) - (y.isGranted ? 1 : 0));
    return PopScope(
      canPop: !_busy,
      child: Scaffold(
        appBar: AppBar(title: const Text('Bring my Haley over')),
        body: SafeArea(
          child: ListView(padding: const EdgeInsets.fromLTRB(16, 12, 16, 36), children: [
            if (_busy)
              Padding(
                padding: const EdgeInsets.only(bottom: 20),
                child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                  Text(_at.part.isEmpty ? 'Starting' : _at.part, style: t.textTheme.titleSmall),
                  const SizedBox(height: 8),
                  LinearProgressIndicator(value: _at.total == 0 ? null : (_at.done / _at.total).clamp(0, 1).toDouble()),
                  const SizedBox(height: 8),
                  const HaleySmall('Keep Haley open until this is done.'),
                ]),
              ),
            if (_note.isNotEmpty)
              Padding(
                padding: const EdgeInsets.only(bottom: 20),
                child: Semantics(
                  liveRegion: true,
                  child: Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
                    Icon(_good ? Icons.check_circle_outline : Icons.error_outline, color: _good ? t.colorScheme.primary : t.colorScheme.error),
                    const SizedBox(width: 10),
                    Expanded(child: Text(_note)),
                  ]),
                ),
              ),
            if (a != null && a.ready && !_busy)
              HaleyGroup(title: 'A Haley is waiting', rows: [
                HaleyRow(mark: Icons.inventory_2_outlined, title: 'Checked and ready', detail: 'She goes into place when Haley starts again.',
                    control: HaleyButton('Put in place', _place)),
                HaleyRow(mark: Icons.delete_outline, title: 'Leave this Haley as she is', control: HaleyButton('Drop it', _drop)),
              ]),
            if (m != null) ...[
              HaleyGroup(title: 'She is here', rows: [
                HaleyRow(
                  mark: Icons.check_rounded,
                  title: 'What came over',
                  detail: [
                    m.memory ? 'Memory' : 'No memory was in the file',
                    '${m.settings} settings and learned things',
                    if (m.files > 0) '${m.files} files',
                    if (m.keys > 0) '${m.keys} keys',
                    if (m.skipped.isNotEmpty) '${m.skipped.length} parts this Haley does not know were left out',
                  ].join(' · '),
                ),
              ]),
              HaleyGroup(title: 'Only you can do these', about: 'Android and your accounts trust each copy of Haley on its own.', rows: [
                for (final p in left)
                  HaleyRow(
                    mark: p.icon,
                    title: p.title,
                    state: p.isGranted ? (Icons.check_rounded, 'On') : null,
                    control: p.isGranted ? null : HaleyButton('Turn on', () => unawaited(_permissions.requestPermission(p.type))),
                  ),
                HaleyRow(mark: Icons.hub_outlined, title: 'Sign in to your accounts', detail: 'Google, Microsoft and connected services',
                    control: HaleyButton('Open', () => unawaited(HaleyConnectedAccountsScreen.open(context)))),
                HaleyRow(mark: Icons.memory_outlined, title: 'Haley\'s models', detail: 'The big files stay with the old copy. Copy or download them here',
                    control: HaleyButton('Open', () => unawaited(Navigator.of(context).push<void>(MaterialPageRoute(builder: (_) => const HaleyModelVaultScreen()))))),
                if (_old)
                  HaleyRow(mark: Icons.delete_sweep_outlined, title: 'Remove the old Haley', detail: 'Last, when all is well here. Until then both listen for your voice',
                      control: HaleyButton('Open', () => unawaited(_move.openOld(m.from)))),
              ]),
            ],
            HaleyGroup(
              title: 'Bring one in',
              about: 'Open the file another Haley made. Nothing changes until every part of it is checked.',
              rows: [
                HaleyRow(mark: Icons.file_open_outlined, title: 'Open the file', control: HaleyButton('Choose', _busy ? null : _in)),
              ],
            ),
            if (!widget.arriving)
              HaleyGroup(
                title: 'Take this Haley along',
                about: 'Her memory, settings, skills, routines, studio work, pictures and sounds, and what she learned of your voice, in one locked file'
                    '${a == null || a.files == 0 ? '' : ' (about ${_size(a.bytes)})'}. Account sign-ins never go along.',
                rows: [
                  if (a != null && a.keys > 0)
                    HaleySwitchRow('AI keys and the smart home sign-in', _keys, _busy ? null : (v) => setState(() => _keys = v), inset: HaleyGrid.edge),
                  if (a != null && a.telegram)
                    HaleySwitchRow('The Telegram remote', _telegram, _busy ? null : (v) => setState(() => _telegram = v),
                        detail: 'It starts switched off in the new copy', inset: HaleyGrid.edge),
                  HaleyRow(mark: Icons.lock_outline, title: 'Make the file', control: HaleyButton('Make it', _busy ? null : _out)),
                ],
              ),
          ]),
        ),
      ),
    );
  }
}
