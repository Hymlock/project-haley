import 'haley_picture_options.dart';
import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';

import 'generated_image_selection.dart';
import 'haley_image_voice_intent.dart';
import 'haley_job_queue.dart';
import 'haley_picture_edits.dart';
import 'haley_experience.dart';
import 'haley_online_pictures.dart';
import 'haley_questions.dart';

/// The Jarvis wake controller owns this adapter and calls it only with a
/// validated owner transcript. Android owns the private catalog and bytes.
/// Makes one picture as a job on the shared queue; null when it did not run.
typedef PictureOnQueue = Future<Map<Object?, Object?>?> Function(
    Future<Map<Object?, Object?>?> Function() make, Future<void> Function() stop);

final class WakeImageTool {
  /// Every picture made here ("make another like it" on a card) is a job on the one shared
  /// queue (#1077 item 2), like the Generated images screen; [onQueue] is for tests.
  WakeImageTool({PictureOnQueue? onQueue}) : _onQueue = onQueue ?? _sharedQueue;
  final PictureOnQueue _onQueue;
  static Future<Map<Object?, Object?>?> _sharedQueue(
          Future<Map<Object?, Object?>?> Function() make, Future<void> Function() stop) =>
      HaleyJobQueue.foregroundMaker('picture', make, stop: stop);

  static final _idPattern = RegExp(r'^g[0-9]{13}-[a-f0-9]{8}$');
  static final _versionPattern = RegExp(r'^[a-f0-9]{64}$');

  final presentation = ValueNotifier<WakeImagePresentation?>(null);
  List<GeneratedImageSummary> _page = const [];
  bool _running = false;
  int _epoch = 0;
  GeneratedImageSummary? _shown;
  String? _exportToken;
  bool _exportArmed = false;

  void dismiss() => presentation.value = null;

  /// [keepPicture] leaves a finished picture on screen: the conversation ending is not a reason
  /// to take away what the owner asked to see. They close it themselves.
  void clear({bool keepPicture = false}) {
    _epoch++;
    if (!(keepPicture && presentation.value?.bytes != null)) {
      _shown = null;
      _page = const [];
      dismiss();
    }
    final hadExport = _exportToken != null;
    _exportToken = null;
    _exportArmed = false;
    if (_running) {
      unawaited(_call<void>('cancel'));
    } else if (hadExport) {
      unawaited(_call<void>('cancelExport'));
    }
  }

  Future<String> run(HaleyImageVoiceIntent intent) async {
    if (_running) return 'An image request is already running.';
    final stamp = ++_epoch;
    _running = true;
    try {
      if (intent is SaveShownImageToPictures) {
        return await _preparePictures(stamp);
      }
      if (intent case GenerateLocalImage(:final description)) {
        _shown = null;
        _page = const [];
        dismiss();
        if (await _call<bool>('available') != true) {
          return 'This phone cannot make pictures itself, and no connected online service can make them now.';
        }
        bool current() => stamp == _epoch && !HaleyExperience.locked;
        if (!current()) return '';
        final ask = HaleyPictureOptions.read(description);
        final result = await _onQueue(
          () async => current() ? await _call<Map<Object?, Object?>>('generate', ask.args()) : null,
          () => _call<void>('cancel'),
        );
        if (!current()) return '';
        final item = _item(result, ask.prompt);
        final bytes = result?['preview'];
        if (item == null || bytes is! Uint8List || bytes.isEmpty) {
          return _pictures.why.isEmpty ? 'I could not generate that image.' : _pictures.why;
        }
        _show(item, bytes);
        final how = HaleyPictureOptions.made(result, ask);
        return 'I made the picture and added it to your private image library.${how == null ? '' : ' $how'}';
      }

      if (intent is ListGeneratedImages || intent is ShowLatestGeneratedImage) {
        final raw = await _call<List<Object?>>('list');
        if (stamp != _epoch) return '';
        final items = <GeneratedImageSummary>[];
        for (final entry in (raw ?? const []).take(20)) {
          if (entry is! Map<Object?, Object?>) continue;
          final item = _item(entry);
          if (item != null) items.add(item);
        }
        if (raw == null ||
            items.map((item) => item.id).toSet().length != items.length) {
          return 'I could not read the private image library.';
        }
        if (intent is ListGeneratedImages) {
          _shown = null;
          _page = List.unmodifiable(items);
          presentation.value = WakeImagePresentation(
            labels: _page.map((e) => e.label).toList(),
          );
          return _page.isEmpty
              ? 'There are no generated images in your library.'
              : 'I found ${_page.length} images. The numbered list is in Haley.';
        }
        if (items.isEmpty) return 'I could not find a recent image.';
        return await _open(items.first, stamp);
      }

      if (intent case ShowNumberedGeneratedImage(:final number)) {
        if (number < 1 || number > _page.length) {
          return 'List your generated images first, then choose a number.';
        }
        return await _open(_page[number - 1], stamp);
      }
      return '';
    } finally {
      _running = false;
    }
  }

  Future<String> _preparePictures(int stamp) async {
    final item = _shown;
    if (item == null) {
      return 'Show the exact image first, then ask me to save it.';
    }
    final review = await _call<Map<Object?, Object?>>('prepareExport', {
      'id': item.id,
      'version': item.contentVersion,
      'name': item.label,
      'destination': 'Pictures',
    });
    if (stamp != _epoch) return '';
    final token = review?['token'];
    if (review?['status'] == 'REVIEW' &&
        review?['destination'] == 'Pictures' &&
        token is String &&
        token.isNotEmpty) {
      _exportToken = token;
      _exportArmed = false;
      return HaleyQuestions.instance.ask('picture_copy', 'Save a copy of this picture to Pictures? Say yes to save it.',
          waiting: () => _exportToken == token, drop: () => _exportToken = null, shown: armPicturesReview,
          verbs: const {'save'}, always: 'pictures.copy', quiet: '');
    }
    if (review?['status'] == 'FOLDER_REQUIRED' ||
        review?['status'] == 'WRONG_FOLDER') {
      return 'Choose Pictures in Generated Images first. I have not saved a copy.';
    }
    return 'I could not prepare that exact picture for saving.';
  }

  void armPicturesReview() => _exportArmed = _exportToken != null;

  Future<String?> interceptPicturesReview(String transcript) async {
    final token = _exportToken;
    if (token == null) return null;
    final armed = _exportArmed;
    _exportToken = null;
    _exportArmed = false;
    final word = transcript.trim().toLowerCase().replaceFirst(
      RegExp(r'[.!?]+$'),
      '',
    );
    if (!armed || word != 'yes') {
      await _call<void>('cancelExport');
      if (word == 'yes' || word == 'no') return 'No picture was saved.';
      return null;
    }
    final stamp = ++_epoch;
    _running = true;
    try {
      final receipt = await _call<Map<Object?, Object?>>(
        'confirmExport',
        token,
      );
      if (stamp != _epoch) return '';
      final bytes = receipt?['bytes'];
      return receipt?['status'] == 'OK' && bytes is int && bytes > 0
          ? 'I verified a PNG copy in Pictures.'
          : 'I could not verify a copy in Pictures.';
    } finally {
      _running = false;
    }
  }

  Future<String> _open(GeneratedImageSummary item, int stamp) async {
    _shown = null;
    dismiss();
    final bytes = await _call<Uint8List>('preview', {
      'id': item.id,
      'version': item.contentVersion,
    });
    if (stamp != _epoch) return '';
    if (bytes == null || bytes.isEmpty) {
      return 'That exact image is no longer available.';
    }
    _show(item, bytes);
    return 'I found the picture in your private image library.';
  }

  /// The picture in the panel, for the edit tool; null when none is shown.
  PictureSurface? get surface {
    final shown = presentation.value;
    final item = _shown;
    if (shown == null || shown.bytes == null || item == null) return null;
    return _PanelSurface(this, item.label, shown);
  }

  /// Keeps an edited picture in the private library as a new item; with
  /// [show] it replaces the picture in the panel. False when it could not.
  Future<bool> keepEdited(Uint8List bytes, String label, {bool show = false}) async {
    final item = await _storeEdited(bytes, label);
    if (item == null) return false;
    if (show) _show(item, bytes);
    return true;
  }

  Future<GeneratedImageSummary?> _storeEdited(Uint8List bytes, String label) async =>
      _item(await _call<Map<Object?, Object?>>('registerEdit', {'bytes': bytes, 'label': label}));

  Future<PictureReplacement> _replacePanel(
    WakeImagePresentation expected, Uint8List bytes, String label,
  ) async {
    bool current() => !HaleyExperience.locked && identical(presentation.value, expected);
    if (!current()) return PictureReplacement.unconfirmed;
    // Even a restored panel frame needs a catalog receipt for "save it".
    final item = await _storeEdited(bytes, label);
    if (item == null) return PictureReplacement.unconfirmed;
    if (!current()) return PictureReplacement.keptOffscreen;
    _show(item, bytes);
    return PictureReplacement.shown;
  }

  /// The newest [count] pictures, newest first (for the picture board).
  Future<List<({Uint8List bytes, String label})>> recent(int count) async {
    final raw = await _call<List<Object?>>('list');
    final out = <({Uint8List bytes, String label})>[];
    for (final entry in (raw ?? const []).take(count)) {
      final item = entry is Map<Object?, Object?> ? _item(entry) : null;
      if (item == null) continue;
      final bytes = await _call<Uint8List>('preview', {'id': item.id, 'version': item.contentVersion});
      if (bytes != null && bytes.isNotEmpty) out.add((bytes: bytes, label: item.label));
    }
    return out;
  }

  void _show(GeneratedImageSummary item, Uint8List bytes) {
    _shown = item;
    presentation.value = WakeImagePresentation(bytes: bytes);
  }

  static GeneratedImageSummary? _item(
    Map<Object?, Object?>? raw, [
    String? fallbackLabel,
  ]) {
    final id = raw?['id'];
    final version = raw?['version'];
    final label = raw?['label'] ?? fallbackLabel;
    if (id is! String ||
        !_idPattern.hasMatch(id) ||
        version is! String ||
        !_versionPattern.hasMatch(version) ||
        label is! String) {
      return null;
    }
    return GeneratedImageSummary(id: id, contentVersion: version, label: label);
  }

  final _pictures = HaleyPictures();
  Future<T?> _call<T>(String method, [Object? args]) async {
    try {
      return await _pictures.call<T>(method, args);
    } on PlatformException {
      return null;
    } on MissingPluginException {
      return null;
    }
  }
}

final class _PanelSurface implements PictureSurface {
  _PanelSurface(this.tool, this.label, this.expected);
  final WakeImageTool tool;
  final WakeImagePresentation expected;
  @override
  final String label;
  @override
  Uint8List get bytes => expected.bytes!;
  @override
  Future<PictureReplacement> replace(Uint8List bytes, String label, {bool keep = true}) =>
      tool._replacePanel(expected, bytes, label);
}

final class WakeImagePresentation {
  const WakeImagePresentation({this.bytes, this.labels = const []});
  final Uint8List? bytes;
  final List<String> labels;
}
