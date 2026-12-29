import 'package:flutter/material.dart';

import '../../services/haley_account_model.dart';
import '../../widgets/haley_rows.dart';

/// Shown right before online models may work on Google content, however that was asked for: what
/// is sent, to whom, and what they may do with it. True when the owner agreed.
Future<bool> showAccountNotice(BuildContext context, {HaleyAccountModel? model}) async {
  final m = model ?? HaleyAccountModel.instance;
  final s = await m.state();
  if (!context.mounted) return false;
  final agreed = await showDialog<bool>(context: context, builder: (_) => _Notice(s));
  if (agreed != true) return false;
  final kept = await m.agree(s, confirmed: true);
  if (!kept && context.mounted) {
    ScaffoldMessenger.maybeOf(context)?.showSnackBar(
        const SnackBar(content: Text('The online model changed meanwhile, so nothing was turned on. Try again.')));
  }
  return kept;
}

class _Notice extends StatefulWidget {
  const _Notice(this.state);
  final AccountModelState state;

  @override
  State<_Notice> createState() => _NoticeState();
}

class _NoticeState extends State<_Notice> {
  bool _confirmed = false;

  @override
  Widget build(BuildContext context) {
    final s = widget.state;
    final refused = s.refused;
    if (refused != null) {
      return AlertDialog(
        title: const Text('This online model cannot be used'),
        content: Text('$refused\n\nYou can change the online model in Settings.'),
        actions: [TextButton(onPressed: () => Navigator.pop(context, false), child: const Text('OK'))],
      );
    }
    final confirm = s.confirm;
    return AlertDialog(
      title: Text('Let ${s.name} work on your Google content?'),
      scrollable: true,
      content: Column(mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.start, children: [
        Text('When you ask for something that needs it, like a summary or a reply, Haley sends your request and the '
            'emails, Drive file or YouTube list it is about to ${s.name} (${s.host}). ${s.name} processes it to write the answer.'),
        const SizedBox(height: 12),
        Text(s.terms?.says ?? 'Haley has not reviewed the terms for ${s.host}.'),
        const SizedBox(height: 12),
        const Text('Only that request is sent. Nothing from it goes into what Haley learns, remembers or logs. The same '
            'applies to your other connected email. If you change the online model, this stops until you agree again. '
            'You can turn it off at any time.'),
        if (confirm != null)
          CheckboxListTile(
            contentPadding: EdgeInsets.zero,
            controlAffinity: ListTileControlAffinity.leading,
            title: Text(confirm),
            value: _confirmed,
            onChanged: (v) => setState(() => _confirmed = v ?? false),
          ),
      ]),
      actions: [
        TextButton(onPressed: () => Navigator.pop(context, false), child: const Text('Not now')),
        FilledButton(
          onPressed: confirm != null && !_confirmed ? null : () => Navigator.pop(context, true),
          child: const Text('Agree and turn on'),
        ),
      ],
    );
  }
}

/// The switch itself, under the Google account.
class HaleyAccountModelSwitch extends StatefulWidget {
  const HaleyAccountModelSwitch({super.key, this.model});
  final HaleyAccountModel? model;

  @override
  State<HaleyAccountModelSwitch> createState() => _HaleyAccountModelSwitchState();
}

class _HaleyAccountModelSwitchState extends State<HaleyAccountModelSwitch> {
  late final HaleyAccountModel _model = widget.model ?? HaleyAccountModel.instance;
  AccountModelState? _state;

  @override
  void initState() {
    super.initState();
    _load();
  }

  Future<void> _load() async {
    final s = await _model.state();
    if (mounted) setState(() => _state = s);
  }

  @override
  Widget build(BuildContext context) {
    final s = _state;
    final on = s != null && s.on && !s.paused;
    return HaleySwitchRow(
      'Let online models work on my Google content',
      on,
      s == null
          ? null
          : (v) async {
              if (v) {
                await showAccountNotice(context, model: _model);
              } else {
                await _model.turnOff();
              }
              await _load();
            },
      inset: HaleyGrid.words,
      detail: s == null || !s.on
          ? 'Off: only the model on this phone reads your Google content. On: your online model can summarize, answer and draft from it when you ask.'
          : s.paused
              ? 'Paused: your online model or its key changed. Turn this on to agree to ${s.name} as it is now.'
              : s.refused ?? 'On: ${s.name} gets only what a request needs.',
    );
  }
}
