// How the chat model on this phone runs: how fast the last answer was, what it takes, and the two
// things its engine can be told, cores and processor only. The same numbers on the Model selection
// page and by voice ("how fast are you thinking", "think with four cores").
import 'package:flutter/services.dart';

final class HaleyEngineNow {
  const HaleyEngineNow(this._m);
  final Map<String, Object?> _m;

  double _d(String key) => (_m[key] as num?)?.toDouble() ?? 0;
  int _i(String key) => (_m[key] as num?)?.toInt() ?? 0;

  /// The owner's number of cores; 0 is automatic.
  bool get tunable => _m['tunable'] != false;
  int get context => _i('context') == 0 ? 1024 : _i('context');

  /// The largest context this phone's memory suits.
  int get largest => _i('largest') < 1024 ? 2048 : _i('largest');

  /// The sizes she offers, doubling from 1,024 up to [largest].
  List<int> get sizes => [for (var v = 1024; v <= largest; v *= 2) v];
  int get temperature => _i('temperature');
  int get cores => _i('cores');
  int get most => _i('most') < 1 ? 1 : _i('most');
  int get usual => _i('usual') < 1 ? 1 : _i('usual');
  bool get processorOnly => _m['processorOnly'] == true;

  /// Why answers are not using the full window now; null when they are.
  String? get fallback => _m['fallback'] as String?;
  bool get working => _m['working'] == true;

  static String _gb(double bytes) => (bytes / (1 << 30)).toStringAsFixed(1);

  /// Null before the first answer since Haley was opened.
  String? get speed {
    if (_d('write') <= 0) return null;
    final read = _d('read');
    return 'The last answer was written at ${_d('write').toStringAsFixed(1)} tokens a second'
        '${read > 0 ? ' and the question read at ${read.round()}' : ''}, on the ${_m['chip'] == true ? 'graphics chip' : 'processor'}'
        '${_m['chip'] == true ? '' : ' with ${_i('threads')} cores'}.';
  }

  String get load =>
      'Haley uses ${_gb(_d('own'))} GB of memory and ${_gb(_d('free'))} GB is free.'
      '${_d('warm') > 0 ? ' The phone is at ${_d('warm').round()} degrees Celsius${_m['slowed'] == true ? ', and is slowing itself down to cool' : ''}.' : ''}';
}

abstract final class HaleyEngine {
  static const _voice = MethodChannel('com.local.haley/local_voice');

  static Future<HaleyEngineNow?> now() async {
    try {
      final m = await _voice.invokeMapMethod<String, Object?>('engine');
      return m == null ? null : HaleyEngineNow(m);
    } on PlatformException {
      return null;
    } on MissingPluginException {
      return null;
    } on Object {
      return null; // an answer of another shape: no engine here to read
    }
  }

  static Future<void> setContext(int value) =>
      _voice.invokeMethod<void>('setEngineContext', value);
  static Future<void> setTemperature(int tenths) =>
      _voice.invokeMethod<void>('setEngineTemperature', tenths);
  static Future<void> setCores(int cores) =>
      _voice.invokeMethod<void>('setEngineCores', cores);
  static Future<void> setProcessorOnly(bool on) =>
      _voice.invokeMethod<void>('setProcessorOnly', on);

  static const _numbers = {
    'one': 1,
    'two': 2,
    'three': 3,
    'four': 4,
    'five': 5,
    'six': 6,
    'seven': 7,
    'eight': 8,
  };
  static final _fast = RegExp(
    r'^(?:how fast (?:are you (?:thinking|running|answering)|do you think|is your (?:chat )?model(?: running)?|was (?:that|the last) answer)'
    r'|(?:what is|what s|whats) your (?:speed|tokens? per second|token speed)|how many tokens (?:per|a) second(?: are you (?:doing|making))?)$',
  );
  static final _cores = RegExp(
    r'^(?:think|run|answer) (?:with|on) (\w+) (?:processor )?cores?$|^use (\w+) (?:processor )?cores?(?: for (?:thinking|your model|chat))?$',
  );

  /// [t] as HaleyModelPickVoice reads it: small letters, no marks. Null when it is about something else.
  static Future<String?> answer(String t, {bool unlocked = true}) async {
    if (_fast.hasMatch(t)) {
      final n = await now();
      return n == null
          ? null
          : '${n.speed ?? 'I have not written an answer on this phone yet since I started, so I have no speed to tell.'} ${n.load}';
    }
    final tuning = RegExp(
      r'^(?:set|change|use|give) (?:your |the |a )?(?:chat |offline )?(context(?: length| size| window)?|temperature|creativity)(?: to| of)? (.+?)(?: tokens)?$',
    ).firstMatch(t);
    final relative = RegExp(
      r'^(?:use|give me) (more|fewer|less) (?:processor )?(cores|threads|(?:offline |chat )?context)$',
    ).firstMatch(t);
    // "Give me more context" is asked of her answer, not of the engine; a temperature over ten is the heating.
    final talk = relative != null && t.startsWith('give me') && relative[2] == 'context';
    final heat = tuning != null && tuning[1] == 'temperature' && (double.tryParse(RegExp(r'\d+(?:\.\d+)?').firstMatch(tuning[2]!)?[0] ?? '') ?? 0) > 10;
    if (talk || heat) return null;
    if (tuning != null || relative != null) {
      if (!unlocked) return 'Unlock your phone first, then ask me again.';
      final n = await now();
      if (n == null) return 'I could not read the offline engine settings.';
      final delta = relative?[1] == 'more' ? 1 : -1;
      if (relative != null && !relative[2]!.endsWith('context')) {
        final old = n.cores == 0 ? n.usual : n.cores;
        final value = (old + delta).clamp(1, n.most).toInt();
        if (value == old) return 'I am already using $old cores.';
        return answer('use $value cores', unlocked: unlocked);
      }
      if (!n.tunable) return 'This build needs an updated offline engine to change context or temperature.';
      if (relative != null || tuning![1]!.startsWith('context')) {
        final value = relative != null
            ? (delta > 0 ? n.context * 2 : n.context ~/ 2)
            : int.tryParse(tuning![2]!.replaceAll(',', ''));
        if (value == null || !n.sizes.contains(value))
          return 'Choose a context of ${n.sizes.join(', ').replaceFirst(RegExp(r', (?=\d+$)'), ' or ')} tokens.';
        await setContext(value);
        return 'My offline chat context is now $value tokens.';
      }
      final spoken = tuning[2]!.replaceFirst(
        RegExp(r'^(?:zero |0 )?point '),
        '0.',
      );
      final said = spoken
          .replaceFirst(RegExp(r'^0 '), '0.')
          .replaceFirstMapped(
            RegExp(r'^0\.(one|two|three|four|five|six|seven|eight|nine)$'),
            (m) => '0.${_numbers[m[1]] ?? 9}',
          );
      final value = double.tryParse(said);
      if (value == null || !value.isFinite || value < 0 || value > 1)
        return 'Choose an offline temperature between zero and one.';
      final tenths = (value * 10).round();
      await setTemperature(tenths);
      return 'My offline answer temperature is now ${(tenths / 10).toStringAsFixed(1)}.';
    }
    final m = _cores.firstMatch(
      t.replaceFirst(RegExp(r'\bthreads?\b'), 'cores'),
    );
    if (m == null) return null;
    final said = (m[1] ?? m[2])!;
    final cores =
        const {'automatic', 'auto', 'the', 'all', 'usual'}.contains(said)
        ? 0
        : int.tryParse(said) ?? _numbers[said];
    final n = cores == null ? null : await now();
    if (cores == null || n == null) return null;
    final want = said == 'all' ? n.most : cores;
    if (want > n.most)
      return 'This phone has ${n.most} cores. Say a number up to ${n.most}.';
    if (!unlocked) return 'Unlock your phone first, then ask me again.';
    await setCores(want);
    return want == 0
        ? 'I pick the cores myself again, ${n.usual} on this phone.'
        : 'From the next answer I think with $want ${want == 1 ? 'core' : 'cores'}.${n.processorOnly ? '' : ' That counts when I use the processor instead of the graphics chip.'}';
  }
}
