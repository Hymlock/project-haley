import 'dart:async';
import 'dart:convert';

import 'package:http/http.dart' as http;
import 'package:shared_preferences/shared_preferences.dart';

import 'haley_model_vault.dart';
import 'settings_service.dart';

/// A model file found on the web for "Add new model". [why] is '' when Haley can use it on this phone.
typedef FoundModel = ({String name, String publisher, String file, int size, String hash, String url, String why});

/// Keeps every model's download working without the owner seeing an address (owner, Dec 12: "The
/// user shouldn't have to see the link. But if it's not there to be downloaded, it will search for
/// it, or it will ask the user to find the location"). It asks each address whether the right file
/// is still there, looks for a moved file by its exact contents, and finds new models by name.
final class HaleyModelFinder {
  HaleyModelFinder({ModelVaultService? vault, http.Client Function()? client, bool Function()? online})
      : _vault = vault ?? ModelVaultService.instance,
        _client = client ?? http.Client.new,
        _online = online ?? (() => SettingsService.instance.onlineAllowed && !SettingsService.instance.localFirstPrivacyMode);
  static final instance = HaleyModelFinder();

  final ModelVaultService _vault;
  final http.Client Function() _client;
  final bool Function() _online;

  /// Why nothing may be asked online now, or null. Privacy mode stops this like everything else.
  String? get closed => _online()
      ? null
      : SettingsService.instance.localFirstPrivacyMode
          ? 'Privacy mode is on, so Haley asks nothing online. Turn it off to search.'
          : 'Turn on Online features first. Haley stays offline until you do.';

  static const _key = 'haley_model_links', _hub = 'https://huggingface.co', _wait = Duration(seconds: 20);
  Future<Set<String>>? _checking;

  /// Asks about every file that is not here. Once a day, each time while one is broken, and now
  /// with [again]. Being offline proves nothing and changes nothing.
  Future<Set<String>> check(ModelVaultStatus now, {bool again = false}) =>
      _checking ??= _check(now, again).whenComplete(() => _checking = null);

  Future<Set<String>> _check(ModelVaultStatus now, bool again) async {
    final prefs = await SharedPreferences.getInstance();
    final kept = prefs.getStringList(_key) ?? const [];
    final bad = {for (final id in kept.skip(1)) if (now.item(id)?.present == false) id};
    final at = int.tryParse(kept.firstOrNull ?? '') ?? 0, age = DateTime.now().millisecondsSinceEpoch - at;
    if (!_online() || (!again && bad.isEmpty && age >= 0 && age < const Duration(days: 1).inMilliseconds)) return bad;
    final client = _client();
    var answered = false;
    try {
      final todo = [for (final i in now.items) if (!i.present && i.urls.isNotEmpty) i];
      for (var from = 0; from < todo.length; from += 6) {
        await Future.wait([
          for (final i in todo.skip(from).take(6))
            _works(client, i).then((ok) {
              if (ok == null) return;
              answered = true;
              ok ? bad.remove(i.id) : bad.add(i.id);
            }),
        ]);
      }
    } finally {
      client.close();
    }
    if (answered) await prefs.setStringList(_key, ['${DateTime.now().millisecondsSinceEpoch}', ...bad]);
    return bad;
  }

  /// True when one of its addresses has the file, false when every one says it has not, null when not known.
  Future<bool?> _works(http.Client client, ModelVaultItem i) async {
    var sure = true;
    for (final u in i.urls) {
      final has = await _has(client, u, i.size);
      if (has == true) return true;
      if (has == null) sure = false;
    }
    return sure ? false : null;
  }

  /// Whether [url] gives a file of [size] bytes; null when it could not be asked.
  Future<bool?> _has(http.Client client, String url, int size) async {
    if (!_online()) return null; // turned off while it was looking
    try {
      final r = await client.send(http.Request('HEAD', Uri.parse(url))).timeout(_wait);
      unawaited(r.stream.drain<void>().catchError((Object _) {}));
      if (!_online()) return null; // turned off meanwhile: what came back is not used
      if (r.statusCode == 200) {
        final n = int.tryParse(r.headers['content-length'] ?? '') ?? r.contentLength ?? 0;
        return n <= 0 ? null : n == size;
      }
      return const {401, 403, 404, 410, 451}.contains(r.statusCode) ? false : null;
    } on Object {
      return null;
    }
  }

  /// The very same file somewhere else: the owner's own release first, then the public model
  /// library. Only an exact match of its contents counts. Null when there is none.
  Future<({String url, String publisher})?> elsewhere(ModelVaultItem i) async {
    if (!_online() || i.hash.isEmpty) return null;
    final client = _client();
    try {
      for (final release in await _list(client, 'https://api.github.com/repos/Hymlock/haley-models/releases')) {
        for (final a in (release['assets'] as List? ?? const []).whereType<Map<Object?, Object?>>()) {
          final url = '${a['browser_download_url']}';
          if (a['digest'] == 'sha256:${i.hash}' && !i.urls.contains(url)) return (url: url, publisher: "Haley's own model store");
        }
      }
      final seen = <String>{};
      for (final words in _words(i)) {
        final q = Uri.encodeQueryComponent(words);
        for (final m in await _list(client, '$_hub/api/models?search=$q&sort=downloads&direction=-1&limit=12')) {
          final repo = '${m['id']}';
          if (!seen.add(repo)) continue;
          for (final f in await _files(client, repo)) {
            if (f.hash == i.hash && !i.urls.contains(f.url)) return (url: f.url, publisher: repo.split('/').first);
          }
        }
      }
      return null;
    } finally {
      client.close();
    }
  }

  /// What to search for: the file's own name without its ending, then without how it was packed.
  static Set<String> _words(ModelVaultItem i) {
    final stem = i.file.replaceAll(RegExp(r'\.[a-zA-Z]+$'), '');
    final plain = stem.replaceAll(RegExp(r'[-._](?:i?q\d\w*|f16|bf16|int8|quantized)$', caseSensitive: false), '');
    return {if (stem.length > 8) stem, if (plain.length > 4) plain, i.title.replaceAll(RegExp(r'[:(].*$'), '').trim()};
  }

  /// A place the owner gave for a missing file. Null when it was kept, otherwise why not.
  Future<String?> use(ModelVaultItem i, String given) async {
    final url = direct(given);
    if (url == null) return 'That is not a web address.';
    if (closed case final why?) return why;
    final client = _client();
    try {
      if (await _has(client, url, i.size) == false) {
        return 'The right file is not at that address. It has to be exactly the published one.';
      }
    } finally {
      client.close();
    }
    final why = await _vault.setAddress(i.id, url);
    if (why != null) return why;
    final prefs = await SharedPreferences.getInstance();
    final kept = prefs.getStringList(_key);
    if (kept != null) await prefs.setStringList(_key, [for (final id in kept) if (id != i.id) id]);
    return null;
  }

  /// A web address as it can be fetched: a library page about a file becomes the file. Null when it is none.
  static String? direct(String given) {
    final text = given.trim();
    if (text.contains(' ')) return null;
    final u = Uri.tryParse(text.contains('://') ? text : 'https://$text');
    if (u == null || !u.isScheme('https') || !u.host.contains('.')) return null;
    return u.host == 'huggingface.co' ? u.toString().replaceFirst('/blob/', '/resolve/').split('?').first : u.toString();
  }

  /// Models for a name or an address, each with whether Haley can use it here. Empty when nothing was found.
  Future<List<FoundModel>> find(String asked, ModelVaultStatus now) async {
    if (!_online()) return const [];
    final text = asked.trim(), link = text.contains('/') ? direct(text) : null;
    final page = link == null
        ? null
        : RegExp(r'^https://huggingface\.co/([\w.-]+/[\w.-]+)(?:/(?:tree/[^/]+/?)?)?$').firstMatch(link)?.group(1);
    if (link != null && page == null) return [await _one(link)];
    final client = _client();
    try {
      final q = Uri.encodeQueryComponent(text);
      final repos = page != null
          ? [page]
          : [for (final m in await _list(client, '$_hub/api/models?search=$q&filter=gguf&sort=downloads&direction=-1&limit=8')) '${m['id']}'];
      final found = (await Future.wait([for (final r in repos) _best(client, r, now)])).nonNulls.toList();
      return [...found.where((f) => f.why.isEmpty), ...found.where((f) => f.why.isNotEmpty)];
    } finally {
      client.close();
    }
  }

  /// Puts a found model on the list and starts its download; no pick changes. Null when it started, else why not.
  Future<String?> add(FoundModel f) async {
    final id = await _vault.addOwn(name: f.name, file: f.file, size: f.size, hash: f.hash, url: f.url);
    return _start(id, () async => _vault.downloadAll([id], await _vault.status()));
  }

  /// Puts a model file already on the phone on the list and moves it into Haley's folder. Null when it started, else why not.
  Future<String?> addFile(({String name, String path, int size, String why}) f) async {
    final id = await _vault.addOwn(name: fileTitle(f.name), file: f.name, size: f.size);
    return _start(id, () => _vault.import(ModelVaultFind(id: id, name: f.name, size: f.size, path: f.path), move: true));
  }

  static String fileTitle(String file) => file.replaceAll(RegExp(r'\.gguf$', caseSensitive: false), '');

  Future<String?> _start(String id, Future<String?> Function() go) async {
    if (id.isEmpty) return 'Haley could not add that file.';
    String? why;
    try {
      why = await go();
    } on Object {
      why = 'That did not work. Try again.';
    }
    // One whose file did not start is taken off again.
    if (why != null && (await _vault.status()).item(id)?.present != true) await _vault.dropOwn(id);
    return why;
  }

  /// One exact file, known only by its address.
  Future<FoundModel> _one(String url) async {
    final p = await _vault.peek(url), at = Uri.parse(url);
    final file = at.pathSegments.lastWhere((s) => s.isNotEmpty, orElse: () => 'model.gguf');
    final hub = at.host == 'huggingface.co' && at.pathSegments.isNotEmpty;
    return (name: p.name.isEmpty ? file : p.name, publisher: hub ? at.pathSegments.first : at.host, file: file, size: p.size, hash: '', url: url, why: p.why);
  }

  static final _part = RegExp(r'-\d{5}-of-\d{5}|mmproj|imatrix', caseSensitive: false);

  /// The file of one library page that suits this phone: the usual middle sizes first, smaller when those do not fit.
  Future<FoundModel?> _best(http.Client client, String repo, ModelVaultStatus now) async {
    final about = await _map(client, '$_hub/api/models/$repo?expand[]=gguf&expand[]=gated');
    final says = about['gguf'];
    if (says is! Map || (about['gated'] != null && about['gated'] != false)) return null; // asks for an account
    final files = [for (final f in await _files(client, repo)) if (f.path.toLowerCase().endsWith('.gguf') && !_part.hasMatch(f.path)) f];
    if (files.isEmpty) return null;
    const liked = ['q4_k_m', 'q4_0', 'q4_k_s', 'iq4', 'q4', 'q5', 'q3', 'q8', 'q6', 'q2'];
    int rank(String path) {
      final at = liked.indexWhere(path.toLowerCase().contains);
      return at < 0 ? liked.length : at;
    }

    files.sort((a, b) => a.size - b.size);
    final smallest = files.first;
    files.sort((a, b) => rank(a.path) != rank(b.path) ? rank(a.path) - rank(b.path) : a.size - b.size);
    final f = files.where((f) => now.ramBytes <= 0 || f.size * 1.18 <= now.ramBytes).firstOrNull ?? smallest;
    final why = await _vault.judge(kind: '${says['architecture'] ?? ''}', template: '${says['chat_template'] ?? ''}', size: f.size);
    final parts = repo.split('/');
    return (
      name: parts.last.replaceAll(RegExp(r'[-_.]?gguf$', caseSensitive: false), ''),
      publisher: parts.first,
      file: f.path.split('/').last,
      size: f.size,
      hash: f.hash,
      url: f.url,
      why: why,
    );
  }

  Future<List<({String path, int size, String hash, String url})>> _files(http.Client client, String repo) async => [
        for (final f in await _list(client, '$_hub/api/models/$repo/tree/main?recursive=true'))
          if (f['type'] == 'file' && f['size'] is int)
            (
              path: '${f['path']}',
              size: f['size']! as int,
              hash: switch (f['lfs']) { final Map<Object?, Object?> l => '${l['oid']}', _ => '' },
              url: '$_hub/$repo/resolve/main/${'${f['path']}'.split('/').map(Uri.encodeComponent).join('/')}',
            )
      ];

  Future<Object?> _json(http.Client client, String url) async {
    if (!_online()) return null; // turned off while it was looking
    try {
      final r = await client.get(Uri.parse(url)).timeout(_wait);
      if (!_online()) return null; // turned off meanwhile: what came back is not used
      return r.statusCode == 200 ? jsonDecode(utf8.decode(r.bodyBytes)) : null;
    } on Object {
      return null;
    }
  }

  Future<List<Map<Object?, Object?>>> _list(http.Client client, String url) async => switch (await _json(client, url)) {
        final List<Object?> l => l.whereType<Map<Object?, Object?>>().toList(),
        _ => const [],
      };

  Future<Map<Object?, Object?>> _map(http.Client client, String url) async => switch (await _json(client, url)) {
        final Map<Object?, Object?> m => m,
        _ => const {},
      };
}
