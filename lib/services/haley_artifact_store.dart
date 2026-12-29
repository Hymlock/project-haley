import 'dart:convert';
import 'dart:io';
import 'dart:math';

import 'package:path_provider/path_provider.dart';

import 'chart_data.dart';
import 'haley_filing.dart';

/// Where a saved chart came from. Names only; never the file itself.
final class ArtifactSource {
  const ArtifactSource({
    required this.kind,
    required this.name,
    this.page = 0,
    this.pages = 1,
  });
  final String kind; // camera, image or pdf
  final String name;
  final int page;
  final int pages;

  String get describe =>
      kind == 'pdf' && pages > 1 ? '$name, page ${page + 1} of $pages' : name;
}

final class SavedChart {
  const SavedChart({
    required this.id,
    required this.savedAt,
    required this.source,
    required this.data,
  });
  final String id;
  final DateTime savedAt;
  final ArtifactSource source;
  final ChartData data;
}

/// Reviewed charts kept in Haley's own app storage. No shared folders, no
/// extra permissions, nothing leaves the device. Each item is one JSON file
/// written atomically; a damaged file is skipped, never half-shown.
class HaleyArtifactStore {
  HaleyArtifactStore({Future<Directory> Function()? root})
    : _root = root ?? getApplicationSupportDirectory;

  final Future<Directory> Function() _root;
  static const maxItems = 200;
  static const maxFileBytes = 512 * 1024;
  static final _id = RegExp(r'^chart-[0-9a-f]{16}$');
  static const _kinds = {'camera', 'image', 'pdf'};
  final _random = Random.secure();

  Future<Directory> _dir() async {
    final d = Directory('${(await _root()).path}/haley_artifacts');
    await d.create(recursive: true);
    return d;
  }

  File _file(Directory d, String id) => File('${d.path}/$id.json');

  static String _cleanName(String s) {
    final t = s
        .replaceAll(
          RegExp(r'[\u0000-\u001f\u007f\u202a-\u202e\u2066-\u2069]'),
          ' ',
        )
        .replaceAll(RegExp(r'\s+'), ' ')
        .trim();
    return t.isEmpty ? 'Document' : (t.length > 80 ? t.substring(0, 80) : t);
  }

  /// Saves a reviewed chart. Throws [StateError] when the store is full so
  /// the owner is told instead of an old item silently disappearing.
  Future<SavedChart> save(
    ChartData data,
    ArtifactSource source, {
    DateTime? now,
  }) async {
    final d = await _dir();
    if ((await list()).length >= maxItems) {
      throw StateError('Saved charts are full. Delete one first.');
    }
    final id =
        'chart-${List.generate(8, (_) => _random.nextInt(256).toRadixString(16).padLeft(2, '0')).join()}';
    final when = (now ?? DateTime.now()).toUtc();
    final src = ArtifactSource(
      kind: _kinds.contains(source.kind) ? source.kind : 'image',
      name: _cleanName(source.name),
      page: source.page.clamp(0, 9999),
      pages: source.pages.clamp(1, 9999),
    );
    final body = jsonEncode({
      'schema': 1,
      'id': id,
      'savedAt': when.toIso8601String(),
      'source': {
        'kind': src.kind,
        'name': src.name,
        'page': src.page,
        'pages': src.pages,
      },
      'chart': data.toJson(),
    });
    if (body.length > maxFileBytes)
      throw StateError('This chart is too large to save.');
    final tmp = File('${d.path}/.$id.tmp');
    await tmp.writeAsString(body, flush: true);
    await tmp.rename(_file(d, id).path);
    HaleyFiling.made();
    return SavedChart(id: id, savedAt: when, source: src, data: data);
  }

  /// Newest first. Damaged or foreign files are skipped.
  Future<List<SavedChart>> list() async {
    final d = await _dir();
    final out = <SavedChart>[];
    await for (final e in d.list(followLinks: false)) {
      if (e is! File || !e.path.endsWith('.json')) continue;
      final id = e.uri.pathSegments.last.replaceAll('.json', '');
      if (!_id.hasMatch(id)) continue;
      final item = await _read(e, id);
      if (item != null) out.add(item);
    }
    out.sort((a, b) => b.savedAt.compareTo(a.savedAt));
    return out;
  }

  Future<SavedChart?> open(String id) async {
    if (!_id.hasMatch(id)) return null;
    final f = _file(await _dir(), id);
    return await f.exists() ? _read(f, id) : null;
  }

  Future<bool> delete(String id) async {
    if (!_id.hasMatch(id)) return false;
    final f = _file(await _dir(), id);
    if (!await f.exists()) return false;
    await f.delete();
    return true;
  }

  Future<SavedChart?> _read(File f, String id) async {
    try {
      if (await f.length() > maxFileBytes) return null;
      final j = jsonDecode(await f.readAsString());
      if (j is! Map || j['schema'] != 1 || j['id'] != id) return null;
      final s = j['source'];
      final at = DateTime.tryParse('${j['savedAt']}');
      if (s is! Map || at == null) return null;
      final kind = s['kind'],
          name = s['name'],
          page = s['page'],
          pages = s['pages'];
      if (kind is! String ||
          !_kinds.contains(kind) ||
          name is! String ||
          page is! int ||
          pages is! int ||
          page < 0 ||
          pages < 1 ||
          page >= pages) {
        return null;
      }
      return SavedChart(
        id: id,
        savedAt: at,
        source: ArtifactSource(
          kind: kind,
          name: _cleanName(name),
          page: page,
          pages: pages,
        ),
        data: ChartData.fromJson(j['chart']),
      );
    } on ChartDataError {
      return null;
    } on FormatException {
      return null;
    } on FileSystemException {
      return null;
    }
  }
}
