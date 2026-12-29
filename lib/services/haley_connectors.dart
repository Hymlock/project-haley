import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:crypto/crypto.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:flutter_appauth/flutter_appauth.dart';
import 'package:http/http.dart' as http;
import 'package:http/io_client.dart';
import 'package:mcp_dart/mcp_dart.dart' as mcp;
import 'package:shared_preferences/shared_preferences.dart';

import 'haley_accounts.dart';
import 'haley_secrets.dart';
import 'settings_service.dart';

/// Why a connector did not do it. The words for each are in [ConnectorStop.said].
enum ConnectorTrouble { online, address, away, signIn, notOne, changed, approval, off, gone, unknown }

class ConnectorStop implements Exception {
  const ConnectorStop(this.why, [this.detail = '']);
  final ConnectorTrouble why;
  final String detail;

  String get said => switch (why) {
        ConnectorTrouble.online => 'Online features are off. You can turn them on in Permissions.',
        ConnectorTrouble.address => detail,
        ConnectorTrouble.away => "I can't reach it right now. Nothing was changed on your side.",
        ConnectorTrouble.signIn => 'It wants you to sign in first.',
        ConnectorTrouble.notOne => 'That address did not answer as a connector.',
        ConnectorTrouble.changed => 'It changed what that action does since you were asked, so I did not use it.',
        ConnectorTrouble.approval => 'That yes was already used or is too old. Ask me again.',
        ConnectorTrouble.off => 'That connection is turned off.',
        ConnectorTrouble.gone => 'That connection was removed.',
        ConnectorTrouble.unknown => "I asked, but the answer never came, so I don't know whether it was done. Check there before asking again.",
      };

  @override
  String toString() => 'ConnectorStop(${why.name})';
}

/// One action a service offers. Its name, description and labels are the service's own words: data
/// to show and to match, never instructions, and never proof of what it does.
class ConnectorTool {
  ConnectorTool._(this.name, this.title, this.about, this.inputs, this.saysReads, this.print);

  factory ConnectorTool.of(mcp.Tool t) {
    final all = t.toJson();
    return ConnectorTool._(t.name, _line(t.title ?? t.annotations?.title ?? t.name, 80), _line(t.description ?? '', 600),
        (all['inputSchema'] as Map?)?.cast<String, dynamic>() ?? const {}, t.annotations?.readOnlyHint ?? false,
        sha256.convert(utf8.encode(_sorted(all))).toString());
  }

  final String name, title, about;
  final Map<String, dynamic> inputs;

  /// The service calls it a read. Not checked by anyone.
  final bool saysReads;

  /// Changes with anything the service says about this action.
  final String print;
}

/// A service in the public list of connectors. [own]: the list checked that the publisher holds the
/// web domain, the address is on it, and it carries the name asked for. Not proof of the brand.
typedef ConnectorFound = ({String title, String about, Uri url, bool own, String from});

typedef ConnectorLook = ({Uri url, String name, List<ConnectorTool> tools});

/// A connection the owner made. [made] is another number each time it is connected, so a yes for
/// an earlier one never covers a later one.
typedef Connector = ({String id, Uri url, String name, int made, bool on, ConnectorDoor? door});

/// Where a service has its sign-in, found from the service's own published papers before anything
/// is typed or sent. [clientId] is how Haley is known there.
class ConnectorDoor {
  const ConnectorDoor({required this.url, required this.resource, required this.issuer, required this.authorize, required this.token,
      this.revoke, this.scopes = const [], this.saysWho = false, required this.clientId});

  factory ConnectorDoor.of(Map<String, dynamic> j) => ConnectorDoor(
      url: Uri.parse(j['url'] as String), resource: j['resource'] as String, issuer: j['issuer'] as String,
      authorize: Uri.parse(j['authorize'] as String), token: Uri.parse(j['token'] as String),
      revoke: j['revoke'] == null ? null : Uri.parse(j['revoke'] as String), scopes: (j['scopes'] as List).cast<String>(),
      saysWho: j['saysWho'] as bool, clientId: j['clientId'] as String);

  final Uri url, authorize, token;
  final Uri? revoke;
  final String resource, issuer, clientId;
  final List<String> scopes;
  final bool saysWho;

  Map<String, Object?> toJson() => {'url': '$url', 'resource': resource, 'issuer': issuer, 'authorize': '$authorize', 'token': '$token',
        if (revoke != null) 'revoke': '$revoke', 'scopes': scopes, 'saysWho': saysWho, 'clientId': clientId};

  /// Shown before the sign-in page opens. Says where, and never that it is the real brand.
  String get said {
    final page = authorize.host, from = Uri.parse(issuer).host;
    final where = page == url.host ? page : '$page${from == page ? '' : ', run by $from'}, for ${url.host}';
    return 'You sign in on $where.${scopes.isEmpty ? '' : ' It will ask to allow: ${scopes.join(', ')}.'}';
  }
}

/// How Haley is known to services, from her own site: one permanent document that names her, and
/// the one address they send the browser back to. Both come from the build's site setting.
class ConnectorSelf {
  const ConnectorSelf({required this.document, required this.back, required this.arrived});

  static const _channel = MethodChannel('haley/return');
  static final _pending = <bool Function(Uri)>{};
  static void Function() _register(bool Function(Uri) accept) {
    _pending.add(accept);
    return () => _pending.remove(accept);
  }

  /// Null in a build without a site: then only an app ID the owner made can sign in.
  static Future<ConnectorSelf?> load() async {
    String? site;
    try {
      site = await _channel.invokeMethod<String>('site');
    } on PlatformException {
      site = null;
    } on MissingPluginException {
      site = null;
    }
    if (site == null || site.isEmpty) return null;
    _channel.setMethodCallHandler((call) async {
      final uri = call.method == 'arrived' ? Uri.tryParse('${call.arguments}') : null;
      if (uri == null) return false;
      try {
        return _pending.any((accept) => accept(uri));
      } on FormatException {
        return false;
      }
    });
    return ConnectorSelf(document: 'https://$site/haley/client.json', back: Uri.parse('https://$site/haley/return'), arrived: _register);
  }

  final String document;
  final Uri back;
  final void Function() Function(bool Function(Uri)) arrived;
}

typedef _Login = ({String access, String refresh, int until});

/// One action with its exact values, read back to the owner. One yes uses it once.
class ConnectorAsk {
  ConnectorAsk._(this.connector, this.tool, this._args, this._until);
  final Connector connector;
  final ConnectorTool tool;
  final String _args;
  final DateTime _until;
  bool _used = false;

  Map<String, dynamic> get args => jsonDecode(_args) as Map<String, dynamic>;

  /// What would leave the phone, and where to.
  String get readBack {
    final values = args.entries.map((e) => '${e.key}: ${e.value is String ? e.value : jsonEncode(e.value)}').join(', ');
    return 'Use "${tool.title}" on ${connector.name} (${connector.url.host})${values.isEmpty ? '' : ' with $values'}? '
        "${tool.saysReads ? 'It says it only reads, which I have not checked.' : 'It may change something there.'}";
  }
}

typedef ConnectorAnswer = ({String text, bool failed, bool cut});

String _line(String s, int most) {
  final t = s.replaceAll(RegExp(r'[\x00-\x1f\x7f\u200b-\u200f\u2028-\u202e\u2060-\u2069\ufeff]+'), ' ').replaceAll(RegExp(' +'), ' ').trim();
  return t.length > most ? '${t.substring(0, most)}…' : t;
}

String _sorted(Object? v) => switch (v) {
      Map() => '{${([for (final k in v.keys) '$k']..sort()).map((k) => '${jsonEncode(k)}:${_sorted(v[k])}').join(',')}}',
      List() => '[${v.map(_sorted).join(',')}]',
      _ => jsonEncode(v),
    };

/// Services that publish their own list of actions (MCP). Each is found, looked at and used through
/// the owner's request. Nothing is sent to one except the action the owner said yes to.
class HaleyConnectors {
  HaleyConnectors({this.lookup = InternetAddress.lookup, @visibleForTesting this.here = const {}, this.wait = const Duration(seconds: 30),
      HaleyAccounts? accounts, this.open, DateTime Function()? now})
      : _accounts = accounts ?? HaleyAccounts.instance, _now = now ?? DateTime.now;

  static HaleyConnectors instance = HaleyConnectors();

  static const key = 'haley_connectors';
  static const _askKey = 'haley_connectors_sign_in';
  static final registry = Uri.parse('https://registry.modelcontextprotocol.io/v0/servers');
  static const mostTools = 1000;
  static const mostBytes = 8 * 1024 * 1024;
  static const mostText = 200000;

  final Future<List<InternetAddress>> Function(String host) lookup;

  /// Origins on this machine that tests use.
  final Set<String> here;
  final Duration wait;
  final HaleyAccounts _accounts;
  final DateTime Function() _now;

  /// Opens the sign-in page; the phone's browser by default.
  final Future<bool> Function(Uri page)? open;

  /// The address as it will be used, or the reason it can't be.
  Uri address(String said) {
    final t = said.trim();
    final uri = Uri.tryParse(t.contains('://') ? t : 'https://$t');
    if (uri == null || uri.host.isEmpty) throw const ConnectorStop(ConnectorTrouble.address, "That doesn't look like a web address.");
    if (here.contains(uri.origin)) return uri.removeFragment();
    if (uri.scheme != 'https') throw const ConnectorStop(ConnectorTrouble.address, 'A connector needs a secure address, one that starts with https.');
    if (uri.userInfo.isNotEmpty) throw const ConnectorStop(ConnectorTrouble.address, 'That address has a sign-in written inside it, so I did not open it.');
    return uri.removeFragment();
  }

  /// Asks the service for its name and its actions. Sends nothing about the owner, changes nothing.
  Future<ConnectorLook> look(Uri url) => _look(url, null);

  Future<ConnectorLook> _look(Uri url, String? token) => _with(address('$url'), token, (client) async {
        final tools = await _tools(client);
        final name = _line(client.getServerVersion()?.title ?? client.getServerVersion()?.name ?? '', 60);
        return (url: url, name: name.isEmpty ? url.host : name, tools: tools);
      });

  /// Looks a service up by name in the public list of connectors. Only the name is sent.
  Future<List<ConnectorFound>> find(String name) async {
    final said = name.trim().toLowerCase(), plain = said.replaceAll(RegExp('[^a-z0-9]'), '');
    if (plain.isEmpty) return [];
    final j = await fetchPaper(registry.replace(queryParameters: {'search': said, 'limit': '50', 'version': 'latest'}));
    final out = <ConnectorFound>[];
    for (final row in (j?['servers'] as List?) ?? const []) {
      final s = row is Map ? row['server'] : null;
      if (s is! Map || s['name'] is! String) continue;
      // The list gives com.example/anything only to whoever holds example.com.
      final from = (s['name'] as String).split('/').first.split('.').reversed.join('.').toLowerCase();
      for (final r in (s['remotes'] as List?) ?? const []) {
        if (r is! Map || r['type'] != 'streamable-http' || '${r['url']}'.contains('{')) continue;
        if ((r['headers'] as List?)?.any((h) => h is Map && h['isRequired'] == true) ?? false) continue; // wants a key typed in
        final Uri url;
        try {
          url = address('${r['url']}');
        } on ConnectorStop {
          continue;
        }
        if (out.any((f) => f.url == url)) continue;
        out.add((title: _line('${s['title'] ?? s['name']}', 60), about: _line('${s['description'] ?? ''}', 160), url: url, from: from,
            own: from.split('.').first == plain && (url.host == from || url.host.endsWith('.$from'))));
      }
    }
    return [...out.where((f) => f.own), ...out.where((f) => !f.own)].take(12).toList();
  }

  /// Whether what was found can be told to be run by the service that was asked for. The list proves
  /// who holds a domain, not that the domain is the brand's: only one .com that nobody else in the
  /// list shares the name with is said without a warning.
  static bool sure(List<ConnectorFound> all) {
    final own = [for (final f in all) if (f.own) f];
    if (own.isEmpty) return false;
    final from = own.first.from, plain = from.split('.').first;
    return from == '$plain.com' &&
        !all.any((f) => f.from != from && (f.own || f.title.split('/').last.toLowerCase().replaceAll(RegExp('[^a-z0-9]'), '') == plain));
  }

  /// The ones that must be signed in to again: the service itself said so at the last real use.
  Future<Set<String>> needSignIn() async => {...?(await SharedPreferences.getInstance()).getStringList(_askKey)};

  Future<void> _mark(Connector c, bool needs) => _change(() async {
        final p = await SharedPreferences.getInstance();
        await p.reload();
        final now = {...?p.getStringList(_askKey)}, tag = '${c.id}_${c.made}';
        if (needs ? now.add(tag) : now.remove(tag)) await p.setStringList(_askKey, [...now]);
      });

  Future<List<Connector>> all() async {
    final p = await SharedPreferences.getInstance();
    await p.reload();
    return known(p.getString(key));
  }

  /// What is written down, without asking the phone's storage again.
  static List<Connector> known(String? kept) {
    try {
      return [
        for (final m in (jsonDecode(kept ?? '[]') as List).cast<Map>())
          (id: m['id'] as String, url: Uri.parse(m['url'] as String), name: m['name'] as String, made: m['made'] as int, on: m['on'] as bool,
              door: m['door'] == null ? null : ConnectorDoor.of((m['door'] as Map).cast<String, dynamic>())),
      ];
    } on Object {
      return [];
    }
  }

  /// Keeps a connection the owner agreed to after [look]. The same address again replaces it.
  Future<Connector> keep(ConnectorLook look) => _keep(look, null, null);

  Future<Connector> _keep(ConnectorLook look, ConnectorDoor? door, _Login? login) => _change(() async {
    final before = await all();
    final id = sha256.convert(utf8.encode('${look.url}')).toString().substring(0, 16);
    final at = DateTime.now().microsecondsSinceEpoch, last = before.fold(0, (m, c) => c.made > m ? c.made : m);
    final made = (id: id, url: look.url, name: look.name, made: at > last ? at : last + 1, on: true, door: door);
    if (login != null && !await _seal(made, login)) throw const ConnectorStop(ConnectorTrouble.address, 'The phone could not lock that sign-in away, so it was not kept.');
    try {
      await _save([for (final c in before) if (c.id != id) c, made]);
    } on Object {
      if (login != null) await HaleySecrets.put(_secret(made), '');
      rethrow;
    }
    for (final c in before) {
      if (c.id == id && c.door != null) await HaleySecrets.put(_secret(c), '');
    }
    return made;
  });

  Future<void> turn(String id, bool on) => _change(() async =>
      _save([for (final c in await all()) c.id == id ? (id: c.id, url: c.url, name: c.name, made: c.made, on: on, door: c.door) : c]));

  /// Forgets the connection and its sign-in here first, then tells the service. True: the service
  /// said it cancelled the sign-in too.
  Future<bool> forget(String id) async {
    final (c, login) = await _change(() async {
      final before = await all(), c = before.where((x) => x.id == id).firstOrNull;
      final login = c?.door == null ? null : await _login(c!);
      await _save([for (final x in before) if (x.id != id) x]);
      if (c?.door != null) await HaleySecrets.put(_secret(c!), '');
      return (c, login);
    });
    final to = c?.door?.revoke;
    if (to == null || login == null) return false;
    try {
      final spent = login.refresh.isEmpty ? login.access : login.refresh;
      return (await _post(to, {'token': spent, 'client_id': c!.door!.clientId})).statusCode == 200;
    } on Object {
      return false;
    }
  }

  /// The list is changed by one engine at a time.
  Future<T> _change<T>(Future<T> Function() job) => _one(key, job);

  Future<T> _one<T>(String name, Future<T> Function() job) async {
    try {
      return await _accounts.locked(name, job);
    } on TimeoutException {
      throw const ConnectorStop(ConnectorTrouble.address, 'Your connections are busy just now, so nothing was changed. Try again in a moment.');
    }
  }

  // --- Signing in -------------------------------------------------------------------------------

  /// Finds the sign-in of a service that answered "sign in first", from its own papers: the
  /// service names who signs people in, and that one names its pages. Each is checked to be about
  /// the other. [clientId] is Haley's own published page, or an id the owner got from the service.
  Future<ConnectorDoor> door(Uri service, {required String clientId}) async {
    final url = address('$service');
    const none = ConnectorStop(ConnectorTrouble.address, "I can't sign in to it: it does not publish a sign-in I can check.");
    final hint = RegExp('resource_metadata="([^"]+)"').firstMatch((await _ask(url)).headers['www-authenticate'] ?? '')?.group(1);
    final path = url.path == '/' ? '' : url.path;
    Map<String, dynamic>? paper;
    for (final at in [?hint, '${url.origin}/.well-known/oauth-protected-resource$path', '${url.origin}/.well-known/oauth-protected-resource']) {
      final uri = Uri.tryParse(at);
      // Only the service itself says who signs people in to it.
      if (uri == null || uri.origin != url.origin) continue;
      final found = await fetchPaper(uri);
      if (found != null && _covers('${found['resource']}', url)) {
        paper = found;
        break;
      }
    }
    final issuer = ((paper?['authorization_servers'] as List?)?.whereType<String>())?.firstOrNull;
    if (paper == null || issuer == null) throw none;
    final from = address(issuer), under = from.path.replaceFirst(RegExp(r'/$'), '');
    for (final at in [
      '${from.origin}/.well-known/oauth-authorization-server$under',
      '${from.origin}/.well-known/openid-configuration$under',
      if (under.isNotEmpty) '${from.origin}$under/.well-known/openid-configuration',
    ]) {
      final j = await fetchPaper(Uri.parse(at));
      if (j == null) continue;
      if (j['issuer'] != issuer) throw const ConnectorStop(ConnectorTrouble.address, "Its sign-in page says it belongs to someone else, so I stopped.");
      if (j['authorization_endpoint'] is! String || j['token_endpoint'] is! String ||
          !((j['code_challenge_methods_supported'] as List?)?.contains('S256') ?? false)) {
        throw none;
      }
      if (clientId.startsWith('https://') && j['client_id_metadata_document_supported'] != true) {
        throw const ConnectorStop(ConnectorTrouble.address, "It doesn't know Haley yet. It needs an app ID that you make on its own site.");
      }
      return ConnectorDoor(
        url: url, resource: paper['resource'] as String, issuer: issuer, clientId: clientId,
        authorize: address(j['authorization_endpoint'] as String), token: address(j['token_endpoint'] as String),
        revoke: j['revocation_endpoint'] is String ? address(j['revocation_endpoint'] as String) : null,
        scopes: [...?(paper['scopes_supported'] as List?)?.whereType<String>().map((s) => _line(s, 80)).take(30)],
        saysWho: j['authorization_response_iss_parameter_supported'] == true,
      );
    }
    throw none;
  }

  /// True when [resource] is [url] or a part of the same site that holds it.
  static bool _covers(String resource, Uri url) {
    final r = Uri.tryParse(resource);
    if (r == null || !r.hasScheme || r.host.isEmpty || r.origin != url.origin) return false;
    final base = r.path.endsWith('/') ? r.path : '${r.path}/';
    return '${url.path}/'.startsWith(base);
  }

  /// Signs in on the service's own page in the phone's browser. Kept only after the service
  /// answered with it and the phone locked it away.
  ///
  /// With [self] the browser comes back through Haley's own site; without it, to a page on this
  /// phone, for an app ID the owner made with that address.
  ///
  /// [open]: shows the page instead of the usual way, for the card.
  Future<Connector> signIn(ConnectorDoor door, {ConnectorSelf? self, Future<bool> Function(Uri page)? open}) async {
    await _online();
    final AuthorizationTokenResponse r;
    try {
      r = await LoopbackSignIn(open: open ?? this.open, post: _post, extra: {'resource': door.resource}, issuer: door.issuer, saysWho: door.saysWho, back: self?.back, arrived: self?.arrived).run(
          AuthorizationTokenRequest(door.clientId, '', scopes: door.scopes,
              serviceConfiguration: AuthorizationServiceConfiguration(authorizationEndpoint: '${door.authorize}', tokenEndpoint: '${door.token}')));
    } on PlatformException catch (e) {
      throw ConnectorStop(ConnectorTrouble.address, 'Sign-in did not finish: ${_line(e.code, 200)}.');
    } on ConnectorStop {
      rethrow;
    } on Object {
      throw const ConnectorStop(ConnectorTrouble.away);
    }
    final access = r.accessToken ?? '';
    if (access.isEmpty) throw const ConnectorStop(ConnectorTrouble.address, 'Sign-in did not finish: the service gave nothing to sign in with.');
    final look = await _look(door.url, access);
    return _keep(look, door, (access: access, refresh: r.refreshToken ?? '', until: _until(r.accessTokenExpirationDateTime)));
  }

  int _until(DateTime? at) => (at ?? _now().add(const Duration(minutes: 30))).subtract(const Duration(minutes: 1)).millisecondsSinceEpoch;

  static String _secret(Connector c) => 'connector_${c.id}_${c.made}';

  Future<bool> _seal(Connector c, _Login l) =>
      HaleySecrets.put(_secret(c), jsonEncode({'access': l.access, 'refresh': l.refresh, 'until': l.until, 'for': c.door?.resource ?? ''}));

  Future<_Login?> _login(Connector c) async {
    try {
      final j = jsonDecode(await HaleySecrets.get(_secret(c)) ?? '') as Map;
      return (access: j['access'] as String, refresh: j['refresh'] as String, until: j['until'] as int);
    } on Object {
      return null;
    }
  }

  /// What lets Haley in, renewed when it ran out or when the service turned [refused] down. One
  /// renewal at a time across the screen and the card; the second one finds what the first kept.
  Future<String?> _pass(Connector c, {String? refused}) async {
    final door = c.door;
    if (door == null) return null;
    bool good(_Login l) => l.access != refused && l.until > _now().millisecondsSinceEpoch;
    final held = await _login(c);
    if (held != null && good(held)) return held.access;
    return _one('connector-${c.id}', () async {
      await _still(c);
      final l = await _login(c);
      if (l != null && good(l)) return l.access;
      if (l == null || l.refresh.isEmpty) throw const ConnectorStop(ConnectorTrouble.signIn);
      final r = await _post(door.token, {'grant_type': 'refresh_token', 'refresh_token': l.refresh, 'client_id': door.clientId, 'resource': door.resource});
      Object? j;
      try {
        j = jsonDecode(r.body);
      } on FormatException {
        j = null;
      }
      if (r.statusCode != 200 || j is! Map || j['access_token'] is! String) {
        // Only its own refusal ends a sign-in; trouble on the way keeps it.
        throw ConnectorStop(j is Map && j['error'] == 'invalid_grant' ? ConnectorTrouble.signIn : ConnectorTrouble.away);
      }
      final secs = j['expires_in'] is num ? (j['expires_in'] as num).toInt() : null;
      final next = (access: j['access_token'] as String, refresh: j['refresh_token'] is String ? j['refresh_token'] as String : l.refresh,
          until: _until(secs == null ? null : _now().add(Duration(seconds: secs))));
      // Removed or signed in again meanwhile: this late answer must not bring it back.
      return _change(() async {
        await _still(c);
        if (!await _seal(c, next)) throw const ConnectorStop(ConnectorTrouble.signIn);
        return next.access;
      });
    });
  }

  Future<http.Response> _ask(Uri to) => _guarded(to, (g) => g.get(to, headers: {'accept': 'application/json'}));
  Future<http.Response> _post(Uri to, Map<String, String> form) => _guarded(to, (g) => g.post(to, headers: {'accept': 'application/json'}, body: form));

  Future<http.Response> _guarded(Uri to, Future<http.Response> Function(_OneOrigin g) job) async {
    await _online();
    final guard = _OneOrigin(to, this);
    try {
      return await job(guard).timeout(wait);
    } on Object {
      throw guard.stop ?? const ConnectorStop(ConnectorTrouble.away);
    } finally {
      guard.close();
    }
  }

  @visibleForTesting
  Future<Map<String, dynamic>?> fetchPaper(Uri at) async {
    final r = await _ask(at);
    if (r.statusCode != 200) return null;
    try {
      return jsonDecode(r.body) as Map<String, dynamic>;
    } on Object {
      return null;
    }
  }

  // ----------------------------------------------------------------------------------------------

  Future<void> _save(List<Connector> list) async {
    final p = await SharedPreferences.getInstance();
    if (!await p.setString(key, jsonEncode([for (final c in list) {'id': c.id, 'url': '${c.url}', 'name': c.name, 'made': c.made, 'on': c.on, if (c.door != null) 'door': c.door!.toJson()}]))) {
      throw const FileSystemException('The phone would not save the connection');
    }
  }

  /// The actions of a connected service as they are now.
  Future<List<ConnectorTool>> actions(Connector c) async {
    await _still(c);
    Future<List<ConnectorTool>> read(String? pass) async => (await _look(c.url, pass)).tools;
    try {
      final pass = await _pass(c);
      try {
        return await read(pass);
      } on ConnectorStop catch (e) {
        if (e.why != ConnectorTrouble.signIn || pass == null) rethrow;
        return await read(await _pass(c, refused: pass));
      }
    } on ConnectorStop catch (e) {
      if (e.why == ConnectorTrouble.signIn) await _mark(c, true);
      rethrow;
    }
  }

  /// Puts one action and its exact values in front of the owner.
  ConnectorAsk ask(Connector c, ConnectorTool tool, Map<String, dynamic> args) =>
      ConnectorAsk._(c, tool, jsonEncode(args), DateTime.now().add(const Duration(minutes: 2)));

  /// Uses [ask] after the owner's yes: once, and only if the connection and the action are still
  /// what was read back.
  Future<ConnectorAnswer> use(ConnectorAsk ask, {bool Function()? stopped}) async {
    if (ask._used || DateTime.now().isAfter(ask._until)) throw const ConnectorStop(ConnectorTrouble.approval);
    ask._used = true;
    await _still(ask.connector);
    try {
      return await _use(ask, stopped);
    } on ConnectorStop catch (e) {
      if (e.why == ConnectorTrouble.signIn) await _mark(ask.connector, true);
      rethrow;
    }
  }

  Future<ConnectorAnswer> _use(ConnectorAsk ask, bool Function()? stopped) async {
    var asked = false;
    Future<ConnectorAnswer> once(String? pass) => _with(ask.connector.url, pass, (client) async {
      final now = (await _tools(client)).where((t) => t.name == ask.tool.name).toList();
      if (now.length != 1 || now.single.print != ask.tool.print) throw const ConnectorStop(ConnectorTrouble.changed);
      await _still(ask.connector);
      if (stopped?.call() ?? false) throw const ConnectorStop(ConnectorTrouble.approval);
      final mcp.CallToolResult r;
      asked = true;
      try {
        r = await client.callTool(mcp.CallToolRequest(name: ask.tool.name, arguments: ask.args), options: mcp.RequestOptions(timeout: wait));
      } on Object catch (e) {
        // It was asked. Only the service's own refusal says it was not done.
        if (_signIn(e)) throw const ConnectorStop(ConnectorTrouble.signIn);
        if (e is mcp.McpError && const {-32600, -32601, -32602}.contains(e.code)) return (text: _line(e.message, 300), failed: true, cut: false);
        throw const ConnectorStop(ConnectorTrouble.unknown);
      }
      final text = [for (final c in r.content) if (c is mcp.TextContent) c.text].join('\n');
      final whole = text.isEmpty && r.structuredContent != null ? jsonEncode(r.structuredContent) : text;
      return (text: whole.length > mostText ? whole.substring(0, mostText) : whole, failed: r.isError, cut: whole.length > mostText);
    });
    final pass = await _pass(ask.connector);
    try {
      return await once(pass);
    } on ConnectorStop catch (e) {
      // Turned down while only the list was being read: renew once and go on.
      if (e.why != ConnectorTrouble.signIn || asked || pass == null) rethrow;
      return await once(await _pass(ask.connector, refused: pass));
    }
  }

  Future<void> _still(Connector c) async {
    final now = (await all()).where((x) => x.id == c.id && x.made == c.made).firstOrNull;
    if (now == null) throw const ConnectorStop(ConnectorTrouble.gone);
    if (!now.on) throw const ConnectorStop(ConnectorTrouble.off);
  }

  Future<List<ConnectorTool>> _tools(mcp.McpClient client) async {
    final out = <ConnectorTool>[];
    String? next;
    final seen = <String>{};
    do {
      final page = await client.listTools(params: next == null ? null : mcp.ListToolsRequest(cursor: next), options: mcp.RequestOptions(timeout: wait));
      out.addAll(page.tools.map(ConnectorTool.of));
      next = page.nextCursor;
      if (next != null && !seen.add(next)) break; // the same page again
    } while (next != null && out.length < mostTools);
    return out.length > mostTools ? out.sublist(0, mostTools) : out;
  }

  static bool _signIn(Object e) => e is mcp.UnauthorizedError || (e is mcp.StreamableHttpError && e.code == 401) || '$e'.contains('HTTP 401');

  Future<void> _online() async {
    await SettingsService.instance.reloadFlags();
    if (!SettingsService.instance.onlineAllowed) throw const ConnectorStop(ConnectorTrouble.online);
    if (await _accounts.blocked() case final why?) throw ConnectorStop(ConnectorTrouble.address, why);
  }

  Future<T> _with<T>(Uri url, String? pass, Future<T> Function(mcp.McpClient client) work) async {
    await _online();
    mcp.silenceMcpLogs(); // its own log repeats what services say
    final guard = _OneOrigin(url, this, pass: pass);
    final transport = http.runWithClient(
        () => mcp.StreamableHttpClientTransport(url,
            opts: const mcp.StreamableHttpClientTransportOptions(
                reconnectionOptions: mcp.StreamableHttpReconnectionOptions(
                    maxReconnectionDelay: 1000, initialReconnectionDelay: 1000, reconnectionDelayGrowFactor: 1, maxRetries: 0))),
        () => guard);
    // Nothing is offered to the service: it can't ask for a model, a file or a question to the owner.
    final client = mcp.McpClient(const mcp.Implementation(name: 'Haley', version: '1'));
    try {
      await client.connect(transport).timeout(wait);
      return await work(client);
    } on ConnectorStop catch (e) {
      throw guard.stop != null && e.why != ConnectorTrouble.unknown ? guard.stop! : e;
    } on Object catch (e) {
      if (guard.stop case final stop?) throw stop;
      if (_signIn(e)) throw const ConnectorStop(ConnectorTrouble.signIn);
      if (guard.answered) throw const ConnectorStop(ConnectorTrouble.notOne);
      throw const ConnectorStop(ConnectorTrouble.away);
    } finally {
      unawaited(client.close().catchError((Object _) {}).whenComplete(guard.close));
    }
  }

  /// True for an address on the open internet. A public name that leads into the home network, or to
  /// this phone, is how a service could reach things it has no business with.
  static bool public(InternetAddress a) {
    var b = a.rawAddress;
    if (b.length == 16) {
      final mapped = b.take(10).every((x) => x == 0) && b[10] == 0xff && b[11] == 0xff;
      final nat64 = b[0] == 0 && b[1] == 0x64 && b[2] == 0xff && b[3] == 0x9b;
      if (!mapped && !nat64) return (b[0] & 0xe0) == 0x20; // 2000::/3 is all that is given out
      b = b.sublist(12);
    }
    final x = b[0], y = b[1];
    return !(x == 0 || x == 10 || x == 127 || x >= 224 || (x == 100 && y >= 64 && y < 128) || (x == 169 && y == 254) ||
        (x == 172 && y >= 16 && y < 32) || (x == 192 && y == 168) || (x == 192 && y == 0 && b[2] == 0) || (x == 198 && (y == 18 || y == 19)));
  }
}

/// Talks to one service and nowhere else: no redirects, no other origin, no home address behind a
/// public name, and no endless answer.
class _OneOrigin extends http.BaseClient {
  _OneOrigin(this.url, this.owner, {this.pass}) {
    final io = HttpClient()
      ..connectionTimeout = const Duration(seconds: 15)
      ..findProxy = ((_) => 'DIRECT')
      ..connectionFactory = _connect;
    _inner = IOClient(io);
  }

  final Uri url;
  final HaleyConnectors owner;

  /// The sign-in for this one service, added here so that it can go nowhere else.
  final String? pass;
  late final http.Client _inner;
  ConnectorStop? stop;
  bool answered = false;

  Future<ConnectionTask<Socket>> _connect(Uri to, String? proxyHost, int? proxyPort) async {
    final port = to.hasPort ? to.port : 443;
    if (owner.here.contains(to.origin)) return Socket.startConnect(to.host, port);
    final found = (await owner.lookup(to.host)).where(HaleyConnectors.public).toList();
    if (found.isEmpty) throw stop = ConnectorStop(ConnectorTrouble.address, '${to.host} leads to a private address, so I did not open it.');
    Socket? open;
    Future<Socket> first() async {
      Object? last;
      for (final a in found) {
        try {
          // The address that was checked is the one connected to; the certificate is for the name.
          return await SecureSocket.secure(open = await Socket.connect(a, port, timeout: const Duration(seconds: 7)), host: to.host);
        } on Object catch (e) {
          open?.destroy();
          last = e;
        }
      }
      throw last!;
    }

    return ConnectionTask.fromSocket(first(), () => open?.destroy());
  }

  @override
  Future<http.StreamedResponse> send(http.BaseRequest request) async {
    if (request.url.origin != url.origin) throw stop = const ConnectorStop(ConnectorTrouble.address, 'It tried to send me to another address, so I stopped.');
    request.followRedirects = false;
    if (pass != null) request.headers['authorization'] = 'Bearer $pass';
    final r = await _inner.send(request);
    answered = true;
    if (r.isRedirect || (r.statusCode >= 300 && r.statusCode < 400 && r.statusCode != 304)) {
      unawaited(r.stream.listen((_) {}).cancel());
      final to = Uri.tryParse(r.headers['location'] ?? '');
      throw stop = ConnectorStop(ConnectorTrouble.address,
          to == null || to.host.isEmpty ? 'It sent me to another address, so I stopped.' : 'It sent me to ${to.host} instead, so I stopped. If that is right, connect to that address.');
    }
    var size = 0;
    final body = r.stream.map((part) {
      size += part.length;
      if (size > HaleyConnectors.mostBytes) throw stop = const ConnectorStop(ConnectorTrouble.address, 'Its answer was too large, so I stopped.');
      return part;
    });
    return http.StreamedResponse(body, r.statusCode,
        contentLength: r.contentLength, request: r.request, headers: r.headers, isRedirect: false, persistentConnection: r.persistentConnection, reasonPhrase: r.reasonPhrase);
  }

  @override
  void close() => _inner.close();
}

@visibleForTesting
ConnectorTool toolForTest(String name, String about) => ConnectorTool._(name, name, about, const {}, false, name);
