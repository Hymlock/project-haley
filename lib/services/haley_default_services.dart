// The service Haley uses for each kind of job when the owner names none: the message app, the
// email account, web search, news, the maps app and the music app. Chosen in
// Connected accounts or by voice. Naming one in a request always wins over the default, and a
// choice that has gone (uninstalled, disconnected, turned off) counts as none made. The online AI
// provider is chosen in Model selection, with the models.
import 'app_launcher_service.dart';
import 'haley_accounts.dart';
import 'haley_app_match.dart';
import 'haley_chat_reply.dart';
import 'haley_lookups.dart';
import 'haley_media_control.dart';
import 'haley_name_match.dart';
import 'haley_undo.dart';
import 'settings_service.dart';

enum DefaultKind {
  message('Messages', 'Text messages', r'(?:messag(?:es?|ing|er)|chat|chat app)'),
  email('Email', 'Your mail app, to review and send', r'(?:e-?mails?|mail)'),
  search('Web search', 'All of them together', r'(?:(?:web |internet )?search(?:es|ing)?(?: engine)?|web)'),
  news('News', 'All of them together', r'news'),
  maps('Directions', "The phone's own choice", r'(?:maps?|directions?|navigation|navigating)'),
  music('Music', 'Whatever is playing or asks first', r'(?:music|songs?|audio)');

  const DefaultKind(this.title, this.none, this.said);

  /// [none]: what happens with no default, as the first choice in the list.
  final String title, none, said;
}

typedef ServiceChoice = ({String id, String name});

class HaleyDefaultServices {
  HaleyDefaultServices({Future<List<HaleyApp>> Function()? installed, HaleyAccounts? accounts, HaleyChatReply? chats})
      : _installed = installed ?? _onPhone, _accounts = accounts, _chats = chats;
  static HaleyDefaultServices instance = HaleyDefaultServices();

  final Future<List<HaleyApp>> Function() _installed;
  final HaleyAccounts? _accounts;
  final HaleyChatReply? _chats;
  SettingsService get _s => SettingsService.instance;

  static Future<List<HaleyApp>> _onPhone() async => AppLauncherService.known(await AppLauncherService.instance.installedApps());

  /// Apps that give directions when handed a place.
  static const mapApps = {
    'com.google.android.apps.maps', 'com.waze', 'com.here.app.maps', 'net.osmand', 'net.osmand.plus', 'app.organicmaps',
    'com.mapquest.android.ace', 'com.sygic.aura', 'com.tomtom.gplay.navapp', 'com.generalmagic.magicearth', 'com.citymapper.app.release',
  };

  Future<List<ServiceChoice>> choices(DefaultKind kind) async {
    final none = [(id: '', name: kind.none)];
    switch (kind) {
      case DefaultKind.message:
        final chats = _chats ?? HaleyChatReply.instance;
        return [...none, if ((await chats.status()).on) for (final a in await chats.apps()) if (!a.sms && (a.reply || a.hands)) (id: a.package, name: a.label)];
      case DefaultKind.email:
        return [...none, for (final a in await (_accounts ?? HaleyAccounts.instance).able('mail')) (id: a.email, name: a.email)];
      case DefaultKind.search:
        return [...none, for (final id in const ['duckduckgo', 'wikipedia']) if (HaleyLookups.on(id)) (id: id, name: HaleyLookups.of(id)!.name)];
      case DefaultKind.news:
        return [...none, for (final id in const ['googlenews', 'bingnews']) if (HaleyLookups.on(id)) (id: id, name: HaleyLookups.of(id)!.name)];
      case DefaultKind.maps:
        return [...none, for (final a in await _installed()) if (mapApps.contains(a.package)) (id: a.package, name: a.label)];
      case DefaultKind.music:
        final players = HaleyMediaControl.apps.values.toSet();
        return [...none, for (final a in await _installed()) if (players.contains(a.package)) (id: a.package, name: a.label)];
    }
  }

  /// What was chosen, whether or not it is still there. For deciding, use [chosen].
  String kept(DefaultKind kind) => _s.defaultService(kind.name);

  /// The default for [kind] that can be used now, or null.
  Future<ServiceChoice?> chosen(DefaultKind kind) async {
    final id = kept(kind);
    return id.isEmpty ? null : (await choices(kind)).where((c) => c.id == id).firstOrNull;
  }

  Future<void> choose(DefaultKind kind, String id) => _s.setDefaultService(kind.name, id);

  static DefaultKind? kindSaid(String said) => DefaultKind.values.where((k) => RegExp('^${k.said}\$').hasMatch(said.trim())).firstOrNull;

  static const _what = r'(?: (?:app|service|provider|account|player|engine))?';
  static final _kinds = [for (final k in DefaultKind.values) k.said].join('|');
  static final _set = [
    RegExp('^(?:make|set) (?<name>.+?) (?:as |to be )?(?:my |the )(?:default|main|usual) (?<kind>$_kinds)$_what\$'),
    RegExp('^(?:set|change|switch) (?:my |the )?(?:default|main|usual) (?<kind>$_kinds)$_what to (?<name>.+)\$'),
    RegExp('^use (?<name>.+?) (?:for|as) (?:my |the )?(?:default |main |usual )(?<kind>$_kinds)$_what\$'),
    RegExp('^(?:always )?use (?<name>.+?) (?:for|as my) (?:my )?(?<kind>$_kinds)$_what (?:by default|from now on|as (?:the )?default)\$'),
    RegExp('^always use (?<name>.+?) (?:for|as my) (?:my )?(?<kind>$_kinds)$_what\$'),
  ];
  static final _ask = RegExp('^(?:what|which)(?: is|s)? (?:my |the )?(?:default|main|usual) (?<kind>$_kinds)$_what\$');

  static bool wants(String plain) => _ask.hasMatch(plain) || _set.any((r) => r.hasMatch(plain));

  /// "Make Spotify my default music app", "what is my default search?". Null for anything else.
  Future<String?> answer(String plain) async {
    if (_ask.firstMatch(plain) case final m?) {
      final kind = kindSaid(m.namedGroup('kind')!)!;
      final now = await chosen(kind);
      return now != null ? '${kind.title}: ${now.name}.' : '${kind.title}: no default. ${kind.none}.';
    }
    final m = [for (final r in _set) r.firstMatch(plain)].nonNulls.firstOrNull;
    if (m == null) return null;
    final kind = kindSaid(m.namedGroup('kind')!)!, name = m.namedGroup('name')!.replaceFirst(RegExp(r'^(?:my |the )'), '');
    final all = await choices(kind);
    ServiceChoice? pick;
    if (RegExp(r'^(?:nothing|none|no default|automatic|all(?: of them)?)$').hasMatch(name) ||
        kind == DefaultKind.message && RegExp(r'^(?:texts?|text messages?|sms)$').hasMatch(name)) {
      pick = all.where((c) => c.id.isEmpty).firstOrNull;
    } else {
      final named = kind == DefaultKind.message ? HaleyChatReply.named(name) : null;
      final real = [for (final c in all) if (c.id.isNotEmpty) c];
      double near(ServiceChoice c) => c.name == named ? 1 : HaleyNameMatch.score(name, c.name.toLowerCase());
      final close = [for (final c in real) if (near(c) >= HaleyNameMatch.closeScore) c]..sort((a, b) => near(b).compareTo(near(a)));
      // "gmail" for me@gmail.com, "google" for Google Maps: the word stands inside the name.
      final inside = [for (final c in real) if (c.name.toLowerCase().contains(name)) c];
      pick = close.firstOrNull ?? (inside.length == 1 ? inside.single : null);
    }
    if (pick == null) {
      final have = [for (final c in all) if (c.id.isNotEmpty) c.name];
      return have.isEmpty
          ? "I have no ${kind.title.toLowerCase()} service to choose from yet. Connect one in Connected accounts."
          : "I can't use $name for that. You can choose ${have.join(', ')}.";
    }
    final was = kept(kind), to = pick;
    await choose(kind, to.id);
    if (kept(kind) != to.id) return 'Your phone did not save that. Nothing changed.';
    if (was != to.id) {
      HaleyUndo.instance.did(() async {
        await choose(kind, was);
        return Undone.done('${kind.title} is back the way it was.');
      });
    }
    return to.id.isEmpty ? '${kind.title}: no default now.' : '${to.name} is your default for ${kind.title.toLowerCase()} now.';
  }
}
