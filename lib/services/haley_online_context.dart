import 'ai_service.dart';
import 'haley_headless_turn.dart';
import 'haley_questions.dart';
import 'settings_service.dart';

/// Whether the online chat model may see the last few turns (owner, Dec 16: memory goes to the
/// connected online model after one yes, then automatically, with an off switch in Settings).
/// The first follow-up that needs earlier turns asks once; the yes answers that same follow-up.
class HaleyOnlineContext {
  HaleyOnlineContext._();
  static final instance = HaleyOnlineContext._();

  static const owner = 'online-context';
  static const turns = 8, eachChars = 1200;
  static const question = 'To follow on from what we just said, your online model needs our last few turns. '
      'Private requests stay on the phone. Send them with online questions from now on?';

  ({String message, List<Map<String, String>> history, DateTime until})? _pending;

  static bool? get allowed => SettingsService.instance.onlineSeesConversation;

  /// Taken when a request is built: [still] is false once the choice changed, if earlier turns went.
  static bool Function() boundary(bool shared) {
    final at = SettingsService.instance.onlineSeesTurn;
    return () => !shared || (SettingsService.instance.onlineSeesTurn == at && allowed == true);
  }

  /// The turns that go with an online question: the latest few, each cut short. A private request
  /// (messages, lists, notes, files, memory: the card's own rule) and her answer to it never go.
  static List<Map<String, String>> recent(List<Map<String, String>> history) {
    final kept = <Map<String, String>>[];
    var skipAnswer = false;
    for (final row in history) {
      final role = row['role'] ?? 'user', text = row['content'] ?? '';
      if (role == 'user') {
        skipAnswer = HaleyHeadlessTurn.privateWords(text) || HaleyHeadlessTurn.private(text);
        if (skipAnswer) continue;
      } else if (skipAnswer) {
        skipAnswer = false;
        continue;
      }
      kept.add({'role': role, 'content': _cut(text)});
    }
    return kept.length > turns ? kept.sublist(kept.length - turns) : kept;
  }

  static String _cut(String s) => s.length <= eachChars ? s : '${s.substring(0, eachChars)}…';

  /// Asks once; the question waits two minutes.
  String ask(String message, List<Map<String, String>> history) {
    _pending = (message: message, history: List.of(history), until: DateTime.now().add(const Duration(minutes: 2)));
    return HaleyQuestions.instance.ask(owner, question, waiting: _fresh, drop: () => _pending = null,
        dropOnOtherRequest: true);
  }

  bool _fresh() => _pending != null && DateTime.now().isBefore(_pending!.until);

  static final _on = RegExp(r'^(?:please )?(?:share|send) (?:our|the|my) (?:conversation|chat|earlier turns) with (?:the |my )?online (?:model|chat)$|'
      r'^(?:let|allow) (?:the |my )?online (?:model|chat) (?:to )?(?:see|follow) (?:our|the|my) (?:conversation|chat)$');
  static final _off = RegExp(r'^(?:please )?(?:stop|don ?t|do not) (?:sharing|share|sending|send) (?:our|the|my) (?:conversation|chat|earlier turns) (?:with|to) (?:the |my )?online (?:model|chat)$|'
      r'^(?:keep|leave) (?:our|the|my) (?:conversation|chat) (?:on|off) (?:the phone|online)$');

  static String _plain(String t) => t.toLowerCase().replaceAll(RegExp(r"[^a-z0-9 ]+"), ' ').replaceAll(RegExp(r'\s+'), ' ').trim();

  HaleyReply? _reply(String t) =>
      _fresh() && HaleyQuestions.instance.current?.owner == owner ? HaleyReply.read(t) : null;

  bool wants(String t) => _reply(t) != null || _on.hasMatch(_plain(t)) || _off.hasMatch(_plain(t));

  Future<String?> answer(String t, {bool Function()? active}) async {
    final reply = _reply(t);
    if (reply != null) {
      final p = _pending!;
      _pending = null;
      HaleyQuestions.instance.clear();
      if (reply == HaleyReply.no) {
        await SettingsService.instance.setOnlineSeesConversation(false);
        return 'Okay. Earlier turns stay on the phone, and only each new question goes online. '
            'You can change that in Settings: Share our conversation with the online model.';
      }
      await SettingsService.instance.setOnlineSeesConversation(true);
      if (active?.call() == false) return '';
      return AiService.instance.chat(message: p.message, history: p.history, inFull: true, active: active);
    }
    final words = _plain(t);
    if (_on.hasMatch(words)) {
      await SettingsService.instance.setOnlineSeesConversation(true);
      return 'Done. Your online chat model now sees our last few turns. Private requests stay on the phone.';
    }
    if (_off.hasMatch(words)) {
      await SettingsService.instance.setOnlineSeesConversation(false);
      return 'Done. Only each new question goes online now; earlier turns stay on the phone.';
    }
    return null;
  }
}
