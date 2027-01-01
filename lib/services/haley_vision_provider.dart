import 'dart:convert';
import 'dart:math';
import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:http/http.dart' as http;
import 'package:shared_preferences/shared_preferences.dart';

import 'haley_experience.dart';
import 'haley_model_catalog.dart';
import 'settings_service.dart';

typedef _Endpoint = ({String provider, String base, String key, int epoch, int keyEpoch});

/// An exact, owner-requested model listing. It cannot send photos or change
/// the chat provider, and becomes unusable when its connection changes.
final class HaleyVisionProviderListing {
  const HaleyVisionProviderListing._(this._endpoint, this.models, this.problem);
  final _Endpoint? _endpoint;
  final List<String> models;
  final String? problem;
  String get providerLabel => SettingsService.providers[_endpoint?.provider]?.label ?? 'Online provider';
  String get destination => _endpoint?.base ?? '';
}

final class HaleyVisionReview {
  const HaleyVisionReview._(this.provider, this.destination, this.model, this.photo, this.question);
  final String provider, destination, model, question;
  final Uint8List photo; // exact metadata-free bytes shown and sent
}

final class HaleyVisionProvider {
  const HaleyVisionProvider({this.clientForPhoto});
  final http.Client Function()? clientForPhoto;

  static const choiceKey = 'haley_vision_provider_choice_v1';

  _Endpoint? _current([String? providerId]) {
    final settings = SettingsService.instance;
    if (HaleyExperience.locked || !settings.onlineAllowed || settings.localFirstPrivacyMode) return null;
    final provider = providerId ?? settings.provider;
    if (!SettingsService.providers.containsKey(provider)) return null;
    final base = settings.choiceFor(provider).baseUrl.trim().replaceAll(RegExp(r'/+$'), '');
    final uri = Uri.tryParse(base);
    final key = settings.keyOf(provider);
    if (uri == null || uri.scheme != 'https' || uri.host.isEmpty ||
        uri.userInfo.isNotEmpty || uri.hasQuery || uri.hasFragment || key.isEmpty) return null;
    final keyEpoch = settings.keyTurn(provider);
    if (keyEpoch.isOdd) return null;
    return (provider: provider, base: base, key: key, epoch: settings.onlineTurn, keyEpoch: keyEpoch);
  }

  Future<HaleyVisionProviderListing> discover({required bool Function() active}) async {
    final settings = SettingsService.instance;
    await settings.reloadFlags();
    if (!active() || !settings.onlineAllowed || settings.localFirstPrivacyMode || HaleyExperience.locked) {
      return const HaleyVisionProviderListing._(null, [], 'Unlock Haley and allow Online features without Privacy mode to check online models.');
    }
    final target = _current();
    if (target == null) return const HaleyVisionProviderListing._(null, [], 'Connect an HTTPS provider with a key in Model selection first.');
    final catalog = await HaleyModelCatalog.list(baseUrl: target.base, key: target.key, visionOnly: true);
    await settings.reloadFlags();
    if (!active() || _current(target.provider) != target) {
      return const HaleyVisionProviderListing._(null, [], 'The provider or privacy setting changed. No model was chosen.');
    }
    return HaleyVisionProviderListing._(target, List.unmodifiable(catalog.imageReaders),
        catalog.problem ?? (catalog.imageReaders.isEmpty ? 'This provider did not list any models verified for picture understanding.' : null));
  }

  Future<bool> choose(HaleyVisionProviderListing listing, String model, {required bool Function() active}) async {
    final p = await SharedPreferences.getInstance();
    await SettingsService.instance.reloadFlags();
    final target = listing._endpoint;
    if (!active() || target == null || target != _current() || !listing.models.contains(model)) return false;
    // Store only the destination and model. This choice is not a photo approval.
    final random = Random.secure();
    final revision = base64Url.encode(List.generate(18, (_) => random.nextInt(256)));
    return p.setStringList(choiceKey, [target.provider, target.base, model, revision]);
  }

  ({String model, String revision})? _savedModel(SharedPreferences prefs, _Endpoint target) {
    final saved = prefs.getStringList(choiceKey);
    if (saved == null || saved.length != 4 ||
        saved[0] != target.provider || saved[1] != target.base ||
        !RegExp(r'^[a-zA-Z0-9][a-zA-Z0-9._:/+-]{0,199}$').hasMatch(saved[2]) ||
        !RegExp(r'^[a-zA-Z0-9_-]{24}$').hasMatch(saved[3])) return null;
    return (model: saved[2], revision: saved[3]);
  }

  /// Fresh screen approval, then exactly one request. The endpoint, key,
  /// Online epoch, saved model, picture and foreground turn must still match.
  /// Returning null means there is no configured online choice.
  Future<String?> describeReviewedPhoto(Uint8List image, String question, {
    required bool Function() active,
    required Future<bool> Function() unlocked,
    required Future<bool> Function(HaleyVisionReview) review,
  }) async {
    final prefs = await SharedPreferences.getInstance();
    final settings = SettingsService.instance;
    await settings.reloadFlags();
    final saved = prefs.getStringList(choiceKey);
    if (saved == null || saved.length != 4 || !active() ||
        !settings.onlineAllowed || settings.localFirstPrivacyMode || HaleyExperience.locked) return null;
    final fresh = await settings.freshKey(saved.first);
    if (!fresh) return null;
    final target = _current(saved.first);
    final selection = target == null ? null : _savedModel(prefs, target);
    if (target == null || selection == null || !active()) return null;
    final model = selection.model;
    bool current() => active() && _current(target.provider) == target && _savedModel(prefs, target) == selection;
    if (!await unlocked() || !current()) return 'The picture is no longer available for review. Nothing was sent.';
    Uint8List photo;
    try {
      if (image.isEmpty || image.length > 24 * 1024 * 1024) return 'This picture is too large to review online. Nothing was sent.';
      final buffer = await ui.ImmutableBuffer.fromUint8List(image);
      try {
        final descriptor = await ui.ImageDescriptor.encoded(buffer);
        try {
          final width = descriptor.width, height = descriptor.height;
          if (width < 1 || height < 1 || width > 12000 || height > 12000 ||
              width * height > 48 * 1024 * 1024) return 'This picture is too large to review online. Nothing was sent.';
          final codec = await descriptor.instantiateCodec(
              targetWidth: width >= height && width > 1536 ? 1536 : null,
              targetHeight: height > width && height > 1536 ? 1536 : null);
          try {
            final frame = await codec.getNextFrame();
            try {
              final bytes = await frame.image.toByteData(format: ui.ImageByteFormat.png);
              if (bytes == null) return 'I could not prepare this picture. Nothing was sent.';
              photo = bytes.buffer.asUint8List(bytes.offsetInBytes, bytes.lengthInBytes).asUnmodifiableView();
            } finally {
              frame.image.dispose();
            }
          } finally {
            codec.dispose();
          }
        } finally {
          descriptor.dispose();
        }
      } finally {
        buffer.dispose();
      }
      if (!current() || !await unlocked() || !current()) return 'The picture changed. Nothing was sent.';
    } on Object {
      return 'I could not prepare this picture. Nothing was sent.';
    }

    final shown = HaleyVisionReview._(
      SettingsService.providers[target.provider]?.label ?? 'Online provider',
      target.base, model, photo, question,
    );
    if (!await review(shown)) return 'Kept the picture on this phone.';
    if (!await settings.freshKey(target.provider) || !current() || !await unlocked() || !current()) {
      return 'The picture, provider, or privacy setting changed. Nothing was sent.';
    }
    final payload = jsonEncode({
      'model': model,
      'messages': [
        {'role': 'user', 'content': [
          {'type': 'text', 'text': question},
          {'type': 'image_url', 'image_url': {'url': 'data:image/png;base64,${base64Encode(photo)}'}},
        ]},
      ],
      // The owner's reply length, as for every answer (full answers by default): 350 cut
      // "what do you see" off mid-sentence.
      // Kept under what picture models take (some refuse more than 4096 with an error).
      'max_tokens': settings.maxTokens.clamp(1024, 4096),
      'stream': false,
    });
    final client = (clientForPhoto ?? http.Client.new)();
    try {
      final request = http.Request('POST', Uri.parse('${target.base}/chat/completions'))
        ..followRedirects = false
        ..headers['Authorization'] = 'Bearer ${target.key}'
        ..headers['Content-Type'] = 'application/json'
        ..body = payload;
      final response = await client.send(request).then(http.Response.fromStream)
          .timeout(const Duration(seconds: 90)); // a whole description takes longer than a line
      await settings.reloadFlags();
      if (!current() || !await unlocked() || !current()) {
        return 'The online reply was discarded because this review ended.';
      }
      if (response.statusCode != 200) return 'The online picture reader did not answer. I did not retry.';
      final json = jsonDecode(response.body);
      final choices = json is Map ? json['choices'] : null;
      final first = choices is List && choices.isNotEmpty ? choices.first : null;
      final message = first is Map ? first['message'] : null;
      final content = message is Map ? message['content'] : null;
      if (content is! String || content.trim().isEmpty) return 'The online picture reader gave no description.';
      // The approved provider can return more than the requested token limit.
      // Keep a generous UI-safety budget, and never hide that it was reached.
      const displayBudget = 8192;
      final bounded = content.trim().runes.take(displayBudget + 1).toList();
      final capped = bounded.length > displayBudget;
      final answer = String.fromCharCodes(bounded.take(displayBudget));
      final reason = first is Map ? first['finish_reason'] : null;
      if (capped || reason == 'length' || reason == 'max_tokens') {
        return 'The picture description was cut short. $answer';
      }
      return answer;
    } on Object {
      return 'I could not confirm the online reply. I did not retry.';
    } finally {
      client.close();
    }
  }
}
