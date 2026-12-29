// Playing a file of the owner's on a TV or speaker at home: Chromecast, and DLNA for other TVs.
// The protocols and the small server that hands the file over are the dart_cast package; what is
// here is which way to use for a device, the right kind for pictures and sound, and one session that
// both of Haley's engines can steer. The server runs only while something is cast, on the home
// network's address only, and serves that one file under a random name.
import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:isolate';
import 'dart:ui' show IsolateNameServer;

import 'package:dart_cast/dart_cast.dart';
// The Chromecast connection itself is not exported; the version in pubspec.yaml is pinned for this.
// ignore: implementation_imports
import 'package:dart_cast/src/protocols/chromecast/castv2_channel.dart';
import 'package:http/http.dart' as http;

import 'haley_nearby.dart';

enum CastKind { video, audio, picture }

/// One file to play. [done] runs once when it is no longer needed (a private copy is deleted).
final class CastThing {
  const CastThing(this.path, this.title, this.mime, this.kind, {this.done, this.blocked});
  final String path, title, mime;
  final CastKind kind;
  final Future<void> Function()? done;
  final Future<String?> Function()? blocked;

  static const _types = {
    'mp4': 'video/mp4', 'm4v': 'video/mp4', 'mov': 'video/mp4', '3gp': 'video/3gpp', 'webm': 'video/webm', 'mkv': 'video/x-matroska', 'ts': 'video/mp2t',
    'avi': 'video/x-msvideo',
    'mp3': 'audio/mpeg', 'm4a': 'audio/mp4', 'aac': 'audio/aac', 'ogg': 'audio/ogg', 'opus': 'audio/ogg', 'flac': 'audio/flac', 'wav': 'audio/wav',
    'jpg': 'image/jpeg', 'jpeg': 'image/jpeg', 'png': 'image/png', 'gif': 'image/gif', 'webp': 'image/webp', 'bmp': 'image/bmp',
  };

  /// Null when a TV or speaker cannot be given that kind of file.
  static CastThing? of(String path, {String? title, Future<void> Function()? done, Future<String?> Function()? blocked}) {
    final name = path.replaceAll(r'\', '/').split('/').last, dot = name.lastIndexOf('.');
    final mime = dot < 0 ? null : _types[name.substring(dot + 1).toLowerCase()];
    if (mime == null) return null;
    final kind = mime.startsWith('video/') ? CastKind.video : mime.startsWith('audio/') ? CastKind.audio : CastKind.picture;
    return CastThing(path, title ?? name.substring(0, dot), mime, kind, done: done, blocked: blocked);
  }

  String get ending => path.substring(path.lastIndexOf('.'));
}

typedef CastSessionMaker = CastSession Function(NearbyDevice device, CastThing thing);

class HaleyCast {
  HaleyCast({CastSessionMaker? session, this.linger = const Duration(seconds: 20)}) : _make = session ?? sessionFor;
  static HaleyCast instance = HaleyCast();

  final CastSessionMaker _make;

  /// How long after the end the connection stays, for a TV that is only between two states.
  final Duration linger;

  static const _port = 'haley_cast';

  CastSession? _session;
  NearbyDevice? _on;
  CastThing? _thing;
  StreamSubscription<SessionState>? _watch;
  Timer? _over;
  ReceivePort? _ear;

  /// Something is cast, from this engine or Haley's other one.
  bool get active => _session != null || IsolateNameServer.lookupPortByName(_port) != null;

  /// '' when [device] took it, or why not, ready to speak.
  Future<String> play(NearbyDevice device, CastThing thing) async {
    if (await thing.blocked?.call() case final String reason) {
      await thing.done?.call();
      return reason;
    }
    await stop();
    if (await thing.blocked?.call() case final String reason) {
      await thing.done?.call();
      return reason;
    }
    final CastSession s;
    try {
      s = _make(device, thing);
    } on Object {
      await thing.done?.call();
      return '${device.name} cannot be played to.';
    }
    try {
      await s.connect();
      final type = switch (thing.mime) {
        'video/x-matroska' => CastMediaType.mkv,
        _ => CastMediaType.mp4,
      };
      final file = File(thing.path);
      if (await thing.blocked?.call() case final String reason) {
        await _close(s);
        await thing.done?.call();
        return reason;
      }
      final length = await file.length();
      if (await thing.blocked?.call() case final String reason) {
        await _close(s);
        await thing.done?.call();
        return reason;
      }
      await s.loadMedia(CastMedia.source(
        MediaSource(length: length, contentType: thing.mime, read: file.openRead),
        type: type, fileExtension: thing.ending, title: thing.title,
      ));
    } on Object catch (e) {
      await _close(s);
      await thing.done?.call();
      return switch (e) {
        MediaLoadFailedException() || PlaybackException() || ProtocolException() => '${device.name} answered, but it could not play ${thing.title}.',
        _ => 'I could not reach ${device.name}. Check that it is on and on the same Wi-Fi.',
      };
    }
    _session = s;
    _on = device;
    _thing = thing;
    _watch = s.stateStream.listen(_state);
    _state(s.state);
    _listen();
    return '';
  }

  void _state(SessionState now) {
    _over?.cancel();
    if (now == SessionState.disconnected) {
      unawaited(_end());
    } else if (now == SessionState.idle && _thing?.kind != CastKind.picture) {
      _over = Timer(linger, () => unawaited(_end()));
    }
  }

  Future<void> _close(CastSession s) async {
    try {
      await s.disconnect().timeout(const Duration(seconds: 12));
    } on Object {
      // The TV is gone already; what is ours is let go below.
    }
    s.dispose();
  }

  Future<void> _end() async {
    final s = _session, t = _thing;
    _session = null;
    _on = null;
    _thing = null;
    _over?.cancel();
    if (_ear != null) IsolateNameServer.removePortNameMapping(_port);
    _ear?.close();
    _ear = null;
    await _watch?.cancel();
    _watch = null;
    if (s == null) return;
    await _close(s);
    await t?.done?.call();
  }

  // ------------------------------------------------------------------ steering, from either engine

  /// The wake card and Haley's screen are two engines in one process: the one that cast it answers
  /// the other, so "pause the TV" works on both.
  void _listen() {
    IsolateNameServer.removePortNameMapping(_port);
    final ear = _ear = ReceivePort();
    IsolateNameServer.registerPortWithName(ear.sendPort, _port);
    ear.listen((m) async {
      if (m case [final SendPort back, final String op, final double by]) back.send(await _steer(op, by));
    });
  }

  /// 'pause', 'resume', 'stop', 'volume' (0 to 1), 'louder' and 'seek' (seconds, either way). What
  /// happened, ready to speak, or null when nothing is cast.
  Future<String?> steer(String op, [double by = 0]) async {
    if (_session != null) return _steer(op, by);
    final other = IsolateNameServer.lookupPortByName(_port);
    if (other == null) return null;
    final ear = ReceivePort();
    try {
      other.send([ear.sendPort, op, by]);
      return await ear.first.timeout(const Duration(seconds: 15)) as String?;
    } on Object {
      IsolateNameServer.removePortNameMapping(_port); // that engine has ended, and its cast with it
      return null;
    } finally {
      ear.close();
    }
  }

  Future<void> stop() async {
    if (active) await steer('stop');
  }

  Future<String?> _steer(String op, double by) async {
    final s = _session, on = _on;
    if (s == null || on == null) return null;
    try {
      switch (op) {
        case 'pause':
          await s.pause();
          return 'Paused on ${on.name}.';
        case 'resume':
          await s.play();
          return 'Playing again on ${on.name}.';
        case 'stop':
          try {
            await s.stop();
          } on Object {
            // Already over there; the session is closed all the same.
          }
          await _end();
          return 'Stopped on ${on.name}.';
        case 'volume' || 'louder':
          final to = (op == 'volume' ? by : (s.volume ?? 0.5) + by).clamp(0.0, 1.0);
          await s.setVolume(to);
          return 'Volume ${(to * 100).round()} percent on ${on.name}.';
        case 'seek':
          final to = s.position + Duration(seconds: by.round());
          await s.seek(to.isNegative ? Duration.zero : to);
          return by < 0 ? 'Went back on ${on.name}.' : 'Skipped ahead on ${on.name}.';
      }
      return null;
    } on Object {
      return '${on.name} did not take that.';
    }
  }

  // ------------------------------------------------------------------ the two protocols

  static CastSession sessionFor(NearbyDevice d, CastThing t) {
    final address = InternetAddress(d.host);
    final cast = d.service('cast');
    if (cast != null) {
      return ChromecastSession.withMocks(
        device: CastDevice(id: d.ids.first, name: d.name, protocol: CastProtocol.chromecast, address: address, port: cast.port == 0 ? 8009 : cast.port),
        channel: TypedCastChannel(CastV2Channel(), t),
      );
    }
    final r = d.service('renderer');
    if (r == null) throw ArgumentError('no player');
    return DlnaSession.fromDevice(
      CastDevice(id: d.ids.first, name: d.name, protocol: CastProtocol.dlna, address: address, port: r.port, metadata: {
        'avTransportControlUrl': r.control,
        if (r.volume.isNotEmpty) 'renderingControlUrl': r.volume,
      }),
      httpClient: DlnaHttpClient(client: _TypedClient(t)),
    );
  }
}

/// dart_cast announces everything as video. This says what the file really is, so that a Chromecast
/// shows pictures and plays sound. The rest passes through as it is.
class TypedCastChannel {
  TypedCastChannel(this._inner, this._thing);
  final dynamic _inner;
  final CastThing _thing;

  Future<void> connect(String host, {int port = 8009}) => _inner.connect(host, port: port) as Future<void>;
  Stream<dynamic> get messageStream => _inner.messageStream as Stream<dynamic>;
  Future<void> close() => _inner.close() as Future<void>;

  void sendMessage({required String namespace, required String sourceId, required String destinationId, required String payload}) =>
      _inner.sendMessage(namespace: namespace, sourceId: sourceId, destinationId: destinationId, payload: typed(payload, _thing));

  static String typed(String payload, CastThing t) {
    final m = jsonDecode(payload);
    if (m is! Map || m['type'] != 'LOAD' || m['media'] is! Map) return payload;
    final media = m['media'] as Map..['contentType'] = t.mime;
    if (t.kind == CastKind.picture) media['streamType'] = 'NONE';
    // Cast's own numbers for a song and a photo.
    if (media['metadata'] case final Map about when t.kind != CastKind.video) about['metadataType'] = t.kind == CastKind.audio ? 3 : 4;
    return jsonEncode(m);
  }
}

class _TypedClient extends http.BaseClient {
  _TypedClient(this._thing);
  final CastThing _thing;
  final _inner = http.Client();

  @override
  Future<http.StreamedResponse> send(http.BaseRequest request) {
    if (request is http.Request && request.body.contains('SetAVTransportURI')) request.body = dlnaTyped(request.body, _thing);
    return _inner.send(request);
  }

  @override
  void close() => _inner.close();
}

/// The same for a DLNA TV, in the note that goes with the file's address.
String dlnaTyped(String body, CastThing t) => body
    .replaceAll(RegExp(r'http-get:\*:video/(?:mp4|x-matroska):'), 'http-get:*:${t.mime}:')
    .replaceAll('object.item.videoItem', switch (t.kind) {
      CastKind.video => 'object.item.videoItem',
      CastKind.audio => 'object.item.audioItem.musicTrack',
      CastKind.picture => 'object.item.imageItem.photo',
    });
