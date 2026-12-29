import '../../theme/app_theme.dart';
import 'package:flutter/material.dart';

import '../../services/haley_work.dart';
import '../../services/haley_connectors.dart';

/// Connects a service Haley has no page of her own for: by its name or its address, then its own
/// sign-in, then what it can do. [again]: the one to sign in to again.
Future<void> showHaleyConnectorSheet(BuildContext context, {String name = '', Connector? again, HaleyConnectors? connectors}) => showModalBottomSheet<void>(
      context: context,
      isScrollControlled: true,
      showDragHandle: true,
      builder: (_) => _ConnectorSheet(name, again, connectors ?? HaleyConnectors.instance),
    );

class _ConnectorSheet extends StatefulWidget {
  const _ConnectorSheet(this.name, this.again, this.hub);
  final String name;
  final Connector? again;
  final HaleyConnectors hub;

  @override
  State<_ConnectorSheet> createState() => _ConnectorSheetState();
}

class _ConnectorSheetState extends State<_ConnectorSheet> {
  late final _ask = TextEditingController(text: widget.again == null ? widget.name : '${widget.again!.url}');
  late final _id = TextEditingController(text: widget.again?.door?.clientId.startsWith('https://') ?? true ? '' : widget.again!.door!.clientId);
  HaleyConnectors get _hub => widget.hub;

  bool _busy = false, _needsId = false;
  String? _said;
  List<ConnectorFound>? _found;
  Uri? _url;
  ConnectorDoor? _door;
  ConnectorSelf? _self;
  ConnectorLook? _look; // open to anyone: no sign-in
  Connector? _made;
  List<ConnectorTool> _tools = const [];

  @override
  void initState() {
    super.initState();
    if (_ask.text.isNotEmpty) WidgetsBinding.instance.addPostFrameCallback((_) => _start());
  }

  @override
  void dispose() {
    _ask.dispose();
    _id.dispose();
    super.dispose();
  }

  Future<void> _do(Future<void> Function() job) async {
    setState(() {
      _busy = true;
      _said = null;
    });
    String? said;
    try {
      await HaleyWork.show('Connecting a service', job);
    } on ConnectorStop catch (e) {
      said = e.said;
    } on Object {
      said = 'That did not work. Try again.';
    }
    if (mounted) {
      setState(() {
        _busy = false;
        _said = said;
      });
    }
  }

  Future<void> _start() => _do(() async {
        final t = _ask.text.trim();
        _found = null;
        _url = null;
        _door = null;
        _look = null;
        _needsId = false;
        if (t.isEmpty) return;
        if (t.contains('://') || RegExp(r'^[\w-]+(\.[\w-]+)+(/|$)').hasMatch(t)) return _open(_hub.address(t));
        _found = await _hub.find(t);
      });

  /// Looks at one address: what it offers, or where its sign-in is.
  Future<void> _open(Uri url) async {
    _url = url;
    try {
      _look = await _hub.look(url);
    } on ConnectorStop catch (e) {
      if (e.why != ConnectorTrouble.signIn) rethrow;
      await _findDoor();
    }
  }

  Future<void> _findDoor() async {
    final own = _id.text.trim();
    _self = own.isEmpty ? await ConnectorSelf.load() : null;
    final id = own.isEmpty ? _self?.document : own;
    if (id == null) {
      _needsId = true;
      return;
    }
    try {
      _door = await _hub.door(_url!, clientId: id);
    } on ConnectorStop {
      _needsId = true;
      rethrow;
    }
  }

  Future<void> _connect() => _do(() async {
        if (_look case final look?) {
          _tools = look.tools;
          _made = await _hub.keep(look);
        } else {
          _made = await _hub.signIn(_door!, self: _self);
          _tools = await _hub.actions(_made!);
        }
      });

  @override
  Widget build(BuildContext context) {
    final t = Theme.of(context);
    Widget small(String s) => Text(s, style: t.textTheme.bodySmall?.copyWith(color: t.colorScheme.onSurfaceVariant));
    final made = _made;
    return SafeArea(
      child: Padding(
        padding: EdgeInsets.fromLTRB(20, 0, 20, 20 + MediaQuery.viewInsetsOf(context).bottom),
        child: SingleChildScrollView(
          child: Column(mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.start, children: [
            Text(made != null ? '${made.name} is connected' : widget.again != null ? 'Sign in to ${widget.again!.name} again' : 'Connect a service',
                style: const TextStyle(fontSize: HaleyDesign.title, fontWeight: FontWeight.w800)),
            const SizedBox(height: 6),
            if (made != null) ...[
              small('It offers ${_tools.length} action${_tools.length == 1 ? '' : 's'}${_tools.isEmpty ? '.' : ', such as ${[for (final a in _tools.take(4)) a.title].join(', ')}.'} '
                  'Say "ask ${made.name} to" and what you want. I read each one back before I use it.'),
              const SizedBox(height: 12),
              Align(alignment: Alignment.centerRight, child: FilledButton(onPressed: () => Navigator.pop(context), child: const Text('Done'))),
            ] else ...[
              small('Type its name and I look in the public list of connectors, or paste its connector address.'),
              const SizedBox(height: 10),
              TextField(
                controller: _ask,
                enabled: !_busy,
                textInputAction: TextInputAction.search,
                autocorrect: false,
                onSubmitted: (_) => _start(),
                decoration: InputDecoration(
                  isDense: true, labelText: 'Service or address',
                  suffixIcon: IconButton(tooltip: 'Look', onPressed: _busy ? null : _start, icon: const Icon(Icons.search_rounded)),
                ),
              ),
              if (_busy) const Padding(padding: EdgeInsets.only(top: 14), child: LinearProgressIndicator()),
              if (_said case final s?) Padding(padding: const EdgeInsets.only(top: 12), child: Text(s)),
              if (_found case final found? when _url == null) ...[
                const SizedBox(height: 8),
                if (found.isEmpty) small('I found no connector by that name. If the service has one, paste its address from its own site.'),
                if (found.isNotEmpty) small('Anyone can publish one, so check who runs it.'),
                for (final f in found)
                  ListTile(
                    contentPadding: EdgeInsets.zero,
                    leading: Icon(f.own && HaleyConnectors.sure(found) ? Icons.domain_verification_rounded : Icons.public_rounded, color: f.own && HaleyConnectors.sure(found) ? t.colorScheme.primary : t.colorScheme.onSurfaceVariant),
                    title: Text(f.title),
                    subtitle: small('${!f.own ? 'Someone else\'s, at' : HaleyConnectors.sure(found) ? 'Run from' : 'I can\'t tell who runs it, at'} ${f.url.host}${f.about.isEmpty ? '' : '\n${f.about}'}'),
                    onTap: _busy ? null : () => _do(() => _open(f.url)),
                  ),
              ],
              if (_url case final url? when !_busy) ...[
                const SizedBox(height: 12),
                if (_look case final look?) ...[
                  Text('${look.name} at ${url.host} needs no sign-in and offers ${look.tools.length} actions.'),
                  small('It is a public connector: what you ask of it goes to ${url.host}.'),
                ],
                if (_door case final door?) Text(door.said),
                if (_needsId) ...[
                  small('${url.host} needs an app ID. Make an app on its site, give it the return address http://localhost, and paste its app ID here.'),
                  const SizedBox(height: 8),
                  TextField(
                    controller: _id, autocorrect: false,
                    decoration: InputDecoration(isDense: true, labelText: 'App ID',
                        suffixIcon: IconButton(tooltip: 'Use this app ID', icon: const Icon(Icons.check_rounded), onPressed: () => _do(() async {
                              _needsId = false;
                              await _findDoor();
                            }))),
                  ),
                ],
                if (_look != null || _door != null)
                  Align(
                    alignment: Alignment.centerRight,
                    child: Padding(
                      padding: const EdgeInsets.only(top: 12),
                      child: FilledButton(onPressed: _connect, child: Text(_look != null ? 'Connect' : 'Open its sign-in page')),
                    ),
                  ),
              ],
            ],
          ]),
        ),
      ),
    );
  }
}
