import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter/foundation.dart' show visibleForTesting;
import 'package:flutter/services.dart';
import 'package:http/http.dart' as http;
import 'package:path_provider/path_provider.dart';

import 'haley_experience.dart';
import 'haley_file_drop.dart';
import 'haley_files.dart';
import 'haley_internet_offer.dart';
import 'haley_library.dart';
import 'haley_name_match.dart';
import 'haley_questions.dart';
import 'haley_undo.dart';
import 'haley_intercepts.dart';
import 'haley_web_pages.dart';
import 'haley_work.dart';
import 'screen_automation_service.dart';
import 'settings_service.dart';
import 'voice_service.dart';

/// A file the owner can have: where it is, and what its site says about it.
final class WebFile {
  const WebFile(this.at, this.name, [this.size = -1, this.label = '']);
  final Uri at;
  final String name;
  final int size;

  /// What the page calls it; its file name where the page only says "download".
  final String label;
  String get called => label.isEmpty ? name : label;

  /// Every one of [words] is in what it is called.
  bool says(List<String> words) => words.every('$label $name'.toLowerCase().contains);
}

/// "Download the pdf from this page", "download the link I copied", "download example.com/a.pdf".
/// The file, its size and its site are named and asked about every time; it is filed by kind like
/// everything else and never opened by itself.
final class HaleyWebDownload {
  HaleyWebDownload({http.Client Function()? client, Future<String?> Function()? page, Future<String?> Function()? copied, bool Function()? online, void Function(String)? say, Future<void> Function(Duration)? wait, this.patience = const Duration(seconds: 12)})
      : _client = client ?? http.Client.new,
        _page = page ?? _openPage,
        _copied = copied ?? (() async => (await Clipboard.getData(Clipboard.kTextPlain))?.text),
        _online = online ?? (() => SettingsService.instance.onlineAllowed),
        _wait = wait ?? ((duration) => Future<void>.delayed(duration)),
        _say = say ?? ((s) => unawaited(VoiceService.instance.speak(s)));
  static final instance = HaleyWebDownload();

  final http.Client Function() _client;
  final Future<String?> Function() _page, _copied;
  final bool Function() _online;
  final void Function(String) _say;
  final Future<void> Function(Duration) _wait;

  /// On the wake card: keeps its engine until the download ends, and says it there or as a notice.
  static void Function(Future<String> ends)? tellLater;

  /// Whether what was downloaded may be named aloud now.
  static bool Function() locked = () => HaleyExperience.locked;

  /// How long the request itself waits; a longer download goes on and is announced when it ends.
  final Duration patience;

  static const _kinds = {
    'pdf': 'pdf',
    'document': 'pdf|docx?|odt|rtf|txt|xlsx?|csv|pptx?|epub',
    'spreadsheet': 'xlsx?|csv|ods',
    'picture': 'jpe?g|png|gif|webp|svg',
    'song': 'mp3|m4a|flac|ogg|wav',
    'video': 'mp4|mkv|mov|webm',
    'zip': 'zip|7z|rar|tar|gz',
    'app file': 'apk',
  };
  static final _any = '${_kinds.values.join('|')}|json|xml|md|ics|vcf';
  static const _noun = r'(?<kind>file|pdf|documents?|doc|spreadsheets?|pictures?|photos?|images?|songs?|audio|music|videos?|zip|zip file|pdf file|app file|apk|attachment)s?';
  static final _address = RegExp(r'(?:https?://)?(?:[a-z0-9-]+\.)+[a-z]{2,}(?:/[^\s<>"]*)?', caseSensitive: false);
  static final _typed = RegExp('^download (?:(?:this |the |a )?(?:(?<words>[\\w \'-]{2,40}?) )?(?<kind>file|link|pdf|document|picture|image|video|song|zip) )?(?:from |at )?(?<url>(?:https?://)?(?:[a-z0-9-]+\\.)+[a-z]{2,}(?:/[^\\s<>"]*)?)\$', caseSensitive: false);
  static final _link = RegExp(r'^download (?:the |this |that |my )?(?:copied (?:link|address)|(?:(?:file|pdf|picture|video|song) (?:from|at|behind) (?:the |this )?)?(?:link|address) (?:that )?i (?:just )?copied|(?:link|address) (?:on|from) (?:my |the )?clipboard)$', caseSensitive: false);
  static final _here = RegExp('^download (?:(?:this|that|the|all the|a) )?(?:(?<words>[\\w \'-]{2,40}?) )?$_noun(?: (?:(?:from|on|off) (?:this|the|that) (?:page|web ?page|site|website|article)|here))?\$', caseSensitive: false);
  static final _stop = RegExp(r'^(?:stop|cancel|end) (?:the |my |that |this )?(?:file )?download(?:ing)?(?: (?:the |that |this )?file)?$|^stop downloading$', caseSensitive: false);
  static final _how = RegExp(r"^(?:how is|how's|hows|where is|is) (?:the |my |that )?download(?: going| doing| done| finished| ready)?$", caseSensitive: false);

  static String _plain(String said) => said
      .trim()
      .replaceAll(RegExp(r'[.!?,]+$'), '')
      .replaceFirst(RegExp(r'^(?:(?:hey )?haley,? |please |can you |could you |would you )+', caseSensitive: false), '')
      .replaceFirst(RegExp(r'(?: please| for me)+$', caseSensitive: false), '');

  WebFile? _asked;
  DateTime? _until;
  bool get _fresh => _until != null && DateTime.now().isBefore(_until!);
  bool get _waiting => _fresh && _asked != null;
  void _drop() {
    _asked = null;
    _until = null;
  }

  ({WebFile file, int come})? _now;
  bool _stopped = false;

  /// How the last one ended, for "is my download finished".
  String? _last;

  static bool _files(RegExpMatch m) {
    final words = (m.namedGroup('words') ?? '').toLowerCase();
    // A model, an app, an update or somebody's sent picture is another feature's word.
    return !RegExp(r'\b(?:models?|apps?|updates?|voices?|language|whatsapp|telegram|messenger|email|from|song called|latest)\b').hasMatch(words);
  }

  bool wants(String said) {
    final t = _plain(said);
    if (_waiting && HaleyReply.read(said, verbs: const {'download'}) != null) return true;
    if (_now != null && _stop.hasMatch(t) || (_now != null || _last != null) && _how.hasMatch(t)) return true;
    if (_link.hasMatch(t) || _typed.hasMatch(t)) return true;
    final m = _here.firstMatch(t);
    return m != null && _files(m);
  }

  Future<HaleyTurnResult> answer(String said) async => HaleyTurnResult(await _answer(said), result: const {'privateRead': true});

  Future<String> _answer(String said) async {
    final t = _plain(said), now = _now;
    if (now != null && _stop.hasMatch(t)) {
      _stopped = true;
      return 'I stopped downloading ${now.file.name}. Nothing of it was kept.';
    }
    if (now != null && _how.hasMatch(t)) return '${now.file.name} is still coming: ${_far(now.file, now.come)}. I will tell you when the download ends.';
    if (_how.hasMatch(t) && _last != null) return _last!;
    final asked = _waiting ? _asked : null, reply = asked == null ? null : HaleyReply.read(said, verbs: const {'download'});
    if (reply != null) {
      _drop();
      return reply == HaleyReply.no ? 'Okay, nothing was downloaded.' : _get(asked!);
    }
    _drop();
    if (!_online()) return HaleyInternetOffer.instance.offer(said);
    if (now != null) return 'I am still downloading ${now.file.name}, ${_far(now.file, now.come)}. Say "stop the download" to cancel. I will tell you when the download ends.';

    final typed = _typed.firstMatch(t), here = typed ?? _here.firstMatch(t);
    String? where = typed?.namedGroup('url');
    if (where == null && _link.hasMatch(t)) {
      where = _address.firstMatch((await _copied() ?? '').trim())?[0];
      if (where == null) return 'There is no web address on your clipboard. Hold the link, choose Copy link, then say "download the link I copied".';
    }
    where ??= await _page();
    if (where == null) {
      final c = (await _copied() ?? '').trim();
      if (_address.matchAsPrefix(c)?.end != c.length || c.isEmpty) {
        return 'I do not see a web page in front. Open the page in your browser, or copy its link and say "download the link I copied".';
      }
      where = c;
    }
    final at = _uri(where);
    if (at == null) return 'I can only download from an ordinary secure web address, and that is not one.';
    final WebFile file;
    try {
      file = await _look(at, '');
    } on Object catch (e) {
      return _whyNot(e, at.host);
    }
    if (file.size != _aPage) return _ask(file);
    final kind = _kindOf(here?.namedGroup('kind') ?? 'file');
    List<WebFile> found;
    try {
      found = links(await _read(file.at), file.at, RegExp('\\.(?:${kind == null ? _any : _kinds[kind]!})\$', caseSensitive: false));
    } on Object catch (e) {
      return _whyNot(e, at.host);
    }
    final words = (here?.namedGroup('words') ?? '').toLowerCase().split(' ').where((w) => w.length > 2).toList();
    if (words.isNotEmpty) {
      final named = [for (final f in found) if (f.says(words)) f];
      if (named.isEmpty && found.isNotEmpty) return 'I found no "${words.join(' ')}" among the ${found.length} on the page at ${at.host}. Say "download the ${kind ?? 'file'} from this page" to hear them.';
      found = named;
    }
    final what = kind == null ? 'file' : kind == 'pdf' ? 'PDF' : kind;
    if (found.isEmpty) {
      return 'I found no $what to download on the page at ${at.host}. If there is a button for it, hold your finger on it, choose Copy link, and say "download the link I copied".';
    }
    if (found.length == 1) {
      try {
        return _ask(await _look(found.single.at, found.single.name));
      } on Object catch (e) {
        return _whyNot(e, at.host);
      }
    }
    final some = found.take(6).toList(), names = HaleyNameMatch.unique([for (final f in some) f.called]), more = found.length - some.length;
    // Picked for this page only: the next page has other files.
    return '${at.host} has ${found.length} ${kind == 'pdf' ? 'PDFs' : kind == 'zip' ? 'zip files' : '${what}s'}${more > 0 ? ', and these are the first ${some.length}. For another one, say its name, such as "download the ${_word(found.last)} ${kind == 'pdf' ? 'pdf' : kind ?? 'file'} from ${typed == null ? 'this page' : where}"' : ''}. '
        '${HaleyNameMatch.instance.ask('web_file', what, names, (pick) async {
      final f = some[names.indexOf(pick)];
      try {
        return _ask(await _look(f.at, f.name));
      } on Object catch (e) {
        return _whyNot(e, f.at.host);
      }
    }, keep: false)}';
  }

  /// What went wrong in words, and what the owner can do instead.
  static String _whyNot(Object e, String host) => e is _No
      ? '$host answered, but ${e.why}. Nothing was downloaded.${e.refused ? ' You can still tap its download button in your browser yourself.' : ''}'
      : 'I could not reach $host. Nothing was downloaded. Check whether the page opens in your browser.';

  static String _word(WebFile f) => f.called.toLowerCase().replaceAll(RegExp(r'\.[a-z0-9]{1,5}$'), '').split(RegExp(r'[^a-z0-9 -]')).first.trim().split(' ').take(3).join(' ');

  static String? _kindOf(String said) => switch (said.toLowerCase()) {
        'pdf' || 'pdf file' => 'pdf',
        'document' || 'documents' || 'doc' => 'document',
        'spreadsheet' || 'spreadsheets' => 'spreadsheet',
        'picture' || 'pictures' || 'photo' || 'photos' || 'image' || 'images' => 'picture',
        'song' || 'songs' || 'audio' || 'music' => 'song',
        'video' || 'videos' => 'video',
        'zip' || 'zip file' => 'zip',
        'app file' || 'apk' => 'app file',
        _ => null,
      };

  String _ask(WebFile f) {
    if (f.size == _aPage) return 'That address gives a web page, not a file. The site may want you to sign in first. Nothing was downloaded.';
    _asked = f;
    _until = DateTime.now().add(const Duration(minutes: 2));
    return HaleyQuestions.instance.ask('web-download', 'Download ${f.name}${f.size < 0 ? '' : ', ${HaleyLibrary.size(f.size)}'}, from ${f.at.host}?',
        waiting: () => _waiting, drop: _drop, verbs: const {'download'});
  }

  static Uri? _uri(String said) {
    var u = Uri.tryParse(said.contains('://') ? said : 'https://$said');
    if (u != null && u.scheme == 'http') u = u.replace(scheme: 'https');
    return u != null && HaleyWebPages.public(u) ? u.removeFragment() : null;
  }

  static const _aPage = -2;

  /// The answer of [first] after its redirects, each of which has to be an ordinary public site too.
  Future<(Uri, http.StreamedResponse)> _open(http.Client client, Uri first, String method) async {
    var at = first;
    for (var hop = 0; hop < 6; hop++) {
      if (!_online() || !HaleyWebPages.public(at)) throw const HttpException('not there');
      final r = await client
          .send(http.Request(method, at)
            ..followRedirects = false
            ..headers.addAll({'User-Agent': HaleyWebPages.agent, 'Accept-Encoding': 'identity'}))
          .timeout(const Duration(seconds: 15));
      final to = r.headers['location'];
      if (r.statusCode < 300 || r.statusCode >= 400 || to == null) return (at, r);
      at = at.resolve(to);
    }
    throw const HttpException('too many redirects');
  }

  /// What is at [at] without fetching it: its name and size, or that it is a page.
  Future<WebFile> _look(Uri at, String name) async {
    final client = _client();
    try {
      var (end, r) = await _open(client, at, 'HEAD');
      if (r.statusCode == 405 || r.statusCode == 403 || r.statusCode == 501) (end, r) = await _open(client, at, 'GET');
      if (r.statusCode != 200) throw _No(r.statusCode);
      if (isPage(r, end)) return WebFile(end, '', _aPage);
      return WebFile(end, nameOf(r.headers, end, name), int.tryParse(r.headers['content-length'] ?? '') ?? -1);
    } finally {
      client.close();
    }
  }

  static bool isPage(http.BaseResponse r, Uri at) =>
      RegExp('text/html|application/xhtml').hasMatch(r.headers['content-type'] ?? '') && !(r.headers['content-disposition'] ?? '').toLowerCase().startsWith('attachment');

  /// The site's own name for it, else the address's, with an ending that says what it is.
  @visibleForTesting
  static String nameOf(Map<String, String> headers, Uri at, String link) {
    final d = headers['content-disposition'] ?? '';
    final sent = RegExp(r"filename\*=(?:utf-8|iso-8859-1)''([^;]+)", caseSensitive: false).firstMatch(d)?[1] ??
        RegExp(r'filename="([^"]+)"', caseSensitive: false).firstMatch(d)?[1] ??
        RegExp(r'filename=([^;\s]+)', caseSensitive: false).firstMatch(d)?[1];
    final last = at.pathSegments.lastWhere((s) => s.isNotEmpty, orElse: () => '');
    var name = HaleyFileDrop.safeName(sent ?? (last.isNotEmpty ? last : link));
    if (!RegExp(r'\.[A-Za-z0-9]{1,8}$').hasMatch(name)) {
      final type = (headers['content-type'] ?? '').split(';').first.trim().toLowerCase();
      final ext = const {
        'application/pdf': 'pdf', 'application/zip': 'zip', 'image/jpeg': 'jpg', 'image/png': 'png', 'image/webp': 'webp', 'image/gif': 'gif',
        'audio/mpeg': 'mp3', 'audio/mp4': 'm4a', 'video/mp4': 'mp4', 'text/plain': 'txt', 'text/csv': 'csv', 'application/json': 'json',
        'application/vnd.android.package-archive': 'apk',
      }[type];
      if (ext != null) name = '$name.$ext';
    }
    return name;
  }

  Future<String> _read(Uri at) async {
    final client = _client();
    try {
      final (_, r) = await _open(client, at, 'GET');
      if (r.statusCode != 200) throw _No(r.statusCode);
      final bytes = <int>[];
      await for (final part in r.stream.timeout(const Duration(seconds: 10))) {
        bytes.addAll(part);
        if (bytes.length > 3000000) break;
      }
      return utf8.decode(bytes, allowMalformed: true);
    } finally {
      client.close();
    }
  }

  /// The files a page links to, each once, in the page's own order.
  @visibleForTesting
  static List<WebFile> links(String html, Uri page, RegExp ending) {
    final seen = <String>{}, out = <WebFile>[];
    for (final m in RegExp(r'''<a\b[^<>]*?\bhref\s*=\s*(?:"([^"<>]*)"|'([^'<>]*)')[^<>]*>([\s\S]{0,600}?)</a>''', caseSensitive: false).allMatches(html)) {
      final Uri u;
      try {
        u = page.resolve((m[1] ?? m[2]!).trim().replaceAll('&amp;', '&')).removeFragment();
      } on FormatException {
        continue;
      }
      if (!HaleyWebPages.public(u) || !ending.hasMatch(u.path) || !seen.add('$u')) continue;
      final text = HaleyWebPages.plain(m[3]!).replaceAll(RegExp(r'\s+'), ' ').replaceFirst(RegExp(r'\s*[(\[]?\bpdf\b[^a-z]*$', caseSensitive: false), '').trim();
      final plain = text.length < 3 || RegExp(r'^(?:click )?(?:here|download(?: (?:now|file|here|it))?|open|view|read more|get it|link|file)$', caseSensitive: false).hasMatch(text);
      out.add(WebFile(u, HaleyFileDrop.safeName(u.pathSegments.last), -1, plain ? '' : String.fromCharCodes(text.runes.take(60)).trim()));
    }
    return out;
  }

  static String _far(WebFile f, int come) =>
      f.size > 0 ? '${(come * 100 / f.size).floor().clamp(0, 100)} percent of ${HaleyLibrary.size(f.size)}' : '${HaleyLibrary.size(come)} so far';

  Future<String> _get(WebFile f) async {
    if (!_online()) return 'Online features are off, so nothing was downloaded.';
    if (_now case final now?) return 'I am still downloading ${now.file.name}. I will tell you when the download ends.';
    _stopped = false;
    _now = (file: f, come: 0);
    var late = false, done = false;
    final job = HaleyWork.run('Downloading ${f.name}', (step) => _fetch(f, step)).whenComplete(() {
      _now = null;
      done = true;
    });
    String aloud(String said) => _stopped ? 'The download has ended.' : locked() ? 'Your download has ended. Unlock your phone to see the result.' : said;
    unawaited(job.then((said) {
      _last = said;
      if (late && !_stopped && tellLater == null) _say(aloud(said));
    }));
    return Future.any([
      job,
      _wait(patience).then((_) {
        if (done) return ''; // answered already
        late = true;
        tellLater?.call(job.then(aloud));
        return 'Downloading ${f.name}. It continues while you do other things. I will tell you whether it finished or stopped.';
      }),
    ]);
  }

  Future<String> _fetch(WebFile f, void Function(int, int, [String]) step) async {
    final client = _client();
    File? part;
    var why = 'the connection broke off';
    try {
      final (end, r) = await _open(client, f.at, 'GET');
      if (r.statusCode != 200) {
        why = _No(r.statusCode).why;
        throw _No(r.statusCode);
      }
      if (isPage(r, end)) {
        why = 'the site gave a web page instead of the file, so it may want you to sign in first';
        throw const HttpException('a page');
      }
      final size = int.tryParse(r.headers['content-length'] ?? '') ?? -1;
      final id = '${DateTime.now().microsecondsSinceEpoch}w-${f.name}';
      final dir = Directory('${(await getApplicationSupportDirectory()).path}/haley/incoming');
      await dir.create(recursive: true);
      final free = await HaleyFileDrop.free() ?? 1 << 30;
      part = File('${dir.path}/$id.part');
      final out = await part.open(mode: FileMode.write);
      var come = 0, shown = DateTime.now();
      try {
        await for (final bytes in r.stream.timeout(const Duration(seconds: 45))) {
          come += bytes.length;
          if (HaleyFileDrop.full(come > size ? come : size, free)) {
            why = 'there is not enough room on your phone for it';
            throw const FileSystemException('full');
          }
          if (_stopped) {
            why = 'you stopped it';
            throw const HttpException('stopped');
          }
          if (!_online()) {
            why = 'online features were turned off';
            throw const HttpException('offline');
          }
          _now = (file: WebFile(f.at, f.name, size), come: come);
          final t = DateTime.now();
          if (t.difference(shown).inMilliseconds >= 500) {
            shown = t;
            // In kilobytes: the bar counts in numbers that end at two billion.
            step(come ~/ 1024, size > 0 ? size ~/ 1024 : 0, _far(_now!.file, come));
          }
          await out.writeFrom(bytes);
        }
        await out.flush();
      } finally {
        await out.close();
      }
      if (size >= 0 && come != size) throw const HttpException('cut short');
      await part.rename('${dir.path}/$id');
      part = null;
      final path = await HaleyFileDrop.filed(id);
      if (path != null) {
        HaleyUndo.instance.did(() async {
          try {
            await HaleyFiles.instance.execute('trash', path, confirmed: true);
            return Undone.done("${f.name} is in Haley's trash.");
          } on Object {
            return const Undone.gone();
          }
        });
      }
      return path == null
          ? '${f.name} is downloaded. I file it on your phone as soon as I can.'
          : '${f.name} is downloaded. It is in ${HaleyFiles.parent(path)}.';
    } on Object {
      return '${f.name} was not downloaded: $why. Nothing of it was kept.';
    } finally {
      client.close();
      try {
        if (part != null && await part.exists()) await part.delete();
      } on Object {
        // Swept with the other leftovers.
      }
    }
  }

  /// The address in the bar of the browser in front; null with none, or behind a locked screen.
  static Future<String?> _openPage() async {
    if (HaleyExperience.locked) return null;
    try {
      return HaleyWebPages.barAddress([for (final n in await ScreenAutomationService.instance.readScreen()) (id: n.viewId, text: n.text)]);
    } on Object {
      return null;
    }
  }
}

/// The site answered with something other than the file.
final class _No implements Exception {
  const _No(this.status);
  final int status;
  bool get refused => const {401, 403, 406, 429, 451}.contains(status);
  String get why => switch (status) {
        401 => 'it wants you to sign in first',
        404 || 410 => 'there is nothing at that address any more',
        429 => 'it is too busy for me right now',
        403 || 406 || 451 => 'it only gives files to a person in a browser',
        >= 500 => 'it is having trouble of its own right now',
        _ => 'not with a file',
      };
}
