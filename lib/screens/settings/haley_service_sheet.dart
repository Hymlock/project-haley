import 'package:flutter/material.dart';

import '../../services/haley_service_setup.dart';
import '../../services/settings_service.dart';
import '../../services/smart_home_service.dart';
import '../../services/telegram_service.dart';
import '../../theme/haley_look.dart';

/// The one form for a service that takes a key or an address: try it, keep it, use it, let it
/// go. Opened from Connected accounts, the settings cards and the first-run guide.
Future<void> showHaleyServiceSheet(BuildContext context, String id) => showModalBottomSheet<void>(
      context: context,
      isScrollControlled: true,
      showDragHandle: true,
      builder: (_) => _ServiceSheet(id),
    );

class _ServiceSheet extends StatefulWidget {
  const _ServiceSheet(this.id);
  final String id;

  @override
  State<_ServiceSheet> createState() => _ServiceSheetState();
}

class _ServiceSheetState extends State<_ServiceSheet> {
  final _s = SettingsService.instance;
  final _setup = HaleyServiceSetup.instance;
  final _address = TextEditingController(), _key = TextEditingController(), _model = TextEditingController();
  late final _device = TextEditingController(text: _s.smartHomeDefaultEntity), _chats = TextEditingController(text: _s.telegramAllowedChats.join(', '));
  bool _busy = false, _hidden = true;
  String? _said;
  List<String> _models = const [];

  String get _id => widget.id;
  bool get _ai => SettingsService.providers.containsKey(_id);

  @override
  void initState() {
    super.initState();
    _address.text = _setup.address(_id);
    if (_ai) _model.text = _s.choiceFor(_id).model;
    _setup.loaded().then((_) {
      if (mounted) setState(() {});
    });
  }

  @override
  void dispose() {
    _address.dispose();
    _key.dispose();
    _model.dispose();
    _device.dispose();
    _chats.dispose();
    super.dispose();
  }

  Future<void> _do(Future<String?> Function() job) async {
    setState(() => _busy = true);
    String? said;
    try {
      said = await job();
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

  Future<String?> _connect() async {
    final r = await _setup.connect(_id, address: _address.text, key: _key.text);
    if (r.kept) {
      _key.clear();
      _address.text = _setup.address(_id);
      _models = r.models;
      if (_ai) _model.text = _s.choiceFor(_id).model;
    }
    return r.said;
  }

  Future<void> _useModel(String model) async {
    _model.text = model.trim();
    await _s.setChoice(_id, baseUrl: _s.choiceFor(_id).baseUrl, model: model);
  }

  Future<void> _disconnect() async {
    final go = await showDialog<bool>(
      context: context,
      builder: (c) => AlertDialog(
        title: Text('Disconnect ${_setup.label(_id)}?'),
        content: const Text('Haley forgets its key and address on this phone. Nothing at the service is changed.'),
        actions: [
          TextButton(onPressed: () => Navigator.pop(c, false), child: const Text('Cancel')),
          FilledButton(onPressed: () => Navigator.pop(c, true), child: const Text('Disconnect')),
        ],
      ),
    );
    if (go != true) return;
    await _do(() => _setup.disconnect(_id));
    if (mounted && _said == null) Navigator.of(context).pop();
  }

  List<Widget> _homeParts() {
    final hub = SmartHomeService.instance;
    return [
      _switch('Let Haley control it', 'Lights, switches and scenes', _s.smartHomeEnabled, _s.setSmartHomeEnabled),
      _switch('Live updates', hub.live ? '${hub.entities.length} devices kept up to date' : 'Keeps device states current while Haley runs', _s.smartHomeLive, (v) async {
        await _s.setSmartHomeLive(v);
        v ? await hub.startLive() : await hub.stopLive();
      }),
      const SizedBox(height: 8),
      TextField(
        controller: _device,
        autocorrect: false,
        decoration: const InputDecoration(labelText: 'Usual device', hintText: 'light.living_room', helperText: 'The one meant when you name none'),
        onChanged: _s.setSmartHomeDefaultEntity,
      ),
      const SizedBox(height: 10),
      Row(children: [
        for (final on in const [true, false]) ...[
          if (!on) const SizedBox(width: 8),
          Expanded(
            child: OutlinedButton(
              onPressed: _busy ? null : () => _do(() async {
                    final done = on ? await hub.turnOn() : await hub.turnOff();
                    return done ? 'Turned it ${on ? 'on' : 'off'}.' : 'It did not answer${hub.lastError == null ? '' : ': ${hub.lastError}'}.';
                  }),
              child: Text(on ? 'Try it on' : 'Try it off'),
            ),
          ),
        ],
      ]),
    ];
  }

  /// The paired chat, or the way to pair one.
  Widget _pairing() {
    final owner = _s.telegramOwnerChatId, code = TelegramService.instance.pairingCode;
    Widget tile(String title, String about, [List<Widget> buttons = const []]) => Padding(
          padding: const EdgeInsets.symmetric(vertical: 6),
          child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
            ListTile(contentPadding: EdgeInsets.zero, title: Text(title), subtitle: Text(about)),
            if (buttons.isNotEmpty) Wrap(spacing: 8, children: buttons),
          ]),
        );
    Widget button(String label, Future<String?> Function() job) => OutlinedButton(onPressed: _busy ? null : () => _do(job), child: Text(label));
    final unpair = button('Unpair', () async {
      await _s.setTelegramOwnerChatId('');
      return 'That chat is no longer paired.';
    });
    if (code != null) {
      return tile('Your code: ${code.substring(0, 3)} ${code.substring(3)}', 'Send it to your bot in Telegram within ten minutes. It works once.', [
        button('Stop pairing', () async {
          TelegramService.instance.endPairing();
          return null;
        }),
      ]);
    }
    if (owner.isEmpty) {
      return tile('Not paired yet', 'Haley shows a code, and you send it to your bot', [button('Pair a chat', _pair)]);
    }
    if (!_s.telegramOwnerChecked) {
      // With a list of chats, only the listed ones get in: a yes here lets this one in again.
      final inNow = _s.telegramAllowedChats.isEmpty || _s.telegramAllowedChats.contains(owner);
      return tile('Is chat $owner yours?', 'It was the first to write to your bot, before Haley used codes. '
          '${inNow ? 'It can send her requests.' : 'It is not on your list of chats, so it cannot send her requests now.'}', [
        button(inNow ? 'Yes, keep it' : 'Yes, let it in', () async {
          await _s.setTelegramOwnerChecked();
          return inNow ? 'Kept.' : 'That chat can send her requests now.';
        }),
        unpair,
      ]);
    }
    return tile('Paired with your chat', 'Chat $owner', [unpair]);
  }

  Future<String?> _pair() async {
    if (_s.telegramToken.isEmpty) return 'Connect your bot first, with its token above.';
    if (!_s.onlineAllowed) return 'Turn on online features first. Telegram needs them.';
    // A new pairing starts without the pictures; the switch is right below the code.
    if (_s.telegramScreenAfter == null && _s.telegramAllowedChats.isEmpty) await _s.setTelegramScreenAfter(false);
    await _s.setTelegramEnabled(true);
    await TelegramService.instance.start();
    TelegramService.instance.startPairing();
    return 'Send the code to your bot. You can choose below whether she also sends a picture of the screen after each task.';
  }

  List<Widget> _telegramParts() {
    final owner = _s.telegramOwnerChatId;
    return [
      ListenableBuilder(listenable: Listenable.merge([TelegramService.instance, _s]), builder: (_, _) => _switch(
          'Take requests from it',
          !_s.onlineAllowed ? 'Needs online features'
              : 'From the chats paired with your bot, while Haley is open or in the background.'
                  '${!_s.telegramEnabled ? '' : TelegramService.instance.isRunning ? ' Listening now.' : ' Not listening.'}',
          _s.telegramEnabled, (v) async {
        await _s.setTelegramEnabled(v);
        v ? await TelegramService.instance.start() : TelegramService.instance.stop();
      })),
      ListenableBuilder(listenable: Listenable.merge([TelegramService.instance, _s]), builder: (_, _) => _pairing()),
      _switch('Send a picture of the screen after each task', 'You can always ask for one with /screenshot', _s.telegramScreenAfter ?? owner.isNotEmpty || _s.telegramAllowedChats.isNotEmpty, _s.setTelegramScreenAfter),
      TextField(
        controller: _chats,
        autocorrect: false,
        decoration: const InputDecoration(labelText: 'Other chats allowed', helperText: 'Chat numbers, with commas between'),
      ),
      const SizedBox(height: 8),
      OutlinedButton(
        onPressed: _busy ? null : () => _do(() async {
              await _s.setTelegramAllowedChats([for (final c in _chats.text.split(RegExp(r'[,\s]+'))) if (c.isNotEmpty) c]);
              if (_s.telegramEnabled) await TelegramService.instance.restart();
              return 'Saved.';
            }),
        child: const Text('Save chats'),
      ),
    ];
  }

  Widget _switch(String title, String about, bool value, Future<void> Function(bool) onChanged) => SwitchListTile(
        contentPadding: EdgeInsets.zero,
        title: Text(title),
        subtitle: Text(about),
        value: value,
        onChanged: _busy ? null : (v) => _do(() async {
              await onChanged(v);
              return null;
            }),
      );

  @override
  Widget build(BuildContext context) {
    final t = Theme.of(context);
    final isSet = _setup.isSet(_id), hasKey = _setup.hasKey(_id);
    final secret = _id == HaleyServiceSetup.home || _id == HaleyServiceSetup.telegram ? 'token' : 'key';
    return SafeArea(
      child: SingleChildScrollView(
        padding: EdgeInsets.fromLTRB(20, 0, 20, 20 + MediaQuery.viewInsetsOf(context).bottom),
        child: Column(crossAxisAlignment: CrossAxisAlignment.start, mainAxisSize: MainAxisSize.min, children: [
          Text(_setup.label(_id), style: t.textTheme.titleMedium?.copyWith(fontWeight: FontWeight.w800)),
          const SizedBox(height: 4),
          Text('Leaves the phone: ${_setup.leaves(_id)}.', style: t.textTheme.bodySmall?.copyWith(color: t.colorScheme.onSurfaceVariant)),
          if (_setup.hasAddress(_id)) ...[
            const SizedBox(height: 14),
            TextField(
              controller: _address,
              keyboardType: TextInputType.url,
              autocorrect: false,
              decoration: InputDecoration(
                labelText: 'Address',
                hintText: _id == HaleyServiceSetup.home ? 'http://homeassistant.local:8123' : _id == 'ollama' ? 'http://127.0.0.1:11434/v1' : 'https://api.example.com/v1',
              ),
            ),
          ],
          if (_id != 'ollama') ...[
            const SizedBox(height: 12),
            TextField(
              controller: _key,
              obscureText: _hidden,
              autocorrect: false,
              enableSuggestions: false,
              decoration: InputDecoration(
                labelText: hasKey ? 'New $secret (one is saved, locked on this phone)' : 'Your $secret',
                helperText: _id == HaleyServiceSetup.telegram ? 'From @BotFather in Telegram' : _id == HaleyServiceSetup.home ? 'A long-lived token from your Home Assistant profile' : _id == 'custom' ? 'If it needs none, type any word' : null,
                suffixIcon: IconButton(
                  tooltip: _hidden ? 'Show' : 'Hide',
                  icon: Icon(_hidden ? Icons.visibility_outlined : Icons.visibility_off_outlined, size: 20),
                  onPressed: () => setState(() => _hidden = !_hidden),
                ),
              ),
            ),
          ],
          const SizedBox(height: 14),
          SizedBox(
            width: double.infinity,
            child: FilledButton(onPressed: _busy ? null : () => _do(_connect), child: Text(_busy ? 'Checking...' : isSet ? 'Save and check' : 'Connect')),
          ),
          if (_said case final said?)
            Padding(padding: const EdgeInsets.only(top: 10), child: Semantics(liveRegion: true, child: Text(said))),
          if (_ai && isSet) ...[
            const SizedBox(height: 14),
            if (_models.isNotEmpty)
              DropdownMenu<String>(
                key: ValueKey(_models.length),
                expandedInsets: EdgeInsets.zero,
                enableFilter: true,
                requestFocusOnTap: true,
                menuHeight: 280,
                label: const Text('Model'),
                initialSelection: _models.contains(_model.text) ? _model.text : null,
                dropdownMenuEntries: [for (final m in _models) DropdownMenuEntry(value: m, label: m)],
                onSelected: (m) {
                  if (m != null) _do(() async {
                    await _useModel(m);
                    return 'It will use $m.';
                  });
                },
              )
            else
              TextField(
                controller: _model,
                autocorrect: false,
                decoration: const InputDecoration(labelText: 'Model', helperText: 'Check it to pick from a list'),
                // Typed letter by letter: kept without touching the field.
                onChanged: (m) => _s.setChoice(_id, baseUrl: _s.choiceFor(_id).baseUrl, model: m),
              ),
            const SizedBox(height: 6),
            if (_s.provider == _id)
              ListTile(contentPadding: EdgeInsets.zero, leading: Icon(Icons.check_circle_rounded, color: Colors.green.ink(context)), title: Text('Your main online model'))
            else
              TextButton(
                onPressed: _busy
                    ? null
                    : () => _do(() async {
                          await _s.setProvider(_id);
                          return '${_setup.label(_id)} is your main online model now.';
                        }),
                child: const Text('Use as main online model'),
              ),
          ],
          if (isSet && _id == HaleyServiceSetup.home) ..._homeParts(),
          if (isSet && _id == HaleyServiceSetup.telegram) ..._telegramParts(),
          if (isSet)
            TextButton(onPressed: _busy ? null : _disconnect, child: const Text('Disconnect')),
        ]),
      ),
    );
  }
}
