import 'package:flutter/material.dart';

import '../../services/haley_model_vault.dart';
import '../../services/haley_owner_check.dart';
import '../../services/haley_voice_id.dart';

/// Permissions: ask for the owner's fingerprint, face or screen lock before the few things that are
/// hard to take back.
class HaleyOwnerCheckTile extends StatefulWidget {
  const HaleyOwnerCheckTile({super.key, this.check});
  final HaleyOwnerCheck? check;

  @override
  State<HaleyOwnerCheckTile> createState() => _HaleyOwnerCheckTileState();
}

class _HaleyOwnerCheckTileState extends State<HaleyOwnerCheckTile> {
  late final HaleyOwnerCheck _check = widget.check ?? HaleyOwnerCheck.instance;
  bool _on = false, _busy = false, _twice = false, _allow = false, _own = false;
  VoiceIdStatus _voice = (available: false, on: false, model: false, learned: false, known: 0, need: 6, storageIssue: false);

  @override
  void initState() {
    super.initState();
    _load();
  }

  Future<void> _load() async {
    final (on, twice, allow, own) = (await _check.on(), await _check.twice(), await _check.allows(), await _check.ownCopy());
    final voice = await HaleyVoiceId.instance.status();
    if (mounted) setState(() { _voice = voice; _on = on; _twice = twice; _allow = allow; _own = own; });
  }

  @override
  Widget build(BuildContext context) => Column(mainAxisSize: MainAxisSize.min, children: [
        _main(context),
        SwitchListTile(
          title: const Text('Know my voice'),
          subtitle: Text(switch (_voice) {
            (available: false, on: _, model: _, learned: _, known: _, need: _, storageIssue: _) =>
              'Voice identification is not available in this build.',
            (available: true, on: _, model: _, learned: _, known: _, need: _, storageIssue: true) =>
              'Haley could not verify the saved voice profile. It is not being used. You can forget it and start again.',
            (available: true, on: true, model: false, learned: _, known: _, need: _, storageIssue: false) =>
              'On, but its model (30 MB) is not on the phone yet. Model Vault shows the download.',
            (available: true, on: true, model: _, learned: true, known: _, need: _, storageIssue: false) =>
              'On. Haley knows your voice. When somebody else asks for your messages, accounts, files or calendar, Android checks it is you first.',
            (available: true, on: true, model: _, learned: _, known: final k, need: final n, storageIssue: false) =>
              'On. Learning your voice from what you ask: ${k < n ? '$k of $n requests so far' : 'a few more requests to be sure'}. Until then nothing is held back.',
            _ => 'Off: anybody near your phone can ask. On: Haley learns your voice by herself from your requests, and when another voice asks '
                'for your messages, accounts, files or calendar, Android checks it is you first. It stays on this phone. '
                'Turning it on downloads a 30 MB model.',
          }),
          value: _voice.on,
          onChanged: _busy || (!_voice.available && !_voice.on) ? null : (on) => _set(context, () => _knowVoice(on)),
        ),
        if (_voice.storageIssue || (_voice.on && _voice.known > 0))
          Align(
            alignment: AlignmentDirectional.centerStart,
            child: Padding(
              padding: const EdgeInsets.symmetric(horizontal: 8),
              child: TextButton(
                onPressed: _busy ? null : () => _set(context, HaleyVoiceId.instance.forget),
                child: Text(_voice.on ? 'Forget my voice and learn it again' : 'Forget my saved voice'),
              ),
            ),
          ),
        SwitchListTile(
          title: const Text('Buy by saying it twice'),
          subtitle: const Text('Off: your phone asks for its PIN, pattern, fingerprint or face before Haley presses anything that buys or pays. '
              'On: saying it a second time is enough. A purchase inside a macro or a task still asks for your lock.'),
          value: _twice,
          onChanged: _busy ? null : (on) => _set(context, () => _check.setFlag(HaleyOwnerCheck.twiceKey, on)),
        ),
        if (_own)
          SwitchListTile(
            title: const Text('Tap Allow for me'),
            subtitle: const Text("Off: Android's permission questions wait for your own tap. On: \"tap Allow\" presses it for you. "
                'Only in your own copy of Haley.'),
            value: _allow,
            onChanged: _busy ? null : (on) => _set(context, () => _check.setFlag(HaleyOwnerCheck.allowKey, on)),
          ),
      ]);

  Future<String?> _knowVoice(bool on) async {
    final why = await HaleyVoiceId.instance.setOn(on);
    if (why != null || !on || _voice.model) return why;
    return ModelVaultService.instance.download(HaleyVoiceId.item);
  }

  Future<void> _set(BuildContext context, Future<String?> Function() change) async {
    final say = ScaffoldMessenger.maybeOf(context);
    setState(() => _busy = true);
    final why = await change();
    if (mounted) setState(() => _busy = false);
    if (why != null) say?.showSnackBar(SnackBar(content: Text(why)));
    await _load();
  }

  Widget _main(BuildContext context) => SwitchListTile(
        title: const Text("Check it's me"),
        subtitle: const Text(
          'Off: your spoken yes is enough. On: Android also asks for your fingerprint, face or screen lock before Haley '
          'unlocks or opens a door, sends a message about money, or erases her whole memory, the sensor record or all her data. '
          'With it on, she can also unlock doors from the wake card. Haley never sees your fingerprint, face or PIN.',
        ),
        value: _on,
        onChanged: _busy
            ? null
            : (on) => _set(context, () => _check.setOn(on)),
      );
}
