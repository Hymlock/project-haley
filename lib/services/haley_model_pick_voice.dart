// Model selection by voice: what a job uses, changing it, and getting, adding, fixing, stopping or
// deleting a model. Every switch
// has a spoken path (owner's standing order). Only whole sentences that name one of Haley's jobs or
// one of her listed models are taken; anything else is left for the rest of Haley.
import 'haley_engine.dart';
import 'haley_model_catalog.dart';
import 'haley_model_choices.dart';
import 'haley_model_finder.dart';
import 'haley_model_vault.dart';
import 'haley_name_match.dart';
import 'haley_service_setup.dart';
import 'settings_service.dart';

final class HaleyModelPickVoice {
  HaleyModelPickVoice({HaleyModelChoices? choices, ModelVaultService? vault, HaleyModelFinder? finder})
      : _choices = choices ?? HaleyModelChoices.instance,
        _vault = vault ?? ModelVaultService.instance,
        _finder = finder ?? HaleyModelFinder.instance;
  static final instance = HaleyModelPickVoice();

  final HaleyModelChoices _choices;
  final ModelVaultService _vault;
  final HaleyModelFinder _finder;

  static const _jobWords = {
    'speech': 'hearing(?: me| you)?|listening(?: to me)?|speech(?: recognition)?',
    'chat': 'conversations?|chat(?:ting)?|talking|answering(?: questions)?',
    'agent': 'tools(?: and steps)?|planning|steps|phone tasks',
    'route': 'understanding(?: my)? requests|router|routing',
    'picture': 'pictures?|images?|making pictures',
    'vision': 'photo understanding|camera understanding|photo and camera understanding|describing photos|vision',
    'sound': 'sounds?|sound effects',
    'song': 'songs?|music|making songs',
    'translate': 'translat(?:ions?|ing)',
    'languages': '(?:hearing )?other languages|(?:the )?interpreter|interpreting',
    'voice': 'speaking(?: voice)?',
    'wake': 'wake (?:word|phrase)',
    'search': '(?:memory search|searching (?:my |your )?memor(?:y|ies))',
  };
  static final _job = '(?<job>${_jobWords.values.join('|')})';
  static const _slot = r'(?<slot>primary|main|first|secondary|second|fallback|backup)';
  static final _asks = RegExp('^(?:what|which) model (?:do you use|are you using|is used|does haley use|is (?:set )?) ?for $_job\$');
  /// What this phone can run, from each model's own capability check, not only the files in place.
  static final _canRun = RegExp(r'^(?:(?:what|which) (?:models? )?can (?:this|my|the) phone (?:run|use|handle)|(?:what|which) models? (?:will|would|can) run on (?:this|my|the) phone)$');
  /// Every job at once: "what models are you using", "which model are you running" (phone run, Dec 19).
  static final _asksAll = RegExp(r'^(?:what|which) models (?:do you use|do you have (?:set|in use)|are you (?:using|running|on)|is (?:in use|running)|are (?:in use|running|set)|does haley use|is haley (?:using|running))(?: right| (?:right )?now| on (?:this|my) phone| for (?:everything|each job|each thing))?$');
  static final _auto = RegExp('^(?:let (?:haley|the phone|yourself) (?:pick|choose) (?:the model )?for $_job|(?:set|put|change|switch) (?:the )?$_job(?: model)? (?:back )?to automatic)\$'.replaceFirst('(?<job>', '(?<job1>'));
  static final _sets = [
    RegExp('^(?:use|switch to|change to|put) (?<name>.+?) (?:as (?:my |the |your )?$_slot (?:model )?)?for $_job\$'),
    RegExp('^(?:make|set) (?<name>.+?) (?:as )?(?:my |the |your )?$_slot(?: model)? for $_job\$'),
    RegExp('^(?:set|change|switch|swap) (?:my |the |your )?$_job(?: model)? to (?<name>.+)\$'),
    RegExp('^(?:set|change|switch|swap) (?:my |the |your )?model for $_job to (?<name>.+)\$'),
    RegExp('^(?:set|change|switch|swap|make) (?:my |the |your )?$_slot(?: model)? for $_job (?:to |as )?(?<name>.+)\$'),
  ];
  static final _placeAuto = RegExp('^(?:(?:set|put|change|switch|make) (?:my |the |your )?$_slot(?: model)? for $_job (?:back )?(?:to )?automatic|clear (?:my |the |your )?${_slot.replaceFirst('slot', 'slot1')}(?: model)? for ${_job.replaceFirst('job', 'job1')})\$');
  static final _asksPlace = RegExp('^(?:what|which|who)(?: is| are| s)? (?:my |the |your )?(?:$_slot )?models?(?: are)?(?: set)? for $_job\$');
  static final _everything = RegExp('^(?:use|make|set) (?<name>.+?) (?:as )?(?:(?:my |the |your )?(?:primary|main|first) (?:model )?)?for everything(?: (?:it|you|she|he) can(?: do)?)?\$');
  static String _placeOf(String? slot) => switch (slot) { 'secondary' || 'second' => 'secondary', 'fallback' || 'backup' => 'fallback', _ => 'primary' };
  // "called" or "new" marks an AI model; "find a model airplane shop" is not one.
  static final _add = RegExp(r'^(?:add|find|search for|look for) (?:me )?(?:(?:a |an |the )?(?:new )?(?:chat )?model (?:called|named)|(?:a |the )?new (?:chat )?model) (?<name>.+)$');
  static final _addBare = RegExp(r'^add (?:a |another )?(?:new )?model$');
  static final _stop = RegExp(r'^(?:(?:stop|cancel) (?:downloading|getting) (?<name>.+)|(?:stop|cancel) (?:the |my )?(?<name1>.+) download)$');
  static final _delete = RegExp(r'^(?:delete|remove|uninstall) (?<name>.+?)(?: model(?: from (?:this|my|the) phone)?| from (?:this|my|the) phone)$');
  static final _drop = RegExp(r'^(?:take|remove) (?<name>.+?) (?:off|from) (?:the |my )?(?:model )?list$');
  static final _rerun = RegExp(r'^(?:(?:re ?run|run|redo) (?:the )?model picker(?: again)?|pick (?:the )?(?:best )?models? again)$');
  static final _back = RegExp(r'^(?:(?:put|bring|get) (?:back )?(?:my |the )?(?:old )?model (?:choices|picks)(?: back)?|restore (?:my |the )?(?:old )?model (?:choices|picks)|undo (?:the )?model picker)$');
  static final _fix = RegExp(r'^(?:fix|repair) (?:the |my )?(?:broken )?(?:model )?downloads?$|^fix (?:the )?(?<name>.+?) download$');
  static final _check = RegExp(r'^check (?:the |my |all )*(?:model downloads?|model links?|download links?)$|^are (?:the |my |any )?(?:model downloads?|model links?|download links?) (?:broken|working|ok|okay)$');
  static final _compare = RegExp(r'^(?:(?:turn|switch) (?<on>on|off) (?:the )?(?:compare hearing models|hearing model comparison|hearing comparison)|(?<go>start|stop) comparing (?:the )?hearing models)$');
  static final _provider = [
    RegExp(r'^(?:use|switch to|change to) (?:the )?(?<name>.+?)(?: model)?(?: from (?<from>.+?))? (?:as|for) (?:my |the |your )?online model$'),
    RegExp(r'^(?:set|change|switch) (?:my |the |your )?online (?:model|provider) to (?:the )?(?<name>.+?)(?: model)?(?: from (?<from>.+))?$'),
    RegExp(r'^(?:use|switch to|change to) (?:the )?(?<name>.+?) model from (?<from>.+)$'),
  ];
  static final _online = RegExp(r'^(?:(?:use|pick|choose|switch to|change to) (?:a different|another) online model|(?:change|switch) (?:my |the |your )?online model'
      r'|(?:which|what) online models (?:are there|can i use|can you use|do you have|do i have))(?: from (?<from>.+))?$');

  // These read the words as said: an address or a file name keeps its dots and slashes.
  static final _file = RegExp(r'^(?:use|add|import|bring in) (?:the |a |my )?model file (?:(?:in|from) (?:my |the )?(?<where>downloads?|documents?)(?: folder)? )?'
      r'(?:(?:called|named) )?(?<name>.+?)(?: (?:in|from) (?:my |the )?(?<where2>downloads?|documents?)(?: folder)?)?$', caseSensitive: false);
  static final _addFrom = RegExp(r'^add (?:a |the |this )?(?:new )?(?:chat )?model (?:from|at|called|named) (?:the )?(?:(?:web )?(?:address|link|page) )?(?<url>.+)$', caseSensitive: false);
  static final _moved = [
    RegExp(r'^(?:the )?(?:new |right )?(?:web )?(?:address|link|location) (?:for|of) (?:the )?(?<name>.+?)(?: model| download)* is (?<url>.+)$', caseSensitive: false),
    RegExp(r'^(?:use|set) (?:the )?(?:web )?(?:address|link) (?<url>.+?) for (?:the )?(?<name>.+?)(?: model| download)*$', caseSensitive: false),
  ];
  static final _get = RegExp(r'^(?:download|get|install) (?<name>.+)$');

  static String _plain(String s) => s.toLowerCase().replaceAll(RegExp(r"[^a-z0-9]+"), ' ').trim();

  static String? _group(RegExpMatch m, String name) => m.groupNames.contains(name) ? m.namedGroup(name) : null;

  static String _jobOf(String said) => _jobWords.entries.firstWhere((e) => RegExp('^(?:${e.value})\$').hasMatch(said)).key;

  /// Words many names share; one of them alone does not name a model.
  static const _common = {'small', 'large', 'medium', 'model', 'open', 'audio', 'speech', 'hearing', 'directly', 'wake', 'word', 'phone', 'this', 'own',
    'voice', 'built', 'in', 's', 'planner', 'listening', 'recogniser', 'spotter', 'music', 'sound', 'song', 'songs'};

  /// The models [said] can mean: every word said is in the name.
  static List<ModelChoice> _named(String said, Iterable<ModelChoice> of) {
    final words = _plain(said).split(' ').where((w) => !const {'the', 'model', 'my', 'your', 'a', 'please', ''}.contains(w)).toList();
    if (words.isEmpty || (words.length == 1 && _common.contains(words.single))) return const [];
    final out = <String, ModelChoice>{};
    for (final m in of) {
      final name = '${_plain(m.name)} ${_plain(m.id)}'.split(' ').toSet();
      if (words.every(name.contains)) out.putIfAbsent(m.name, () => m);
    }
    return out.values.toList();
  }

  static const _digits = {'zero': '0', 'one': '1', 'two': '2', 'three': '3', 'four': '4', 'five': '5', 'six': '6', 'seven': '7', 'eight': '8', 'nine': '9'};

  /// A name in parts that match however it was said or written: "grok four fast" and "grok-4-fast".
  static List<String> _bits(String s) => [
        for (final m in RegExp(r'[a-z]+|\d+').allMatches(s.toLowerCase()))
          if (!const {'point', 'dot', 'dash', 'the', 'model', 'file', 'gguf'}.contains(m[0])) _digits[m[0]] ?? m[0]!,
      ];

  /// Those of [of] that hold every part said; only the exact one when there is one.
  static List<T> _like<T>(String said, Iterable<T> of, String Function(T) name) {
    final want = _bits(said);
    if (want.isEmpty) return const [];
    final some = [for (final o in of) if (want.every(_bits(name(o)).contains)) o];
    final same = [for (final o in some) if (_bits(name(o)).join(' ') == want.join(' ')) o];
    return same.length == 1 ? same : some;
  }

  /// A web address as it was said or typed: "hugging face dot co slash maker slash name". Null when it is none.
  static String? address(String said) {
    var s = said.trim().replaceFirst(RegExp(r'^https?\s*(?:colon|:)\s*(?:(?:forward )?slash\s*|/){2}', caseSensitive: false), '');
    for (final (word, sign) in const [('dot', '.'), ('(?:forward )?slash', '/'), ('(?:dash|hyphen|minus)', '-'), ('underscore', '_')]) {
      s = s.replaceAll(RegExp('\\s+$word\\s+', caseSensitive: false), sign);
    }
    final at = s.indexOf('/');
    if (at < 1 || at == s.length - 1) return null;
    return HaleyModelFinder.direct('${s.substring(0, at).replaceAll(' ', '')}${s.substring(at).trim().replaceAll(RegExp(r'\s+'), '-')}');
  }

  /// The reply, or null when the sentence is not about Haley's models.
  /// Locked, she says what a job uses but changes nothing.
  /// The last [answer] needed what only Haley's screen serves: it is not to be said, and the
  /// request goes to her screen instead.
  bool get neededScreen => _vault.missedHere;

  Future<String?> answer(String text, {bool unlocked = true}) async {
    _vault.missedHere = false;
    final t = _plain(text)
        .replaceFirst(RegExp(r'^(?:(?:hey )?haley |please |(?:can|could|will|would) you |i (?:want|would like|d like) (?:you )?to )+'), '')
        .replaceFirst(RegExp(r'(?: please| now| instead)+$'), '');
    if (await HaleyEngine.answer(t, unlocked: unlocked) case final engine?) return engine;
    final asks = _asks.firstMatch(t), auto = _auto.firstMatch(t);
    if (_canRun.hasMatch(t)) {
      final List<ModelChoice> all;
      try {
        all = await _choices.list();
      } on Object {
        return null; // no model list in this build
      }
      final local = all.where((m) => !m.online);
      List<String> names(Iterable<ModelChoice> ms) => {for (final m in ms) m.name}.toList();
      final ready = names(local.where((m) => m.present && m.blocked.isEmpty));
      final could = names(local.where((m) => !m.present && m.blocked.isEmpty)).where((n) => !ready.contains(n)).toList();
      final no = {for (final m in local.where((m) => m.blocked.isNotEmpty)) m.name: m.blocked};
      final online = names(all.where((m) => m.online && m.present));
      return [
        ready.isEmpty ? 'No model on this phone is ready to run yet.' : 'Ready on this phone: ${ready.join(', ')}.',
        if (could.isNotEmpty) 'It can also run, once downloaded: ${could.join(', ')}.',
        if (no.isNotEmpty) 'It cannot run: ${no.entries.map((e) => '${e.key} (${e.value})').join('; ')}.',
        if (online.isNotEmpty) 'Online: ${online.join(', ')}.',
      ].join(' ');
    }
    if (_asksAll.hasMatch(t)) {
      final List<ModelChoice> all;
      try {
        all = await _choices.list();
      } on Object {
        return null; // no model list in this build
      }
      final used = [
        for (final job in HaleyModelChoices.jobs.keys)
          if (all.where((m) => m.job == job && m.inUse).firstOrNull case final m?) 'For ${HaleyModelChoices.jobs[job]} I use ${m.name}.',
      ];
      return used.isEmpty ? 'No model is set for any job on this phone yet. Open Model Vault to add one.' : used.join(' ');
    }
    const locked = 'Unlock your phone first, then ask me again.';
    final other = await _others(t, text, unlocked ? null : locked);
    if (other != null) return other;
    final set = _sets.map((r) => r.firstMatch(t)).nonNulls.firstOrNull, get = _get.firstMatch(t);
    final place = _placeAuto.firstMatch(t), which = _asksPlace.firstMatch(t), whole = _everything.firstMatch(t);
    if ([asks, auto, set, get, place, which, whole].every((m) => m == null)) return null;
    final List<ModelChoice> all;
    try {
      all = await _choices.list();
    } on Object {
      return null; // no model list in this build
    }
    if (asks != null) {
      final job = _jobOf(asks.namedGroup('job')!), now = all.where((m) => m.job == job && m.inUse).firstOrNull;
      return now == null ? 'Nothing does ${HaleyModelChoices.jobs[job]} on this phone yet.' : 'For ${HaleyModelChoices.jobs[job]} I use ${now.name}.';
    }
    if (which != null) {
      final job = _jobOf(which.namedGroup('job')!), title = HaleyModelChoices.jobs[job]!, slot = which.namedGroup('slot');
      String at(String s) {
        final m = all.where((m) => m.job == job && m.slot == s).firstOrNull;
        return '${HaleyModelChoices.slotNames[s]}: ${m == null ? 'nothing' : '${m.name}${m.auto ? ', automatic' : ''}${m.present ? '' : m.online ? ', not connected' : ', not on this phone'}'}';
      }
      return 'For $title. ${(slot == null ? HaleyModelChoices.slots : [_placeOf(slot)]).map(at).join('. ')}.';
    }
    if (place != null) {
      if (!unlocked) return locked;
      final job = _jobOf(place.namedGroup('job') ?? place.namedGroup('job1')!), slot = _placeOf(place.namedGroup('slot') ?? place.namedGroup('slot1'));
      return await _choices.place(job, slot, '', all) ? 'The ${HaleyModelChoices.slotNames[slot]} for ${HaleyModelChoices.jobs[job]} is automatic again.' : 'I could not change that. Nothing else changed.';
    }
    if (whole != null) {
      final found = _named(whole.namedGroup('name')!, all.where((m) => m.present && m.blocked.isEmpty));
      if (found.isEmpty) return null;
      if (!unlocked) return locked;
      // An online model has another name in some jobs; it is one choice.
      final one = found.every((m) => m.online) ? [found.first] : found;
      return _one('model for everything', whole.namedGroup('name')!, one, (m) async {
        final ok = m.slot == 'primary' && !m.auto || await _choices.change(m.job, m.id, all);
        return ok ? _everywhere(m, HaleyModelChoices.alsoDoes(m, all), all) : 'I could not change that. Nothing else changed.';
      });
    }
    if (auto != null) {
      if (!unlocked) return locked;
      final job = _jobOf(_group(auto, 'job1') ?? _group(auto, 'job')!);
      return await _choices.automatic(job) ? '${HaleyModelChoices.jobs[job]} follows the best order for this phone again.' : 'I could not change that. Nothing else changed.';
    }
    if (set != null) return _set(_jobOf(set.namedGroup('job')!), set.namedGroup('name')!, _group(set, 'slot'), all, unlocked ? null : locked);
    final found = _named(get!.namedGroup('name')!, all.where((m) => !m.online && (m.present || m.downloads.isNotEmpty)));
    if (found.isEmpty) return null;
    if (!unlocked) return locked;
    return _one('model download', get.namedGroup('name')!, found, (m) => _fetch(m, all));
  }

  /// A question only a clear yes answers; nothing is remembered from it.
  static String _sure(String question, String yes, Future<String> Function() run) {
    HaleyNameMatch.instance.ask('model change', yes, [yes], (_) => run(), keep: false, strict: true);
    return question;
  }

  /// The rest of the page's buttons. Null when [t] is none of them.
  Future<String?> _others(String t, String said, String? locked) async {
    final compare = _compare.firstMatch(t);
    if (compare != null) {
      if (locked != null) return locked;
      final on = const {'on', 'start'}.contains(compare.namedGroup('on') ?? compare.namedGroup('go'));
      await _choices.setCompare(on);
      return on ? 'Comparing the hearing models. Replies are a little slower, and both readings go in the diagnostics log.' : 'I stopped comparing the hearing models.';
    }
    if (_rerun.hasMatch(t)) {
      return locked ?? _sure('I check this phone and pick the best model for every job again. ${await _choices.rerunWords()} Shall I?', 'Pick again',
          () async => await _choices.rerunPicker() ? 'Done. Each job now uses the best model for this phone. Say "put my model choices back" to undo it.' : 'The picker could not run. Nothing changed.');
    }
    if (_back.hasMatch(t)) {
      return locked ?? (await _choices.putBackCleared() ? 'Your model choices are back as they were.' : 'There are no cleared model choices to put back.');
    }
    if (_addBare.hasMatch(t)) return 'Tell me its name, like "add a model called Qwen3 4B".';
    final provider = _provider.map((r) => r.firstMatch(t)).nonNulls.firstOrNull;
    if (provider != null) return _useOnline(provider.namedGroup('name')!, _group(provider, 'from'), locked);
    final online = _online.firstMatch(t);
    if (online != null) return _useOnline('', online.namedGroup('from'), locked);
    final raw = said.trim().replaceFirst(RegExp(r'[\s.!?]+$'), '')
        .replaceFirst(RegExp(r'^(?:(?:hey )?haley,? |please |(?:can|could|will|would) you )+', caseSensitive: false), '');
    final moved = _moved.map((r) => r.firstMatch(raw)).nonNulls.firstOrNull;
    if (moved != null) return _move(moved.namedGroup('name')!, address(moved.namedGroup('url')!), locked);
    final from = address(_addFrom.firstMatch(raw)?.namedGroup('url') ?? '');
    if (from != null) return locked ?? _sure('I heard ${_aloud(from)}. Is that the right address?', 'Yes, look there', () => _find(from));
    final file = _file.firstMatch(raw);
    if (file != null) return locked ?? _useFile(file.namedGroup('name')!, file.namedGroup('where') ?? file.namedGroup('where2') ?? '');
    final add = _add.firstMatch(t);
    if (add != null) {
      // The name as it was said: "Qwen3.5" keeps its dot.
      final name = RegExp(r'\bmodel(?:\s+(?:called|named))?\s+(.+?)[\s.!?]*$', caseSensitive: false).firstMatch(said)?[1] ?? add.namedGroup('name')!;
      return locked ?? _find(name);
    }
    if (_check.hasMatch(t) || _fix.hasMatch(t)) return _links(_fix.firstMatch(t), locked);
    final stop = _stop.firstMatch(t), delete = _delete.firstMatch(t), drop = _drop.firstMatch(t);
    if (stop == null && delete == null && drop == null) return null;
    final List<ModelChoice> all;
    try {
      all = await _choices.list();
    } on Object {
      return null;
    }
    if (stop != null) {
      final now = await _vault.status();
      bool busy(ModelChoice m) => m.downloads.any((id) => now.item(id)?.busy ?? false);
      final found = _named(stop.namedGroup('name') ?? stop.namedGroup('name1')!, all.where(busy));
      if (found.isEmpty) return null;
      return locked ?? _one('model stop', 'stop', found, (m) async {
        for (final id in m.downloads) {
          if (now.item(id)?.busy ?? false) await _vault.cancel(id);
        }
        return 'I stopped downloading ${m.name}.';
      });
    }
    if (drop != null) {
      final found = _named(drop.namedGroup('name')!, all.where((m) => m.own && !m.present));
      if (found.isEmpty) return null;
      return locked ?? _one('model list', drop.namedGroup('name')!, found, (m) async {
        await _vault.dropOwn(m.id);
        return '${m.name} is off the list.';
      });
    }
    final found = _named(delete!.namedGroup('name')!, all.where((m) => !m.online && m.ownBytes > 0));
    if (found.isEmpty) return null;
    return locked ?? _one('model delete', delete.namedGroup('name')!, found, (m) async => _sure(
        [
          'Deleting ${m.name} frees ${ModelChoice.sized(m.ownBytes)}.',
          if (m.alsoLost.isNotEmpty) 'It also takes away ${m.alsoLost.join(', ')}.',
          'Shall I delete it?',
        ].join(' '),
        'Delete ${m.name}',
        () async {
          final freed = await _choices.delete(m.job, m.id);
          return freed > 0 ? 'Deleted ${m.name}. That freed ${ModelChoice.sized(freed)}.' : 'Nothing was deleted.';
        }));
  }

  static String? _providerOf(String name) {
    final words = _plain(name);
    return SettingsService.providers.entries
        .where((p) => _plain(p.key) == words || _plain(p.value.label) == words || _plain(p.value.label).split(' ').contains(words)).firstOrNull?.key;
  }

  /// A provider by name, or one of a provider's own models; no [name]: what there is to choose from.
  Future<String?> _useOnline(String name, String? from, String? locked) async {
    final s = SettingsService.instance, whole = from == null && name.isNotEmpty ? _providerOf(name) : null;
    final id = whole ?? (from == null ? s.provider : _providerOf(from));
    if (id == null) return null;
    if (locked != null) return locked;
    await s.keysLoaded.timeout(const Duration(seconds: 3), onTimeout: () {});
    final label = SettingsService.providers[id]!.label;
    if (!s.connected(id)) return '$label is not connected yet. Add its key in Model selection, Online AI providers.';
    if (whole != null) {
      await s.setProvider(id);
      return _led('The online model is now from $label.');
    }
    if (_finder.closed case final why?) return why;
    final now = s.choiceFor(id), offered = await HaleyModelCatalog.list(baseUrl: now.baseUrl, key: s.keyOf(id));
    if (offered.models.isEmpty) return offered.problem ?? '$label listed no models.';
    Future<String> use(String model) async {
      await s.setChoice(id, baseUrl: now.baseUrl, model: model);
      if (s.provider != id) await s.setProvider(id);
      return _led('The online model is now $model from $label.');
    }

    final found = name.isEmpty ? HaleyServiceSetup.forTalk(offered.models).where((m) => m != now.model).toList() : _like(name, offered.models, (m) => m);
    if (found.isEmpty) return name.isEmpty ? '$label offers no other model for talking.' : '$label offers no model called $name.';
    if (name.isNotEmpty && found.length == 1) return use(found.single);
    final some = found.take(5).toList();
    if (name.isNotEmpty) return HaleyNameMatch.instance.choose('online model', name, some, use);
    HaleyNameMatch.instance.ask('online model', name, some, use, keep: false);
    return '$label has ${some.join(', ')}${found.length > some.length ? ', and ${found.length - some.length} more you can name' : ''}. Say the one you want.';
  }

  static String _aloud(String url) => url.replaceFirst('https://', '');

  /// The owner gives the new address of a listed model's file. It is read back before anything is asked there.
  Future<String?> _move(String name, String? url, String? locked) async {
    if (url == null) return null;
    final found = _like(name, (await _vault.status()).items.where((i) => !i.present), (i) => i.title);
    if (found.isEmpty) return null;
    if (locked != null) return locked;
    if (found.length > 1) return 'Say the whole name: ${found.map((i) => i.title).join(', ')}.';
    final i = found.single;
    return _sure('I heard ${_aloud(url)} for ${i.title}. Shall I use it?', 'Use it',
        () async => await _finder.use(i, url) ?? '${i.title} now downloads from there. Say "download ${i.title}" to get it.');
  }

  /// A model file already on the phone, by its name.
  Future<String> _useFile(String name, String where) async {
    final known = await _vault.scan();
    if (known == null) {
      return _sure('I may not look through your files yet. Shall I open that setting?', 'Open it', () async => await _vault.openAccess()
          ? 'Turn on all files access for Haley there, then ask me again.' : 'I could not open it. Model Vault has a button for it.');
    }
    final folder = where.isEmpty ? '' : '/${where.toLowerCase().replaceFirst(RegExp(r's$'), '')}';
    final files = [
      for (final f in known) (name: f.name, path: f.path ?? '', size: f.size, why: '', run: () => _vault.import(f, move: true)),
      for (final f in _vault.lastOthers) (name: f.name, path: f.path, size: f.size, why: f.why, run: () => _finder.addFile(f)),
    ].where((f) => f.path.toLowerCase().contains(folder));
    final found = _like(name, files, (f) => f.name);
    if (found.isEmpty) return 'I found no model file called $name${where.isEmpty ? '' : ' in $where'}.';
    if (found.length > 1) {
      return HaleyNameMatch.instance.choose('model file', name, [for (final f in found.take(5)) f.name], (pick) => _useFile(pick, where));
    }
    final f = found.single;
    if (f.why.isNotEmpty) return '${f.name} cannot be used here. ${f.why}';
    return _sure('I found ${f.name}, ${vaultSize(f.size)}. I move it into my own folder and check it. Your picks stay as they are. Shall I?', 'Use it',
        () async => await f.run() ?? 'Checking ${f.name}. When it is ready, say which job should use it.');
  }

  Future<String> _find(String name) async {
    if (_finder.closed case final why?) return why;
    final found = await _finder.find(name, await _vault.status()), can = [for (final f in found) if (f.why.isEmpty) f].take(3).toList();
    if (found.isEmpty) return 'I found no model called $name.';
    if (can.isEmpty) return 'I found ${found.first.name}, but it cannot be used here. ${found.first.why} An online model works on any phone.';
    Future<String> add(FoundModel f) async =>
        await _finder.add(f) ?? 'Downloading ${f.name}, ${vaultSize(f.size)}, on Wi-Fi. Your picks stay as they are. I have not been tested with this one.';
    String title(FoundModel f) => '${f.name} from ${f.publisher}';
    if (can.length == 1) return _sure('I found ${title(can.single)}, ${vaultSize(can.single.size)}. Shall I download it?', 'Download it', () => add(can.single));
    HaleyNameMatch.instance.ask('model add', name, [for (final f in can) title(f)], (pick) => add(can.firstWhere((f) => title(f) == pick)), keep: false);
    return 'I found ${can.map((f) => '${title(f)}, ${vaultSize(f.size)}').join('; ')}. Tell me the one to download.';
  }

  /// Asks about every download address, and with [fix] mends the broken ones from an exact copy elsewhere.
  Future<String?> _links(RegExpMatch? fix, String? locked) async {
    final now = await _vault.status();
    final name = fix?.namedGroup('name');
    bool meant(ModelVaultItem i) => name == null || _plain(name).split(' ').every(_plain(i.title).split(' ').contains);
    if (name != null && !now.items.any(meant)) return null;
    if (locked != null) return locked;
    if (_finder.closed case final why?) return why;
    final broken = [for (final id in await _finder.check(now, again: true)) ?now.item(id)].where(meant).toList();
    if (broken.isEmpty) return 'I found no broken model downloads.';
    if (fix == null) return 'These downloads no longer work: ${broken.map((i) => i.title).join(', ')}. Say "fix the model downloads" and I look for the same files elsewhere.';
    final done = <String>[], left = <String>[];
    for (final i in broken) {
      final at = await _finder.elsewhere(i);
      (at != null && await _finder.use(i, at.url) == null ? done : left).add(i.title);
    }
    return [
      if (done.isNotEmpty) 'Fixed: ${done.join(', ')}.',
      if (left.isNotEmpty) 'I found no other copy of ${left.join(', ')}. If you have the file, say "use the model file called" and its name. Or say "the new address for", the model, "is", and the address.',
    ].join(' ');
  }

  /// Several fit: the owner is asked once, and the answer is remembered.
  static Future<String> _one(String kind, String heard, List<ModelChoice> of, Future<String> Function(ModelChoice m) run) => of.length == 1
      ? run(of.single)
      : HaleyNameMatch.instance.choose(kind, heard, [for (final m in of) m.name], (name) => run(of.firstWhere((m) => m.name == name)));

  Future<String?> _set(String job, String name, String? slot, List<ModelChoice> all, String? locked) async {
    final found = _named(name, all.where((m) => m.job == job)), title = HaleyModelChoices.jobs[job]!;
    if (found.isEmpty) return null;
    if (locked != null) return locked;
    return _one('$job model', name, found, (m) => _place(m, title, slot, all));
  }

  Future<String> _place(ModelChoice m, String title, String? slot, List<ModelChoice> all) async {
    if (m.blocked.isNotEmpty) return '${m.name} does not run on this phone. ${m.blocked}';
    if (!m.present) {
      return m.online
          ? 'No online model is ready for $title. Connect a provider in Settings, Model provider, with Online features on.'
          : '${m.name} is not on this phone yet${m.size.isEmpty ? '' : ' (${m.size})'}. Say "download ${m.name}" first.';
    }
    final place = _placeOf(slot);
    final ok = await _choices.place(m.job, place, m.id, all);
    if (!ok) return 'I could not change that. Nothing else changed.';
    final more = place == 'primary' ? HaleyModelChoices.alsoDoes(m, all) : const <ModelChoice>[];
    if (more.isNotEmpty) {
      final mine = HaleyModelChoices.replaced(more, all);
      return _sure('$title now uses ${m.name}. It can also do ${more.map((o) => HaleyModelChoices.jobs[o.job]).join(', ')}.'
          '${mine.isEmpty ? '' : ' That would replace your own choice for ${mine.join(', ')}.'} Shall I use it first for those too?', 'Use it for all', () => _everywhere(m, more, all));
    }
    return place == 'primary' ? '$title now uses ${m.name}.' : '${m.name} is now the ${HaleyModelChoices.slotNames[place]} for $title.';
  }

  /// One model by its id, for a command that names it ("switch to Gemma"); "auto" makes the job
  /// automatic. Null when there is no model list here.
  Future<String?> use(String job, String id) async {
    final List<ModelChoice> all;
    try {
      all = await _choices.list();
    } on Object {
      return null;
    }
    final title = HaleyModelChoices.jobs[job]!;
    if (id == 'auto') return await _choices.automatic(job) ? '$title follows the best order for this phone again.' : 'I could not change that. Nothing else changed.';
    final m = all.where((m) => m.job == job && m.id == id).firstOrNull;
    return m == null ? null : _place(m, title, null, all);
  }

  /// After the online model was changed by voice: the jobs a choice keeps from it are offered.
  Future<String> _led(String said) async {
    List<ModelChoice> all;
    try {
      all = await _choices.list();
    } on Object {
      all = const [];
    }
    final held = HaleyModelChoices.heldFromOnline(all);
    if (held.isEmpty) return '$said Every job that uses the online model follows.';
    final jobs = held.map((m) => HaleyModelChoices.jobs[m.job]).join(', ');
    return _sure('$said Another model is still first for $jobs. Shall I use the online one first there too?', 'Use it for all',
        () async => await _choices.lead(held, all) ? 'The online model is now first for $jobs.' : 'I could not change every job. Model selection shows what each one uses.');
  }

  Future<String> _everywhere(ModelChoice m, List<ModelChoice> more, List<ModelChoice> all) async {
    if (!await _choices.lead(more, all)) return 'I could not change every job. Model selection shows what each one uses.';
    return '${m.name} is now first for ${[m, ...more].map((o) => HaleyModelChoices.jobs[o.job]).join(', ')}.';
  }

  Future<String> _fetch(ModelChoice m, List<ModelChoice> all) async {
    if (m.present) return '${m.name} is already on this phone.';
    if (m.blocked.isNotEmpty) {
      return _sure('${m.name} does not run on this phone. ${m.blocked} I can still download it${m.size.isEmpty ? '' : ', ${m.size}'}, but I cannot use it here. Shall I?',
          'Download it anyway', () => _start(m, all));
    }
    return _start(m, all);
  }

  Future<String> _start(ModelChoice m, List<ModelChoice> all) async {
    final now = await _vault.status();
    if (!now.online) return 'Downloading needs Online features, and they are off.';
    return await (m.blocked.isEmpty ? _vault.downloadAll(m.downloads, now) : _vault.downloadAnyway(m.downloads, now)) ??
        'Downloading ${m.name}${m.size.isEmpty ? '' : ', ${m.size}'}, on Wi-Fi. Your picks stay as they are. Model selection shows how far it is.';
  }
}
