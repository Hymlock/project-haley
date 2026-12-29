import 'dart:async';
import 'dart:convert';
import 'dart:io' show SocketException;

import 'package:flutter/services.dart';
import 'package:http/http.dart' as http;

import 'haley_experience.dart';
import 'haley_model_catalog.dart';
import 'haley_model_choices.dart';
import 'haley_service_setup.dart';
import 'settings_service.dart';

/// The picture channel, with one thing added: "generate" is done by a connected service that makes
/// pictures only when the owner explicitly selected Online for Pictures in
/// Model selection. Otherwise only this phone may generate.
/// Everything else (the library, the review screens, export) is the same.
/// Only the description leaves the phone, and only with online features on.
final class HaleyPictures {
  /// One for each place that makes pictures, so stopping there never stops another's.
  HaleyPictures({this.onlyHere = false, this.beforeHere});

  /// Never a connected service, whatever is allowed: a picture started again by itself.
  final bool onlyHere;

  /// Told, and waited for, just before this phone itself begins one.
  final Future<void> Function()? beforeHere;
  static const _channel = MethodChannel('com.local.haley/generated_images');

  /// Why the last picture was not made, in words for the owner; empty after one was.
  String why = '';

  /// Injected in tests.
  static http.Client Function() clientForTest = http.Client.new;
  final _running = <_PictureJob>{};
  bool _drawsHere = false;
  bool _queueBound = false;
  _PictureService? _queuedService;

  bool get _queuedOnline => _queueBound && _queuedService != null;

  /// Read-only intake for the queue: no catalog request, image, or prompt.
  /// Even a null receipt is final for this job, not a new chance to go online.
  Future<String?> prepareQueued({
    required bool allowOnline,
    Future<Object?> Function(String, [Object?])? local,
  }) async {
    assert(!_queueBound);
    _queueBound = true;
    final phone = local ?? _channel.invokeMethod<Object?>;
    final here = await _phoneAvailable(phone);
    final flags = SettingsService.instance;
    if (allowOnline && !onlyHere) await flags.reloadFlags();
    final leads = allowOnline && !onlyHere && !HaleyExperience.locked &&
        flags.onlineAllowed && !flags.localFirstPrivacyMode && await _onlineLeads();
    if (leads) _queuedService = await _pinned();
    return here || _queuedService != null ? null : _notReady(leads);
  }

  Future<bool> _phoneAvailable(Future<Object?> Function(String, [Object?]) phone) async {
    try {
      return await phone('available') == true;
    } on PlatformException {
      return false;
    } on MissingPluginException {
      return false;
    }
  }

  String _notReady(bool leads) {
    final settings = SettingsService.instance;
    return onlyHere
        ? 'This phone cannot make that picture locally.'
        : settings.localFirstPrivacyMode || !settings.onlineAllowed
            ? 'This phone cannot make pictures itself, and going online is turned off. See Pictures in Model selection.'
            : leads
                ? 'I could not use your chosen picture service. Check Pictures in Model selection.'
                : 'This phone has no ready picture model. Choose one under Pictures in Model selection. Nothing was sent online.';
  }

  /// Whether the online model stands first for pictures.
  static Future<bool> _onlineLeads() async {
    final choices = HaleyModelChoices.instance;
    final picks = await choices.picksNow();
    return picks?['picture.primary'] == 'online' && await choices.first('picture') == 'online';
  }

  Future<T?> call<T>(String method, [Object? args]) async =>
      await through(_channel.invokeMethod<Object?>, method, args) as T?;

  Future<Object?> plain(String method, [Object? args]) => call<Object?>(method, args);

  Future<Object?> through(Future<Object?> Function(String, [Object?]) phone, String method, [Object? args]) async {
    switch (method) {
      case 'available':
        _drawsHere = await _phoneAvailable(phone);
        return _drawsHere || (!onlyHere && await service() != null);
      case 'cancel':
        // A picture made online, or not begun yet, is only this caller's; the phone's own maker
        // has one at a time.
        final mine = _running.isNotEmpty && !_running.any((j) => j.onPhone);
        for (final job in _running) {
          job.stop();
        }
        return mine ? null : phone('cancel');
      case 'generate':
        why = '';
        // Claimed before anything is looked up: a stop counts from the first moment.
        final job = _PictureJob();
        _running.add(job);
        try {
          final here = await _phoneAvailable(phone);
          final leads = !onlyHere && (_queueBound ? _queuedOnline : await _onlineLeads());
          final at = _queueBound ? _queuedService : leads ? await _pinned() : null;
          var note = leads && at == null ? 'I could not use your online service just now.' : '';
          if (job.stopped) {
            why = 'Stopped.';
            return null;
          }
          if (!here && at == null) {
            why = _notReady(leads);
            return null;
          }
          if (at != null) {
            final made = await _make(phone, at, args, job);
            // One that was made but not kept is never made again by itself: the owner decides.
            if (made != null || !here || job.stopped || job.made) {
              if (made == null && why.isEmpty) why = 'The picture could not be made.';
              return made;
            }
            // The next in line makes it, and the owner is told why.
            note = why;
            why = '';
          }
          await beforeHere?.call();
          if (job.stopped) {
            why = 'Stopped.';
            return null;
          }
          job.onPhone = true;
          final made = await phone('generate', args);
          if (made == null && why.isEmpty) why = 'The picture could not be made.';
          return made is Map && note.isNotEmpty ? <Object?, Object?>{
                  ...made,
                  // The phone's own note (the small model stood in) is kept after this one.
                  'note': ['$note I made this one on the phone instead.', if (made['note'] case final String also when also.isNotEmpty) also].join(' '),
                }
              : made;
        } on PlatformException catch (e) {
          why = e.code == 'UNAVAILABLE'
              ? 'The picture could not be made. Unlock the phone and ask again.'
              : 'The picture could not be made.';
          rethrow;
        } finally {
          _running.remove(job);
          job.stop();
        }
      default:
        return phone(method, args);
    }
  }

  static const _makers = [...SettingsService.pictureMakers, 'custom'];

  /// The connected service that would make a picture now: the main one when it can, else another.
  static Future<String?> service() async {
    final s = SettingsService.instance;
    if (!s.onlineAllowed || s.localFirstPrivacyMode || !await _onlineLeads()) return null;
    await s.keysLoaded.timeout(const Duration(seconds: 3), onTimeout: () {});
    final p = s.provider;
    final base = Uri.tryParse(s.choiceFor(p).baseUrl.trim());
    if (!_makers.contains(p) || s.keyOf(p).isEmpty || base == null ||
        !base.isScheme('https') || base.host.isEmpty || base.userInfo.isNotEmpty ||
        base.hasQuery || base.hasFragment) return null;
    return p;
  }

  /// After 'available': the service that makes the pictures; null when this phone does.
  Future<String?> onlineMaker() async {
    if (onlyHere || _drawsHere && !await _onlineLeads()) return null;
    final p = await service();
    return p == null ? null : SettingsService.providers[p]?.label ?? p;
  }

  static final Map<String, List<String>> _lists = {};
  static Future<List<String>> _models(String p) async {
    final s = SettingsService.instance, at = s.choiceFor(p).baseUrl;
    if (_lists['$p $at'] case final known?) return known;
    final got = await HaleyModelCatalog.list(baseUrl: at, key: s.keyOf(p));
    return got.models.isEmpty ? got.models : _lists['$p $at'] = got.models;
  }

  static final _draws = RegExp(r'image|imagine|imagen|dall-e|flux', caseSensitive: false);
  static final _notDraws = RegExp(r'video|edit|embed|vision|caption|upscale', caseSensitive: false);

  /// The most efficient capable picture model in a service's own list; '' when it has none.
  static String pick(List<String> models) {
    final from = [for (final m in models) if (_draws.hasMatch(m) && !_notDraws.hasMatch(m)) m];
    // The old family only when there is nothing else.
    final newer = [for (final m in from) if (!m.toLowerCase().contains('dall-e')) m];
    return HaleyServiceSetup.mostEfficient(newer.isEmpty ? from : newer);
  }

  /// The service that makes this one picture, as it is now. Nothing later swaps it for another.
  static Future<_PictureService?> _pinned() async {
    final s = SettingsService.instance;
    await s.reloadFlags();
    final online = s.onlineTurn; // before looking anything up, so turning online off meanwhile is seen
    final p = await service();
    if (p == null || !await s.freshKey(p)) return null;
    return (id: p, label: SettingsService.providers[p]?.label ?? p, base: s.choiceFor(p).baseUrl.trim(), turn: s.keyTurn(p), online: online);
  }

  /// Still allowed, and still the same connection the picture was begun with.
  static Future<bool> _still(_PictureService at) async {
    final s = SettingsService.instance;
    await s.reloadFlags();
    if (!await _onlineLeads()) return false;
    return !HaleyExperience.locked && s.onlineAllowed && !s.localFirstPrivacyMode && s.onlineTurn == at.online &&
        s.provider == at.id && s.keyOf(at.id).isNotEmpty && s.keyTurn(at.id) == at.turn &&
        s.choiceFor(at.id).baseUrl.trim() == at.base;
  }

  /// Whether [job] may go on. The stop is looked at last, because it can come while the settings are read.
  Future<bool> _goesOn(_PictureService at, _PictureJob job) async {
    final still = await _still(at);
    if (!job.stopped && still) return true;
    why = job.stopped ? 'Stopped.' : 'Going online or that service was changed meanwhile, so no picture was kept.';
    return false;
  }

  Future<Object?> _make(Future<Object?> Function(String, [Object?]) phone, _PictureService at, Object? args, _PictureJob job) async {
    final s = SettingsService.instance;
    final p = at.id, label = at.label;
    final m = args is Map ? args : {'prompt': args};
    final prompt = '${m['prompt'] ?? ''}'.trim();
    if (prompt.isEmpty) return null;
    if (!await _goesOn(at, job)) return null;
    var model = pick(await _models(p));
    if (model.isEmpty && p == 'xai') model = 'grok-imagine-image-2.0'; // its list may leave pictures out
    if (model.isEmpty) {
      why = '$label offers no picture model for your key.';
      return null;
    }
    final w = m['width'], h = m['height'];
    final ratio = w is int && h is int && h > 0 ? w / h : 1.0;
    final base = at.base.replaceAll(RegExp(r'/+$'), '');
    final chat = p == 'openrouter'; // its pictures come through its chat address
    final body = <String, Object?>{
      'model': model,
      if (chat) ...{
        'modalities': ['image', 'text'],
        'messages': [
          {'role': 'user', 'content': prompt}
        ],
      } else ...{
        'prompt': prompt,
        'n': 1,
        if (!model.contains('gpt-image')) 'response_format': 'b64_json',
        if (p == 'xai' && ratio != 1) 'aspect_ratio': _shape(ratio),
        if (p == 'openai' && ratio != 1 && model.contains('gpt-image')) 'size': ratio > 1 ? '1536x1024' : '1024x1536',
      },
    };
    if (!await _goesOn(at, job)) return null;
    final client = job.open(clientForTest());
    try {
      final request = http.Request('POST', Uri.parse('$base/${chat ? 'chat/completions' : 'images/generations'}'))
        ..followRedirects = false
        ..headers.addAll({'Authorization': 'Bearer ${s.keyOf(p)}', 'Content-Type': 'application/json'})
        ..body = jsonEncode(body);
      final res = await (() async => http.Response.fromStream(await client.send(request)))()
          .timeout(const Duration(seconds: 120));
      if (res.statusCode != 200) {
        why = switch (res.statusCode) {
          401 || 403 => '$label did not allow a picture with your key.',
          402 || 429 => '$label says your account is out of credit or over its limit, so it made no picture.',
          400 || 422 => '$label did not accept that picture request. Try saying it another way.',
          _ => '$label could not make the picture just now (error ${res.statusCode}).',
        };
        return null;
      }
      if (!await _goesOn(at, job)) return null; // the picture may still have to be fetched
      final bytes = await _bytes(client, jsonDecode(utf8.decode(res.bodyBytes)));
      if (!await _goesOn(at, job)) return null;
      if (bytes == null) {
        why = '$label answered without a picture. It may still charge for one.';
        return null;
      }
      job.made = true;
      Object? kept;
      try {
        kept = await phone('keepMade', {'bytes': bytes, 'label': prompt});
      } on PlatformException {
        kept = null;
      }
      if (kept is! Map) {
        why = '$label made the picture, but I could not keep it on this phone. Ask again to have another made, which may cost again, '
            "or choose this phone's model under Pictures in Model selection.";
        return null;
      }
      return <Object?, Object?>{...kept, 'model': model, 'by': label};
    } on PlatformException {
      rethrow;
    } on TimeoutException {
      why = '$label did not answer in time. It may still charge for a picture.';
    } on FormatException {
      why = '$label sent something I could not read. It may still charge for a picture.';
    } on Object catch (e) {
      // No connection: nothing was asked for. One lost on the way may have been.
      final lost = e is! SocketException;
      why = job.stopped ? 'Stopped.' : lost ? 'The connection to $label was lost. It may still charge for a picture.' : 'I could not reach $label to make the picture.';
    } finally {
      client.close();
    }
    return null;
  }

  static String _shape(double ratio) {
    const shapes = {'16:9': 16 / 9, '3:2': 1.5, '4:3': 4 / 3, '1:1': 1.0, '3:4': 0.75, '2:3': 2 / 3, '9:16': 9 / 16};
    return shapes.entries.reduce((a, b) => (a.value - ratio).abs() <= (b.value - ratio).abs() ? a : b).key;
  }

  static Future<Uint8List?> _bytes(http.Client client, Object? body) async {
    if (body is! Map) return null;
    Object? data, url;
    if (body['data'] case [final Map first, ...]) {
      data = first['b64_json'];
      url = first['url'];
    } else if (body['choices'] case [{'message': {'images': [{'image_url': {'url': final String at}}, ...]}}, ...]) {
      url = at;
    }
    if (url is String && url.startsWith('data:')) data = url.substring(url.indexOf(',') + 1);
    if (data is String && data.isNotEmpty) return base64Decode(data);
    final at = url is String ? Uri.tryParse(url) : null;
    if (at == null || !at.isScheme('https')) return null;
    final got = await client.get(at).timeout(const Duration(seconds: 60)); // no key goes to this address
    return got.statusCode == 200 && got.bodyBytes.isNotEmpty ? got.bodyBytes : null;
  }
}

typedef _PictureService = ({String id, String label, String base, int turn, int online});

/// One picture asked for: its own stop, and its own connection when it is made online.
final class _PictureJob {
  bool stopped = false, onPhone = false, made = false;
  http.Client? _client;
  http.Client open(http.Client c) => _client = c;
  void stop() {
    stopped = true;
    _client?.close();
  }
}
