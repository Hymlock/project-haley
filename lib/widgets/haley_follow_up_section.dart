import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

/// How long Haley goes on listening after her reply without her name (HaleyFollowUp.java).
class HaleyFollowUpSection extends StatefulWidget {
  const HaleyFollowUpSection({super.key, required this.channel});
  final MethodChannel channel;

  @override
  State<HaleyFollowUpSection> createState() => _HaleyFollowUpSectionState();
}

class _HaleyFollowUpSectionState extends State<HaleyFollowUpSection> {
  Map<Object?, Object?>? _now;
  double? _dragging;

  static const _modes = {'OFF': 'Off', 'AUTOMATIC': 'Automatic', 'FIXED': 'Set time', 'AT_LEAST': 'At least'};
  static const _means = {
    'OFF': 'Say "Haley" for every request.',
    'AUTOMATIC': 'Haley learns how long to listen. Saying her name again right after a reply makes it longer; '
        'silence or "stop listening" makes it shorter.',
    'FIXED': 'Always this long after a reply.',
    'AT_LEAST': 'Never shorter than this; learning can make it longer.',
  };

  @override
  void initState() {
    super.initState();
    unawaited(_call('followUp'));
  }

  Future<void> _call(String method, [Map<String, Object?>? change]) async {
    try {
      final got = await widget.channel.invokeMethod<Object?>(method, change);
      if (mounted && got is Map) setState(() => _now = got);
    } on PlatformException {
      // Older builds only answer to the name.
    } on MissingPluginException {
      // Optional Android feature.
    }
  }

  Future<void> _set(Map<String, Object?> change) => _call('setFollowUp', change);

  static String _seconds(Object? v) => v is num ? (v < 1.5 ? 'off for now' : '${v.round()} seconds') : 'not yet';

  @override
  Widget build(BuildContext context) {
    final now = _now;
    if (now == null) return const SizedBox.shrink();
    final mode = now['mode'] as String? ?? 'AUTOMATIC';
    final seconds = (now['seconds'] as num?)?.toDouble() ?? 8;
    final learns = mode == 'AUTOMATIC' || mode == 'AT_LEAST';
    Widget when(String key, String title, String subtitle) => SwitchListTile(
          key: ValueKey('follow-$key'),
          contentPadding: EdgeInsets.zero,
          title: Text(title),
          subtitle: Text(subtitle),
          value: now[key] != false,
          onChanged: (on) => unawaited(_set({key: on})),
        );
    return Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
      const SizedBox(height: 12),
      Text('Keep listening after a reply', style: Theme.of(context).textTheme.titleMedium),
      const SizedBox(height: 4),
      const Text(
        'Say the next thing without "Haley" first. Whatever you say is taken as if you had said her '
        'name: a request, a question, a correction or just talk. It ends when nobody speaks, or when '
        'you say "stop listening".',
      ),
      const SizedBox(height: 8),
      Wrap(spacing: 8, children: [
        for (final m in _modes.entries)
          ChoiceChip(
            key: ValueKey('follow-mode-${m.key}'),
            label: Text(m.value),
            selected: mode == m.key,
            onSelected: (_) => unawaited(_set({'mode': m.key})),
          ),
      ]),
      const SizedBox(height: 4),
      Text(_means[mode] ?? ''),
      if (mode == 'FIXED' || mode == 'AT_LEAST')
        Row(children: [
          Expanded(
            child: Slider(
              key: const ValueKey('follow-seconds'),
              min: 3,
              max: 30,
              divisions: 27,
              value: (_dragging ?? seconds).clamp(3, 30).toDouble(),
              label: '${(_dragging ?? seconds).round()} seconds',
              onChanged: (v) => setState(() => _dragging = v),
              onChangeEnd: (v) async {
                await _set({'seconds': v.round()});
                if (mounted) setState(() => _dragging = null);
              },
            ),
          ),
          Text('${(_dragging ?? seconds).round()} s'),
        ]),
      if (learns) ...[
        Text('Learned: ${_seconds(now['plainLearned'])} after a reply, '
            '${_seconds(now['workingLearned'])} with a card open.'),
        TextButton(
          key: const ValueKey('follow-forget'),
          onPressed: () => unawaited(_set({'forget': true})),
          child: const Text('Forget what she learned'),
        ),
      ],
      if (mode != 'OFF') ...[
        when('unlocked', 'Only while unlocked', 'Off: she also keeps listening on the lock screen.'),
        when('askFirst', 'Ask "Did you mean me?" first',
            'Off: what you say is taken as a request, as if you had said her name. On: she asks first, and only a yes runs it.'),
        when('quiet', 'Only when nothing is playing',
            'Off: she also keeps listening over music and videos, which she may mistake for you.'),
        if (learns)
          when('working', 'Separate time while cards are open', 'Off: one time for everything.'),
      ],
    ]);
  }
}
