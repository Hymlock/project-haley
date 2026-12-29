// The one Haley library the app uses (shared storage on Android), built on
// first use so other answerers and host tests never touch storage.
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter/services.dart';

import 'haley_library.dart';
import 'haley_files.dart';
import 'haley_library_voice.dart';

HaleyLibraryVoice? _voice;

HaleyLibraryVoice get haleyLibraryVoice => _voice ??= HaleyLibraryVoice(
      HaleyLibrary(
        writeBytes: Platform.isAndroid ? (path,bytes) async {
          await HaleyFiles.instance.channel.invokeMethod<void>('writeNew',{'path':path,'bytes':Uint8List.fromList(bytes)});
        }:null,
        fileAction: Platform.isAndroid ? (action, path, {to}) async { await HaleyFiles.instance.execute(action, path, to: to, confirmed: true); } : null,
        storageRoot: Directory(Platform.isAndroid ? '/storage/emulated/0' : '${Directory.systemTemp.path}/HaleyStorage'),
      ),
      latestMade: Platform.isAndroid ? latestFromCatalogs() : null,
    );

typedef CatalogCall = Future<Object?> Function(String method, [Object? args]);

/// The newest generated picture or audio from Haley's private catalogs (the same
/// generated_images / generated_audio bridges the review screens use). Only the
/// owner's "save that to my library" calls this, so nothing leaves the private
/// catalog without the owner asking.
LatestMade latestFromCatalogs({CatalogCall? images, CatalogCall? audio}) {
  final img = images ?? const MethodChannel('com.local.haley/generated_images').invokeMethod<Object?>;
  final aud = audio ?? const MethodChannel('com.local.haley/generated_audio').invokeMethod<Object?>;
  Future<Map<Object?, Object?>?> newest(CatalogCall call) async {
    try {
      final list = await call('list');
      if (list is List && list.isNotEmpty && list.first is Map) return (list.first as Map).cast<Object?, Object?>();
    } on PlatformException {
      return null;
    } on MissingPluginException {
      return null;
    }
    return null;
  }

  Future<Uint8List?> bytesOf(CatalogCall call, Map<Object?, Object?> e) async {
    try {
      final b = await call('preview', {'id': e['id'], 'version': e['version']});
      return b is Uint8List ? b : null;
    } on PlatformException {
      return null;
    } on MissingPluginException {
      return null;
    }
  }

  return (String? word) async {
    const pictureWords = {'picture', 'image', 'photo'};
    final p = word == null || pictureWords.contains(word) ? await newest(img) : null;
    final a = word == null || !pictureWords.contains(word) ? await newest(aud) : null;
    int at(Map<Object?, Object?>? e) => (e?['createdAt'] as num?)?.toInt() ?? 0;
    final usePicture = p != null && (a == null || at(p) >= at(a));
    final entry = usePicture ? p : a;
    if (entry == null) return null;
    final bytes = await bytesOf(usePicture ? img : aud, entry);
    if (bytes == null) return null;
    final prompt = '${entry['label'] ?? ''}';
    if (usePicture) {
      final png = bytes.length > 4 && bytes[0] == 0x89 && bytes[1] == 0x50;
      return (kind: LibraryKind.pictures, bytes: bytes, ext: png ? 'png' : 'jpg', prompt: prompt, source: 'Generated images');
    }
    final song = word == 'song' || word == 'music' || wavSeconds(bytes) > 12;
    return (kind: song ? LibraryKind.songs : LibraryKind.sounds, bytes: bytes, ext: 'wav', prompt: prompt, source: 'Generated audio');
  };
}

/// Length of a PCM WAV from its header (0 when it cannot tell).
double wavSeconds(Uint8List b) {
  if (b.length < 44) return 0;
  final rate = ByteData.sublistView(b).getUint32(28, Endian.little);
  return rate == 0 ? 0 : (b.length - 44) / rate;
}
