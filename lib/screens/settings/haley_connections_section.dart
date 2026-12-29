import 'package:flutter/material.dart' hide ConnectionState;

import '../../services/haley_accounts.dart';
import '../../services/haley_chat_reply.dart';
import '../../services/edge_tts_service.dart';
import '../../services/haley_connections.dart';
import '../../services/haley_default_services.dart';
import '../../services/haley_lookups.dart';
import '../../services/haley_mail.dart';
import '../../services/permission_manager_service.dart';
import '../../services/settings_service.dart';
import '../../widgets/haley_rows.dart';
import 'haley_account_notice.dart';
import 'haley_connection_look.dart';
import 'haley_connector_sheet.dart';
import 'haley_model_choices_screen.dart';
import 'haley_model_vault_screen.dart';
import 'haley_service_sheet.dart';

/// The Connected accounts page. Everything Haley can be connected to, what
/// state each is in and the one button that moves it on: what needs the owner first, then
/// online accounts, the messaging apps found on this phone, and the services that take a
/// key or an address. Each group has its own switch, and each chat app its own Read and Reply.
class HaleyConnectionsSection extends StatefulWidget {
  const HaleyConnectionsSection({super.key, this.connections, this.allowReader, this.allowControl, this.at = ''});

  /// The row to go to first.
  final String at;
  final HaleyConnections? connections;

  /// Opens Android's notification access page.
  final Future<void> Function()? allowReader;

  /// Opens Android's accessibility page.
  final Future<void> Function()? allowControl;

  @override
  State<HaleyConnectionsSection> createState() => _HaleyConnectionsSectionState();
}

class _HaleyConnectionsSectionState extends State<HaleyConnectionsSection> with WidgetsBindingObserver {
  late final HaleyConnections _of = widget.connections ?? HaleyConnections.instance;
  ConnectionList? _list;
  bool _busy = false, _more = false, _failed = false;
  String _find = '';
  Map<DefaultKind, (List<ServiceChoice>, String)> _defaults = const {};
  final _there = GlobalKey();
  late String _goTo = widget.at;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    HaleyMail.attach();
    _load();
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    super.dispose();
  }

  // Back from Android's settings or a sign-in page: the states may have changed.
  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.resumed) _load();
  }

  Future<void> _load() async {
    ConnectionList? l;
    try {
      l = await _of.load();

    } on Object {
      l = null; // what was shown stays; with nothing yet, the card offers another try
    }
    if (mounted) {
      setState(() {
        _failed = l == null;
        _list = l ?? _list;
      });
      if (l != null && _goTo.isNotEmpty) _arrive();
    }
    await _loadDefaults();
  }

  /// After the list, which is not kept waiting for the phone's apps to be looked through.
  Future<void> _loadDefaults() async {
    try {
      final d = HaleyDefaultServices.instance;
      final now = {for (final k in DefaultKind.values) k: (await d.choices(k), d.kept(k))};
      if (mounted) setState(() => _defaults = now);
    } on Object catch (e) {
      debugPrint('[Connected accounts] defaults not read: ${e.runtimeType}');
    }
  }

  /// Brought here for one service: its row in view, and its form when it is set up with a key.
  void _arrive() {
    final at = _goTo;
    _goTo = '';
    WidgetsBinding.instance.addPostFrameCallback((_) async {
      final there = _there.currentContext;
      if (there != null) await Scrollable.ensureVisible(there, alignment: 0.2);
      if (mounted && at.startsWith('service:')) await _openService(at.substring(8));
    });
  }

  Future<void> _pickDefault(DefaultKind kind, List<ServiceChoice> all, String now) async {
    final id = await showModalBottomSheet<String>(
      context: context,
      showDragHandle: true,
      isScrollControlled: true,
      builder: (c) => SafeArea(
        child: SingleChildScrollView(
          child: RadioGroup<String>(
            groupValue: all.any((x) => x.id == now) ? now : '',
            onChanged: (v) => Navigator.pop(c, v),
            child: Column(mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.start, children: [
              Padding(
                padding: const EdgeInsets.fromLTRB(20, 0, 20, 8),
                child: Text(kind.title, style: Theme.of(c).textTheme.titleMedium?.copyWith(fontWeight: FontWeight.w800)),
              ),
              for (final x in all) RadioListTile<String>(value: x.id, title: Text(x.name)),
            ]),
          ),
        ),
      ),
    );
    if (id == null || id == now) return;
    await _do(() async {
      await HaleyDefaultServices.instance.choose(kind, id);
      return null;
    });
  }

  Widget _default(DefaultKind kind) {
    final (all, kept) = _defaults[kind]!;
    final now = all.where((c) => c.id == kept).firstOrNull ?? all.where((c) => c.id.isEmpty).firstOrNull;
    return HaleyRow(
      mark: switch (kind) {
        DefaultKind.message => Icons.chat_bubble_outline_rounded,
        DefaultKind.email => Icons.mail_outline_rounded,
        DefaultKind.search => Icons.search_rounded,
        DefaultKind.news => Icons.newspaper_rounded,
        DefaultKind.maps => Icons.map_outlined,
        DefaultKind.music => Icons.music_note_rounded,
      },
      title: kind.title,
      detail: now?.name ?? 'None connected yet',
      control: all.where((c) => c.id != now?.id).isEmpty ? null : HaleyButton('Change', _busy ? null : () => _pickDefault(kind, all, kept)),
    );
  }

  Future<void> _do(Future<String?> Function() job) async {
    setState(() => _busy = true);
    final said = await job();
    if (!mounted) return;
    setState(() => _busy = false);
    if (said != null) ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(said)));
    await _load();
  }

  Future<void> _openService(String id) async {
    await showHaleyServiceSheet(context, id);
    await _load();
  }

  Future<void> _openSetup(Connection c) async {
    await Navigator.of(context).push<void>(MaterialPageRoute(
        builder: (_) => c.page == 'vault' ? const HaleyModelVaultScreen() : const HaleyModelChoicesScreen()));
    await _load();
  }

  Future<void> _signIn(Connection c) async {
    final a = c.account, service = a?.service ?? c.service!;
    if (service != AccountService.mail) {
      return _do(() => _of.accounts.connect(service, again: a, addOther: (email) async =>
          mounted &&
          (await showDialog<bool>(
                context: context,
                builder: (c) => AlertDialog(
                  title: const Text('That is a different account'),
                  content: Text('You signed in as $email, not ${a!.email}. Add $email as well?'),
                  actions: [
                    TextButton(onPressed: () => Navigator.pop(c, false), child: const Text('No')),
                    FilledButton(onPressed: () => Navigator.pop(c, true), child: const Text('Add it')),
                  ],
                ),
              ) ??
              false)));
    }
    final email = TextEditingController(text: a?.email), password = TextEditingController();
    final go = await showDialog<bool>(
      context: context,
      builder: (c) => AlertDialog(
        title: const Text('Sign in to email'),
        content: Column(mainAxisSize: MainAxisSize.min, children: [
          TextField(
            controller: email,
            keyboardType: TextInputType.emailAddress,
            autofillHints: const [AutofillHints.email],
            decoration: const InputDecoration(labelText: 'Email address'),
          ),
          const SizedBox(height: 12),
          TextField(
            controller: password,
            obscureText: true,
            autofillHints: const [AutofillHints.password],
            decoration: const InputDecoration(labelText: 'Password'),
          ),
        ]),
        actions: [
          TextButton(onPressed: () => Navigator.pop(c, false), child: const Text('Cancel')),
          FilledButton(onPressed: () => Navigator.pop(c, true), child: const Text('Sign in')),
        ],
      ),
    );
    final address = email.text.trim(), secret = password.text;
    email.dispose();
    password.dispose();
    if (go == true) await _do(() => _of.accounts.connectMail(address, secret));
  }

  Future<void> _disconnect(ConnectedAccount a) async {
    final go = await showDialog<bool>(
      context: context,
      builder: (c) => AlertDialog(
        title: Text('Disconnect ${a.email}?'),
        content: const Text('Haley forgets its sign-in on this phone. Nothing in the account is deleted.'),
        actions: [
          TextButton(onPressed: () => Navigator.pop(c, false), child: const Text('Cancel')),
          FilledButton(onPressed: () => Navigator.pop(c, true), child: const Text('Disconnect')),
        ],
      ),
    );
    if (go == true) await _do(() => _of.accounts.disconnect(a));
  }

  Future<void> _addService([Connection? again]) async {
    await showHaleyConnectorSheet(context, again: again?.connector, connectors: _of.connectors);
    await _load();
  }

  Future<void> _forget(Connection c) async {
    final go = await showDialog<bool>(
      context: context,
      builder: (d) => AlertDialog(
        title: Text('Disconnect ${c.name}?'),
        content: Text('Haley forgets its sign-in on this phone and asks ${c.detail} to cancel it. Nothing there is deleted.'),
        actions: [
          TextButton(onPressed: () => Navigator.pop(d, false), child: const Text('Cancel')),
          FilledButton(onPressed: () => Navigator.pop(d, true), child: const Text('Disconnect')),
        ],
      ),
    );
    if (go == true) {
      await _do(() async {
        final told = await _of.connectors.forget(c.connector!.id);
        return '${c.name} is disconnected here.${told ? ' It cancelled the sign-in too.' : ''}';
      });
    }
  }

  Future<void> _allowReader() async {
    await (widget.allowReader?.call() ?? PermissionManagerService.instance.requestPermission(AppPermissionType.notificationListener));
    await _load();
  }

  Future<void> _allowControl() async {
    await (widget.allowControl?.call() ?? PermissionManagerService.instance.requestPermission(AppPermissionType.accessibility));
    await _load();
  }

  // ---- drawing

  IconData _icon(Connection c) => switch (c.id) {
        'add:google' => Icons.account_circle_outlined,
        'add:microsoft' => Icons.account_circle_outlined,
        'service:home' => Icons.home_outlined,
        'service:telegram' => Icons.send_outlined,
        'extra:voice' => Icons.record_voice_over_outlined,
        'extra:models' => Icons.download_outlined,
        'lookup:weather' => Icons.wb_sunny_outlined,
        'lookup:googlenews' || 'lookup:bingnews' => Icons.newspaper_rounded,
        'lookup:places' => Icons.place_outlined,
        'lookup:routes' => Icons.route_outlined,
        'lookup:area' => Icons.my_location_rounded,
        'lookup:songs' => Icons.music_note_rounded,
        'lookup:flights' => Icons.flight_rounded,
        'lookup:space' => Icons.public_rounded,
        'lookup:prices' => Icons.show_chart_rounded,
        _ when c.kind == ConnectionKind.lookup => Icons.search_rounded,
        'extra:ai' => Icons.auto_awesome_outlined,
        _ when c.kind == ConnectionKind.connector => Icons.extension_outlined,
        _ => c.kind == ConnectionKind.chatApp ? Icons.chat_bubble_outline_rounded : Icons.mail_outline_rounded,
      };

  /// The one button that moves this connection on, or null.
  Widget? _action(Connection c) {
    final (label, tap) = switch (c) {
      Connection(setup: final id?, :final state) => (
          switch (state) { ConnectionState.notConnected => 'Connect', ConnectionState.needsKey => 'New key', _ => 'Change' },
          () => _openService(id)
        ),
      Connection(kind: ConnectionKind.extra, page: 'vault' || 'ai') => ('Open', () => _openSetup(c)),
      Connection(state: ConnectionState.needsPermission, app: null) => ('Allow', _allowReader),
      Connection(state: ConnectionState.needsSignIn, connector: _?) => ('Sign in again', () => _addService(c)),
      Connection(state: ConnectionState.needsSignIn) => ('Sign in again', () => _signIn(c)),
      Connection(state: ConnectionState.notConnected) => ('Connect', () => _signIn(c)),
      Connection(state: ConnectionState.off, app: final app?) when _list!.chatsOn => ('Turn on', () => _do(() => _of.turnOn(app))),
      _ => (null, null),
    };
    if (label == null) return null;
    // A build without this service's registration can't open its page.
    final ready = c.service == null || (AccountProvider.of(c.service!)?.ready ?? true);
    return HaleyButton(ready ? label : 'Not in this build', _busy || !ready ? null : tap);
  }

  Widget _row(Connection c, ThemeData t) {
    final action = _action(c), l = _list!, app = c.app;
    final plain = c.account == null && app == null && c.lookup == null && c.can.isEmpty;
    // The button for an app that is off shows without opening the row.
    final shows = plain || (app != null && c.state == ConnectionState.off);
    final row = HaleyRow(
        key: PageStorageKey(c.id),
        open: c.id == widget.at,
        mark: _icon(c),
        tint: c.state.tint(t),
        title: c.name,
        state: c.state.mark,
        detail: c.detail,
        control: shows ? action : null,
        more: plain ? const [] : [
          if (c.can.isNotEmpty) _note(c.can),
          if (c.leaves.isNotEmpty) _note('Leaves the phone: ${c.leaves}.'),
          if (c.lookup case final look?)
            _switch('Haley may use it', HaleyLookups.on(look.id), (v) => _do(() async {
                  await SettingsService.instance.setServiceOn(look.id, v);
                  return null;
                })),
          if (c.page == 'voice') ...[
            _switch('Speak with an online voice', SettingsService.instance.onlineVoiceSelected, l.online ? (v) => _do(() async {
                  await SettingsService.instance.setOnlineVoiceSelected(v);
                  return null;
                }) : null),
            Padding(
              padding: const EdgeInsets.only(top: 4, right: HaleyGrid.edge),
              child: DropdownButtonFormField<String>(
                initialValue: EdgeTtsService.voices.any((v) => v.$1 == SettingsService.instance.jarvisNeuralVoice) ? SettingsService.instance.jarvisNeuralVoice : null,
                isExpanded: true,
                decoration: const InputDecoration(labelText: 'Voice', isDense: true),
                items: [for (final (id, name) in EdgeTtsService.voices) DropdownMenuItem(value: id, child: Text(name, overflow: TextOverflow.ellipsis))],
                onChanged: _busy || !l.online ? null : (v) => _do(() async {
                      await SettingsService.instance.setJarvisNeuralVoice(v!);
                      return null;
                    }),
              ),
            ),
          ],
          if (c.connector case final k?)
            _switch('Haley may use it', k.on, l.accountsOn && l.online ? (v) => _do(() async {
                  await _of.connectors.turn(k.id, v);
                  return null;
                }) : null),
          if (app != null) ...[
            _switch('Read its messages', app.read, _list!.chatsOn ? (v) => _do(() async {
                  return HaleyChatReply.notKept(await _of.chats.setApp(app.package, read: v));
                }) : null),
            _switch('Reply after my yes', app.reply, _list!.chatsOn ? (v) => _do(() async {
                  return HaleyChatReply.notKept(await _of.chats.setApp(app.package, reply: v));
                }) : null),
            _switch('Send new messages by screen', app.hands, _list!.chatsOn ? (v) => _do(() async {
                  return HaleyChatReply.notKept(await _of.chats.setApp(app.package, hands: v));
                }) : null),
            _note('After your yes, Haley opens the chat, types and presses Send. She checks the name first, but a chat that '
                'changes at that moment could get the message.'),
            if (app.hands && !_list!.control) _wide('Allow screen control', _allowControl),
            _note('If you use two accounts in this app, a message could go from the other one.'),
            // After its first reply: the answer she asks for aloud, and the way to change it.
            if (app.reply && (app.tried || app.astray))
              _switch('Its replies reach the right chat', !app.astray, _list!.chatsOn ? (v) => _do(() async {
                    return HaleyChatReply.notKept(await _of.chats.setApp(app.package, astray: !v));
                  }) : null),
          ],
          if (app == null && action != null || c.connector != null || c.account != null)
            Padding(
              padding: const EdgeInsets.only(top: 8, right: HaleyGrid.edge),
              child: Wrap(spacing: 8, runSpacing: 8, children: [
                if (app == null) ?action,
                if (c.connector != null) HaleyButton('Disconnect', _busy ? null : () => _forget(c)),
                if (c.account case final a?) HaleyButton('Disconnect', _busy ? null : () => _disconnect(a)),
              ]),
            ),
        ],
    );
    return c.id == widget.at ? KeyedSubtree(key: _there, child: row) : row;
  }

  Widget _note(String text) => Padding(padding: const EdgeInsets.only(top: 4, right: HaleyGrid.edge), child: HaleySmall(text));

  Widget _switch(String title, bool value, ValueChanged<bool>? onChanged) => HaleySwitchRow(title, value, _busy ? null : onChanged);

  /// A button that stands on its own line: adding something, or showing more of a list.
  Widget _wide(String label, VoidCallback tap, {IconData? icon}) => Align(
        alignment: Alignment.centerLeft,
        child: Padding(
          padding: const EdgeInsets.symmetric(horizontal: 4, vertical: 4),
          child: TextButton.icon(onPressed: _busy ? null : tap, icon: icon == null ? null : Icon(icon, size: 20), label: Text(label)),
        ),
      );

  Widget _group(String title, String about, {bool? on, ValueChanged<bool>? onChanged, required List<Widget> rows}) => HaleyGroup(
        title: title,
        about: about,
        control: on == null ? null : Semantics(label: title, child: Switch(value: on, onChanged: _busy ? null : onChanged)),
        rows: rows,
      );

  /// Another account with a service that has one already.
  static const _others = {
    AccountService.google: Connection(id: 'another:google', kind: ConnectionKind.account, name: 'Google', state: ConnectionState.notConnected, service: AccountService.google),
    AccountService.microsoft: Connection(id: 'another:microsoft', kind: ConnectionKind.account, name: 'Microsoft', state: ConnectionState.notConnected, service: AccountService.microsoft),
  };

  @override
  Widget build(BuildContext context) {
    final t = Theme.of(context);
    final l = _list;
    if (l == null) {
      return Card(
        child: ListTile(
          title: const Text('Connected accounts'),
          subtitle: Text(_failed ? 'I could not read them just now.' : 'Checking...'),
          trailing: _failed ? TextButton(onPressed: _load, child: const Text('Try again')) : null,
        ),
      );
    }
    final find = _find.trim().toLowerCase();
    bool shown(Connection c) => find.isEmpty || '${c.name} ${c.detail}'.toLowerCase().contains(find);
    final all = [for (final c in l.all) if (c.kind != ConnectionKind.ai && shown(c)) c];
    const asks = ConnectionStanding.asks;
    final noReader = l.needsReader;
    final owner = [
      for (final c in all) if (asks(c)) c,
      if (noReader && find.isEmpty)
        const Connection(id: 'reader', kind: ConnectionKind.chatApp, name: 'Chat apps', state: ConnectionState.needsPermission,
            detail: 'Haley needs notification access to read and answer them'),
    ];
    List<Connection> of(ConnectionKind k) => [for (final c in all) if (c.kind == k && !asks(c)) c];
    final chats = of(ConnectionKind.chatApp);
    final likely = [for (final c in chats) if (c.app!.sure) c], maybe = [for (final c in chats) if (!c.app!.sure) c];
    final settings = of(ConnectionKind.setting), lookups = of(ConnectionKind.lookup), accounts = of(ConnectionKind.account), extras = of(ConnectionKind.extra), connectors = of(ConnectionKind.connector);
    // Its switch covers every Google account, so it stands once, under the first.
    final google = accounts.where((c) => c.account?.service == AccountService.google).firstOrNull?.id;
    List<Connection> looks(LookupGroup g) => [for (final c in lookups) if (c.lookup!.group == g) c];
    final media = [for (final c in extras) if (c.page == 'voice') c, ...looks(LookupGroup.media)];
    final others = [...settings, for (final c in extras) if (c.page != 'voice') c, ...looks(LookupGroup.other)];
    final anyChat = l.all.any((c) => c.kind == ConnectionKind.chatApp);

    return Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
          Card(
            margin: EdgeInsets.zero,
            clipBehavior: Clip.antiAlias,
            child: Column(children: [
              HaleyRow(
                mark: Icons.hub_outlined,
                tint: l.waiting > 0 ? Colors.amber : null,
                title: l.standing,
                detail: 'Every outside service Haley uses, and what each one may do.',
              ),
              const Divider(height: 1, indent: HaleyGrid.edge, endIndent: HaleyGrid.edge),
              HaleyRow(
                mark: Icons.add_rounded,
                title: 'Connect another service',
                detail: l.online && l.accountsOn ? 'Find it by name, or use its address' : 'Needs ${[if (!l.online) 'online features', if (!l.accountsOn) 'online accounts'].join(' and ')} on',
                control: HaleyButton(l.online && l.accountsOn ? 'Connect' : 'Turn on', _busy
                    ? null
                    : l.online && l.accountsOn
                        ? _addService
                        : () => _do(() async {
                              if (!l.online) await SettingsService.instance.setOnlineAllowed(true);
                              if (!l.accountsOn) await _of.accounts.setOn(true);
                              return null;
                            })),
              ),
            ]),
          ),
          if (l.all.length > 8)
            Padding(
              padding: const EdgeInsets.only(top: 12),
              child: TextField(
                onChanged: (s) => setState(() => _find = s),
                decoration: const InputDecoration(isDense: true, prefixIcon: Icon(Icons.search_rounded, size: 20), hintText: 'Find an app or account'),
              ),
            ),
          const SizedBox(height: 20),
          if (all.isEmpty) HaleySmall('Nothing here is called "${_find.trim()}".'),
          if (owner.isNotEmpty) _group('Needs you', '', rows: [for (final c in owner) _row(c, t)]),
          if (find.isEmpty && _defaults.isNotEmpty)
            HaleyGroup(title: 'Default services', about: 'Used when you name none. Naming one always wins.', rows: [for (final k in DefaultKind.values) _default(k)]),
          if (find.isEmpty || accounts.isNotEmpty || connectors.isNotEmpty)
            _group(
                'Online accounts',
                l.accountsOn && !l.online
                    ? 'Online features are off, so Haley reaches none of these.'
                    : 'You sign in on each service\'s own page. Sign-ins stay locked on this phone. Sending and uploading wait for your yes.',
                on: l.accountsOn,
                onChanged: (v) => _do(() async {
                      await _of.accounts.setOn(v);
                      return null;
                    }),
                rows: [
                  for (final c in accounts)
                    if (l.accountsOn || c.account != null) ...[
                      _row(c, t),
                      if (c.id == google) HaleyAccountModelSwitch(key: ValueKey([for (final c in l.all) if (c.account != null || c.kind == ConnectionKind.ai) '${c.id} ${c.state.name} ${c.detail}'].join('|'))),
                    ],
                  for (final c in connectors) _row(c, t),
                  if (l.accountsOn && l.online && find.isEmpty)
                    for (final MapEntry(key: service, value: c) in _others.entries)
                      if (l.all.any((c) => c.account?.service == service))
                        _wide('Connect another ${c.name} account', () => _signIn(c), icon: Icons.person_add_alt_rounded),
                ]),
          if (looks(LookupGroup.search) case final found when found.isNotEmpty)
            _group('Search and maps', 'No account needed. Open one to see what it is sent, or to turn it off.', rows: [for (final c in found) _row(c, t)]),
          if (media.isNotEmpty) _group('Voices and media', '', rows: [for (final c in media) _row(c, t)]),
          if (anyChat && (find.isEmpty || chats.isNotEmpty))
            _group(
                'Chat apps',
                'Haley reads new messages from their notifications and replies after your yes, only while the phone is unlocked. '
                    'Android\'s notification access covers every app; she uses only the ones you turn on here.',
                on: l.chatsOn,
                onChanged: (v) => _do(() async {
                      await _of.chats.setOn(v);
                      return null;
                    }),
                rows: [
                  for (final c in likely) _row(c, t),
                  if (maybe.isNotEmpty && find.isEmpty)
                    _wide(_more ? 'Fewer apps' : 'More apps that may have messages (${maybe.length})', () => setState(() => _more = !_more),
                        icon: _more ? Icons.expand_less_rounded : Icons.expand_more_rounded),
                  if (_more || find.isNotEmpty) for (final c in maybe) _row(c, t),
                ]),
          if (others.isNotEmpty) _group('Other services', '', rows: [for (final c in others) _row(c, t)]),
        ]);
  }
}
