// What Haley is connected to and what needs the owner, in one list: the online accounts
// (HaleyAccounts), the messaging apps on the phone (HaleyChatReply), the services that take a
// key or an address (HaleyServiceSetup), and what she looks up with no account. A view over
// those, with no store and no secret of its own. Looking reaches no service and reads no message: a sign-in state is
// what the last real use found, and it works offline.
import 'haley_accounts.dart';
import 'haley_chat_reply.dart';
import 'edge_tts_service.dart';
import 'haley_connectors.dart';
import 'haley_lookups.dart';
import 'haley_service_setup.dart';
import 'settings_service.dart';
import 'haley_undo.dart';
import 'smart_home_service.dart';

enum ConnectionState {
  connected('Connected'),
  ready('Ready'),
  needsSignIn('Needs sign-in'),
  needsPermission('Needs permission'),
  needsKey('Needs a new key'),
  saved('Saved, not checked'),
  unreachable("Can't reach it"),
  off('Off'),
  notConnected('Not connected');

  const ConnectionState(this.label);
  final String label;

  bool get working => this == connected || this == ready;

  /// Something only the owner can put right.
  bool get needsOwner => this == needsSignIn || this == needsPermission || this == needsKey;
}

enum ConnectionKind { account, connector, chatApp, ai, setting, lookup, extra }

final class Connection {
  const Connection({required this.id, required this.kind, required this.name, required this.state, this.detail = '', this.can = '', this.leaves = '', this.account, this.service, this.app, this.setup, this.connector, this.lookup, this.page = ''});

  /// Never the name: two accounts can share one.
  final String id;
  final ConnectionKind kind;
  final ConnectionState state;

  /// [can]: what she can do with it. [leaves]: what goes off the phone when she does.
  final String name, detail, can, leaves;
  final ConnectedAccount? account;

  /// Set on an account that can be connected here.
  final AccountService? service;
  final ChatApp? app;

  /// A service that publishes its own list of actions.
  final Connector? connector;

  /// The service set up here with a key or an address (HaleyServiceSetup).
  final String? setup;

  /// A service that needs no account, with its own switch.
  final HaleyLookup? lookup;

  /// For [ConnectionKind.extra]: what opens for it, 'voice' or 'vault'.
  final String page;
}

typedef ConnectionList = ({bool accountsOn, bool online, bool chatsOn, bool reader, bool control, List<Connection> all});

extension ConnectionStanding on ConnectionList {
  /// One permission covers every chat app, so it is asked for once and not app by app.
  /// The AI providers are asked about where they are kept, in Model selection.
  static bool asks(Connection c) => c.state.needsOwner && c.kind != ConnectionKind.chatApp && c.kind != ConnectionKind.ai;
  static bool _always(Connection c) => c.kind == ConnectionKind.extra || c.kind == ConnectionKind.lookup || c.kind == ConnectionKind.ai;
  bool get needsReader => !reader && all.any((c) => c.state == ConnectionState.needsPermission && (c.app?.read == true || c.app?.reply == true));
  int get waiting => all.where(asks).length + (needsReader ? 1 : 0);

  /// "3 connected, 1 needs you".
  String get standing {
    final working = all.where((c) => c.state.working && !_always(c)).length;
    return '$working connected${waiting > 0 ? ', $waiting ${waiting == 1 ? 'needs' : 'need'} you' : ''}';
  }
}

class HaleyConnections {
  HaleyConnections({HaleyAccounts? accounts, HaleyChatReply? chats, HaleyConnectors? connectors, Future<List<Connection>> Function()? settings})
      : _accounts = accounts,
        _chats = chats,
        _connectors = connectors,
        _settings = settings ?? _fromSettings;

  static HaleyConnections instance = HaleyConnections();

  final HaleyAccounts? _accounts;
  final HaleyChatReply? _chats;
  final HaleyConnectors? _connectors;
  HaleyConnectors get connectors => _connectors ?? HaleyConnectors.instance;
  final Future<List<Connection>> Function() _settings;
  HaleyAccounts get accounts => _accounts ?? HaleyAccounts.instance;
  HaleyChatReply get chats => _chats ?? HaleyChatReply.instance;

  Future<ConnectionList> load() async {
    await accounts.finishErasing();
    final on = await accounts.on(), online = await accounts.online();
    final health = await accounts.health(), signedIn = await accounts.list();
    final chat = await chats.status();
    final made = await connectors.all(), again = await connectors.needSignIn();
    final apps = await chats.apps();

    Connection account(ConnectedAccount a) {
      final h = health[a.secretName];
      return Connection(
        id: 'account:${a.secretName}', kind: ConnectionKind.account, name: a.label, account: a,
        // "Needs sign-in" and "can't reach it" are only what a real use found; off is the owner's.
        state: h?.check == AccountCheck.signIn
            ? ConnectionState.needsSignIn
            : !on || !online
                ? ConnectionState.off
                : h?.check == AccountCheck.unreachable ? ConnectionState.unreachable : ConnectionState.connected,
        detail: a.email,
        can: a.service == AccountService.google ? 'Reads, searches and sends email. Finds and saves Drive files. Plays your YouTube playlists.' : 'Reads, searches and sends email.',
        leaves: AccountProvider.of(a.service)?.leaves ??
            'your search words go to its mail server when you ask about mail, and an email goes only after your yes',
      );
    }

    final services = {for (final a in signedIn) a.service};
    return (
      accountsOn: on, online: online, chatsOn: chat.on, reader: chat.reader, control: chat.control,
      all: [
        for (final a in signedIn) account(a),
        if (!services.contains(AccountService.google))
          const Connection(id: 'add:google', kind: ConnectionKind.account, name: 'Google', detail: 'Gmail, Drive and YouTube', state: ConnectionState.notConnected, service: AccountService.google),
        if (!services.contains(AccountService.microsoft))
          const Connection(id: 'add:microsoft', kind: ConnectionKind.account, name: 'Microsoft', detail: 'Outlook, Hotmail and Live mail', state: ConnectionState.notConnected, service: AccountService.microsoft),
        const Connection(id: 'add:mail', kind: ConnectionKind.account, name: 'Other email', detail: 'Any provider, with its address and password', state: ConnectionState.notConnected, service: AccountService.mail),
        for (final c in made)
          Connection(
            id: 'connector:${c.id}', kind: ConnectionKind.connector, name: c.name, connector: c, detail: c.url.host,
            state: !c.on || !on || !online
                ? ConnectionState.off
                : again.contains('${c.id}_${c.made}') ? ConnectionState.needsSignIn : ConnectionState.connected,
            can: 'Does what ${c.name} offers. Try "ask ${c.name} to find something". You hear each action and say yes before it is used.',
            leaves: 'the action you said yes to and its words, to ${c.url.host}. If your online model picks the action, it sees your request and the list of actions, never the answer',
          ),
        for (final a in apps)
          if (!a.sms)
            Connection(
              id: 'chat:${a.package}', kind: ConnectionKind.chatApp, name: a.label, app: a,
              state: !chat.on || (!a.read && !a.reply && !a.hands)
                  ? ConnectionState.off
                  : (a.read || a.reply ? chat.reader : chat.control) ? ConnectionState.ready : ConnectionState.needsPermission,
              detail: !chat.on || (!a.read && !a.reply && !a.hands)
                  ? 'On this phone'
                  : a.hands && !a.read && !a.reply ? 'Sends new messages' : !a.read ? 'Opens it with your words' : a.reply ? (a.astray ? 'Reads new messages and opens the chat to reply' : 'Reads and replies to new messages') : 'Reads new messages',
              can: 'Reads its message notifications and answers through their reply button. You hear the words and say yes before anything goes.',
              leaves: 'nothing until your yes; then the reply goes to ${a.label}, which sends it',
            ),
        ...await _settings(),
      ],
    );
  }

  static Future<List<Connection>> servicesForTest() => _fromSettings();
  static Future<Connection> _service(String id, ConnectionKind kind, {String detail = '', bool on = true, bool online = true}) async {
    final s = SettingsService.instance, setup = HaleyServiceSetup.instance;
    final failed = id == HaleyServiceSetup.home ? SmartHomeService.instance.lastError : null;
    final check = failed == null
        ? await HaleyServiceHealth.of(id)
        : failed.contains('refused the token') ? ServiceCheck.refused : ServiceCheck.unreachable;
    return Connection(
      id: 'service:$id', kind: kind, name: setup.label(id), setup: id,
      detail: detail, leaves: setup.leaves(id),
      state: !setup.isSet(id)
          ? ConnectionState.notConnected
          : check == ServiceCheck.refused
              ? ConnectionState.needsKey
              : !on || (online && !s.onlineAllowed)
                  ? ConnectionState.off
                  : switch (check) {
                      ServiceCheck.ok => ConnectionState.connected,
                      ServiceCheck.unreachable => ConnectionState.unreachable,
                      _ => ConnectionState.saved,
                    },
    );
  }

  /// The online AI providers, as Model selection lists them.
  static Future<List<Connection>> aiProviders() async {
    final s = SettingsService.instance, setup = HaleyServiceSetup.instance;
    await setup.loaded();
    return [
      for (final p in SettingsService.providers.keys)
        await _service(p, ConnectionKind.ai,
            detail: setup.isSet(p)
                ? [if (p == s.provider) 'Main online model', if (s.choiceFor(p).model.isNotEmpty) s.choiceFor(p).model else 'no model chosen yet'].join(', ')
                : p == 'ollama' ? 'A model on your own computer' : p == 'custom' ? 'Any service with an OpenAI-style address' : ''),
    ];
  }

  static Future<List<Connection>> _fromSettings() async {
    final s = SettingsService.instance, setup = HaleyServiceSetup.instance;
    await setup.loaded();
    final ai = await aiProviders();
    final main = ai.where((c) => c.setup == s.provider && c.state != ConnectionState.notConnected).firstOrNull;
    final stuck = ai.where((c) => c.state == ConnectionState.needsKey).firstOrNull;
    final homeUrl = s.homeAssistantUrl.trim();
    return [
      ...ai,
      await _service(HaleyServiceSetup.home, ConnectionKind.setting, detail: 'Lights, switches and scenes',
          on: s.smartHomeEnabled, online: homeUrl.isNotEmpty && !SmartHomeService.isLocalAddress(homeUrl)),
      await _service(HaleyServiceSetup.telegram, ConnectionKind.setting,
          detail: setup.isSet(HaleyServiceSetup.telegram) && s.telegramOwnerChatId.isEmpty && s.telegramAllowedChats.isEmpty
              ? 'Open it to pair your chat with a code'
              : s.telegramOwnerChatId.isNotEmpty && !s.telegramOwnerChecked
              ? 'Check that the paired chat is yours'
              : 'Send Haley requests from a Telegram chat',
          on: s.telegramEnabled),
      Connection(id: 'extra:voice', kind: ConnectionKind.extra, name: 'Online voices', page: 'voice',
          detail: s.onlineVoiceSelected ? 'Speaking with ${EdgeTtsService.nameOf(s.jarvisNeuralVoice)}' : 'Microsoft. Her own voice is in use',
          can: 'Reads her answers in a studio voice. When it can\'t be reached, her own voice speaks. Account content is always read in her own voice.',
          leaves: 'the words she says, to Microsoft',
          state: !s.onlineAllowed || !s.onlineVoiceSelected ? ConnectionState.off : ConnectionState.ready),
      Connection(id: 'extra:ai', kind: ConnectionKind.extra, name: 'AI models and keys', page: 'ai',
          detail: stuck != null ? '${stuck.name} needs a new key' : main == null ? 'Kept in Model selection' : '${main.name}, in Model selection',
          state: stuck != null ? ConnectionState.needsKey : !s.onlineAllowed || main == null ? ConnectionState.off : ConnectionState.ready),
      Connection(id: 'extra:models', kind: ConnectionKind.extra, name: 'Model downloads', page: 'vault',
          detail: 'Voices and models she can fetch when you ask', state: !s.onlineAllowed ? ConnectionState.off : ConnectionState.ready),
      for (final l in HaleyLookups.all)
        Connection(id: 'lookup:${l.id}', kind: ConnectionKind.lookup, name: l.title, detail: l.about, lookup: l, leaves: l.sent,
            state: s.onlineAllowed && HaleyLookups.on(l.id) ? ConnectionState.ready : ConnectionState.off),
    ];
  }

  static String _and(List<String> x) => x.length < 2 ? x.join() : '${x.take(x.length - 1).join(', ')} and ${x.last}';

  /// "Which accounts are connected?"
  Future<String> summary() async {
    final l = await load();
    String name(Connection c) => c.account == null ? c.name : '${c.name} (${c.detail})';
    final working = [for (final c in l.all) if (c.state.working && c.kind != ConnectionKind.extra && c.kind != ConnectionKind.lookup) name(c)];
    final owner = [for (final c in l.all) if (c.state.needsOwner) c];
    final away = [for (final c in l.all) if (c.state == ConnectionState.unreachable) name(c)];
    final chatsOff = !l.chatsOn && l.all.any((c) => c.kind == ConnectionKind.chatApp && c.app!.sure);
    return [
      working.isEmpty ? 'Nothing is connected right now.' : 'Connected: ${_and(working)}.',
      if (owner.any((c) => c.state == ConnectionState.needsSignIn))
        '${_and([for (final c in owner) if (c.state == ConnectionState.needsSignIn) name(c)])} needs signing in again.',
      if (owner.any((c) => c.state == ConnectionState.needsKey))
        '${_and([for (final c in owner) if (c.state == ConnectionState.needsKey) name(c)])} needs a new key.',
      if (owner.any((c) => c.state == ConnectionState.needsPermission)) 'Your chat apps need notification access.',
      if (away.isNotEmpty) 'I could not reach ${_and(away)} last time.',
      if (chatsOff) 'Chat apps are off.',
    ].join(' ');
  }

  /// The chat app called [said] when it is on this phone and still off, for "connect Messenger".
  Future<ChatApp?> chatToTurnOn(String said) async {
    final name = HaleyChatReply.named(said), l = await load();
    return l.all.where((c) => c.app != null && c.name == name && c.state == ConnectionState.off).firstOrNull?.app;
  }

  /// The key-and-address service meant by "OpenAI", "Gemini", "Grok" or "Home Assistant".
  static String? serviceNamed(String said) {
    final t = said.toLowerCase().replaceAll(RegExp(r'[^a-z]'), '');
    return switch (t) {
      'openai' || 'chatgpt' => 'openai',
      'gemini' || 'googlegemini' => 'gemini',
      'xai' || 'grok' => 'xai',
      'deepseek' || 'openrouter' || 'ollama' => t,
      'nvidia' || 'nvidianim' => 'nvidia',
      'homeassistant' || 'smarthome' => HaleyServiceSetup.home,
      'telegramremote' || 'telegrambot' => HaleyServiceSetup.telegram,
      _ => null,
    };
  }

  /// The owner said yes to [app]: reading and answering it, and what it still needs.
  Future<String> turnOn(ChatApp app) async {
    final wasOn = (await chats.status()).on;
    await chats.setOn(true);
    final kept = HaleyChatReply.notKept(await chats.setApp(app.package, read: true, reply: true));
    if (kept != null) return kept;
    HaleyUndo.instance.did(() async {
      final why = HaleyChatReply.notKept(await chats.setApp(app.package, read: app.read, reply: app.reply));
      if (why != null) return Undone.failed(why);
      if (!wasOn) await chats.setOn(false);
      return Undone.done('${app.label} is off again.');
    });
    return (await about(app.label)) ?? '${app.label} is on.';
  }

  /// "Is Discord connected?", "connect Messenger": how the thing called [said] stands and what
  /// to do next. Null when nothing here has that name.
  Future<String?> about(String said) async {
    final l = await load();
    final app = HaleyChatReply.named(said);
    final c = l.all.where((c) => c.kind == ConnectionKind.chatApp && c.name == app).firstOrNull ??
        l.all.where((c) => c.name.toLowerCase() == said.trim().toLowerCase()).firstOrNull ??
        l.all.where((c) => c.setup != null && serviceNamed(said) == c.setup).firstOrNull;
    if (c == null) return app == null ? null : "I don't see $app on this phone.";
    return switch (c.state) {
      ConnectionState.ready => '${c.name} is ready: ${c.detail.toLowerCase()}.',
      ConnectionState.needsPermission => HaleyChatReply.why('NEEDS_READER'),
      ConnectionState.off when c.kind == ConnectionKind.chatApp =>
        '${c.name} is on this phone but off for me. Say connect to ${c.name} to turn it on.',
      ConnectionState.notConnected || ConnectionState.needsKey when c.setup != null =>
        '${c.name} ${c.state == ConnectionState.needsKey ? 'needs a new key' : 'is not set up yet'}. Say open ${c.kind == ConnectionKind.ai ? 'model selection' : 'connected accounts'}.',
      final s => '${c.name}: ${s.label.toLowerCase()}.',
    };
  }
}
