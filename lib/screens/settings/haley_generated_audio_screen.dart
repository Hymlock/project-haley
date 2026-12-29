import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import '../../services/haley_job_queue.dart';
import '../../services/haley_audio_voice_adapter.dart';
import '../../services/haley_audio_voice_intent.dart';
import '../../services/haley_online_audio.dart';
import '../../services/haley_media_studio_engine.dart' show haleyStudio;
import 'package:flutter/services.dart';

import '../../services/haley_phone_sounds.dart';
import '../../services/settings_service.dart';

/// Offline neural audio: generate, list/reopen, play, save a WAV copy.
/// Mirrors the generated-images surface over the generated_audio bridge.
/// Playback is native (MediaPlayer); no new plugin.
class HaleyGeneratedAudioScreen extends StatefulWidget {
  const HaleyGeneratedAudioScreen({super.key, this.initialId, this.initialVersion, this.reviewSound, this.maker, this.onlineAudio});

  /// When the voice adapter presents a finished clip, the host opens this
  /// screen with the exact catalog identity (seq345); it is selected after
  /// the first refresh and never autoplayed.
  final String? initialId;
  final String? initialVersion;
  final PhoneSound? reviewSound;

  final HaleyForegroundMaker? maker;
  final HaleyOnlineAudio Function()? onlineAudio;
  @override
  State<HaleyGeneratedAudioScreen> createState() => _Audio();
}

class _Audio extends State<HaleyGeneratedAudioScreen> with WidgetsBindingObserver {
  static const channel = MethodChannel('com.local.haley/generated_audio');
  static const folderAccess = MethodChannel('com.local.haley/folder_access');
  final prompt = TextEditingController();
  int seconds = 4;
  bool busy = false;
  bool generating = false;
  bool stopRequested = false;
  bool choosingFolder = false;
  String? folderStatus;
  bool visible = true;
  bool available = false;
  int epoch = 0;
  int previewSequence = 0;
  String? previewRequest;
  Timer? previewPoll;
  String status = 'Checking the offline audio bundle.';
  List<Map<Object?, Object?>> items = const [];
  Map<Object?, Object?>? selected;

  Future<T?> call<T>(String name, [Object? args]) async {
    try {
      if (kIsWeb || defaultTargetPlatform != TargetPlatform.android) return null;
      return await channel.invokeMethod<T>(name, args);
    } on PlatformException {
      return null;
    } on MissingPluginException {
      return null;
    }
  }

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    unawaited(refresh());
  }

  Future<void> refresh() async {
    final isAvailable = await call<bool>('available') ?? false;
    final result = await call<List<Object?>>('list', widget.reviewSound == null ? null : HaleyPhoneSounds.reviewWindow);
    final online = isAvailable ? null : await HaleyOnlineAudio.prepare('sound');
    if (!mounted || !visible) return;
    setState(() {
      available = isAvailable || online != null;
      items = (result ?? const []).whereType<Map<Object?, Object?>>().toList();
      final wanted = widget.initialId;
      if (wanted != null && selected == null) {
        for (final item in items) {
          if (item['id'] == wanted && item['version'] == widget.initialVersion) {
            selected = item;
            status = 'Generated audio ready for your review.';
            break;
          }
        }
      }
      if (status.startsWith('Checking')) {
        status = available
            ? 'Audio follows your Sounds choice in Model Selection.'
            : 'This build does not include the offline audio models.';
      }
    });
  }

  Future<void> generate() async {
    final text = prompt.text.trim();
    if (busy || choosingFolder || !visible || !available || text.isEmpty) return;
    FocusScope.of(context).unfocus();
    final ticket = ++epoch;
    setState(() {
      busy = true;
      generating = true;
      stopRequested = false;
      selected = null;
      status = 'In the queue. Keep this screen open.';
    });
    final duration = seconds;
    bool cancelled() => !mounted || !visible || ticket != epoch || stopRequested;
    final pin = await HaleyOnlineAudio.prepare('sound');
    final online = pin == null ? null : (widget.onlineAudio ?? HaleyOnlineAudio.new)();
    final adapter = HaleyAudioVoiceAdapter(call: call<Object?>);
    AudioVoiceOutcome? outcome;
    final item = await (widget.maker ?? HaleyJobQueue.foregroundMaker)('sound',
        () async {
          final result = outcome = await adapter.generate(
            GenerateLocalAudio(text, seconds: duration), online: online,
            approved: pin, keepCommitted: true, externallyStopped: cancelled,
          );
          return result is PresentAudioReview ? {
            'id': result.id, 'version': result.version, 'label': text,
            'by': ?result.maker,
          } : null;
        },
        cancelled: cancelled,
        stop: () async { online?.stop(); await adapter.cancel(); });
    if (!mounted || !visible || ticket != epoch) return;
    setState(() {
      busy = false;
      generating = false;
      final stopping = stopRequested;
      stopRequested = false;
      selected = item;
      status = item == null
          ? (stopping ? 'The request ended without new audio.'
              : widget.maker == null && outcome == null && HaleyJobQueue.lastOpenError != null ? HaleyJobQueue.unavailableLine
              : (outcome?.spoken ?? 'The audio could not be generated.'))
          : (stopping ? 'The audio finished before it could stop.' : (item['by'] is String
              ? 'Audio made by ${item['by']} and added to your private library.'
              : 'Audio added to your private library.'));
    });
    await refresh();
  }

  Future<void> play(Map<Object?, Object?> item) async {
    if (!visible || busy || choosingFolder) return;
    final id = item['id'], version = item['version'];
    if (id is! String || version is! String) return;
    final stamp = DateTime.now().microsecondsSinceEpoch;
    final owner = identityHashCode(this);
    final seq = ++previewSequence;
    final request = '$stamp-$owner-$seq';
    previewPoll?.cancel();
    setState(() {
      previewRequest = request;
      selected = item;
      status = 'Loading preview.';
    });
    final ok = await call<bool>('play', {'id': id, 'version': version, 'request': request});
    if (!mounted || !visible || previewRequest != request) return;
    await updatePreview(request, ok);
  }

  Future<void> updatePreview(String request, [bool? started]) async {
    final state = await call<String>('previewStatus', request);
    if (!mounted || !visible || previewRequest != request) return;
    setState(() {
      status = switch (state) {
        'PLAYING' => 'Playing preview.',
        'FINISHED' => 'Preview finished.',
        'STALE' => 'This exact audio is no longer available.',
        'STOPPED' || 'NOT_CURRENT' => 'Preview stopped.',
        _ => started == true ? 'Android started the preview; playback status is unavailable.'
            : 'Haley could not start the preview.',
      };
      if (state != 'PLAYING') previewRequest = null;
    });
    if (state == 'PLAYING') {
      previewPoll = Timer(const Duration(milliseconds: 350), () => unawaited(updatePreview(request)));
    }
  }

  Future<void> stopPreview({bool showStatus = false}) async {
    previewPoll?.cancel();
    final request = previewRequest;
    previewRequest = null;
    if (request == null) return;
    await call<void>('stopPlayback', request);
    if (showStatus && mounted && visible && previewRequest == null) {
      setState(() => status = 'Preview stop requested.');
    }
  }

  Future<void> save() async {
    final item = selected;
    if (busy || choosingFolder || !visible || item == null) return;
    final ticket = ++epoch;
    setState(() => busy = true);
    try {
      final review = await call<Map<Object?, Object?>>('prepareExport', {
        'id': item['id'],
        'version': item['version'],
        'name': item['label'] is String ? item['label'] : 'Haley audio',
      });
      if (!mounted || !visible || ticket != epoch) return;
      final token = review?['token'];
      if (review?['status'] != 'REVIEW' || token is! String) {
        setState(() => status = review?['status'] == 'FOLDER_REQUIRED'
            ? 'Choose a writable folder with Choose export folder first.'
            : 'This audio could not be prepared for saving.');
        return;
      }
      final name = review?['name'];
      final approved = await showDialog<bool>(
        context: context,
        builder: (ctx) => AlertDialog(
          title: const Text('Save a copy?'),
          content: Text('Save $name to the selected folder. The private original will be kept.'),
          actions: [
            TextButton(onPressed: () => Navigator.pop(ctx, false), child: const Text('Cancel')),
            FilledButton(onPressed: () => Navigator.pop(ctx, true), child: const Text('Save WAV')),
          ],
        ),
      );
      if (approved != true || !mounted || !visible || ticket != epoch) {
        await call<void>('cancelExport');
        return;
      }
      final receipt = await call<Map<Object?, Object?>>('confirmExport', token);
      if (!mounted || !visible || ticket != epoch) return;
      setState(() => status = receipt?['status'] == 'OK'
          ? 'Saved a verified WAV copy.'
          : 'Haley could not verify the save. Check the selected folder.');
    } finally {
      if (mounted && ticket == epoch) setState(() => busy = false);
    }
  }

  Future<void> setAsPhoneSound(PhoneSound sound) async {
    final item = selected;
    if (busy || choosingFolder || !visible || item == null) return;
    final ticket = ++epoch;
    setState(() => busy = true);
    try {
      final said = await HaleyPhoneSounds().setAs(item, sound, (name, what) async {
        if (!mounted || !visible || ticket != epoch) return false;
        return await showDialog<bool>(
              context: context,
              builder: (ctx) => AlertDialog(
                title: Text('Use as your $what?'),
                content: Text('Haley will copy $name to the phone’s sounds and make it your $what. '
                    'You can change it back in Android’s sound settings.'),
                actions: [
                  TextButton(onPressed: () => Navigator.pop(ctx, false), child: const Text('Cancel')),
                  FilledButton(onPressed: () => Navigator.pop(ctx, true), child: const Text('Use it')),
                ],
              ),
            ) ==
            true && mounted && visible && ticket == epoch;
      });
      if (mounted && ticket == epoch) setState(() => status = said);
    } finally {
      if (mounted && ticket == epoch) setState(() => busy = false);
    }
  }

  Future<void> chooseFolder() async {
    if (busy || choosingFolder || !visible) return;
    setState(() {
      choosingFolder = true;
      folderStatus = null;
    });
    String next;
    try {
      final chosen = await folderAccess.invokeMethod<bool>('chooseFolder');
      if (chosen != true) {
        next = 'Folder unchanged.';
      } else {
        // Images and audio use the same owner-selected writable tree.
        final writable = await folderAccess.invokeMethod<bool>(
          'hasImageExportFolder',
        );
        next = writable == true
            ? 'Export folder set. Select audio to review a copy.'
            : 'Android did not grant write access to this folder.';
      }
    } on PlatformException {
      next = 'Folder unavailable. No audio was saved.';
    } on MissingPluginException {
      next = 'Folder picker unavailable in this build.';
    }
    if (!mounted) return;
    setState(() {
      choosingFolder = false;
      folderStatus = next;
    });
  }

  void requestStop() {
    if (!generating || stopRequested) return;
    setState(() {
      stopRequested = true;
      status = 'Stop requested. Waiting for the job to end.';
    });
  }

  void suspendScreen() {
    ++epoch;
    // Do not claim the shared maker exited. Its queue fence owns the stop.
    final wasGenerating = generating;
    setState(() {
      busy = false;
      generating = false;
      stopRequested = false;
      if (wasGenerating) status = 'Check the queue for the last request.';
    });
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    visible = state == AppLifecycleState.resumed;
    if (visible) {
      unawaited(refresh());
    } else {
      unawaited(stopPreview());
      suspendScreen();
    }
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    // Only the shared queue may stop this screen's claimed maker.
    unawaited(stopPreview());
    prompt.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => Scaffold(
        appBar: AppBar(title: const Text('Generated audio')),
        body: SafeArea(
          child: ListView(
            padding: const EdgeInsets.all(20),
            children: [
              Semantics(liveRegion: true, child: Text(status)),
              TextField(
                controller: prompt,
                enabled: available && !busy && !choosingFolder,
                maxLength: 400,
                decoration: const InputDecoration(labelText: 'Describe a sound'),
              ),
              Row(children: [
                // Large text folds onto more lines here; it does not push the slider off the row.
                const Flexible(flex: 2, child: Text('Seconds (2–11):')),
                Expanded(
                  flex: 3,
                  child: Slider(
                    value: seconds.toDouble(),
                    min: 2,
                    max: 11,
                    divisions: 9,
                    label: '$seconds',
                    onChanged: (busy || choosingFolder) ? null : (v) => setState(() => seconds = v.round()),
                  ),
                ),
              ]),
              FilledButton(
                onPressed: generating ? (stopRequested ? null : requestStop) : (!busy && available && !choosingFolder ? generate : null),
                child: Text(generating ? (stopRequested ? 'Stop requested' : 'Cancel request') : 'Generate audio'),
              ),
              OutlinedButton.icon(
                onPressed: busy || choosingFolder ? null : chooseFolder,
                icon: const Icon(Icons.folder_open_outlined),
                label: const Text('Choose export folder'),
              ),
              if (previewRequest != null)
                TextButton(onPressed: () => stopPreview(showStatus: true),
                  child: const Text('Stop preview')),
              if (folderStatus != null)
                Semantics(liveRegion: true, child: Text(folderStatus!)),
              if (selected case {'id': final String id, 'version': final String version})
                FilledButton.tonal(onPressed: (busy || choosingFolder) ? null : () async {
                  await stopPreview();
                  final opened = await haleyStudio.openGenerated(id, version);
                  if (!opened && mounted) setState(() => status = 'This exact audio is no longer available.');
                }, child: const Text('Edit')),
              if (selected != null)
                FilledButton.tonal(onPressed: (busy || choosingFolder) ? null : save, child: const Text('Save copy to selected folder')),
              if (widget.reviewSound != null &&
                  selected?['id'] == widget.initialId &&
                  selected?['version'] == widget.initialVersion &&
                  selected != null)
                FilledButton.tonal(
                  onPressed: busy || choosingFolder ? null : () => setAsPhoneSound(widget.reviewSound!),
                  child: Text('Review ${HaleyPhoneSounds.label(widget.reviewSound!)}'),
                ),
              if (selected != null && SettingsService.instance.phoneSoundsAllowed)
                PopupMenuButton<PhoneSound>(
                  enabled: !busy && !choosingFolder,
                  onSelected: setAsPhoneSound,
                  itemBuilder: (_) => [
                    for (final s in PhoneSound.values)
                      PopupMenuItem(value: s, child: Text('Use as ${HaleyPhoneSounds.label(s)}')),
                  ],
                  child: const ListTile(
                    leading: Icon(Icons.ring_volume_outlined),
                    title: Text('Use as ringtone, alarm or notification sound'),
                  ),
                ),
              if (items.isNotEmpty) ...[
                const SizedBox(height: 16),
                Text('Recent audio', style: Theme.of(context).textTheme.titleLarge),
                for (final (index, item) in items.indexed)
                  ListTile(
                    title: Text('${index + 1}. ${item['label']?.toString() ?? 'Generated audio'}'),
                    trailing: const Icon(Icons.play_arrow_outlined),
                    onTap: (busy || choosingFolder) ? null : () => play(item),
                  ),
              ],
            ],
          ),
        ),
      );
}
