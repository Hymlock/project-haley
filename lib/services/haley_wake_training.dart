import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

/// What the wake learning loop reports for one wake word's learning: the active word's at the
/// top (Training subsection), and under [stores] both "Haley"'s own, which is kept for good, and
/// the custom word's, for the statistics.
class HaleyWakeTrainingStatus {
  const HaleyWakeTrainingStatus({
    required this.haley,
    required this.stage,
    required this.mode,
    required this.state,
    required this.version,
    required this.lastChange,
    required this.canUndo,
    required this.bytes,
    required this.wakes,
    required this.repeats,
    required this.falseWakes,
    required this.eligibleHours,
    this.success,
    this.rate,
    this.rateUpper,
    this.active = true,
    this.present = true,
    this.allWakes = 0,
    this.real = 0,
    this.unknown = 0,
    this.samples = 0,
    this.clipsReal = 0,
    this.clipsFalse = 0,
    this.clipBytes = 0,
    this.trainedCode = 0,
    this.trainedCount = -1,
    this.trainedHour = 0,
    this.lastCode = 0,
    this.lastHour = 0,
    this.shadowHours = 0,
    this.hour = 0,
    this.stores = const [],
  });

  factory HaleyWakeTrainingStatus.fromMap(Map<Object?, Object?> m) {
    double? number(String key) {
      final v = m[key];
      return v is num && v.isFinite ? v.toDouble() : null;
    }

    int count(String key) => (m[key] as num?)?.toInt() ?? 0;
    String text(String key, String fallback) {
      final v = m[key];
      return v is String && v.isNotEmpty ? v : fallback;
    }

    final now = count('hour');
    final stores = <HaleyWakeTrainingStatus>[
      if (m['stores'] case final List<Object?> list)
        for (final one in list)
          if (one is Map<Object?, Object?>)
            HaleyWakeTrainingStatus.fromMap({...one, 'hour': now}),
    ];
    return HaleyWakeTrainingStatus(
      active: m['active'] != false,
      present: m['present'] != false,
      allWakes: count('allWakes'),
      real: count('real'),
      unknown: count('unknown'),
      samples: count('samples'),
      clipsReal: count('clipsReal'),
      clipsFalse: count('clipsFalse'),
      clipBytes: count('clipBytes'),
      trainedCode: count('trainedCode'),
      trainedCount: (m['trainedCount'] as num?)?.toInt() ?? -1,
      trainedHour: count('trainedHour'),
      lastCode: count('lastCode'),
      lastHour: count('lastHour'),
      shadowHours: number('shadowHours') ?? 0,
      hour: now,
      stores: stores,
      haley: m['haley'] != false,
      stage: text('stage', 'spotter only'),
      mode: text('mode', 'on'),
      state: text('state', 'watching'),
      version: text('version', 'spotter'),
      lastChange: text('lastChange', ''),
      canUndo: m['canUndo'] == true,
      bytes: count('bytes'),
      wakes: count('wakes'),
      repeats: count('repeats'),
      falseWakes: count('falseWakes'),
      eligibleHours: number('eligibleHours') ?? 0,
      success: number('success'),
      rate: number('rate'),
      rateUpper: number('rateUpper'),
    );
  }

  final bool haley;
  final String stage, mode, state, version, lastChange;
  final bool canUndo;
  final int bytes, wakes, repeats, falseWakes;
  final double eligibleHours;
  final double? success, rate, rateUpper;

  /// This is the learning in use now; false for the one that is resting.
  final bool active;

  /// A custom wake word exists (always true for "Haley").
  final bool present;

  /// Every wake she took, and of those the ones known to be real and the ones nothing
  /// certain is known about.
  final int allWakes, real, unknown;

  /// Wakes saved to learn from, and the last training: what was decided, from how many
  /// examples and when (hours since 1970); then the last change to how she wakes.
  final int samples, trainedCode, trainedCount, trainedHour, lastCode, lastHour, hour;

  /// The recorded clips kept on the phone: of real wakes, of false wakes, and the space they take.
  final int clipsReal, clipsFalse, clipBytes;
  final double shadowHours;

  /// "Haley"'s own learning first, then the custom word's.
  final List<HaleyWakeTrainingStatus> stores;

  String get title => haley
      ? 'What she learned for "Haley" (kept for good)'
      : 'What she learned for your own wake word';

  /// Where this learning stands, in plain words.
  String get standingText {
    if (!present) {
      return 'You have no wake word of your own now. When you choose one, its learning '
          'starts fresh and shows here.';
    }
    if (mode == 'off') return 'Off. Nothing is noted.';
    if (!active) {
      return haley
          ? 'Resting while your own wake word is in use. Nothing is lost: it carries on '
                'from here when you go back to "Haley".'
          : 'Resting.';
    }
    return paused ? 'Paused. Everything is kept.' : 'In use now.';
  }

  String get wakesText =>
      'Wakes: $allWakes. Real: $real. False: $falseWakes. Repeated: $repeats. '
      'Not known: $unknown.';

  String get samplesText => samples == 0
      ? 'Wakes saved to learn from: none yet. Learning starts at about ${HaleyWakeTraining.startsAt}.'
      : 'Wakes saved to learn from: $samples.';

  bool get hasClips => clipsReal + clipsFalse > 0;

  static String _size(int bytes) => bytes < 1024 * 1024
      ? '${(bytes / 1024).ceil()} KB'
      : '${(bytes / (1024 * 1024)).toStringAsFixed(1)} MB';

  /// The recordings kept and the space they use.
  String get clipsText => !hasClips
      ? 'Recorded wake clips: none. Space used: 0 KB.'
      : 'Recorded wake clips: $clipsReal of real wakes, $clipsFalse of false wakes '
            '(at most ${HaleyWakeTraining.clipsKept} of each, the oldest replaced). '
            'Space used: ${_size(clipBytes)}.';

  /// What the owner is told before the recordings of this learning are deleted.
  String get clearClipsWarning => haley
      ? 'This deletes the recorded wake clips kept for "Haley": $clipsReal of real wakes and '
            '$clipsFalse of false wakes. They are what lets Haley carry her learning over '
            'when an update brings a new wake model; without them that learning would start '
            'again after such an update. What she has learned so far stays in use, and new '
            'clips are kept from the next wake on. This cannot be undone.'
      : 'This deletes the recorded wake clips kept for your own wake word: $clipsReal of real '
            'wakes and $clipsFalse of false wakes. What she has learned so far stays in use, '
            'and new clips are kept from the next wake on. This cannot be undone.';

  static String _ago(int now, int then) {
    final hours = now - then;
    if (now <= 0 || then <= 0 || hours < 0) return '';
    if (hours < 1) return ' (in the last hour)';
    if (hours < 48) return ' ($hours ${hours == 1 ? 'hour' : 'hours'} ago)';
    return ' (${hours ~/ 24} days ago)';
  }

  /// The last training and whether its result was kept or refused, and why.
  String get trainingText {
    if (trainedCount < 0) {
      return 'Last training: none yet. She trains while the phone is idle, once there are '
          'enough examples.';
    }
    final what = switch (trainedCode) {
      1 =>
        'It did better on the saved wakes it had not trained on and no worse on anything, so '
            'it is being tried silently beside the one in use for about a day'
            '${shadowHours > 0 ? ' (${shadowHours.toStringAsFixed(0)} hours of listening so far)' : ''}. '
            'It is used only if it is no worse there either.',
      3 => 'Refused: it caught fewer real wakes on the saved wakes it had not trained on. Nothing changed.',
      4 => 'Refused: it let more false wakes through on the saved wakes it had not trained on. Nothing changed.',
      5 => 'Refused: it was not better on the saved wakes it had not trained on. Nothing changed.',
      _ => 'Nothing changed.',
    };
    return 'Last training${_ago(hour, trainedHour)}, from $trainedCount examples. $what';
  }

  /// The last change to how she wakes, or the last refusal after the silent trial; empty when none.
  String get decisionText {
    final what = switch (lastCode) {
      2 => 'Kept: it was better on the saved wakes and no worse in the silent trial.',
      6 => 'Refused after the silent trial: it missed real wakes the one in use caught.',
      7 => 'Refused after the silent trial: it would have woken when it should not.',
      8 => 'Refused: the silent trial could not be finished.',
      9 => 'Taken back by itself: in use it did worse than what she started with.',
      10 => 'You undid the last change.',
      _ => '',
    };
    return what.isEmpty ? '' : 'Last decision${_ago(hour, lastHour)}. $what';
  }

  /// Learning is switched on (watching or paused); Off erased it.
  bool get on => mode == 'on' || mode == 'paused';
  bool get paused => mode == 'paused';
  bool get erasing => state == 'erasing';

  String get word => haley ? '"Haley"' : 'your wake word';

  String get successText => success == null
      ? 'Wake success: not enough wakes yet to say.'
      : 'Wake success: ${(success! * 100).round()}% (estimated).';

  String get falseWakeText => rate == null || rateUpper == null
      ? 'False wakes: not enough listening yet to say.'
      : 'False wakes: ${rate!.toStringAsFixed(1)} per hour of listening with nothing playing '
            '(at most ${rateUpper!.toStringAsFixed(1)}).';

  String get countsText =>
      'Wakes she took: $wakes. Wakes you had to repeat: $repeats.';

  String get stateText => switch (state) {
    'watching' => 'Watching how wakes go. Nothing about how she wakes changes yet.',
    'learning' => 'Learning from how wakes go. A change is used only when it is better.',
    'waiting for evidence' =>
      'Trying what she learned silently beside the one in use. It is used only if it is better.',
    'quarantined' =>
      'Stopped trying changes for about a month: two in a row were taken back. Reset starts '
          'learning again at once.',
    'resting' => 'Resting. Everything is kept.',
    'paused' => 'Paused. Everything she learned is kept.',
    'off' => 'Off. Nothing is noted.',
    'erasing' => 'Erasing what she learned...',
    'failed' => 'Could not read what she learned.',
    'waiting for word change' =>
      'Waiting for the wake word change to finish. Nothing is noted or erased.',
    _ => state,
  };

  String get versionText => decisionText.isEmpty
      ? 'Detector: $stage ($version). No changes yet.'
      : 'Detector: $stage ($version). $decisionText';
}

/// The Training subsection's link to the native wake learning loop and its warnings.
class HaleyWakeTraining {
  HaleyWakeTraining._();

  static const channel = MethodChannel('com.local.haley/local_voice');

  /// Labelled wakes before the first learning step, and the recorded clips kept of each kind
  /// (the same numbers as HaleyWakeWiring.START_AT and HaleyWakeClips.CAP).
  static const startsAt = 24, clipsKept = 200;

  /// What is kept, said wherever learning is switched on or described.
  static const keptText =
      'To learn, Haley keeps a short recording (the 2.5 seconds up to the wake) of each wake: up to '
      '$clipsKept real wakes and $clipsKept false wakes for each wake word, the oldest '
      'replaced. A recording of a false wake can hold other people\'s voices or the '
      'television. The recordings are locked with a key that stays in this phone, are never '
      'backed up, shared or sent anywhere, and you can delete them under Statistics.';

  static const wordChangeWarning =
      'Changing your wake word erases all the training for the wake word you have now: '
      'its saved examples and everything Haley learned from them. This cannot be undone. '
      'The new word starts fresh. What she learned for "Haley" is kept.';

  /// Going back to "Haley": the custom word's training is lost, Haley's carries on.
  static const backToHaleyWarning =
      'Going back to "Haley" erases all the training for the wake word you have now: '
      'its saved examples and everything Haley learned from them. This cannot be undone. '
      'What she learned for "Haley" was kept and carries on from where it was.';

  /// What the owner is told before the change from [current] to [next]; empty when nothing is lost.
  static String warningFor(String current, String next) =>
      !changeErasesLearning(current, next)
      ? ''
      : normalize(next) == 'haley'
      ? backToHaleyWarning
      : wordChangeWarning;

  static String normalize(String phrase) => phrase
      .toLowerCase()
      .replaceAll(RegExp(r'[^a-z ]'), ' ')
      .trim()
      .replaceAll(RegExp(r' +'), ' ');

  /// True when moving from [current] to [next] erases learning: only a custom word's
  /// learning is erased; "Haley" keeps hers in its own protected store.
  static bool changeErasesLearning(String current, String next) {
    final from = normalize(current), to = normalize(next);
    return from.isNotEmpty && from != 'haley' && from != to;
  }

  /// Read-only. The word is the one the native side has committed; the screen never names it.
  static Future<HaleyWakeTrainingStatus?> status() async {
    try {
      final got = await channel.invokeMapMethod<Object?, Object?>(
        'wakeLearning',
      );
      return got == null ? null : HaleyWakeTrainingStatus.fromMap(got);
    } on PlatformException {
      return null;
    } on MissingPluginException {
      return null;
    }
  }

  /// The recorded wakes of both words as WAV files, read one at a time, for the confirmed export.
  static Future<List<({String name, DateTime date, Future<Uint8List?> Function() load})>> clips() async {
    final List<Object?> got;
    try {
      got = await channel.invokeListMethod<Object?>('wakeClips') ?? const [];
    } on MissingPluginException {
      return const [];
    }
    return [
      for (final c in got.cast<Map<Object?, Object?>>())
        (
          name: '${c['haley'] == true ? 'Haley' : 'Custom word'} ${c['real'] == true ? 'wake' : 'false wake'} '
              '${DateTime.fromMillisecondsSinceEpoch(c['at'] as int).toIso8601String().substring(0, 19).replaceAll(':', '-').replaceAll('T', ' ')}',
          date: DateTime.fromMillisecondsSinceEpoch(c['at'] as int),
          load: () => channel.invokeMethod<Uint8List>('wakeClip', c['id']),
        ),
    ];
  }

  /// pause, resume, off, reset or undo on the active word; clearHaleyClips or clearCustomClips
  /// deletes the recorded clips of that learning and nothing else.
  static Future<bool> act(String action) async {
    try {
      return await channel.invokeMethod<bool>('wakeLearningAction', action) ??
          false;
    } on PlatformException {
      return false;
    } on MissingPluginException {
      return false;
    }
  }

  /// Shows the serious warning before a custom word's learning is erased by a word change.
  /// True when the change may go ahead.
  static Future<bool> confirmWordChange(
    BuildContext context,
    String current,
    String next,
  ) async {
    if (!changeErasesLearning(current, next)) return true;
    final sure = await showDialog<bool>(
      context: context,
      builder: (context) => AlertDialog(
        title: const Text('Change your wake word?'),
        content: Text(warningFor(current, next)),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(context, false),
            child: const Text('Cancel'),
          ),
          FilledButton(
            style: FilledButton.styleFrom(
              backgroundColor: Theme.of(context).colorScheme.error,
              foregroundColor: Theme.of(context).colorScheme.onError,
            ),
            onPressed: () => Navigator.pop(context, true),
            child: const Text('Erase and change word'),
          ),
        ],
      ),
    );
    return sure == true;
  }
}
