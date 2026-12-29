import 'dart:async';

import 'package:flutter/material.dart';

import '../services/haley_engine.dart';
import 'haley_rows.dart';

/// How the chat model on this phone runs: its speed, memory and warmth, kept up to date while the
/// page is open, with the choices its engine takes. Nothing is drawn where there is no such engine.
class HaleyEngineGroup extends StatefulWidget {
  const HaleyEngineGroup({super.key});

  @override
  State<HaleyEngineGroup> createState() => _HaleyEngineGroupState();
}

class _HaleyEngineGroupState extends State<HaleyEngineGroup> {
  HaleyEngineNow? _now;
  Timer? _next;

  /// Where the slider is while a finger is on it.
  double? _held, _context, _temperature;

  @override
  void initState() {
    super.initState();
    unawaited(_look());
  }

  @override
  void dispose() {
    _next?.cancel();
    super.dispose();
  }

  Future<void> _look() async {
    _next?.cancel();
    final now = await HaleyEngine.now();
    if (!mounted || now == null) return;
    setState(() => _now = now);
    _next = Timer(const Duration(seconds: 3), _look);
  }

  Future<void> _set(Future<void> change) async {
    await change;
    _held = null;
    await _look();
  }

  @override
  Widget build(BuildContext context) {
    final n = _now;
    if (n == null) return const SizedBox.shrink();
    final cores = (_held ?? n.cores.toDouble()).round();
    final words = cores == 0 ? 'Automatic (${n.usual})' : '$cores';
    return HaleyGroup(title: 'Speed of the offline model', rows: [
      HaleyRow(
        key: const ValueKey('engine-now'),
        wide: true,
        mark: Icons.speed_rounded,
        title: n.working ? 'Working now' : 'Last answer',
        detail: '${n.speed ?? 'No answer written on this phone yet since Haley started.'} ${n.load}',
      ),
      HaleySwitchRow('Thinking on the processor only', n.processorOnly, (on) => _set(HaleyEngine.setProcessorOnly(on)),
          inset: HaleyGrid.edge, detail: 'Off: the graphics chip is used where it can be, which is usually faster. Counts from the next answer.'),
      Padding(
        padding: const EdgeInsets.fromLTRB(HaleyGrid.edge, 8, HaleyGrid.edge, 8),
        child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
          Text('Processor cores: $words', style: const TextStyle(fontWeight: FontWeight.w700)),
          Slider(
            key: const ValueKey('engine-cores'),
            max: n.most.toDouble(),
            divisions: n.most,
            value: cores.clamp(0, n.most).toDouble(),
            label: words,
            semanticFormatterCallback: (v) => v == 0 ? 'Automatic' : '${v.round()} cores',
            onChanged: (v) => setState(() => _held = v),
            onChangeEnd: (v) => _set(HaleyEngine.setCores(v.round())),
          ),
          const HaleySmall('All the way left, Haley picks the fast ones. More cores can warm the phone.'),
          if (!n.tunable) const HaleySmall('An updated offline engine is needed to adjust context and temperature.'),
          if (n.tunable && n.fallback != null) HaleySmall('Not using the full window: ${n.fallback}.'),
          if (n.tunable) ...[
          Text('Offline context: ${_context == null ? n.context : n.sizes[_context!.round()]} tokens'),
          // Doubling steps: the slider moves along the sizes, not the token count.
          Slider(max:(n.sizes.length-1).toDouble(),divisions:n.sizes.length>1?n.sizes.length-1:null,
            value:(_context ?? n.sizes.indexOf(n.context).clamp(0, n.sizes.length-1).toDouble()),
            label:'${n.sizes[(_context ?? n.sizes.indexOf(n.context).clamp(0, n.sizes.length-1).toDouble()).round()]} tokens',
            onChanged:(v)=>setState(()=>_context=v),
            onChangeEnd:(v){_context=null;unawaited(_set(HaleyEngine.setContext(n.sizes[v.round()])));}),
          const HaleySmall('Say "set context to 4096". A larger window remembers more of the conversation and uses more memory.'),
          Text('Offline answer temperature: ${((_temperature ?? n.temperature)/10).toStringAsFixed(1)}'),
          Slider(max:10,divisions:10,value:_temperature ?? n.temperature.toDouble(),
            onChanged:(v)=>setState(()=>_temperature=v),
            onChangeEnd:(v){_temperature=null;unawaited(_set(HaleyEngine.setTemperature(v.round())));}),
          const HaleySmall('Say "set temperature to 0.5". Higher values give more varied replies.'),
          ],
        ]),
      ),
    ]);
  }
}
