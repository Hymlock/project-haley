// One index over Haley's learning stores (W4.1, audit finding 6).
//
// The index points to each store and copies nothing: every entry still lives in the store
// that owns it, listing reads that store as it is now, and forgetting goes through that
// store's own forget. One "what have you learned" and one "forget that" read the index.
// Two matches for the owner's words are settled by HaleyNameMatch's which-one question,
// never by taking the first. Nothing here runs a learned item: listing, importing or
// forgetting never executes a skill, workflow or macro by itself.
//
// While the phone is locked (HaleyExperience.locked) the index shows and forgets nothing,
// the same rule the learning layer already keeps.

import '../pipeline_studio/studio_legacy.dart';
import '../pipeline_studio/studio_session.dart';
import 'haley_approvals.dart';
import 'haley_experience.dart';
import 'haley_learned_meaning.dart';
import 'haley_learned_settings.dart';
import 'haley_name_match.dart';
import 'haley_pipeline_store.dart';
import 'haley_setting_routes.dart' show SettingSend;
import 'haley_taught_skill.dart';
import 'skill_memory_service.dart';

/// One learned thing, as its owning store knows it.
final class LearnedEntry {
  const LearnedEntry({required this.store, required this.id, required this.label, this.detail = ''});

  /// The index id of the owning store (see [HaleyLearningIndex] store ids).
  final String store;

  /// The owning store's own id for this entry: forgetting uses exactly this.
  final String id;

  /// What the owner would call it.
  final String label;

  /// One short line of context (where it came from), never the stored value itself.
  final String detail;

  String get spoken => detail.isEmpty ? label : '$label ($detail)';
}

/// One owning store, behind the two operations the index is allowed: list and forget.
final class LearnedStore {
  const LearnedStore({required this.id, required this.title, required this.list, required this.forget});

  final String id, title;
  final Future<List<LearnedEntry>> Function() list;

  /// True when the entry is gone (or was already gone and the store kept the change).
  final Future<bool> Function(String entryId) forget;
}

final class HaleyLearningIndex {
  HaleyLearningIndex({List<LearnedStore>? stores, HaleyNameMatch? names, bool Function()? locked})
      : _stores = stores ?? _productionStores(),
        _names = names ?? HaleyNameMatch.instance,
        _locked = locked ?? (() => HaleyExperience.locked);

  static final instance = HaleyLearningIndex();

  final List<LearnedStore> _stores;
  final HaleyNameMatch _names;
  final bool Function() _locked;

  /// The stores, in the order they are read out.
  List<LearnedStore> get stores => List.unmodifiable(_stores);

  static List<LearnedStore> _productionStores() {
    LearnedSettingsAccess settings() => LearnedSettingsAccess();
    return [
      LearnedStore(
        id: 'names',
        title: 'Names you taught me',
        list: () async => [
          for (final e in await HaleyNameMatch.instance.taughtEntries())
            LearnedEntry(store: 'names', id: '${e.kind}|${e.heard}', label: '"${e.heard}" means ${e.name}', detail: e.kind),
        ],
        forget: (id) async {
          final cut = id.indexOf('|');
          if (cut < 0) return false;
          return await HaleyNameMatch.instance.forget(id.substring(0, cut), id.substring(cut + 1)) != NameForgetResult.failed;
        },
      ),
      LearnedStore(
        id: 'meanings',
        title: 'What your words mean',
        list: () async => [
          for (final l in await HaleyExperience.instance.lessons())
            LearnedEntry(
              store: 'meanings',
              id: l.key,
              label: l.skillId == HaleyLearnedMeaning.skillId
                  ? '"${l.argumentId.replaceAll('_', ' ')}" opens ${HaleyLearnedMeaning.labelOf(l.argumentId.replaceAll('_', ' '), l.optionId) ?? l.optionId}'
                  : '${l.skillId} ${l.argumentId} uses ${l.optionId}',
              detail: l.enabled ? 'remembered' : 'suggested until you pick it again',
            ),
        ],
        forget: (id) async {
          final cut = id.lastIndexOf('|');
          if (cut < 0) return false;
          return await HaleyExperience.instance.forget(id.substring(0, cut), id.substring(cut + 1)) == HaleyForgetResult.forgotten;
        },
      ),
      LearnedStore(
        id: 'settingRoutes',
        title: 'Switch routes and settings I learned',
        list: () async => [
          for (final s in await settings().all())
            LearnedEntry(store: 'settingRoutes', id: s.id, label: s.label, detail: s.screen),
        ],
        forget: (id) => settings().forget(id),
      ),
      LearnedStore(
        id: 'taughtSkills',
        title: 'Taught skills',
        list: () async {
          await HaleyTaughtSkills.instance.load(again: true);
          return [
            for (final s in HaleyTaughtSkills.instance.skills)
              LearnedEntry(store: 'taughtSkills', id: s.id, label: s.name),
          ];
        },
        forget: (id) async {
          await HaleyTaughtSkills.instance.load(again: true);
          if (!HaleyTaughtSkills.instance.skills.any((s) => s.id == id)) return false;
          await HaleyTaughtSkills.instance.remove(id);
          return true;
        },
      ),
      LearnedStore(
        id: 'workflows',
        title: 'Workflows',
        list: () async {
          await HaleyPipelineStore.instance.load();
          await StudioSession.instance.load();
          // The same name in both is two workflows, each shown and forgotten by itself, unless the
          // Studio one is the untouched import of the other: that is one, and goes as one.
          final studio = StudioSession.instance;
          final old = HaleyPipelineStore.instance.graphs;
          return [
            for (final n in studio.savedNames)
              LearnedEntry(store: 'workflows', id: 'studio:$n', label: n, detail: 'Studio workflow'),
            for (final n in HaleyPipelineStore.instance.names)
              if (!studio.hasSaved(n) || !isLegacyImport(studio.savedWire(n)!, old[n]!))
                LearnedEntry(store: 'workflows', id: 'text:$n', label: n, detail: 'text workflow'),
          ];
        },
        forget: (id) async {
          final name = id.substring(id.indexOf(':') + 1);
          if (id.startsWith('studio:')) {
            await StudioSession.instance.load();
            if (!StudioSession.instance.hasSaved(name)) return false;
            await HaleyPipelineStore.instance.load();
            final old = HaleyPipelineStore.instance.graphs[name];
            final same = old != null && isLegacyImport(StudioSession.instance.savedWire(name)!, old);
            await StudioSession.instance.deleteSaved(name);
            if (same && !StudioSession.instance.hasSaved(name)) await HaleyPipelineStore.instance.remove(name);
            return !StudioSession.instance.hasSaved(name);
          }
          await HaleyPipelineStore.instance.load();
          if (!HaleyPipelineStore.instance.names.contains(name)) return false;
          await HaleyPipelineStore.instance.remove(name);
          return true;
        },
      ),
      LearnedStore(
        id: 'macros',
        title: 'Macros I recorded',
        list: () async => [
          for (final s in await SkillMemoryService.instance.all())
            LearnedEntry(store: 'macros', id: s.id, label: s.goal),
        ],
        forget: (id) async {
          if (!(await SkillMemoryService.instance.all()).any((s) => s.id == id)) return false;
          await SkillMemoryService.instance.delete(id);
          return true;
        },
      ),
      LearnedStore(
        id: 'alwaysAllow',
        title: 'Choices you said not to ask about again',
        list: () async {
          await HaleyApprovals.instance.init();
          return [
            for (final f in HaleyApprovals.features)
              if (HaleyApprovals.instance.isAlways(f.id))
                LearnedEntry(store: 'alwaysAllow', id: f.id, label: f.label),
          ];
        },
        forget: (id) => HaleyApprovals.instance.setAlways(id, false),
      ),
    ];
  }

  /// Everything learned, grouped by its store. Empty while locked; the lock is
  /// checked again after the stores answer, so a phone locked mid-listing
  /// publishes nothing (audit).
  Future<List<({LearnedStore store, List<LearnedEntry> entries})>> list() async {
    if (_locked()) return const [];
    final groups = [
      for (final s in _stores) (store: s, entries: await s.list()),
    ];
    return _locked() ? const [] : groups;
  }

  /// The one "what have you learned": a short spoken list, store by store.
  Future<String> whatWasLearned() async {
    if (_locked()) return 'I do not use anything I learned while the phone is locked.';
    final groups = await list();
    if (_locked()) return 'I do not use anything I learned while the phone is locked.';
    final kept = [for (final g in groups) if (g.entries.isNotEmpty) g];
    if (kept.isEmpty) return 'I have not learned anything yet. Teach me by picking when I ask, or by showing me a skill.';
    final parts = [
      for (final g in kept)
        '${g.store.title}: ${g.entries.take(6).map((e) => e.label).join('; ')}'
            '${g.entries.length > 6 ? '; and ${g.entries.length - 6} more' : ''}',
    ];
    return 'Here is what I have learned. ${parts.join('. ')}.';
  }

  /// The one "forget that": [words] name the learned thing (or follow a listing).
  /// One match is forgotten through its owning store. Two or more matches ask which one
  /// through HaleyNameMatch, and nothing is forgotten until the owner picks.
  Future<String> forgetThat(String words) async {
    if (_locked()) return 'I do not change anything I learned while the phone is locked.';
    final said = HaleyNameMatch.plain(words);
    if (said.isEmpty) return 'Tell me which learned thing to forget, for example "forget the timer name".';
    final groups = await list();
    final matches = [
      for (final g in groups)
        for (final e in g.entries)
          if (_matches(e, said)) (store: g.store, entry: e),
    ];
    if (matches.isEmpty) return 'I have nothing learned that matches "$words". Say "what have you learned" to hear the list.';
    if (_locked()) return 'I do not change anything I learned while the phone is locked.';
    if (matches.length == 1) return _forgetOne(matches.single.store, matches.single.entry);
    // Store-qualified, id-backed labels: two entries with the same spoken label in
    // different stores stay separately selectable (audit).
    final byLabel = <String, ({LearnedStore store, LearnedEntry entry})>{};
    for (final m in matches) {
      var label = '${m.store.title}: ${m.entry.spoken}';
      if (byLabel.containsKey(label)) label = '$label [${m.entry.id}]';
      byLabel[label] = m;
    }
    return _names.ask(
      'learning',
      words,
      byLabel.keys.take(6).toList(),
      (pick) async {
        final m = byLabel[pick];
        if (m == null) return 'That one is not in the learned list any more.';
        return _forgetOne(m.store, m.entry);
      },
      keep: false, // a pick made to forget is not itself a thing learned
    );
  }

  /// Settlement is revalidated at the last moment (audit): the phone may
  /// have locked, or the entry may have gone, since the list was read — including
  /// when this runs as the deferred pick of a which-one question.
  Future<String> _forgetOne(LearnedStore store, LearnedEntry entry) async {
    if (_locked()) return 'I do not change anything I learned while the phone is locked.';
    final stillThere = (await store.list()).any((e) => e.id == entry.id);
    if (!stillThere) return 'That one is not in the learned list any more. Nothing was changed.';
    if (_locked()) return 'I do not change anything I learned while the phone is locked.';
    final ok = await store.forget(entry.id);
    return ok
        ? 'Forgotten: ${entry.label}. It will not be used again.'
        : 'I could not forget ${entry.label}. Nothing was changed; try again.';
  }

  static const _generic = {'the', 'my', 'that', 'name', 'names', 'thing', 'learned', 'learning', 'choice', 'pick', 'please', 'forget'};

  static bool _matches(LearnedEntry e, String said) {
    final label = HaleyNameMatch.plain(e.label);
    final id = HaleyNameMatch.plain(e.id.replaceAll('_', ' '));
    if (label.contains(said) || id.contains(said)) return true;
    final words = said.split(' ').where((w) => w.length > 2 && !_generic.contains(w)).toList();
    if (words.isEmpty) return false;
    final text = '$label $id ${HaleyNameMatch.plain(e.detail)}';
    return words.every((w) => text.contains(w));
  }
}

/// The learned switch routes as stored, without a shell: listing and forgetting read the
/// saved rows only, so a [SettingSend] that is never used stands in for the shell side.
final class LearnedSettingsAccess extends HaleyLearnedSettings {
  LearnedSettingsAccess() : super(send: _neverSent);

  static Future<({String? out, bool sent})> _neverSent(String _) async => (out: null, sent: false);
}

/// The one voice door to the index: "what have you learned" lists it, and a forget that names a
/// learned thing forgets it through the owning store. A bare "forget that" is memory's, or the choice
/// just made; "what have you learned about me" is her personality notes.
final class HaleyLearningRoute {
  HaleyLearningRoute({HaleyLearningIndex? index}) : _index = index ?? HaleyLearningIndex.instance;

  static final instance = HaleyLearningRoute();

  final HaleyLearningIndex _index;

  static const _learned = r"(?:you(?: ?ve| have)? (?:learned|learnt|picked up)|i(?: ?ve| have)? taught you|you(?: ?ve| have)? been taught)";
  static const _soFar = r'(?: (?:so far|from me|by now|until now|already|lately))*';
  static final _lead = RegExp(r'^(?:(?:hey |ok |okay )?haley |please |(?:can|could|will|would) you (?:please )?)+');
  static final _listWords = RegExp(
      '^(?:(?:what(?: (?:things|stuff|skills))?|which things) (?:have you (?:learned|learnt|picked up)|did you learn|did i teach you|have i taught you)$_soFar'
      '|(?:show me|tell me|list|read me)(?: (?:everything|all|all the things|the things|what|a list of what|a list of everything))*(?: that)? $_learned$_soFar)\$');
  static final _forgetWords = RegExp(
      '^(?:(?:forget|unlearn|erase|delete) (?:everything |what )?$_learned (?:about|for|with) (?:the |my )?(.+)'
      r'|(?:forget|unlearn|erase|delete) (?:that |the |my )?(.+?) (?:that )?you(?: ?ve| have)? (?:learned|learnt)'
      r'|forget (?:that |the |my )?learned (.+)'
      r'|unlearn (?:that |the |my )?(.+))$');

  static String _clean(String said) => HaleyNameMatch.plain(said.replaceAll(RegExp("[’']"), ' ')).replaceFirst(_lead, '');

  static String? _toForget(String said) {
    final m = _forgetWords.firstMatch(_clean(said));
    return m == null ? null : m[1] ?? m[2] ?? m[3] ?? m[4];
  }

  bool wants(String said) => _listWords.hasMatch(_clean(said)) || _toForget(said) != null;

  Future<String> answer(String said) async {
    final what = _toForget(said);
    return what == null ? _index.whatWasLearned() : _index.forgetThat(what);
  }
}
