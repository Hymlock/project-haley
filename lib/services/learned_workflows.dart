// "Do what you did last time" and "run my morning thing": learned workflows.
//
// Adapted from Studio LearnedWorkflowMatch (itself ranked like Jarvis
// SkillMemoryService): exact name first, then word overlap >= 0.75 after
// filler words are dropped. It only suggests. Nothing runs until the owner
// hears the name and says yes, on the same route, within 60 seconds.
//
// Sources are names the owner already approved: Haley routines, Jarvis saved
// workflows and Jarvis learned skills. The caller supplies them and runs the
// chosen one through its own gate (screen skills go through ScreenControlGate).
// "Last time" is kept in RAM only; no transcript is stored.
import 'jarvis_memory_gate.dart' show JarvisTurnOrigin;
import 'haley_questions.dart';

final class WorkflowChoice {
  const WorkflowChoice(this.name, this.score, {required this.exact});
  final String name;
  final double score;
  final bool exact;
}

final class LearnedWorkflowReply {
  const LearnedWorkflowReply(this.text, {this.run, this.heard = '', this.several = const []});
  final String text;
  /// Set only after the owner confirmed: the approved name to run now.
  final String? run;
  /// Several fit what was [heard]: the caller asks which through the shared question.
  final String heard;
  final List<String> several;
}

final class LearnedWorkflows {
  LearnedWorkflows({required Iterable<String> Function() approvedNames, int Function()? clockMs})
      : _names = approvedNames,
        _clock = clockMs ?? (() => DateTime.now().millisecondsSinceEpoch);

  final Iterable<String> Function() _names;
  final int Function() _clock;
  String? _last;
  ({String name, JarvisTurnOrigin origin, int at})? _offer;

  static const threshold = 0.75;
  static const offerMs = 60000;
  static const _fillers = {'please', 'haley', 'run', 'workflow', 'the', 'my', 'execute', 'start', 'do', 'routine'};
  static final _again = RegExp(
      r"^(?:haley[, ]+)?(?:please )?(?:do (?:what you did|that|it) (?:last time|again)|same as last time|do that again|repeat (?:that|the last one))[.!]?$",
      caseSensitive: false);
  static final _runAsk = RegExp(r'^(?:haley[, ]+)?(?:please )?(?:run|start|do) (?:my |the )?(.+?)(?: workflow| routine)?[.!]?$',
      caseSensitive: false);


  /// Drops a pending offer (called for non-owner and intervening turns).
  void cancelOffer() => _offer = null;

  /// Record a workflow the owner ran (after it finished), for "last time".
  void ranByOwner(String name) => _last = name;

  /// Ranked approved names for [text]; never runs anything.
  List<WorkflowChoice> suggest(String text, {int limit = 3}) {
    if (text.length > 180) return const [];
    final exact = _normalize(text);
    final want = _tokens(exact);
    if (want.isEmpty) return const [];
    final out = <WorkflowChoice>[];
    var seen = 0;
    for (final name in _names()) {
      if (seen++ >= 100) break;
      if (name.trim().isEmpty || name.length > 60) continue;
      final clean = _normalize(name);
      if (clean == exact || _tokens(clean).join(' ') == want.join(' ')) {
        out.add(WorkflowChoice(name, 1, exact: true));
        continue;
      }
      final got = _tokens(clean);
      if (got.isEmpty) continue;
      final same = want.intersection(got).length;
      final score = same / want.union(got).length;
      if (score >= threshold) out.add(WorkflowChoice(name, score, exact: false));
    }
    out.sort((a, b) => a.exact != b.exact ? (a.exact ? -1 : 1) : b.score.compareTo(a.score));
    return out.take(limit.clamp(1, 8)).toList();
  }

  /// Handles one owner turn. Returns null when it is not about workflows.
  LearnedWorkflowReply? intercept(String text, JarvisTurnOrigin origin) {
    final t = text.trim();
    final owner = origin == JarvisTurnOrigin.ownerVoice || origin == JarvisTurnOrigin.ownerTyped;
    final offer = _offer;
    // An offer is answered by the very next turn only; anything else cancels it.
    if (offer != null && !HaleyReply.isYes(t, verbs: const {'run'})) _offer = null;
    if (offer != null && HaleyReply.isYes(t, verbs: const {'run'})) {
      _offer = null;
      if (!owner || origin != offer.origin || _clock() - offer.at > offerMs) {
        return const LearnedWorkflowReply('That yes did not match my question. Ask again.');
      }
      if (!_names().contains(offer.name)) return const LearnedWorkflowReply('That workflow is gone now.');
      return LearnedWorkflowReply('Running ${offer.name}.', run: offer.name);
    }
    if (!owner) return null;
    String? pick;
    if (_again.hasMatch(t)) {
      pick = _last;
      // With nothing run, "repeat that" is what she said last (standard commands).
      if (pick == null && t.toLowerCase().contains('repeat')) return null;
      if (pick == null) return const LearnedWorkflowReply('I have not run anything for you yet this time.');
    } else {
      final m = _runAsk.firstMatch(t);
      if (m == null) return null;
      final hits = suggest(m.group(1)!);
      if (hits.isEmpty) return null; // not a saved workflow: let normal chat or tools answer
      if (hits.length > 1 && !hits.first.exact && hits[0].score - hits[1].score < 0.1) {
        return LearnedWorkflowReply('Do you mean ${hits.map((h) => h.name).join(' or ')}?', heard: m.group(1)!, several: [for (final h in hits) h.name]);
      }
      pick = hits.first.name;
    }
    _offer = (name: pick, origin: origin, at: _clock());
    return LearnedWorkflowReply(HaleyQuestions.instance.ask('workflow', 'Run $pick? Say yes.',
        waiting: () => _offer != null && _clock() - _offer!.at <= offerMs, drop: cancelOffer, verbs: const {'run'}, always: 'workflow.run', quiet: ''));
  }

  static String _normalize(String s) =>
      s.toLowerCase().replaceAll(RegExp(r'[^\p{L}\p{N}]+', unicode: true), ' ').replaceAll(RegExp(' +'), ' ').trim();
  static Set<String> _tokens(String s) => {for (final w in s.split(' ')) if (w.isNotEmpty && !_fillers.contains(w)) w};
}
