// QR codes and barcodes by voice, from the card and from her screen, with no model:
// "scan the QR code" (Haley's own camera, or the picture that is up), "read the QR code in this
// picture", "what does the QR code on my screen say", "make a QR code for haley.example".
// What a code holds is data: it is said, and a link in it opens only when the owner says "open it".
import 'dart:typed_data';

import 'package:flutter/services.dart';
import 'package:url_launcher/url_launcher.dart';

import '../widgets/haley_picture_viewer.dart';
import 'haley_intercepts.dart' show HaleyTurnResult;
import 'haley_live_camera.dart';
import 'haley_picture_tools.dart';
import 'haley_pictures.dart';
import 'haley_screenshot.dart';

enum CodePlace { any, camera, picture, screen }

class HaleyCodeReader {
  HaleyCodeReader({
    MethodChannel? channel,
    HaleyLiveCamera Function()? camera,
    Uint8List? Function()? up,
    Future<Uint8List?> Function()? picture,
    Future<Uint8List?> Function()? screen,
    Future<bool> Function(Uri)? open,
    void Function(Uint8List, String)? show,
    this.card = false,
    DateTime Function()? clock,
  })  : _channel = channel ?? const MethodChannel('haley/picture'),
        _camera = camera ?? (card ? haleyCardCamera : () => haleyLiveCamera),
        _up = up ?? _pictureUp,
        _picture = picture ?? HaleyPictureTools.instance.source,
        _screen = screen ?? (card ? HaleyScreenshot.onCard : HaleyScreenshot.instance).capture,
        _open = open ?? ((u) => launchUrl(u, mode: LaunchMode.externalApplication)),
        _show = show ?? ((b, label) => haleyPictureBoard.show(b, label)),
        _clock = clock ?? DateTime.now;

  static final instance = HaleyCodeReader();
  static final onCard = HaleyCodeReader(card: true);

  final bool card;
  final MethodChannel _channel;
  final HaleyLiveCamera Function() _camera;
  final Uint8List? Function() _up;
  final Future<Uint8List?> Function() _picture;
  final Future<Uint8List?> Function() _screen;
  final Future<bool> Function(Uri) _open;
  final void Function(Uint8List, String) _show;
  final DateTime Function() _clock;

  Uri? _link;
  DateTime? _linkAt;

  /// The picture the owner is looking at: full screen first, then the card on top of the table.
  static Uint8List? _pictureUp() {
    final b = HaleyPictureViewer.currentImage ?? haleyPictureBoard.front?.bytes;
    return b == null || b.isEmpty ? null : b;
  }

  static String _clean(String t) => t
      .toLowerCase()
      .replaceAll('’', "'")
      .replaceAll(RegExp(r'[?!.,]+(?=\s|$)'), ' ')
      .replaceAll(RegExp(r'\s+'), ' ')
      .replaceAll(RegExp(r'\b(?:q\.? ?r\.?|cue are|queue are|qr)[ -]?(codes?)\b'), 'qr code')
      .replaceAll(RegExp(r'\bbar[ -]codes?\b'), 'barcode')
      .replaceAll(RegExp(r'\s+'), ' ')
      .trim()
      .replaceFirst(RegExp(r'^(?:(?:hey|ok|okay) )?(?:haley|hailey|hayley) '), '')
      .replaceFirst(RegExp(r'^(?:please |can you |could you |would you |will you |i want you to |help me )+'), '')
      .replaceFirst(RegExp(r'(?: please| for me| to me| now)+$'), '');

  static const _code = r'(?:qr code|barcode|qr)';
  static final _ask = RegExp(
      r'^(?:(?:open|start|use) (?:up )?(?:my |the |your )?camera (?:and|to|then) )?'
      r'(?:(?:scan|read|check|decode|look at) (?:(?:this|that|the|a|an|my) )?' '$_code'
      r"|(?:tell me )?what(?:'s|s| is| does| do)? (?:(?:in|on) )?(?:this|that|the) " '$_code'
      r'(?: (?:says?|is|means?|holds?|contains?|goes? to|links? to|for))?)'
      r'(?: (.+))?$');
  static final _inPicture = RegExp(r'^(?:that is |that.s )?(?:in|from|on|off) (?:this|the|that|my|the last|my last) (?:photo|picture|image|pic|screenshot)$');
  static final _onScreen = RegExp(r'^(?:that is |that.s )?(?:on|from|off) (?:my|the|this) (?:screen|phone|page|phone screen)$');
  static final _withCamera = RegExp(r'^(?:with|using|from|through) (?:my |the |your |haley.s )?(?:live )?camera$');
  static final _onThing = RegExp(r'^(?:that is |that.s )?(?:on|off|from) (?:this|the|that|my) [a-z]+(?: [a-z]+){0,2}$');
  static final _openIt = RegExp(r'^(?:(?:yes|yeah|yep|ok|okay|sure) )?(?:open (?:it|that|this|the (?:link|website|web site|site|page))(?: up)?|go (?:there|to it)|take me there)$');
  static final _make = RegExp(r'^(?:make|create|generate|give) (?:me )?(?:a |an )?(?:new )?' '$_code' r' (?:for|with|that says|saying|of|from|containing|to) (.+)$');

  /// Where to look, or null when the request is not about reading a code.
  static CodePlace? place(String text) {
    final m = _ask.firstMatch(_clean(text));
    if (m == null) return null;
    final where = m[1];
    if (where == null) return CodePlace.any;
    if (_inPicture.hasMatch(where)) return CodePlace.picture;
    if (_onScreen.hasMatch(where)) return CodePlace.screen;
    return _withCamera.hasMatch(where) || _onThing.hasMatch(where) ? CodePlace.camera : null;
  }

  /// What a new code should hold, in the owner's own letters. "For this link" names nothing here.
  static String? made(String text) {
    text = text.replaceAllMapped(RegExp(r'\b dot (com|org|net|edu|gov|io|app|dev|co|uk|me|info|example)\b', caseSensitive: false), (m) => '.${m[1]}')
        .replaceAll(RegExp(r'(?<=\.\w{2,7}) slash ', caseSensitive: false), '/');
    final what = _make.firstMatch(_clean(text))?[1];
    if (what == null || what.length > 1200 || RegExp(r'^(?:this|that|it|my|the|our|me)\b').hasMatch(what)) return null;
    final at = text.toLowerCase().lastIndexOf(what);
    return at < 0 ? what : text.substring(at, at + what.length);
  }

  // A reference is not literal QR data. Do not let the planner guess it.
  static bool _needsMakeText(String text) =>
      _make.hasMatch(_clean(text)) && made(text) == null;

  bool get _waiting => _link != null && _clock().difference(_linkAt!) < const Duration(minutes: 1);

  /// Words about a code, or "open it" right after a link was offered: the picture cards leave
  /// these alone ("read the QR code in this picture" was answered with the picture's title).
  bool claims(String text) =>
      place(text) != null || made(text) != null || _needsMakeText(text) || (_waiting && _openIt.hasMatch(_clean(text)));

  bool wants(String text) {
    if (claims(text)) return true;
    _link = null; // the owner went on to something else: "open it" is about that now
    return false;
  }

  Future<HaleyTurnResult?> answer(String text) async {
    if (_waiting && _openIt.hasMatch(_clean(text))) return _follow();
    _link = null;
    final what = made(text);
    if (what != null) return HaleyTurnResult(await _makeOne(what));
    if (_needsMakeText(text)) {
      return const HaleyTurnResult(
        'What exact text or link should the QR code contain? '
        'Say "make a QR code containing" followed by the text or link.',
      );
    }
    final where = place(text);
    if (where == null) return null;
    switch (where) {
      case CodePlace.screen:
        final shot = await _screen();
        if (shot == null) {
          return const HaleyTurnResult('I could not look at your screen. It needs Haley Screen Control turned on in Permissions, on Android 11 or newer.');
        }
        return _say(await scan(shot), 'I do not see a code on your screen.');
      case CodePlace.picture:
        final pic = _up() ?? await _picture();
        if (pic == null) return const HaleyTurnResult('No picture is up. Say "scan the code" and I will use the camera.');
        return _say(await scan(pic), 'I do not see a code in that picture.');
      case CodePlace.any:
        final pic = _up();
        final found = pic == null ? null : await scan(pic);
        if (found?['status'] == 'OK') return _say(found, '');
      case CodePlace.camera:
        break;
    }
    Map<Object?, Object?>? seen;
    final failed = await _camera().findCode((jpeg) async {
      final r = await scan(jpeg);
      if (r?['status'] == 'OK') seen = r;
      return r?['status'] == 'OK' ? told(r!).say : null;
    });
    return seen == null ? HaleyTurnResult(failed) : _say(seen, '');
  }

  Future<Map<Object?, Object?>?> scan(Uint8List bytes) async {
    try {
      return await _channel.invokeMapMethod<Object?, Object?>('qrScan', {'bytes': bytes});
    } on PlatformException {
      return null;
    } on MissingPluginException {
      return null;
    }
  }

  HaleyTurnResult _say(Map<Object?, Object?>? r, String none) {
    if (r?['status'] == 'NOT_FOUND') return HaleyTurnResult(none);
    if (r?['status'] != 'OK') return const HaleyTurnResult('I could not read that picture.');
    final t = told(r!);
    _link = t.link;
    _linkAt = _clock();
    return HaleyTurnResult(t.say);
  }

  Future<HaleyTurnResult> _follow() async {
    final to = _link!;
    _link = null;
    if (card) return HaleyTurnResult('Opening ${to.host}.', result: {'launch': 'haley-link:$to'});
    var ok = false;
    try {
      ok = await _open(to);
    } on Object {
      // Said below.
    }
    return HaleyTurnResult(ok ? 'Opening ${to.host}.' : 'I could not open a browser for that link.');
  }

  Future<String> _makeOne(String what) async {
    try {
      final r = await _channel.invokeMapMethod<Object?, Object?>('qrMake', {'text': what});
      final bytes = r?['bytes'];
      if (r?['status'] == 'OK' && bytes is Uint8List) {
        _show(bytes, 'QR code: $what');
        return 'Here is the QR code for $what.';
      }
    } on PlatformException {
      // Said below.
    } on MissingPluginException {
      // Said below.
    }
    return 'I could not make that QR code.';
  }

  /// A code's contents in words. The link, when it holds one, is only offered.
  static ({String say, Uri? link}) told(Map<Object?, Object?> r) {
    final raw = '${r['text'] ?? ''}'.replaceAll(RegExp(r'[\x00-\x08\x0b-\x1f\x7f\u200b-\u200f\u202a-\u202e\u2066-\u2069]'), ' ').trim();
    String short(String s, [int n = 300]) => s.length > n ? '${s.substring(0, n)}...' : s;
    if (raw.isEmpty) return (say: 'The code is empty.', link: null);
    final uri = Uri.tryParse(raw);
    if (uri != null && (uri.isScheme('https') || uri.isScheme('http')) && uri.host.isNotEmpty) {
      return (say: 'It goes to ${short(raw, 120)}. Say "open it" and I will.', link: uri);
    }
    final up = raw.toUpperCase();
    if (up.startsWith('WIFI:')) {
      String? part(String k) => RegExp('(?:^|;)$k:((?:\\\\.|[^;\\\\])*)', caseSensitive: false)
          .firstMatch(raw.substring(5))?[1]?.replaceAllMapped(RegExp(r'\\(.)'), (m) => m[1]!);
      final name = part('S') ?? '', pass = part('P') ?? '';
      return (say: 'It is for the Wi-Fi network $name. ${pass.isEmpty ? 'It has no password.' : 'The password is $pass'}', link: null);
    }
    if (up.startsWith('TEL:')) return (say: 'It is a phone number: ${short(raw.substring(4), 40)}.', link: null);
    if (up.startsWith('MAILTO:')) return (say: 'It is an email address: ${short(raw.substring(7).split('?').first, 120)}.', link: null);
    if (up.startsWith('BEGIN:VCARD')) {
      String? line(String k) => RegExp('^$k[^:\\n]*:(.+)\$', caseSensitive: false, multiLine: true).firstMatch(raw)?[1]?.trim();
      final parts = [line('FN') ?? line('N'), line('TEL'), line('EMAIL')].nonNulls;
      return (say: 'It is a contact card: ${short(parts.join(', '))}.', link: null);
    }
    final format = '${r['format'] ?? ''}';
    if (RegExp(r'^(?:EAN|UPC)').hasMatch(format)) return (say: 'It is a product barcode, number $raw.', link: null);
    return (say: 'It says: ${short(raw)}', link: null);
  }
}
