import 'dart:convert';

import 'package:flutter/foundation.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'haley_questions.dart';
import 'haley_record.dart';

/// One feature that asks for the owner's yes before acting.
@immutable
class ApprovalFeature {
  const ApprovalFeature(this.id, this.label, this.cues, {this.risky = false});

  /// Same id as the feature's skill-book entry where there is one.
  final String id;

  /// Shown in Settings and read back by voice ("saving memories").
  final String label;

  /// Words that name the feature in "stop asking me before …".
  final List<String> cues;

  /// Sends, pays or deletes: Always allow is still allowed, but only when the owner names
  /// this feature (never through "stop asking me before everything").
  final bool risky;
}

/// "Ask every time" or "Always allow" for every confirmation in Haley (owner, Dec 6: "you need
/// to be able to overwrite so you do not have to put up with saying yes every time").
///
/// Default is Ask. The owner sets it in Settings, by voice ("stop asking me before saving
/// memories", "ask me again before tidying"), or from a prompt itself ("yes, and don't ask
/// again"). Other features call [isAlways] before asking and [rememberFromAnswer] on the yes.
class HaleyApprovals extends ChangeNotifier {
  HaleyApprovals._();
  static final HaleyApprovals instance = HaleyApprovals._();

  @visibleForTesting
  factory HaleyApprovals.forTest() => HaleyApprovals._();

  static const _key = 'haley_always_allow_v2';
  static const _oldKey = 'haley_always_allow_v1';

  /// The only questions that can never be skipped: a purchase, which takes the phone's PIN every time
  /// (owner, Dec 12), and the boxes Android shows itself, which no app can answer.
  static const neverSkipped = {'purchase', 'android'};

  static const features = <ApprovalFeature>[
    ApprovalFeature('memory.save', 'saving, changing or forgetting memories',
        ['saving memories', 'saving memory', 'remembering', 'memories', 'memory', 'forgetting']),
    ApprovalFeature('memory.learn', 'keeping things you noticed in our conversations',
        ['things you notice', 'what you notice', 'learning', 'learned', 'noticing']),
    ApprovalFeature('personality.evolve', 'adding to your personality notes',
        ['self evolve', 'self-evolve', 'personality', 'evolving']),
    ApprovalFeature('memory.tidy', 'tidying your memory', ['tidying', 'tidy', 'cleaning up memory', 'merging']),
    ApprovalFeature('memory.clear', 'deleting everything I remember',
        ['deleting everything', 'clearing my memory', 'clearing memory', 'wiping memory', 'forgetting everything'],
        risky: true),
    ApprovalFeature('online.turn_on', 'turning on online features', ['internet', 'online', 'going online']),
    // One for each setting that protects the owner (HaleyOwnSettings.loosens): a yes kept for one
    // says nothing about another.
    ApprovalFeature('settings.confirm_risky_actions', 'turning off asking before sensitive actions',
        ['turning off asking before sensitive actions', 'turning off sensitive action checks'], risky: true),
    ApprovalFeature('settings.haley_call_direct', 'turning on direct calls', ['turning on direct calls'], risky: true),
    ApprovalFeature('settings.haley_otp_auto', 'turning on automatic code typing', ['turning on automatic code typing', 'turning on code typing'], risky: true),
    ApprovalFeature('settings.haley_skill_shell', 'turning on the shell', ['turning on the shell', 'turning on shell'], risky: true),
    ApprovalFeature('settings.haley_timer_gestures', 'turning on motion controls for Haley timers',
        ['turning on timer motion controls', 'turning on timer gestures']),
    ApprovalFeature('settings.local_first_privacy_mode', 'turning off privacy mode', ['turning off privacy mode'], risky: true),
    // What she reads back before doing. Each is one action only: texts say nothing about emails.
    ApprovalFeature('send.text', 'sending texts', ['sending texts', 'sending a text', 'texting', 'texts'], risky: true),
    ApprovalFeature('send.chat', 'sending chat messages', ['sending chat messages', 'sending messages', 'chat messages', 'replying in apps'], risky: true),
    ApprovalFeature('send.open', 'opening another app with your message in it', ['opening another app with a message', 'opening an app to send']),
    ApprovalFeature('send.email', 'sending emails', ['sending emails', 'sending an email', 'emailing', 'emails'], risky: true),
    ApprovalFeature('send.drive', 'uploading to Google Drive', ['uploading to google drive', 'uploading to drive', 'uploading'], risky: true),
    ApprovalFeature('files.save', 'saving documents', ['saving documents', 'saving a document', 'saving files']),
    ApprovalFeature('files.change', 'renaming, copying, moving or making files',
        ['changing files', 'renaming files', 'moving files', 'copying files', 'making files', 'making folders', 'renaming', 'moving', 'copying']),
    ApprovalFeature('files.delete', 'deleting a file', ['deleting a file', 'deleting files'], risky: true),
    ApprovalFeature('files.many', 'changing many files at once', ['changing many files', 'many files at once'], risky: true),
    ApprovalFeature('files.delete_many', 'deleting many files at once', ['deleting many files'], risky: true),
    ApprovalFeature('made.delete', 'deleting something I made for you', ['deleting things you made', 'deleting something you made'], risky: true),
    ApprovalFeature('library.delete', "moving things to my library's trash", ['moving things to the trash', 'deleting from the library', 'cleaning up the library'], risky: true),
    ApprovalFeature('library.empty', "emptying my library's trash", ['emptying the trash', 'emptying your trash'], risky: true),
    ApprovalFeature('photos.delete', "moving photos to your phone's trash", ['deleting photos', 'moving photos to the trash'], risky: true),
    ApprovalFeature('home.open', 'unlocking or opening doors', ['unlocking doors', 'opening doors', 'opening the garage', 'unlocking'], risky: true),
    ApprovalFeature('code.apply', 'changing your code', ['changing my code', 'changing code', 'code changes']),
    ApprovalFeature('workflow.run', 'running a saved workflow', ['running workflows', 'running a workflow', 'running a saved workflow']),
    ApprovalFeature('notes.todos', 'adding to-dos from a recording', ['adding to dos', 'adding to-dos', 'adding todos']),
    ApprovalFeature('sensors.delete', 'deleting the sensor record', ['deleting the sensor record'], risky: true),
    ApprovalFeature('pictures.copy', 'saving a copy of a picture to Pictures', ['saving a copy', 'saving pictures', 'saving copies']),
    ApprovalFeature('permissions.open', 'opening Permissions', ['opening permissions']),
    ApprovalFeature('tasks.sensitive', 'doing something sensitive in another app', ['sensitive actions', 'sensitive things in apps'], risky: true),
  ];

  static ApprovalFeature? feature(String id) {
    for (final f in features) {
      if (f.id == id) return f;
    }
    return null;
  }

  final Set<String> _always = {};
  bool _ready = false;

  Future<void> init() async {
    if (_ready) return;
    _ready = true;
    _always
      ..clear()
      ..addAll(_in(await HaleyRecord.read(_key), (await SharedPreferences.getInstance()).getStringList(_oldKey)));
    notifyListeners();
  }

  /// Before every request of the owner, on both: what was turned off in one place must not still be
  /// allowed in the other.
  Future<void> refresh() {
    _ready = false;
    return init();
  }

  /// True when the owner chose Always allow for [id]. False until loaded (so: ask).
  bool isAlways(String id) => _always.contains(id);

  static Set<String> _in(String? stored, List<String>? before) =>
      {...?(stored == null ? before : (jsonDecode(stored) as List).cast<String>())};

  /// Onto what is stored now, whichever of the screen and the card wrote it last. True when kept.
  Future<bool> setAlways(String id, bool always) async {
    if (always && neverSkipped.contains(id)) return false;
    final before = (await SharedPreferences.getInstance()).getStringList(_oldKey);
    final kept = await HaleyRecord.update(_key, (now) {
      final all = _in(now, before);
      always ? all.add(id) : all.remove(id);
      return jsonEncode(all.toList()..sort());
    });
    await refresh();
    return kept;
  }

  /// "yes, and don't ask again": a yes that also switches [id] to Always allow.
  static bool isYesDontAskAgain(String said) => HaleyReply.read(said) == HaleyReply.always;

  /// Call with the owner's answer to a prompt for [id]. Returns true when it was
  /// "yes, and don't ask again" (Always allow is now on for [id]).
  Future<bool> rememberFromAnswer(String id, String said) async {
    if (!isYesDontAskAgain(said)) return false;
    await setAlways(id, true);
    return true;
  }

  static final _stop = RegExp(
      r"^(?:please )?(?:stop|don'?t|do not|no need to|never) (?:ask(?:ing)?|check(?:ing)?) (?:me )?(?:for permission |for a yes )?(?:before|about|when|for) (.+?)[.!]?$",
      caseSensitive: false);
  static final _start = RegExp(
      r"^(?:please )?(?:always |start )?(?:ask(?:ing)?|check(?:ing)?) (?:me )?(?:again )?(?:before|about|when|for) (.+?)(?: again)?[.!]?$",
      caseSensitive: false);

  /// Voice: "stop asking me before saving memories" / "ask me again before tidying".
  /// Returns what to say, or null when [said] is not such a request.
  Future<String?> handleVoice(String said) async {
    final t = said.trim();
    final stop = _stop.firstMatch(t);
    final start = stop == null ? _start.firstMatch(t) : null;
    final what = (stop ?? start)?.group(1)?.toLowerCase();
    if (what == null) return null;
    final f = _match(what);
    if (f == null) {
      return 'I am not sure which yes you mean. I can stop asking before: '
          '${features.map((f) => f.label).join(', ')}.';
    }
    if (!await setAlways(f.id, stop != null)) return 'I could not change that. Try again.';
    return stop != null
        ? 'Okay, I will stop asking before ${f.label}. Say "ask me again before ${f.cues.first}" to change it back.'
        : 'Okay, I will ask before ${f.label} again.';
  }

  static ApprovalFeature? _match(String what) {
    ApprovalFeature? best;
    var bestLen = 0;
    for (final f in features) {
      for (final c in f.cues) {
        if (RegExp(r'\b' + RegExp.escape(c) + r'\b').hasMatch(what) && c.length > bestLen) {
          best = f;
          bestLen = c.length;
        }
      }
    }
    return best;
  }
}
