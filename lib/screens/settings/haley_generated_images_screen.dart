import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import '../../services/haley_job_queue.dart';
import '../../services/haley_picture_options.dart';
import 'package:flutter/services.dart';
import '../../services/haley_online_pictures.dart';

class HaleyGeneratedImagesScreen extends StatefulWidget {
  const HaleyGeneratedImagesScreen({super.key, this.maker});
  final HaleyForegroundMaker? maker;
  @override
  State<HaleyGeneratedImagesScreen> createState() => _Images();
}

class _Images extends State<HaleyGeneratedImagesScreen>
    with WidgetsBindingObserver {
  static const folderAccess = MethodChannel('com.local.haley/folder_access');
  final pictures = HaleyPictures();
  final prompt = TextEditingController();
  // The owner's picture settings (FLUX takes them; the small model makes one square size).
  String shape = 'default';
  int? steps;
  final seed = TextEditingController();
  bool choosingFolder = false;
  String? folderStatus;
  List<Map<Object?, Object?>> images = const [];
  Map<Object?, Object?>? selected;
  Uint8List? preview;
  bool available = false;
  String? online; // the service that makes them now, when the phone does not
  bool busy = false;
  bool generating = false;
  bool stopRequested = false;
  bool visible = true;
  int epoch = 0;
  String status = 'Checking the offline image bundle.';

  Future<T?> call<T>(String name, [Object? args]) async {
    try {
      if (kIsWeb || defaultTargetPlatform != TargetPlatform.android) {
        return null;
      }
      return await pictures.call<T>(name, args);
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
    final result = await call<List<Object?>>('list');
    final maker = isAvailable ? await pictures.onlineMaker() : null;
    if (!mounted || !visible) return;
    setState(() {
      available = isAvailable;
      online = maker;
      images = (result ?? const []).whereType<Map<Object?, Object?>>().toList();
      if (status.startsWith('Checking')) {
        status = available
            ? (online == null
                ? 'Images are generated on this device.'
                : '$online makes your pictures. Only your description is sent, and $online may charge your account. Model selection, Pictures, changes this.')
            : 'This phone cannot make pictures itself, and no connected online service can make them now.';
      }
    });
  }

  Future<void> generate() async {
    final text = prompt.text.trim();
    if (busy || choosingFolder || !visible || !available || text.isEmpty) {
      return;
    }
    FocusScope.of(context).unfocus();
    final said = HaleyPictureOptions.read(text);
    final size = HaleyPictureOptions.shapes[shape];
    final ask = PictureAsk(said.prompt,
        width: size?.$1 ?? said.width, height: size?.$2 ?? said.height,
        steps: steps ?? said.steps, seed: int.tryParse(seed.text.trim()) ?? said.seed);
    final ticket = ++epoch;
    setState(() {
      busy = true;
      generating = true;
      stopRequested = false;
      preview = null;
      selected = null;
      status = 'In the queue. Keep this screen open.';
    });
    final item = await (widget.maker ?? HaleyJobQueue.foregroundMaker)('picture',
        () => call<Map<Object?, Object?>>('generate', ask.args()),
        cancelled: () => !mounted || !visible || ticket != epoch || stopRequested,
        stop: () async { await call<void>('cancel'); });
    if (!mounted || !visible || ticket != epoch) return;
    final bytes = item?['preview'];
    setState(() {
      busy = false;
      generating = false;
      final stopping = stopRequested;
      stopRequested = false;
      preview = bytes is Uint8List ? bytes : null;
      selected = item;
      status = preview == null
          ? (stopping ? 'The request ended without a new image.'
              : widget.maker == null && HaleyJobQueue.lastOpenError != null ? HaleyJobQueue.unavailableLine
              : pictures.why.isEmpty ? 'The image could not be generated.' : pictures.why)
          : (stopping
              ? 'The image finished before it could stop.'
              : 'Image added to your private library.${switch (HaleyPictureOptions.made(item, ask)) { final how? => ' $how', _ => '' }}');
    });
    await refresh();
  }

  Future<void> open(Map<Object?, Object?> item) async {
    if (busy || choosingFolder || !visible) return;
    final ticket = ++epoch;
    final bytes = await call<Uint8List>('preview', {
      'id': item['id'],
      'version': item['version'],
    });
    if (!mounted || !visible || ticket != epoch) return;
    setState(() {
      preview = bytes;
      selected = bytes == null ? null : item;
      status = bytes == null ? 'This exact image is no longer available.' : '';
    });
  }

  Future<void> chooseExportFolder() async {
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
        final writable = await folderAccess.invokeMethod<bool>(
          'hasImageExportFolder',
        );
        next = writable == true
            ? 'Export folder set. Select the image to review a copy.'
            : 'Android did not grant write access to this folder.';
      }
    } on PlatformException {
      next = 'Folder unavailable. No image was saved.';
    } on MissingPluginException {
      next = 'Folder picker unavailable in this build.';
    }
    if (!mounted) return;
    setState(() {
      choosingFolder = false;
      folderStatus = next;
    });
  }

  Future<void> save() async {
    final item = selected;
    if (busy || choosingFolder || !visible || item == null || preview == null) {
      return;
    }
    final ticket = ++epoch;
    setState(() => busy = true);
    try {
      final review = await call<Map<Object?, Object?>>('prepareExport', {
        'id': item['id'],
        'version': item['version'],
        'name': item['label'] is String ? item['label'] : 'Haley image',
      });
      if (!mounted || !visible || ticket != epoch) return;
      final token = review?['token'];
      if (review?['status'] != 'REVIEW' || token is! String) {
        setState(() {
          status = review?['status'] == 'FOLDER_REQUIRED'
              ? 'Choose a writable folder with Choose export folder first.'
              : 'This image could not be prepared for saving.';
        });
        return;
      }
      final folder = review?['folder'];
      final name = review?['name'];
      final approved = await showDialog<bool>(
        context: context,
        builder: (ctx) => AlertDialog(
          title: const Text('Save a copy?'),
          content: Text(
            'Save $name to $folder. If the name exists, Haley will '
            'choose a new name. The private original will be kept.',
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(ctx, false),
              child: const Text('Cancel'),
            ),
            FilledButton(
              onPressed: () => Navigator.pop(ctx, true),
              child: const Text('Save PNG'),
            ),
          ],
        ),
      );
      if (approved != true || !mounted || !visible || ticket != epoch) {
        await call<void>('cancelExport');
        return;
      }
      final receipt = await call<Map<Object?, Object?>>('confirmExport', token);
      if (!mounted || !visible || ticket != epoch) return;
      setState(() {
        status = receipt?['status'] == 'OK'
            ? 'Saved a verified PNG copy to $folder.'
            : 'Haley could not verify the save. Check the selected folder.';
      });
    } finally {
      if (mounted && ticket == epoch) setState(() => busy = false);
    }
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
      suspendScreen();
      setState(() {
        preview = null;
        selected = null;
        images = const [];
      });
    }
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    // Only the shared queue may stop this screen's claimed maker.
    prompt.dispose();
    seed.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => Scaffold(
    appBar: AppBar(title: const Text('Generated images')),
    body: SafeArea(
      child: ListView(
        padding: const EdgeInsets.all(20),
        children: [
          Semantics(liveRegion: true, child: Text(status)),
          TextField(
            controller: prompt,
            enabled: available && !busy,
            maxLength: 400,
            decoration: const InputDecoration(labelText: 'Describe an image'),
          ),
          // Picture settings: also said with the request ("a wide picture of ...", "with 8 steps", "seed 42").
          Wrap(
            spacing: 12,
            crossAxisAlignment: WrapCrossAlignment.center,
            children: [
              // As wide as its words, and no wider than the page: large text folds inside it.
              IntrinsicWidth(child: DropdownButton<String>(
                isExpanded: true,
                itemHeight: null,
                value: shape,
                onChanged: busy ? null : (v) => setState(() => shape = v ?? 'default'),
                items: [
                  for (final (v, label) in const [
                    ('default', 'Haley picks the size'), ('square', 'Square'), ('wide', 'Wide'), ('tall', 'Tall'),
                    ('phone wallpaper', 'Phone wallpaper'), ('large', 'Large square'),
                  ])
                    DropdownMenuItem(value: v, child: Text(label)),
                ],
              )),
              IntrinsicWidth(child: DropdownButton<int?>(
                isExpanded: true,
                itemHeight: null,
                value: steps,
                onChanged: busy ? null : (v) => setState(() => steps = v),
                items: [
                  const DropdownMenuItem<int?>(value: null, child: Text('Usual steps')),
                  for (final n in const [2, 4, 8, 12]) DropdownMenuItem<int?>(value: n, child: Text('$n steps')),
                ],
              )),
              SizedBox(
                width: 140,
                child: TextField(
                  controller: seed,
                  enabled: !busy,
                  keyboardType: TextInputType.number,
                  decoration: const InputDecoration(labelText: 'Seed (blank: new)'),
                ),
              ),
              TextButton(
                onPressed: busy || HaleyPictureOptions.lastSeed == null
                    ? null
                    : () => setState(() => seed.text = '${HaleyPictureOptions.lastSeed}'),
                child: const Text('Same seed as last'),
              ),
            ],
          ),
          FilledButton(
            onPressed: generating ? (stopRequested ? null : requestStop) : (!busy && available && !choosingFolder ? generate : null),
            child: Text(generating ? (stopRequested ? 'Stop requested' : 'Cancel request') : online == null ? 'Generate offline' : 'Generate with $online'),
          ),
          OutlinedButton.icon(
            onPressed: busy || choosingFolder || !visible
                ? null
                : chooseExportFolder,
            icon: const Icon(Icons.folder_open_outlined),
            label: const Text('Choose export folder'),
          ),
          if (folderStatus case final String notice)
            Semantics(liveRegion: true, child: Text(notice)),
          if (preview case final Uint8List bytes) ...[
            const SizedBox(height: 12),
            Image.memory(bytes, semanticLabel: 'Selected Haley image'),
            FilledButton.tonal(
              onPressed: busy ? null : save,
              child: const Text('Save copy to selected folder'),
            ),
          ],
          if (images.isNotEmpty) ...[
            const SizedBox(height: 16),
            Text(
              'Recent images',
              style: Theme.of(context).textTheme.titleLarge,
            ),
            for (final (index, item) in images.indexed)
              ListTile(
                title: Text(
                  '${index + 1}. ${item['label']?.toString() ?? 'Generated image'}',
                ),
                onTap: busy ? null : () => open(item),
              ),
          ],
        ],
      ),
    ),
  );
}
