// The live preview of a coding project: a tiny web server on this phone only
// (127.0.0.1, a random port, no outside access) that serves the project's
// files and tells the page to reload itself whenever a change lands. Pages
// get a small script added that reloads them, reports script errors back (so
// Haley can fix them), and remembers the last element the owner tapped (so
// "make this bigger" knows what "this" is). Nothing outside the project is
// served. Other apps on the phone can reach 127.0.0.1 too, so every request
// needs this run's secret key (handed to the preview once in [openUrl], then
// kept as a cookie only that page sends), and a Host other than 127.0.0.1:port
// is refused so a web page cannot rebind its own name to the preview.
import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:math';

class HaleyCodePreview {
  HaleyCodePreview(this.projectDir, {this.online = _offline});
  final Directory Function() projectDir;

  /// Whether Haley's Online switch is on. While it is off, pages may load only
  /// from this preview (a WebView's own fetches do not pass Haley's online gate,
  /// so a page linking a font or script site would otherwise reach the internet).
  final bool Function() online;
  static bool _offline() => false;

  HttpServer? _server;
  String _key = '';
  static const _keyParam = '__haley_key', _cookie = 'haley_preview';
  final _listeners = <HttpResponse>{};
  int _version = 0;

  /// Errors the page reported since [clearErrors] (newest last, at most 20).
  final errors = <String>[];

  /// The element the owner last tapped in the preview, and when.
  String? picked;
  DateTime? pickedAt;

  /// Open preview pages (each keeps a reload connection).
  int get viewers => _listeners.length;

  void clearErrors() => errors.clear();

  /// The tapped element, if it was tapped in the last [within].
  String? pickedWithin(Duration within) =>
      pickedAt != null && DateTime.now().difference(pickedAt!) <= within ? picked : null;

  Uri? get url => _server == null ? null : Uri.parse('http://127.0.0.1:${_server!.port}/');
  bool get running => _server != null;

  /// The address to open the preview at: [url] plus this run's key, which the
  /// page trades for a cookie on its first load.
  Uri? get openUrl => url?.replace(queryParameters: {_keyParam: _key});

  static const _reload = '<script>(function(){'
      'function send(p,q){try{new Image().src=p+"?"+q+"&t="+Date.now();}catch(e){}}'
      'function say(m){send("/__haley_log","m="+encodeURIComponent(String(m).slice(0,300)));}'
      'window.addEventListener("error",function(e){say((e.message||"Error")+(e.lineno?" (line "+e.lineno+" of "+(e.filename||"").split("/").pop()+")":""));});'
      'window.addEventListener("unhandledrejection",function(e){say("Unhandled promise: "+(e.reason&&e.reason.message||e.reason));});'
      'var ce=console.error;console.error=function(){say(Array.prototype.join.call(arguments," "));ce.apply(console,arguments);};'
      'function path(el){var p=[];while(el&&el.nodeType===1&&p.length<5){var s=el.tagName.toLowerCase();'
      'if(el.id){p.unshift(s+"#"+el.id);break;}if(el.className&&typeof el.className==="string")s+="."+el.className.trim().split(/\\s+/).join(".");'
      'p.unshift(s);el=el.parentElement;}return p.join(" > ");}'
      'document.addEventListener("click",function(e){var el=e.target;'
      'send("/__haley_pick","s="+encodeURIComponent(path(el))+"&h="+encodeURIComponent((el.outerHTML||"").slice(0,300)));},true);'
      'try{var s=new EventSource("/__haley_reload");s.onmessage=function(){location.reload();};}catch(e){}'
      '})();</script>';

  static const _types = {
    'html': 'text/html; charset=utf-8', 'htm': 'text/html; charset=utf-8', 'css': 'text/css; charset=utf-8',
    'js': 'text/javascript; charset=utf-8', 'mjs': 'text/javascript; charset=utf-8', 'json': 'application/json',
    'svg': 'image/svg+xml', 'png': 'image/png', 'jpg': 'image/jpeg', 'jpeg': 'image/jpeg', 'gif': 'image/gif',
    'webp': 'image/webp', 'ico': 'image/x-icon', 'txt': 'text/plain; charset=utf-8', 'woff2': 'font/woff2',
    'mp3': 'audio/mpeg', 'wav': 'audio/wav', 'mp4': 'video/mp4',
  };

  Future<Uri> start() async {
    if (_server != null) return url!;
    final r = Random.secure();
    _key = List.generate(16, (_) => r.nextInt(256).toRadixString(16).padLeft(2, '0')).join();
    final s = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
    _server = s;
    s.listen(_handle);
    return url!;
  }

  Future<void> stop() async {
    for (final r in _listeners) {
      try {
        unawaited(r.close().catchError((_) {}));
      } on StateError {
        // Already closing.
      }
    }
    _listeners.clear();
    await _server?.close(force: true);
    _server = null;
  }

  /// Every open preview page reloads.
  void changed() {
    _version++;
    for (final r in [..._listeners]) {
      try {
        r.write('data: $_version\n\n');
        unawaited(r.flush().catchError((_) => _listeners.remove(r)));
      } on Object {
        _listeners.remove(r);
      }
    }
  }

  Future<void> _handle(HttpRequest req) async {
    final res = req.response;
    // Only this phone; the bind already ensures it, this is a second lock.
    if (!(req.connectionInfo?.remoteAddress.isLoopback ?? false) || req.method != 'GET') {
      res.statusCode = HttpStatus.forbidden;
      await res.close();
      return;
    }
    // Same name and port as this server, or a rebound web page is asking.
    if (req.headers.value(HttpHeaders.hostHeader) != '127.0.0.1:${_server?.port}') {
      res.statusCode = HttpStatus.forbidden;
      await res.close();
      return;
    }
    if (_key.isNotEmpty && req.uri.queryParameters[_keyParam] == _key) {
      final rest = Map.of(req.uri.queryParameters)..remove(_keyParam);
      res.cookies.add(Cookie(_cookie, _key)
        ..path = '/'
        ..httpOnly = true
        ..sameSite = SameSite.strict);
      res.statusCode = HttpStatus.seeOther;
      res.headers.set(HttpHeaders.locationHeader,
          Uri(path: req.uri.path, queryParameters: rest.isEmpty ? null : rest).toString());
      await res.close();
      return;
    }
    if (_key.isEmpty || !req.cookies.any((c) => c.name == _cookie && c.value == _key)) {
      res.statusCode = HttpStatus.forbidden;
      await res.close();
      return;
    }
    final path = Uri.decodeComponent(req.uri.path);
    if (path == '/__haley_log' || path == '/__haley_pick') {
      final q = req.uri.queryParameters;
      if (path == '/__haley_log') {
        final m = (q['m'] ?? '').trim();
        if (m.isNotEmpty && !errors.contains(m)) {
          errors.add(m.length > 300 ? m.substring(0, 300) : m);
          if (errors.length > 20) errors.removeAt(0);
        }
      } else {
        final s = (q['s'] ?? '').trim(), h = (q['h'] ?? '').trim();
        if (s.isNotEmpty) {
          picked = '$s ${h.length > 300 ? h.substring(0, 300) : h}'.trim();
          pickedAt = DateTime.now();
        }
      }
      res.statusCode = HttpStatus.noContent;
      await res.close();
      return;
    }
    if (path == '/__haley_reload') {
      res.headers
        ..contentType = ContentType('text', 'event-stream')
        ..set('Cache-Control', 'no-cache');
      res.bufferOutput = false;
      res.write(': ok\n\n');
      await res.flush();
      _listeners.add(res);
      unawaited(res.done.whenComplete(() => _listeners.remove(res)));
      return;
    }
    var rel = path.startsWith('/') ? path.substring(1) : path;
    if (rel.isEmpty || rel.endsWith('/')) rel = '${rel}index.html';
    final parts = rel.split('/');
    if (parts.any((p) => p == '..' || p.startsWith('.')) || rel.contains('\\') || rel.contains(':')) {
      res.statusCode = HttpStatus.notFound;
      await res.close();
      return;
    }
    final file = File('${projectDir().path}/$rel');
    if (!await file.exists()) {
      res.statusCode = HttpStatus.notFound;
      res.write('Not in this project: $rel');
      await res.close();
      return;
    }
    final ext = rel.split('.').last.toLowerCase();
    res.headers
      ..set('Content-Type', _types[ext] ?? 'application/octet-stream')
      ..set('Cache-Control', 'no-store');
    if (ext == 'html' || ext == 'htm') {
      if (!online()) {
        res.headers.set('Content-Security-Policy', "default-src 'self' 'unsafe-inline' 'unsafe-eval' data: blob:");
      }
      final html = await file.readAsString();
      final i = html.toLowerCase().lastIndexOf('</body>');
      res.add(utf8.encode(i < 0 ? '$html$_reload' : '${html.substring(0, i)}$_reload${html.substring(i)}'));
    } else {
      await res.addStream(file.openRead());
    }
    await res.close();
  }
}
