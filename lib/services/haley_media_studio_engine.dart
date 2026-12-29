// The real studio engine and player: record, FFmpeg Kit, media_kit and the
// phone library channel. Kept apart from haley_media_studio.dart so the
// studio's logic is tested with fakes on the PC.
import 'dart:async';
import 'dart:io';

import 'package:ffmpeg_kit_flutter_new/ffmpeg_kit.dart';
import 'package:ffmpeg_kit_flutter_new/ffprobe_kit.dart';
import 'package:ffmpeg_kit_flutter_new/return_code.dart';
import 'package:flutter/services.dart';
import 'package:flutter/widgets.dart';
import 'package:media_kit/media_kit.dart';
import 'package:path_provider/path_provider.dart';
import 'package:record/record.dart';

import 'haley_media_studio.dart';

class AppStudioEngine implements StudioEngine, CancellableStudioEngine {
  final _outputSessions = <String, int?>{};
  final _cancelPending = <String>{};
  AudioRecorder? _rec;
  AudioRecorder get _recorder => _rec ??= AudioRecorder(); // created on first use, not at start-up
  static const _library = MethodChannel('haley/media_library');

  @override
  Future<Directory> folder() async {
    final d = Directory('${(await getApplicationSupportDirectory()).path}/haley/studio');
    await d.create(recursive: true);
    return d;
  }

  @override
  Future<bool> startRecording(String path) async {
    try {
      if (!await _recorder.hasPermission(request: false)) return false;
      await _recorder.start(const RecordConfig(encoder: AudioEncoder.aacLc, bitRate: 160000, sampleRate: 48000), path: path);
      return await _recorder.isRecording();
    } on Object {
      return false;
    }
  }

  @override
  Future<String?> stopRecording() async {
    try {
      return await _recorder.stop();
    } on Object {
      return null;
    }
  }

  /// Transcode a transient service response in Studio's private scratch.
  /// Only the existing catalog writer can keep the result.
  static Future<Uint8List?> waveFromService(Uint8List mp3, int seconds) async {
    Directory? scratch;
    try {
      scratch = await (await getTemporaryDirectory()).createTemp(
        'haley-sound-',
      );
      final original = File('${scratch.path}/effect.mp3');
      final output = File('${scratch.path}/effect.wav');
      await original.writeAsBytes(mp3);
      final engine = AppStudioEngine();
      final made = await engine.runFfmpeg([
        '-nostdin',
        '-hide_banner',
        '-loglevel',
        'error',
        '-protocol_whitelist',
        'file',
        '-f',
        'mp3',
        '-i',
        original.path,
        '-map',
        '0:a:0',
        '-map_metadata',
        '-1',
        '-t',
        '$seconds',
        '-ac',
        '2',
        '-ar',
        '48000',
        '-c:a',
        'pcm_s16le',
        output.path,
      ]);
      if (!made ||
          !await output.exists() ||
          await output.length() > 2 * 1024 * 1024 + 4096)
        return null;
      return output.readAsBytes();
    } on Object {
      return null;
    } finally {
      if (scratch != null) {
        try {
          await scratch.delete(recursive: true);
        } on FileSystemException {
          /* cache eviction */
        }
      }
    }
  }

  @override
  Future<bool> runFfmpeg(List<String> args) async {
    try {
      final out = args.last;
      if (_outputSessions.containsKey(out)) return false;
      final done = Completer<bool>();
      _outputSessions[out] = null;
      try {
        final session = await FFmpegKit.executeWithArgumentsAsync(args, (result) async {
          try {
            done.complete(ReturnCode.isSuccess(await result.getReturnCode()));
          } on Object { done.complete(false); }
        });
        final id = session.getSessionId();
        _outputSessions[out] = id;
        if (id != null && _cancelPending.contains(out)) await FFmpegKit.cancel(id);
        return await done.future;
      } finally {
        _outputSessions.remove(out);
        _cancelPending.remove(out);
      }
    } on Object {
      return false;
    }
  }

  @override
  Future<void> cancelOutput(String output) async {
    if (!_outputSessions.containsKey(output)) return;
    final id = _outputSessions[output];
    if (id == null) { _cancelPending.add(output); } else { await FFmpegKit.cancel(id); }
  }

  @override
  Future<double?> durationOf(String path) async {
    try {
      final info = (await FFprobeKit.getMediaInformation(path)).getMediaInformation();
      return double.tryParse(info?.getDuration() ?? '');
    } on Object {
      return null;
    }
  }

  Future<Map<Object?, Object?>> _call(String method, Map<String, Object?> args) async {
    try {
      return await _library.invokeMapMethod<Object?, Object?>(method, args) ?? const {'status': 'ERROR'};
    } on PlatformException {
      return const {'status': 'ERROR'};
    } on MissingPluginException {
      return const {'status': 'ERROR'};
    }
  }

  @override
  Future<Map<Object?, Object?>> librarySearch(List<String> words, String kind) => _call('search', {'words': words, 'kind': kind});

  @override
  Future<Map<Object?, Object?>> libraryImport(String uri, String dest) => _call('import', {'uri': uri, 'dest': dest});
}

/// media_kit's Player (mpv): audio and video in nearly any format.
class AppStudioPlayer with WidgetsBindingObserver implements StudioPlayer {
  AppStudioPlayer();

  Player? _p;
  String? _current;
  bool _watching = false;

  /// The underlying player, for the panel's video view.
  Player get raw {
    if (!_watching) {
      _watching = true;
      WidgetsBinding.instance.addObserver(this);
    }
    return _p ??= Player();
  }

  /// The screen's engine is going away: mpv's own thread must stop before Dart's callbacks
  /// are gone, or it aborts the whole app (phone crash Dec 8, 9:36 AM: "Callback invoked
  /// after it has been deleted" on the mpv core thread).
  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state != AppLifecycleState.detached) return;
    final p = _p;
    _p = null;
    _current = null;
    if (p != null) unawaited(p.dispose());
  }

  @override
  Future<void> open(String path, {bool play = true}) async {
    try {
      await raw.open(Media(Uri.file(path).toString()), play: play);
      _current = path;
      // Wait briefly for the length so seeks and replies are right.
      if (raw.state.duration == Duration.zero) {
        await raw.stream.duration.firstWhere((d) => d > Duration.zero).timeout(const Duration(seconds: 3), onTimeout: () => Duration.zero);
      }
    } on Object {
      _current = null;
    }
  }

  @override
  Future<void> play() async => _p?.play();
  @override
  Future<void> pause() async => _p?.pause();
  @override
  Future<void> seek(Duration to) async => _p?.seek(to);
  @override
  Duration get position => _p?.state.position ?? Duration.zero;
  @override
  Duration get duration => _p?.state.duration ?? Duration.zero;
  @override
  bool get playing => _p?.state.playing ?? false;
  @override
  String? get current => _current;
}

/// The one studio in the app.
final haleyStudioPlayer = AppStudioPlayer();
const _generated = MethodChannel('com.local.haley/generated_audio');
final haleyStudio = HaleyMediaStudio(
  engine: AppStudioEngine(), player: haleyStudioPlayer,
  generatedList: () async {
    try {
      final all = await _generated.invokeListMethod<Object?>('list') ?? const [];
      return [for (final e in all) if (e is Map) e.cast<Object?, Object?>()];
    } on Object { return const []; }
  },
  generatedBytes: (id, version) async {
    try {
      return await _generated.invokeMethod<Uint8List>('preview', {'id': id, 'version': version});
    } on Object { return null; }
  },
);

/// Call once from main() before the studio plays anything.
void initHaleyStudio() {
  if (Platform.isAndroid || Platform.isWindows || Platform.isLinux) MediaKit.ensureInitialized();
}
