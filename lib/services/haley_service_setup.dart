// Setting up a service Haley reaches with a key or an address: the online model providers,
// Home Assistant and the Telegram bot. The values stay where they always were (SettingsService
// and the sealed keys); this is only the one way in, and what the last real use of each found.
import 'dart:async';
import 'dart:convert';

import 'package:http/http.dart' as http;
import 'package:shared_preferences/shared_preferences.dart';

import 'haley_model_catalog.dart';
import 'settings_service.dart';
import 'smart_home_service.dart';
import 'telegram_service.dart';

enum ServiceCheck { ok, refused, unreachable }

/// What the last check or real use of a service found. No key and no words are kept.
final class HaleyServiceHealth {
  const HaleyServiceHealth._();
  static String _key(String id) => 'haley_service_health_$id';

  static Future<ServiceCheck?> of(String id) async {
    final p = await SharedPreferences.getInstance();
    return ServiceCheck.values.asNameMap()[p.getString(_key(id)) ?? ''];
  }

  /// Kept only when it changed: this runs after every online answer.
  static Future<void> keep(String id, ServiceCheck? check) async {
    try {
      final p = await SharedPreferences.getInstance();
      await p.reload(); // the card answers from its own engine
      if (p.getString(_key(id)) == check?.name) return;
      check == null ? await p.remove(_key(id)) : await p.setString(_key(id), check.name);
    } on Object {
      // the state shown stays as it was
    }
  }

  /// An online answer came back with [status] for [key]. Nothing is kept when that key has been
  /// replaced or removed meanwhile. Only a refused key says so; being busy, out of
  /// credit or a model that isn't there says nothing about the key.
  static void answered(String id, String key, int status) {
    if (SettingsService.instance.keyOf(id) != key) return;
    if (status == 200) unawaited(keep(id, ServiceCheck.ok));
    if (status == 401) unawaited(keep(id, ServiceCheck.refused));
  }
}

/// How a try went. [kept]: the new values are in use. [models]: what the service offers.
typedef SetupResult = ({bool kept, String said, List<String> models});

final class HaleyServiceSetup {
  HaleyServiceSetup({SettingsService? settings}) : _s = settings ?? SettingsService.instance;
  static HaleyServiceSetup instance = HaleyServiceSetup();

  final SettingsService _s;
  static const home = 'home', telegram = 'telegram';

  /// Goes up with each disconnect, so a try still on its way can't bring the service back.
  final _left = <String, int>{};
  SetupResult _gone(String id) => (kept: false, said: '${label(id)} was disconnected meanwhile, so nothing was saved.', models: const <String>[]);

  /// Injected in tests.
  static http.Client Function() clientForTest = http.Client.new;

  String label(String id) => switch (id) {
        home => 'Home Assistant',
        telegram => 'Telegram remote',
        'custom' => 'Another AI service',
        _ => SettingsService.providers[id]?.label ?? id,
      };

  /// What goes to it when it is used.
  String leaves(String id) => switch (id) {
        home => 'your device commands go to your own Home Assistant',
        telegram => 'what you send your bot, and her answers there, go through Telegram',
        'ollama' => 'your questions go to the computer at that address',
        _ => 'what you ask goes to ${label(id)} when an online model is chosen for it under Model selection',
      };

  bool needsKey(String id) => id != 'ollama';
  bool hasAddress(String id) => id == 'ollama' || id == 'custom' || id == home;

  String address(String id) => switch (id) { home => _s.homeAssistantUrl, telegram => '', _ => _s.choiceFor(id).baseUrl };
  bool hasKey(String id) => switch (id) { home => _s.homeAssistantToken.isNotEmpty, telegram => _s.telegramToken.isNotEmpty, _ => _s.keyOf(id).isNotEmpty };

  /// Whether the owner has set it up at all.
  bool isSet(String id) => switch (id) {
        home => _s.homeAssistantUrl.trim().isNotEmpty && hasKey(home), // the address has a usual value
        telegram => hasKey(telegram),
        'ollama' => _s.hasChoice('ollama') || _s.provider == 'ollama',
        _ => hasKey(id),
      };

  Future<void> loaded() async {
    await _s.keysLoaded.timeout(const Duration(seconds: 3), onTimeout: () {});
    await _s.loadHomeAssistantToken();
    await _s.loadTelegramToken();
  }

  static final _special = RegExp(r'image|imagine|vision|video|embed|audio|speech|tts|whisper|transcri|realtime|live|moderation|rerank|code|build|search|research|multi-agent|guard|robotics', caseSensitive: false);
  static final _quick = RegExp(r'(?:^|[-_./])(?:fast|mini|flash|small|instant|haiku)(?:$|[-_.:])', caseSensitive: false);
  // The dearest, the weakest and the unfinished ones: only when there is nothing else.
  static final _odd = RegExp(r'(?:^|[-_./])(?:pro|opus|ultra|max|heavy|nano|lite|tiny|preview|exp|experimental|beta)(?:$|[-_.:])', caseSensitive: false);
  static final _version = RegExp(r'(\d{1,2})(?:[-.](\d)(?![\da-z]))?(?!\d)', caseSensitive: false);

  static double _generation(String name) {
    final v = _version.firstMatch(name);
    return v == null ? 0 : double.parse('${v[1]}.${v[2] ?? 0}');
  }

  /// The most efficient model that is still fully capable, from a service's own list (owner,
  /// Dec 12): of the service's current generation, its quick model, else its newest. An older
  /// quick one never wins over a clearly newer model. Where the list gives [prices], the
  /// cheapest of the current generation. [like] is the service's usual model: where a list mixes
  /// several makers, only that family is looked at. '' when none fits.
  static String usualModel(List<String> models, {String like = '', Map<String, double> prices = const {}}) {
    String last(String m) => m.split('/').last;
    final maker = like.contains('/') ? '${like.split('/').first}/' : '';
    final family = RegExp(r'^[a-z]+', caseSensitive: false).stringMatch(last(like))?.toLowerCase() ?? '';
    Iterable<String> orAll(Iterable<String> some, Iterable<String> all) => some.isEmpty ? all : some;
    Iterable<String> from = models.where((m) => !_special.hasMatch(m));
    from = orAll(from.where((m) => m.startsWith(maker) && last(m).toLowerCase().startsWith(family)), from);
    from = orAll(from.where((m) => !_odd.hasMatch(m)), from);
    return mostEfficient(from.toList(), prices: prices);
  }

  /// The models of a service's list that can talk, newest first.
  static List<String> forTalk(List<String> models) =>
      [for (final m in models) if (!_special.hasMatch(m)) m]
        ..sort((a, b) => _generation(b.split('/').last).compareTo(_generation(a.split('/').last)));

  /// Of [from]: the newest generation, and in it the cheapest, or the quick one.
  static String mostEfficient(List<String> from, {Map<String, double> prices = const {}}) {
    String last(String m) => m.split('/').last;
    final usual = from.where((m) => !_odd.hasMatch(m)).toList();
    if (usual.isNotEmpty) from = usual;
    if (from.isEmpty) return '';
    final newest = from.map((m) => _generation(last(m))).reduce((a, b) => a > b ? a : b);
    final current = [for (final m in from) if (newest - _generation(last(m)) < 0.45) m];
    int order(String a, String b) {
      final pa = prices[a], pb = prices[b];
      if (pa != null && pb != null && pa != pb) return pa.compareTo(pb);
      final qa = _quick.hasMatch(a), qb = _quick.hasMatch(b);
      if (qa != qb) return qa ? -1 : 1;
      final g = _generation(last(b)).compareTo(_generation(last(a)));
      if (g != 0) return g;
      return a.length != b.length ? a.length.compareTo(b.length) : a.compareTo(b); // the plain name, not a dated copy
    }
    return (current..sort(order)).first;
  }

  /// A connection made before Haley picked models herself has none: it gets one now, so it works
  /// without the owner doing anything. A model that is set is never changed.
  Future<void> finishModel() async {
    try {
      await loaded();
      final id = _s.provider;
      final now = _s.choiceFor(id);
      if (now.model.trim().isNotEmpty || now.baseUrl.trim().isEmpty || !_s.onlineAllowed || (needsKey(id) && !hasKey(id))) return;
      final left = _left[id];
      final found = await HaleyModelCatalog.list(baseUrl: now.baseUrl, key: _s.keyOf(id), online: _s.onlineAllowed);
      final pick = usualModel(found.models, like: SettingsService.providers[id]?.model ?? '', prices: found.prices);
      if (pick.isEmpty || _left[id] != left || _s.provider != id) return;
      final still = _s.choiceFor(id);
      if (still.model.trim().isEmpty && still.baseUrl == now.baseUrl) await _s.setChoice(id, baseUrl: still.baseUrl, model: pick);
    } on Object {
      // Tried again the next time Haley starts.
    }
  }

  /// Tries the service, then keeps the values. Values it refused are never kept, so a wrong
  /// new key can't push out one that works; when it can't be reached they are kept unchecked.
  /// [key] empty: the key already held.
  Future<SetupResult> connect(String id, {String address = '', String key = ''}) async {
    final left = _left[id];
    await loaded();
    var base = address.trim().replaceAll(RegExp(r'/+$'), '');
    if (base.isNotEmpty && !base.contains('://')) base = '${id == 'custom' ? 'https' : 'http'}://$base';
    final typed = key.trim();
    if (hasAddress(id)) {
      final u = Uri.tryParse(base);
      if (u == null || !(u.isScheme('http') || u.isScheme('https')) || u.host.isEmpty) {
        return (kept: false, said: 'That address is not complete.', models: const <String>[]);
      }
      // A key belongs to the service it was typed for, and never goes along to another one.
      // Home Assistant is the owner's own, at an address the router may change.
      if (id != home && typed.isEmpty && hasKey(id) && base != this.address(id).trim().replaceAll(RegExp(r'/+$'), '')) {
        return (kept: false, said: 'That is a new address, so type its key as well.', models: const <String>[]);
      }
    }
    if (needsKey(id) && typed.isEmpty && !hasKey(id)) return (kept: false, said: 'It needs its key first.', models: const <String>[]);
    if (_left[id] != left) return _gone(id);
    if (id == home) return _home(base, typed);
    if (id == telegram) return _telegram(typed);

    final at = hasAddress(id) ? base : this.address(id);
    final found = await HaleyModelCatalog.list(baseUrl: at, key: typed.isEmpty ? _s.keyOf(id) : typed, online: _s.onlineAllowed);
    if (_left[id] != left) return _gone(id);
    if (found.refused) {
      // The key already in use is the one that failed: its row must say so.
      if (typed.isEmpty) await HaleyServiceHealth.keep(id, ServiceCheck.refused);
      return (kept: false, said: '${label(id)} did not accept that key.', models: const <String>[]);
    }
    final firstTime = !isSet(id);
    final sealed = typed.isEmpty || await _s.setProviderKey(id, typed);
    final before = _s.choiceFor(id);
    // Haley picks from the service's own list, so a connected key works at once. What the owner
    // picked stays; the usual model built into Haley gives way the first time, or when the
    // service no longer offers it.
    final usual = SettingsService.providers[id]?.model ?? '';
    final free = before.model.trim().isEmpty ||
        before.model == usual && (firstTime || found.models.isNotEmpty && !found.models.any((m) => m == usual || m.endsWith('/$usual')));
    final chosen = free ? usualModel(found.models, like: usual, prices: found.prices) : '';
    await _s.setChoice(id, baseUrl: at, model: chosen.isEmpty ? before.model : chosen);
    await HaleyServiceHealth.keep(id, found.proved ? ServiceCheck.ok : found.models.isEmpty && _s.onlineAllowed ? ServiceCheck.unreachable : null);
    final first = id != _s.provider && !isSet(_s.provider);
    if (first) await _s.setProvider(id);
    return (
      kept: true,
      models: found.models,
      said: [
        if (found.proved)
          '${label(id)} is connected.'
        else if (found.models.isNotEmpty)
          'Saved. ${label(id)} only checks the key when it is first used.'
        else
          'Saved, not checked. ${found.problem ?? ''}'.trim(),
        if (first) 'It is your main online model.',
        if (chosen.isNotEmpty) 'I picked $chosen, the quickest capable model it offers. You can pick another below.'
        else if (_s.choiceFor(id).model.trim().isEmpty) 'Choose a model below to finish. It cannot answer until you do.',
        if (!sealed) 'The phone could not lock the key away, so it will be gone after a restart.',
      ].join(' '),
    );
  }

  Future<SetupResult> _home(String base, String token) async {
    await _s.reread();
    final previousToken = await _s.loadHomeAssistantToken();
    final was = (url: _s.homeAssistantUrl, token: previousToken);
    final wasOn = _s.smartHomeEnabled, left = _left[home];
    if (!await _s.setHomeAssistantUrl(base)) {
      return (kept: false, said: 'I could not save that Home Assistant address.', models: const <String>[]);
    }
    final sealed = token.isEmpty || await _s.setHomeAssistantToken(token);
    if (!sealed) {
      await _s.setHomeAssistantUrl(was.url);
      return (kept: false, said: 'I could not securely save that Home Assistant token.', models: const <String>[]);
    }
    if (!wasOn) await _s.setSmartHomeEnabled(true);
    final r = await SmartHomeService.instance.checkConnection();
    if (_left[home] != left) return _gone(home);
    final refused = r.message.contains('refused the token');
    if (refused && (token.isNotEmpty || base != was.url)) {
      await _s.setHomeAssistantUrl(was.url);
      await _s.setHomeAssistantToken(was.token);
      if (!wasOn) await _s.setSmartHomeEnabled(false);
      return (kept: false, said: token.isEmpty
          ? 'That Home Assistant address needs a token issued by that hub.'
          : 'Home Assistant did not accept that token.', models: const <String>[]);
    }
    await HaleyServiceHealth.keep(home, r.success ? ServiceCheck.ok : refused ? ServiceCheck.refused : ServiceCheck.unreachable);
    return (
      kept: !refused,
      said: [
        r.success ? 'Home Assistant is connected.' : refused ? 'Home Assistant did not accept that token.' : 'Saved, not checked. ${r.message}',

      ].join(' '),
      models: const <String>[],
    );
  }

  Future<SetupResult> _telegram(String typed) async {
    final token = typed.isEmpty ? _s.telegramToken : typed;
    final left = _left[telegram];
    ServiceCheck? check;
    String? bot;
    if (_s.onlineAllowed) {
      final client = clientForTest();
      try {
        final res = await client.get(Uri.parse('https://api.telegram.org/bot$token/getMe')).timeout(const Duration(seconds: 15));
        if (res.statusCode == 200) {
          check = ServiceCheck.ok;
          bot = ((jsonDecode(res.body) as Map)['result'] as Map?)?['username'] as String?;
        } else if (res.statusCode == 401 || res.statusCode == 404) {
          check = ServiceCheck.refused;
        } else {
          check = ServiceCheck.unreachable;
        }
      } on Object {
        check ??= ServiceCheck.unreachable; // the address holds the token, so the error is never shown or logged
      } finally {
        client.close();
      }
    }
    if (_left[telegram] != left) return _gone(telegram);
    if (check == ServiceCheck.refused) {
      if (typed.isEmpty) await HaleyServiceHealth.keep(telegram, check);
      return (kept: false, said: 'Telegram did not accept that token.', models: const <String>[]);
    }
    final sealed = typed.isEmpty || await _s.setTelegramToken(typed);
    await HaleyServiceHealth.keep(telegram, check);
    if (_s.telegramEnabled) await TelegramService.instance.restart();
    return (
      kept: true,
      said: [
        check == ServiceCheck.ok ? 'Telegram is connected${bot == null ? '' : ' as @$bot'}.' : 'Saved, not checked.',

      ].join(' '),
      models: const <String>[],
    );
  }

  /// Takes the key and address off this phone. Nothing at the service is changed.
  Future<String?> disconnect(String id) async {
    _left[id] = (_left[id] ?? 0) + 1;
    var gone = true;
    switch (id) {
      case home:
        gone = await _s.setHomeAssistantToken('');
        await SmartHomeService.instance.stopLive();
        await _s.setHomeAssistantUrl('');
      case telegram:
        TelegramService.instance.stop();
        await _s.setTelegramEnabled(false);
        gone = await _s.setTelegramToken('');
      default:
        if (id != 'ollama') gone = await _s.setProviderKey(id, '');
        // With nothing to mark it as unset, the local one only leaves by not being the main one.
        if (id == 'ollama' && _s.provider == id) {
          await _s.setProvider(SettingsService.providers.keys.firstWhere((p) => !isSet(p), orElse: () => 'deepseek'));
        }
        await _s.forgetChoice(id);
    }
    await HaleyServiceHealth.keep(id, null);
    return gone ? null : 'The phone did not confirm that the key was removed. Try Disconnect again.';
  }
}
