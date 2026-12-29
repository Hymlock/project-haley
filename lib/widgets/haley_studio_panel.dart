import 'dart:async';

import 'package:audio_waveforms/audio_waveforms.dart';
import 'package:flutter/material.dart';
import 'package:media_kit_video/media_kit_video.dart';

import '../services/haley_work.dart';
import '../services/haley_media_studio.dart';
import '../services/haley_media_studio_engine.dart';
import 'glass_widgets.dart';
import '../theme/app_theme.dart';
import '../theme/haley_look.dart';

/// Haley's audio and video studio panel, shown over whatever is on screen when the owner
/// asks by voice ("show my recordings", "load a song into the studio"), the same in-activity
/// panel pattern as the wake image panel. Haley glass style. Touch controls mirror the voice
/// commands; every edit is also a voice command.
class HaleyStudioPanel extends StatelessWidget {
  const HaleyStudioPanel({super.key, required this.studio, required this.player});
  final HaleyMediaStudio studio;
  final AppStudioPlayer player;

  @override
  Widget build(BuildContext context) => ValueListenableBuilder<StudioView?>(
        valueListenable: studio.presentation,
        builder: (context, view, _) {
          if (view == null) return const SizedBox.shrink();
          if (view.fullScreen) {
            return Positioned.fill(child: Material(
              color: Theme.of(context).colorScheme.surface,
              child: SafeArea(child: Padding(
                padding: const EdgeInsets.all(HaleyDesign.gutter),
                child: _StudioBody(studio: studio, player: player, view: view),
              )),
            ));
          }
          final size = MediaQuery.sizeOf(context);
          return SafeArea(
            child: Align(
              alignment: Alignment.bottomCenter,
              child: Padding(
                padding: const EdgeInsets.all(12),
                child: Material(
                  type: MaterialType.transparency,
                  child: ConstrainedBox(
                    constraints: BoxConstraints(maxWidth: 560, maxHeight: size.height * 0.7),
                    child: GlassCard(
                      padding: const EdgeInsets.fromLTRB(16, 8, 8, 12),
                      child: _StudioBody(studio: studio, player: player, view: view),
                    ),
                  ),
                ),
              ),
            ),
          );
        },
      );
}

class _StudioBody extends StatefulWidget {
  const _StudioBody({required this.studio, required this.player, required this.view});
  final HaleyMediaStudio studio;
  final AppStudioPlayer player;
  final StudioView view;

  @override
  State<_StudioBody> createState() => _StudioBodyState();
}

class _StudioBodyState extends State<_StudioBody> {
  VideoController? _video;
  final _wave = PlayerController();
  String? _waveFor;
  String _note = '';
  bool _busy = false;
  RangeValues? _range;
  double _gain = 0, _fade = 3;
  String _format = 'wav';

  @override
  void didUpdateWidget(covariant _StudioBody old) {
    super.didUpdateWidget(old);
    if (old.view.item?.path != widget.view.item?.path) _range = null;
    _prepare();
  }

  @override
  void initState() {
    super.initState();
    _prepare();
  }

  void _prepare() {
    final it = widget.view.item;
    if (it == null) return;
    if (it.isVideo) {
      _video ??= VideoController(widget.player.raw);
    } else if (_waveFor != it.path) {
      _waveFor = it.path;
      unawaited(_wave.preparePlayer(path: it.path, shouldExtractWaveform: true, noOfSamples: 120).catchError((_) {}));
    }
  }

  @override
  void dispose() {
    _wave.dispose();
    super.dispose();
  }

  Future<String> _do(StudioAsk ask) async {
    setState(() => _busy = true);
    final it = widget.view.item;
    String said;
    try {
      said = await HaleyWork.show('Working on your sound', () => widget.studio.run(StudioAsk(ask.action, a: ask.a, b: ask.b, text: ask.text,
          n: ask.n, target: ask.target, wanted: ask.wanted, itemPath: it?.path)));
    } on Object { said = 'The studio could not complete that action.'; }
    if (mounted) {
      setState(() {
        _busy = false;
        _note = said;
      });
    }
    return said;
  }

  String _clock(Duration d) => '${d.inMinutes}:${(d.inSeconds % 60).toString().padLeft(2, '0')}';

  Widget _editControls(StudioItem item) => StreamBuilder<Duration>(
    stream: widget.player.raw.stream.duration,
    builder: (context, _) {
      final max = widget.player.current == item.path ? widget.player.duration.inMilliseconds / 1000 : 0.0;
      final range = _range ?? RangeValues(0, max);
      final valid = max > 0 && range.end <= max && range.end - range.start >= 0.2;
      return Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
        if (max <= 0)
          OutlinedButton(onPressed: _busy ? null : () async {
            await widget.player.open(item.path, play: false);
            if (mounted) setState(() {});
          }, child: const Text('Load waveform range')),
        if (max > 0) ...[
          Semantics(label: 'Audio edit range', child: RangeSlider(
            max: max,
            values: RangeValues(range.start.clamp(0, max).toDouble(), range.end.clamp(0, max).toDouble()),
            labels: RangeLabels(range.start.toStringAsFixed(3), range.end.toStringAsFixed(3)),
            onChanged: _busy ? null : (value) => setState(() => _range = value),
          )),
          Wrap(spacing: 8, children: [
            for (final (label, value, start) in [('Start seconds', range.start, true), ('End seconds', range.end, false)])
              SizedBox(width: 130, child: TextFormField(
                key: ValueKey('$label:$value'), initialValue: value.toStringAsFixed(3),
                decoration: InputDecoration(labelText: label),
                keyboardType: const TextInputType.numberWithOptions(decimal: true),
                onFieldSubmitted: (text) {
                  final n = double.tryParse(text);
                  if (n == null || !n.isFinite || n < 0 || n > max || (start ? n >= range.end : n <= range.start)) return;
                  setState(() => _range = start ? RangeValues(n, range.end) : RangeValues(range.start, n));
                },
              )),
          ]),
          Wrap(spacing: 8, children: [
            OutlinedButton(onPressed: _busy || !valid ? null : () => _do(StudioAsk('trim', a: range.start, b: range.end)), child: const Text('Trim to range')),
            OutlinedButton(onPressed: _busy || !valid ? null : () => _do(StudioAsk('cut', a: range.start, b: range.end)), child: const Text('Cut range')),
            OutlinedButton(onPressed: _busy || !valid ? null : () => _do(widget.studio.looping ? const StudioAsk('stop_loop') : StudioAsk('loop', a: range.start, b: range.end)), child: Text(widget.studio.looping ? 'Stop loop' : 'Loop range')),
          ]),
        ],
        Wrap(spacing: 8, children: [
          SizedBox(width: 130, child: TextFormField(
            initialValue: _fade.toString(),
            decoration: const InputDecoration(labelText: 'Fade seconds'),
            keyboardType: const TextInputType.numberWithOptions(decimal: true),
            onChanged: (text) {
              final n = double.tryParse(text);
              if (n != null && n.isFinite && n > 0) _fade = n;
            },
          )),
          OutlinedButton(onPressed: _busy ? null : () => _do(StudioAsk('fade_in', a: _fade)), child: const Text('Fade in copy')),
          OutlinedButton(onPressed: _busy ? null : () => _do(StudioAsk('fade_out', a: _fade)), child: const Text('Fade out copy')),
          OutlinedButton(onPressed: _busy ? null : () => _do(const StudioAsk('normalize')), child: const Text('Normalize copy to −16 LUFS')),
        ]),
        Text('Gain: ${_gain.toStringAsFixed(1)} dB${_gain > 0 ? ' (may clip)' : ''}'),
        Slider(min: -24, max: 12, divisions: 72, value: _gain,
            onChanged: _busy ? null : (v) => setState(() => _gain = v)),
        Wrap(spacing: 8, children: [
          OutlinedButton(onPressed: _busy ? null : () => _do(StudioAsk('gain', a: _gain)), child: const Text('Save gain copy')),
          DropdownButton<String>(value: _format, items: [
            for (final f in ['wav','m4a','flac','mp3','ogg','opus']) DropdownMenuItem(value: f, child: Text(f.toUpperCase())),
          ], onChanged: _busy ? null : (v) { if (v != null) setState(() => _format = v); }),
          OutlinedButton(onPressed: _busy ? null : () => _do(StudioAsk('convert', text: _format)), child: const Text('Save as format')),
        ]),
      ]);
    },
  );

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final view = widget.view;
    final it = view.item;
    final accent = theme.colorScheme.primary;
    return Column(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Row(children: [
          Icon(view.recording ? Icons.fiber_manual_record : Icons.graphic_eq, color: view.recording ? AppTheme.danger.ink(context) : accent),
          const SizedBox(width: 8),
          Expanded(
            child: Text(
              view.recording ? 'Recording…' : (it?.title ?? 'Studio'),
              style: theme.textTheme.titleMedium,
              overflow: TextOverflow.ellipsis,
            ),
          ),
          // X while recording stops and saves the recording first: closing never leaves it running unseen.
          IconButton(
            tooltip: view.recording ? 'Stop and save the recording, then close' : 'Close the studio',
            onPressed: _busy ? null : view.recording ? () async {
              final said = await _do(const StudioAsk('stop_recording'));
              // Closes only once the recording really stopped and saved; otherwise it stays, with the reason.
              if (mounted && !widget.studio.recording && said.startsWith('Saved')) widget.studio.dismiss();
            } : widget.studio.dismiss,
            icon: const Icon(Icons.close),
          ),
        ]),
        // Under the title everything scrolls as one, so large text never runs off the panel.
        Flexible(child: SingleChildScrollView(child: Column(mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.stretch, children: [
        if (widget.studio.deleteOffer case final offer?)
          Wrap(spacing: 8, children: [
            Text('Move ${offer.title} to the studio trash?'),
            OutlinedButton(onPressed: _busy ? null : () => _do(const StudioAsk('deny_delete')), child: const Text('Keep')),
            FilledButton(onPressed: _busy ? null : () => _do(const StudioAsk('approve_delete')), child: const Text('Move to trash')),
          ]),
        if (view.recording)
          Padding(
            padding: const EdgeInsets.symmetric(vertical: 8),
            child: FilledButton.icon(
              onPressed: _busy ? null : () => _do(const StudioAsk('stop_recording')),
              icon: const Icon(Icons.stop),
              label: const Text('Stop recording'),
            ),
          ),
        if (view.choices.isNotEmpty) ...[
          const Padding(padding: EdgeInsets.only(top: 4), child: Text('Which one?')),
          for (final (i, c) in view.choices.indexed)
            ListTile(
              dense: true,
              leading: CircleAvatar(radius: MediaQuery.textScalerOf(context).scale(12), child: Text('${i + 1}')),
              title: Text(c.spoken),
              subtitle: Text([c.kind, if (c.folder != null) c.folder!].join(' · ')),
              onTap: () => _do(StudioAsk('choose', n: i + 1)),
            ),
        ],
        if (it != null && !view.recording) ...[
          if (it.isVideo && _video != null)
            AspectRatio(aspectRatio: 16 / 9, child: Video(controller: _video!))
          else
            SizedBox(
              height: 64,
              child: AudioFileWaveforms(
                size: Size(MediaQuery.sizeOf(context).width, 64),
                playerController: _wave,
                waveformType: WaveformType.fitWidth,
                enableSeekGesture: false,
                playerWaveStyle: PlayerWaveStyle(fixedWaveColor: accent.withValues(alpha: 0.35), liveWaveColor: accent),
              ),
            ),
          StreamBuilder<Duration>(
            stream: widget.player.raw.stream.position,
            builder: (context, snap) {
              final pos = snap.data ?? Duration.zero;
              final len = widget.player.duration;
              return Column(children: [
                Slider(
                  value: len.inMilliseconds == 0 ? 0 : (pos.inMilliseconds / len.inMilliseconds).clamp(0, 1).toDouble(),
                  onChanged: len == Duration.zero
                      ? null
                      : (v) => widget.player.seek(Duration(milliseconds: (v * len.inMilliseconds).round())),
                ),
                Row(mainAxisAlignment: MainAxisAlignment.spaceBetween, children: [
                  Text(_clock(pos), style: theme.textTheme.bodySmall),
                  Row(children: [
                    IconButton(tooltip: 'Back 10 seconds', onPressed: () => _do(const StudioAsk('seek_by', a: -10)), icon: const Icon(Icons.replay_10)),
                    StreamBuilder<bool>(
                      // Started by asking, it is already playing before this button is built (Dec 29).
                      initialData: widget.player.playing,
                      stream: widget.player.raw.stream.playing,
                      builder: (context, p) => IconButton.filled(
                        tooltip: p.data == true ? 'Pause' : 'Play',
                        onPressed: () async {
                          if (widget.player.current != it.path) {
                            await widget.player.open(it.path);
                          } else {
                            p.data == true ? await widget.player.pause() : await widget.player.play();
                          }
                        },
                        icon: Icon(p.data == true ? Icons.pause : Icons.play_arrow),
                      ),
                    ),
                    IconButton(tooltip: 'Ahead 10 seconds', onPressed: () => _do(const StudioAsk('seek_by', a: 10)), icon: const Icon(Icons.forward_10)),
                  ]),
                  Text(_clock(len), style: theme.textTheme.bodySmall),
                ]),
              ]);
            },
          ),
          if (!it.isVideo && view.fullScreen)
            Flexible(child: SingleChildScrollView(child: _editControls(it))),
          Wrap(spacing: 6, runSpacing: 4, children: [
            for (final (label, ask) in [
              ('Fade in', const StudioAsk('fade_in', a: 3)),
              ('Fade out', const StudioAsk('fade_out', a: 3)),
              ('Normalize', const StudioAsk('normalize')),
              ('Louder', const StudioAsk('louder')),
              ('MP3', const StudioAsk('convert', text: 'mp3')),
              if (it.isVideo) ('Extract audio', const StudioAsk('extract_audio')),
              ('Undo', const StudioAsk('undo')),
              ('Redo', const StudioAsk('redo')),
              ('Delete', const StudioAsk('delete')),
            ])
              ActionChip(label: Text(label), onPressed: _busy ? null : () => _do(ask)),
          ]),
        ],
        if (it == null && !view.recording && view.choices.isEmpty)
          Align(alignment: Alignment.centerLeft, child: FilledButton.icon(
            onPressed: _busy ? null : () => _do(const StudioAsk('record')),
            icon: const Icon(Icons.mic_none), label: const Text('Start recording'),
          )),
        if (it == null && !view.recording && view.choices.isEmpty)
          Flexible(
            child: ListView(shrinkWrap: true, children: [
              if (widget.studio.items.isEmpty && widget.studio.generated.isEmpty)
                const Padding(padding: EdgeInsets.all(8), child: Text('Empty. Say "start recording", or "load" a song or video by name.')),
              for (final item in widget.studio.generated)
                if (item['id'] is String && item['version'] is String)
                  ListTile(
                    leading: const Icon(Icons.graphic_eq),
                    title: Text(item['label']?.toString() ?? 'Generated audio'),
                    subtitle: const Text('Generated audio'),
                    onTap: _busy ? null : () async {
                      await widget.studio.openGenerated(item['id'] as String, item['version'] as String);
                    },
                  ),
              for (final s in widget.studio.items.reversed)
                ListTile(
                  dense: true,
                  leading: Icon(s.isVideo ? Icons.movie_outlined : (s.origin == 'recording' ? Icons.mic_none : Icons.music_note_outlined)),
                  title: Text(s.title, overflow: TextOverflow.ellipsis),
                  subtitle: Text(s.origin),
                  onTap: () async {
                    await widget.player.open(s.path);
                    widget.studio.select(s);
                  },
                ),
            ]),
          ),
        if (it != null && !view.recording)
          TextButton.icon(
            onPressed: widget.studio.showList,
            icon: const Icon(Icons.list),
            label: const Text('All studio items'),
          ),
        if (_note.isNotEmpty) Padding(padding: const EdgeInsets.only(top: 4), child: Text(_note, style: theme.textTheme.bodySmall)),
        if (_busy) const LinearProgressIndicator(),
        if (_busy && widget.studio.editBusy)
          TextButton(onPressed: () async {
            final said = await widget.studio.run(const StudioAsk('cancel_edit'));
            if (mounted) setState(() => _note = said);
          }, child: const Text('Cancel edit')),
        ]))),
      ],
    );
  }
}
