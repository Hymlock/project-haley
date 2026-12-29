import 'haley_experience.dart';
import 'haley_exports.dart';
import 'haley_questions.dart';

/// B26: the separate, confirmed export of Haley's sealed data (memories, notes, to-dos,
/// reminders, knowledge) by voice, the same as the Files button "Export encrypted data".
/// It says first that the copies will be readable and waits for a yes; passwords, keys,
/// tokens and sign-ins are never exported (HaleyExports.clean). Refused while locked.
class HaleyPersonalExport {
  HaleyPersonalExport._();
  static final instance = HaleyPersonalExport._();
  static const owner = 'personal-export';

  DateTime? _until;
  Set<String>? _only;
  String? _folder;
  bool _fresh() => _until != null && DateTime.now().isBefore(_until!);

  static final _ask = RegExp(
      r'^(?:please )?(?:export|copy out|save a copy of) (?:all )?(?:of )?(?:my |your |haley ?s )?'
      r'(?:encrypted|personal|private|sealed) (?:data|records|information|stuff)(?: (?:to|into) (?:my )?files)?$|'
      r'^(?:please )?export (?:all )?(?:my )?(?:memories|notes and memories|memories and notes)$');

  static String _plain(String t) =>
      t.toLowerCase().replaceAll("'", ' ').replaceAll(RegExp(r'[^a-z0-9 ]+'), ' ').replaceAll(RegExp(r'\s+'), ' ').trim();

  HaleyReply? _reply(String t) =>
      _fresh() && HaleyQuestions.instance.current?.owner == owner ? HaleyReply.read(t) : null;

  bool wants(String t) => _reply(t) != null || _ask.hasMatch(_plain(t));

  Future<String?> answer(String t, {bool Function()? active}) async {
    final reply = _reply(t);
    if (reply != null) {
      _until = null;
      HaleyQuestions.instance.clear();
      if (reply == HaleyReply.no) return 'Personal data stayed private.';
      if (HaleyExperience.locked || active?.call() == false) {
        return 'Unlock your phone, then ask again to export personal data.';
      }
      return HaleyExports.instance.export(confirmPersonal: () async => true, only: _only, approvedFolder: _folder);
    }
    if (!_ask.hasMatch(_plain(t))) return null;
    if (HaleyExperience.locked || active?.call() == false) {
      return 'Unlock your phone to export personal data.';
    }
    // The question names the folder the copies go to: the owner's current choice.
    try {
      final lib = HaleyExports.instance.lib;
      await lib.settle?.call(lib);
    } catch (_) {}
    _until = DateTime.now().add(const Duration(minutes: 2));
    // "Export my memories" copies the memories only; the other words mean every personal group.
    final plain = _plain(t);
    _only = RegExp(r'\b(?:data|records|information|stuff)\b').hasMatch(plain)
        ? null
        : RegExp(r'\bnotes\b').hasMatch(plain)
            ? const {'Memories', 'Notes and knowledge', 'Personal notes'}
            : const {'Memories'};
    _folder = HaleyExports.personalFolder();
    return HaleyQuestions.instance.ask(owner, HaleyExports.warningFor(_only),
        waiting: _fresh, drop: () => _until = null, dropOnOtherRequest: true);
  }
}
