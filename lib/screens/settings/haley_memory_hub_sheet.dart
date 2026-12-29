import '../../widgets/haley_loading.dart';
import 'package:flutter/material.dart';

import '../../models/skill.dart';
import '../../services/conversational_memory_service.dart';
import '../../services/haley_approvals.dart';
import '../../services/haley_experience.dart';
import '../../services/haley_learned_meaning.dart';
import '../../services/haley_memory.dart';
import '../../services/haley_memory_history_filter.dart';
import '../../services/haley_personality_growth.dart';
import '../../services/owner_memory.dart';
import '../../services/skill_memory_service.dart';
import '../../services/workflow_service.dart';
import 'jarvis_settings_screen.dart';

/// Everything Haley remembers, in one place (owner, Dec 6). Opened from Jarvis's existing
/// "Conversational Memory & Facts > Manage" row in Settings > Memory and privacy; every
/// action here is also a voice command (HaleyMemory.handleVoice).
class HaleyMemoryHubSheet extends StatefulWidget {
  const HaleyMemoryHubSheet({super.key, this.initialSearch = ''});
  final String initialSearch;

  static Future<void> open(BuildContext context, {String query = ''}) => showModalBottomSheet<void>(
        context: context,
        isScrollControlled: true,
        builder: (_) => FractionallySizedBox(heightFactor: 0.92, child: HaleyMemoryHubSheet(initialSearch: query)),
      );

  @override
  State<HaleyMemoryHubSheet> createState() => _HaleyMemoryHubSheetState();
}

class _HaleyMemoryHubSheetState extends State<HaleyMemoryHubSheet> with WidgetsBindingObserver {
  final _hub = HaleyMemory.instance;
  final _growth = HaleyPersonalityGrowth.instance;
  final _approvals = HaleyApprovals.instance;
  List<Skill> _macros = const [];
  List<HaleyLesson> _lessons = const [];
  bool _learningPaused = false;
  bool _loading = true;
  final _search = TextEditingController();
  final _dialogEpoch = ValueNotifier<int>(0);
  String _query = '';
  bool _away = false, _queryClearedOnLeave = false;
  bool _checkingReturn = false, _returnUnavailable = false;
  Future<void> _foregroundRead = Future<void>.value();
  final _criteria = <String, String>{};

  MemoryHistoryFilter get _filter {
    final dates = _dates;
    return MemoryHistoryFilter(_query,
      person: _criteria['Person'] ?? '', topic: _criteria['Topic'] ?? '',
      from: dates?.start,
      until: dates == null ? null : DateTime(dates.end.year, dates.end.month, dates.end.day + 1),
    );
  }

  bool _foregroundCurrent(int expected) =>
      mounted && !_away && !HaleyExperience.locked && _dialogEpoch.value == expected;

  bool _privateCurrent(int expected) =>
      _foregroundCurrent(expected) && !_checkingReturn && !_returnUnavailable;

  Widget _dialogBody(BuildContext context, int expected, WidgetBuilder builder) =>
      ValueListenableBuilder<int>(
        valueListenable: _dialogEpoch,
        builder: (_, __, ___) => _privateCurrent(expected) ? builder(context) : AlertDialog(
          content: const Text('Private memory closed. Open it again to continue.'),
          actions: [TextButton(onPressed: () => Navigator.of(context).pop(), child: const Text('Close'))],
        ),
      );

  Future<T?> _privateDialog<T>(WidgetBuilder builder) async {
    final epoch = _dialogEpoch.value;
    if (!_privateCurrent(epoch)) return null;
    final result = await showDialog<T>(context: context, builder: (dialog) => _dialogBody(dialog, epoch, builder));
    return _privateCurrent(epoch) ? result : null;
  }

  Future<void> _editCriterion(String label) async {
    if (HaleyExperience.locked) return;
    var value = _criteria[label] ?? '';
    final result = await _privateDialog<String>((dialog) =>
      AlertDialog(
        scrollable: true,
        title: Text('Filter by ${label.toLowerCase()}'),
        content: TextFormField(
          initialValue: value,
          autofocus: true,
          maxLength: 100,
          enableSuggestions: false,
          autocorrect: false,
          enableIMEPersonalizedLearning: false,
          textInputAction: TextInputAction.search,
          decoration: InputDecoration(
            labelText: label == 'Person' ? 'Name you mentioned' : 'Topic you mentioned',
            helperText: 'Matches consecutive words in your messages only.',
            helperMaxLines: 3,
          ),
          onChanged: (text) => value = text,
          onFieldSubmitted: (text) => Navigator.pop(dialog, text.trim()),
        ),
        actions: [
          TextButton(onPressed: () => Navigator.pop(dialog), child: const Text('Cancel')),
          FilledButton(onPressed: () => Navigator.pop(dialog, value.trim()), child: const Text('Apply')),
        ],
      ));
    if (!mounted || result == null || HaleyExperience.locked) return;
    _filtersChanged(() {
      if (result.isEmpty) {
        _criteria.remove(label);
      } else {
        _criteria[label] = result;
      }
    });
  }
  DateTimeRange? _dates;
  String _kind = 'All';
  RelatedMemoryExchanges? _related;
  bool Function(String)? _meaningOwnerFilter;
  bool _relatedBusy = false, _relatedUnavailable = false;
  int _relatedRequest = 0;
  int _factLimit = 30, _episodeLimit = 30, _summaryLimit = 15;

  bool get _filtersActive => _criteria.isNotEmpty || _query.isNotEmpty || _dates != null || _kind != 'All';

  void _filtersChanged(VoidCallback change) => setState(() {
    change();
    _relatedRequest++;
    _related = null;
    _meaningOwnerFilter = null;
    _relatedBusy = false;
    _relatedUnavailable = false;
    _factLimit = 30;
    _episodeLimit = 30;
    _summaryLimit = 15;
  });

  Future<void> _findRelated({bool older = false}) async {
    if (_relatedBusy || _query.isEmpty || HaleyExperience.locked || _away) return;
    final previous = older ? _related : null;
    if (older && previous?.hasOlder != true) return;
    final request = ++_relatedRequest;
    final filter = _filter;
    final scope = _dialogEpoch.value;
    if (!older) _meaningOwnerFilter = filter.matchesOwner;
    setState(() {
      _relatedBusy = true;
      _relatedUnavailable = false;
      if (!older) _related = null;
    });
    RelatedMemoryExchanges? found;
    try {
      found = await _hub.findRelatedExchanges(_query, from: filter.from, until: filter.until,
        includeOwnerText: _meaningOwnerFilter, older: previous,
        stillCurrent: () => _privateCurrent(scope) && request == _relatedRequest);
    } on Exception {
      // Whole-history word search does not depend on the optional model.
    }
    if (!_privateCurrent(scope) || request != _relatedRequest) return;
    setState(() {
      _related = found ?? previous;
      _relatedBusy = false;
      _relatedUnavailable = found == null;
    });
  }

  Future<void> _pickDates() async {
    final epoch = _dialogEpoch.value;
    if (!_privateCurrent(epoch)) return;
    final now = DateTime.now();
    final range = await showDateRangePicker(
      context: context, firstDate: DateTime(1970), lastDate: DateTime(now.year + 1),
      initialDateRange: _dates,
      builder: (dialog, child) => _dialogBody(dialog, epoch, (_) => child ?? const SizedBox.shrink()),
    );
    if (range != null && _privateCurrent(epoch)) _filtersChanged(() => _dates = range);
  }

  Future<void> _eraseDates(DateTimeRange range) async {
    final epoch = _dialogEpoch.value;
    if (!_privateCurrent(epoch)) return;
    final reviewed = await _hub.reviewHistoryRange(range.start,
        DateTime(range.end.year, range.end.month, range.end.day + 1));
    if (!_privateCurrent(epoch) || !identical(_dates, range)) return;
    if (reviewed == null) {
      _say('The history could not be reviewed. Nothing was deleted.', '');
      return;
    }
    final turns = reviewed.exchangeCount, summaries = reviewed.summaryCount;
    if (turns + summaries == 0) {
      _say('There is no saved history for those dates.', '');
      return;
    }
    final dates = range.start == range.end ? _dayLabel(range.start)
        : '${_dayLabel(range.start)} through ${_dayLabel(range.end)}';
    if (!await _confirm('Delete history for these dates?',
        'Delete $turns saved ${turns == 1 ? 'conversation' : 'conversations'} '
        'and $summaries ${summaries == 1 ? 'day summary' : 'day summaries'} for $dates? '
        'This includes exchanges kept only for undo. Saved facts and other dates stay. This cannot be undone.',
        'Delete history') || !_privateCurrent(epoch) || !identical(_dates, range)) return;
    _say(await _hub.forgetHistoryRange(reviewed), 'History for those dates deleted.');
  }

  static String _dayLabel(DateTime d) =>
      '${d.year}-${d.month.toString().padLeft(2, '0')}-${d.day.toString().padLeft(2, '0')}';

  Future<void> _readExchange(Map<String, Object?> ep) async {
    if (HaleyExperience.locked) return;
    final at = ep['at'] as num?;
    await _privateDialog<void>((dialog) => ListenableBuilder(
      listenable: _hub,
      builder: (_, __) {
        final available = !HaleyExperience.locked && _hub.available && _hub.episodes.any((row) =>
            row['turnId'] == ep['turnId'] && row['at'] == at &&
            row['u'] == ep['u'] && row['h'] == ep['h']);
        if (!available) {
          return AlertDialog(
            content: const Text('This exchange is no longer available.'),
            actions: [TextButton(onPressed: () => Navigator.pop(dialog), child: const Text('Close'))],
          );
        }
        return AlertDialog(
          title: Text(at == null ? 'Saved exchange' : 'Saved exchange · ${_dayLabel(DateTime.fromMillisecondsSinceEpoch(at.toInt()))}'),
          content: SingleChildScrollView(child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            mainAxisSize: MainAxisSize.min,
            children: [
              const Text('You'), Text('${ep['u'] ?? ''}'),
              const SizedBox(height: 12),
              const Text('Haley'), Text('${ep['h'] ?? ''}'),
            ],
          )),
          actions: [TextButton(onPressed: () => Navigator.pop(dialog), child: const Text('Close'))],
        );
      },
    ));
  }

  @override
  void initState() {
    super.initState();
    _query = widget.initialSearch;
    _search.text = _query;
    WidgetsBinding.instance.addObserver(this);
    _hub.addListener(_changed);
    _growth.addListener(_changed);
    _approvals.addListener(_changed);
    _load();
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    final returning = _away && state == AppLifecycleState.resumed;
    if (state != AppLifecycleState.resumed) _dialogEpoch.value++;
    _filtersChanged(() {
      _away = state != AppLifecycleState.resumed;
      if (_away && widget.initialSearch.isNotEmpty) {
        _queryClearedOnLeave = true;
        _query = '';
        _search.clear();
      }
    });
    if (returning && !_queryClearedOnLeave) _refreshForReturn();
  }

  void _refreshForReturn() {
    final epoch = _dialogEpoch.value;
    if (!_foregroundCurrent(epoch)) return;
    setState(() {
      _checkingReturn = true;
      _returnUnavailable = false;
    });
    // A late read from a previous focus cannot reopen this sheet. Serialize
    // resume reads so a later return is checked against the latest store.
    _foregroundRead = _foregroundRead.then((_) async {
      if (!_foregroundCurrent(epoch)) return;
      var available = false;
      try {
        final store = await _hub.memory();
        available = store != null && await store.refresh();
      } on Object {
        // Do not show an old snapshot if the sealed store cannot be read.
      }
      if (!_foregroundCurrent(epoch)) return;
      setState(() {
        _checkingReturn = false;
        _returnUnavailable = !available;
      });
    });
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    _search.dispose();
    _dialogEpoch.dispose();
    _hub.removeListener(_changed);
    _growth.removeListener(_changed);
    _approvals.removeListener(_changed);
    super.dispose();
  }

  void _changed() {
    if (mounted) setState(() {});
  }

  Future<void> _load() async {
    await _hub.init();
    await _growth.reload();
    await (await _hub.memory())?.refresh();
    try {
      _macros = await SkillMemoryService.instance.all();
    } on Object {
      _macros = const [];
    }
    await _loadLessons();
    if (mounted) setState(() => _loading = false);
  }

  Future<void> _loadLessons() async {
    try {
      _lessons = await HaleyExperience.instance.lessons();
      _learningPaused = await HaleyExperience.instance.paused;
    } on Object {
      _lessons = const [];
    }
    if (mounted) setState(() {});
  }

  /// "my_photos" / "phone_gallery" in the owner's words.
  static String _lessonText(HaleyLesson l) {
    final phrase = l.argumentId.replaceAll('_', ' ');
    final place = HaleyLearnedMeaning.labelOf(phrase, l.optionId) ?? l.optionId.replaceAll('_', ' ');
    return '"$phrase" means $place';
  }

  void _say(String? err, String done) {
    if (!mounted) return;
    ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(err ?? done)));
    _load();
  }

  Future<bool> _confirm(String title, String body, String action) async {
    final ok = await _privateDialog<bool>(
      (ctx) => AlertDialog(
        title: Text(title),
        content: Text(body),
        actions: [
          TextButton(onPressed: () => Navigator.of(ctx).pop(false), child: const Text('Cancel')),
          FilledButton(onPressed: () => Navigator.of(ctx).pop(true), child: Text(action)),
        ],
      ),
    );
    return ok ?? false;
  }

  Future<void> _edit({MemoryEntry? entry}) async {
    final subject = TextEditingController(text: entry?.subject ?? '');
    final value = TextEditingController(text: entry?.value ?? '');
    var kind = entry?.kind ?? MemoryKind.fact;
    final saved = await _privateDialog<bool>(
      (ctx) => StatefulBuilder(
        builder: (ctx, set) => AlertDialog(
          title: Text(entry == null ? 'Add a memory' : 'Change this memory'),
          content: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              SegmentedButton<MemoryKind>(
                segments: const [
                  ButtonSegment(value: MemoryKind.fact, label: Text('Fact')),
                  ButtonSegment(value: MemoryKind.preference, label: Text('Preference')),
                ],
                selected: {kind},
                onSelectionChanged: (s) => set(() => kind = s.first),
              ),
              TextField(
                controller: subject,
                enabled: entry == null,
                enableSuggestions: false,
                enableIMEPersonalizedLearning: false,
                decoration: const InputDecoration(labelText: 'About (for example: dentist, units)'),
              ),
              TextField(controller: value, enableSuggestions: false, enableIMEPersonalizedLearning: false,
                  decoration: const InputDecoration(labelText: 'What to remember')),
            ],
          ),
          actions: [
            TextButton(onPressed: () => Navigator.of(ctx).pop(false), child: const Text('Cancel')),
            FilledButton(onPressed: () => Navigator.of(ctx).pop(true), child: const Text('Save')),
          ],
        ),
      ),
    );
    final name = subject.text, words = value.text;
    if (saved != true || name.trim().isEmpty || words.trim().isEmpty) return;
    _say(await _hub.put(name, words, kind, reviewed: entry), 'Saved.');
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    if (_away || HaleyExperience.locked) {
      return const SafeArea(child: Center(child: Text('Unlock your phone to open Memory.')));
    }
    if (_queryClearedOnLeave) {
      return const SafeArea(child: Center(child: Text('Private search cleared. Ask again to search local memory.')));
    }
    if (_checkingReturn) {
      return const SafeArea(child: HaleyLoading('Checking memory'));
    }
    if (_returnUnavailable) {
      return SafeArea(child: Center(child: Column(mainAxisSize: MainAxisSize.min, children: [
        const Text('Could not reopen encrypted memory.'),
        TextButton(onPressed: _refreshForReturn, child: const Text('Try again')),
      ])));
    }
    final m = _hub.available ? _hubMemory : null;
    final d = _dates;
    final filter = _filter;
    final live = filter.ownerOnly ? <MemoryEntry>[] : m?.live.where((e) =>
        filter.matches([e.subject, e.value, _source(e)], timestamp: e.updatedMs)).toList() ?? <MemoryEntry>[];
    live.sort((a, b) => b.updatedMs.compareTo(a.updatedMs));
    final past = m?.past.reversed.toList() ?? const [];
    final history = _kind == 'Facts' ? const <Map<String, Object?>>[] :
        _hub.episodes.reversed.where((e) => filter.matchesOwner(e['u']));
    final exact = history.where((e) =>
        filter.matches([e['u'], e['h']], timestamp: (e['at'] as num?)?.toInt())).toList();
    final candidate = _related;
    final related = candidate != null && m != null && candidate.revision == m.syncVersion &&
        candidate.era == m.shadowEra ? candidate : null;
    final moreById = <String, Map<String, Object?>>{};
    if (related != null && related.ids.isNotEmpty) {
      final wanted = related.ids.toSet()..removeAll(exact.map(HaleyMemory.exchangeSearchId));
      for (final e in history) {
        if (wanted.isEmpty) break;
        final id = HaleyMemory.exchangeSearchId(e);
        if (wanted.remove(id)) moreById[id] = e;
      }
    }
    final eps = [...exact, if (related != null)
      for (final id in related.ids) if (moreById[id] case final e?) e];
    final sums = _hub.summaries.reversed.where((e) => !filter.ownerOnly &&
        filter.matches([e['day'], e['topics'], e['first']], timestamp: (e['at'] as num?)?.toInt())).toList();
    final legacy = ConversationalMemoryService.instance.legacyFacts;
    final small = theme.textTheme.bodySmall?.copyWith(color: theme.colorScheme.onSurfaceVariant);

    Widget section(String title, String hint, List<Widget> children, {Widget? action}) => Padding(
          padding: const EdgeInsets.only(top: 12),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Row(children: [
                Expanded(child: Text(title, style: theme.textTheme.titleSmall)),
                ?action,
              ]),
              Text(hint, style: small),
              if (children.isEmpty) Padding(padding: const EdgeInsets.all(8), child: Text('Nothing yet.', style: small)),
              ...children,
            ],
          ),
        );

    return SafeArea(
      child: _loading
          ? const HaleyLoading('Opening memory')
          : ListView(
              key: const ValueKey('memoryHubScroll'),
              padding: const EdgeInsets.fromLTRB(16, 12, 16, 24),
              children: [
                Text('Her memory', style: theme.textTheme.titleLarge),
                Text(
                  _hub.available
                      ? 'Everything she remembers, encrypted on this phone. Say "what do you remember about me", '
                          '"forget my …", "tidy your memory" or "turn off learning" to do the same by voice.'
                      : 'Her encrypted memory is not available right now (the phone may be locked).',
                  style: small,
                ),
                if (m?.broken ?? false)
                  Padding(
                    padding: const EdgeInsets.only(top: 12),
                    child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                      const Text('Her memory file is damaged, so she is not using it.'),
                      const SizedBox(height: 8),
                      FilledButton.icon(
                        key: const Key('memoryReset'),
                        icon: const Icon(Icons.restart_alt, size: 18),
                        label: const Text('Start her memory fresh'),
                        onPressed: () async {
                          if (!await _confirm('Start her memory fresh?', 'The damaged file is kept aside in case it can be recovered, and she begins with an empty memory. Macros and workflows stay.', 'Start fresh')) return;
                          _say(await _hub.resetDamaged(), 'Her memory is working again.');
                          if (mounted) setState(() {});
                        },
                      ),
                    ]),
                  ),
                TextField(
                  key: const ValueKey('memoryHistorySearch'),
                  controller: _search,
                  maxLength: 200,
                  enableSuggestions: false,
                  enableIMEPersonalizedLearning: false,
                  textInputAction: TextInputAction.search,
                  decoration: InputDecoration(
                    labelText: 'Search facts and conversation history',
                    helperText: 'Match words locally, without sending a search online.',
                    helperMaxLines: 2,
                    suffixIcon: IconButton(tooltip: 'Search memory', icon: const Icon(Icons.search),
                      onPressed: () => _filtersChanged(() => _query = _search.text.trim())),
                  ),
                  onSubmitted: (q) => _filtersChanged(() => _query = q.trim()),
                ),
                Wrap(spacing: 8, children: [
                  for (final kind in const ['All', 'Facts', 'Conversations'])
                    ChoiceChip(label: Text(kind), selected: _kind == kind,
                      onSelected: (_) => _filtersChanged(() {
                        _kind = kind;
                        if (kind == 'Facts') _criteria.clear();
                      })),
                  if (_kind != 'Facts')
                    for (final label in const ['Person', 'Topic'])
                      if (_criteria[label] case final value?)
                        InputChip(
                          label: Text('$label · $value', overflow: TextOverflow.ellipsis),
                          onPressed: () => _editCriterion(label),
                          deleteButtonTooltipMessage: 'Remove $label',
                          onDeleted: () => _filtersChanged(() => _criteria.remove(label)),
                        )
                      else
                        ActionChip(label: Text(label), onPressed: () => _editCriterion(label)),
                  if (d == null)
                    ActionChip(label: const Text('Dates'), onPressed: _pickDates)
                  else
                    InputChip(
                      label: Text(d.start == d.end ? _dayLabel(d.start) :
                          '${_dayLabel(d.start)} to ${_dayLabel(d.end)}'),
                      onPressed: _pickDates,
                      deleteButtonTooltipMessage: 'Remove dates',
                      onDeleted: () => _filtersChanged(() => _dates = null),
                    ),
                  if (_filtersActive) ActionChip(label: const Text('Clear filters'), onPressed: () => _filtersChanged(() {
                    _query = ''; _dates = null; _kind = 'All'; _search.clear(); _criteria.clear();
                  })),
                ]),
                if (!_filtersActive) section('Switches', 'Manage the memory Haley keeps and uses on this device.', [
                  for (final e in HaleyMemory.switches.entries)
                    SwitchListTile(
                      dense: true,
                      contentPadding: EdgeInsets.zero,
                      title: Text(e.value.label),
                      subtitle: Text(e.value.detail),
                      value: _hub.isOn(e.key),
                      onChanged: e.key == 'shareOnline' ? null : (v) => _hub.setOn(e.key, v),
                    ),
                ]),
                if (!_filtersActive) section('Asking before saving', 'Ask every time, or always allow. You can also say "yes, and don\'t ask again".', [
                  for (final f in HaleyApprovals.features)
                    SwitchListTile(
                      dense: true,
                      contentPadding: EdgeInsets.zero,
                      title: Text('Always allow ${f.label}'),
                      subtitle: f.risky ? const Text('This one is sensitive. Off means she asks every time.') : null,
                      value: _approvals.isAlways(f.id),
                      onChanged: (v) => _approvals.setAlways(f.id, v),
                    ),
                ]),
                if (!filter.ownerOnly && _kind != 'Conversations') section(
                  'Facts and preferences',
                  'What you told her and what she learned automatically. Each shows how it was saved.',
                  [
                    for (final e in live.take(_factLimit))
                      ListTile(
                        dense: true,
                        contentPadding: EdgeInsets.zero,
                        title: Text(e.kind == MemoryKind.preference ? 'Prefers ${e.value}' : '${e.subject}: ${e.value}'),
                        subtitle: Text(_source(e)),
                        onTap: () => _edit(entry: e),
                        trailing: IconButton(
                          tooltip: 'Forget',
                          icon: const Icon(Icons.delete_outline, size: 18),
                          onPressed: () async {
                            if (await _confirm('Forget this?', '"${e.subject}: ${e.value}" will be removed '
                                'from memory and related stored conversations on this device.', 'Forget') && mounted) {
                              _say(await _hub.forget(e.subject, reviewed: e), 'Forgotten.');
                            }
                          },
                        ),
                      ),
                  ],
                  action: TextButton.icon(onPressed: _edit, icon: const Icon(Icons.add, size: 18), label: const Text('Add')),
                ),
                if (!filter.ownerOnly && _kind != 'Conversations' && live.length > _factLimit)
                  TextButton(onPressed: () => setState(() => _factLimit += 30), child: const Text('Show more facts')),
                if (!_filtersActive) section('How she talks to you', 'Personality lines from self-evolve (also under Personality).', [
                  for (final l in _growth.lines)
                    ListTile(
                      dense: true,
                      contentPadding: EdgeInsets.zero,
                      title: Text(l.text),
                      trailing: IconButton(
                        icon: const Icon(Icons.delete_outline, size: 18),
                        tooltip: 'Delete personality line',
                        onPressed: () async {
                          if (await _confirm('Delete this personality line?', l.text, 'Delete') && mounted) {
                            _say(await _growth.remove(l), 'Line deleted.');
                          }
                        },
                      ),
                    ),
                ]),
                if (_kind != 'Facts') section('Conversations',
                  'Haley keeps the newest full exchanges within ${HaleyMemory.historyBytes >> 20} MiB. '
                  'When it fills up, only summaries may remain for older days.', [
                  if (_hub.historyRolloverNotice case final String notice) Text(notice),
                  if (d != null && _query.isEmpty && _criteria.isEmpty)
                    TextButton.icon(
                      icon: const Icon(Icons.delete_outline, size: 18),
                      label: const Text('Delete history for these dates'),
                      onPressed: () => _eraseDates(d),
                    ),
                  if (_hub.lastHistoryError case final String error)
                    Text('Conversation not saved: $error'),
                  if (_query.isNotEmpty) ...[
                    TextButton.icon(
                      onPressed: _relatedBusy ? null : _findRelated,
                      icon: const Icon(Icons.search, size: 18),
                      label: Text(_relatedBusy ? 'Looking locally…' : 'Find related conversations'),
                    ),
                    if (_relatedUnavailable)
                      Text('Related search is unavailable right now. Word matches still work.', style: small),
                    if (related != null)
                      Text(related.examined < related.total
                          ? 'Related search checked ${related.examined} of ${related.total} saved exchanges.'
                          : 'Related search checked ${related.examined} saved exchanges in this range.', style: small),
                    if (related?.hasOlder == true)
                      TextButton(
                        onPressed: _relatedBusy ? null : () => _findRelated(older: true),
                        child: const Text('Search older conversations'),
                      ),
                  ],
                  if (filter.ownerOnly && eps.isEmpty && !_relatedBusy)
                    const Text('No matching conversations in your messages.'),
                  for (final ep in eps.take(_episodeLimit))
                    ListTile(
                      dense: true,
                      contentPadding: EdgeInsets.zero,
                      title: Text('${ep['u']}', maxLines: 2, overflow: TextOverflow.ellipsis),
                      subtitle: Text('${ep['at'] is num ? _dayLabel(DateTime.fromMillisecondsSinceEpoch((ep['at'] as num).toInt())) : 'Date unavailable'} · ${ep['h']}',
                          maxLines: 1, overflow: TextOverflow.ellipsis),
                      onTap: () => _readExchange(Map<String, Object?>.of(ep)),
                      trailing: IconButton(
                        icon: const Icon(Icons.delete_outline, size: 18),
                        tooltip: 'Delete this conversation',
                        onPressed: () async {
                          final reviewed = Map<String, Object?>.of(ep);
                          if (await _confirm(
                              'Delete this conversation?',
                              'Delete this saved exchange? Any day summary based on it as the first exchange is also removed.',
                              'Delete') && mounted) {
                            _say(await _hub.forgetEpisode(reviewed), 'Conversation deleted.');
                          }
                        },
                      ),
                    ),
                  for (final s in sums.take(_summaryLimit))
                    ListTile(
                      dense: true,
                      contentPadding: EdgeInsets.zero,
                      leading: const Icon(Icons.summarize_outlined, size: 18),
                      title: Text('${s['day']}: ${s['n']} requests about ${s['topics']}'),
                      subtitle: const Text('Day summary, not a full conversation'),
                      onTap: () async {
                        if (HaleyExperience.locked) return;
                        await _privateDialog<void>((dialog) => AlertDialog(
                          title: Text('Day summary · ${s['day']}'),
                          content: Text('This summary covers ${s['n']} requests about ${s['topics']}.\n\n'
                              'First request kept: ${s['first'] ?? 'Not available.'}'),
                          actions: [TextButton(onPressed: () => Navigator.pop(dialog), child: const Text('Close'))],
                        ));
                      },
                    ),
                  if (sums.length > _summaryLimit)
                    TextButton(onPressed: () => setState(() => _summaryLimit += 15), child: const Text('Show more summaries')),
                ]),
                if (_kind != 'Facts' && eps.length > _episodeLimit)
                  TextButton(onPressed: () => setState(() => _episodeLimit += 30), child: const Text('Show more conversations')),
                if (!_filtersActive) section('No longer true', 'Facts that changed or were forgotten, with the dates they held.', [
                  for (final p in past.take(20))
                    ListTile(
                      dense: true,
                      contentPadding: EdgeInsets.zero,
                      title: Text('${p['subject']}: ${p['value']}'),
                      subtitle: Text('until ${DateTime.fromMillisecondsSinceEpoch((p['to'] as num).toInt()).toLocal().toString().split(' ').first}'),
                    ),
                ]),
                section(
                  'Choices she has learned',
                  'When she asks which one you mean, she keeps your answer once it opened. Say "no, I meant ..." to change it. '
                      'Ones marked "will check" come from before and are only suggested until you pick again.',
                  [
                    SwitchListTile(
                      dense: true,
                      contentPadding: EdgeInsets.zero,
                      title: const Text('Learn my choices'),
                      subtitle: const Text('Off pauses learning and using them. Nothing is deleted.'),
                      value: !_learningPaused,
                      onChanged: (on) async {
                        final ok = await HaleyExperience.instance.setPaused(!on);
                        await _loadLessons();
                        if (!ok) _say(null, 'That did not save. Try again.');
                      },
                    ),
                    for (final l in _lessons)
                      ListTile(
                        dense: true,
                        contentPadding: EdgeInsets.zero,
                        title: Text(_lessonText(l)),
                        subtitle: l.enabled ? null : const Text('Will check with you first'),
                        trailing: IconButton(
                          icon: const Icon(Icons.delete_outline, size: 18),
                          tooltip: 'Forget this choice',
                          onPressed: () async {
                            final r = await HaleyExperience.instance.forget(l.skillId, l.argumentId);
                            await _loadLessons();
                            _say(null, r == HaleyForgetResult.failed ? 'That did not save. Try again.' : 'Forgotten. She will ask next time.');
                          },
                        ),
                      ),
                  ],
                ),
                section(
                  'Taught skills',
                  '${_macros.length} macro${_macros.length == 1 ? '' : 's'} and ${WorkflowService.instance.workflows.length} '
                      'workflows. Workflows are managed under Workflows and taught skills.',
                  [
                    ListTile(
                      contentPadding: EdgeInsets.zero,
                      title: const Text('Manage workflows and taught skills'),
                      trailing: const Icon(Icons.chevron_right),
                      onTap: () async {
                        await Navigator.of(context).push(MaterialPageRoute<void>(
                          builder: (_) => const JarvisSettingsScreen(open: 'workflows'),
                        ));
                        if (mounted) await _load();
                      },
                    ),
                    for (final workflow in WorkflowService.instance.workflows)
                      ListTile(
                        dense: true,
                        contentPadding: EdgeInsets.zero,
                        title: Text(workflow.name),
                        subtitle: Text(workflow.description),
                      ),
                    for (final mac in _macros)
                      ListTile(
                        dense: true,
                        contentPadding: EdgeInsets.zero,
                        title: Text(mac.goal),
                        subtitle: Text('${mac.steps.length} steps, used ${mac.successCount} times'),
                        trailing: IconButton(
                          tooltip: 'Delete macro',
                          icon: const Icon(Icons.delete_outline, size: 18),
                          onPressed: () async {
                            if (await _confirm('Delete this macro?', '"${mac.goal}" will be deleted.', 'Delete')) {
                              await SkillMemoryService.instance.delete(mac.id);
                              _say(null, 'Macro deleted.');
                            }
                          },
                        ),
                      ),
                  ],
                ),
                if (legacy.isNotEmpty)
                  section('Older notes', 'Saved by the earlier build in plain text. Never used in answers.', [
                    for (final f in legacy)
                      ListTile(
                        dense: true,
                        contentPadding: EdgeInsets.zero,
                        title: Text(f.fact),
                        trailing: IconButton(
                          icon: const Icon(Icons.delete_outline, size: 18),
                          tooltip: 'Delete older note',
                          onPressed: () async {
                            if (await _confirm('Delete this older note?', f.fact, 'Delete') && mounted) {
                              await ConversationalMemoryService.instance.deleteFact(f.id);
                              _say(null, 'Deleted.');
                            }
                          },
                        ),
                      ),
                  ]),
                const SizedBox(height: 16),
                Wrap(
                  spacing: 8,
                  runSpacing: 8,
                  children: [
                    FilledButton.tonalIcon(
                      icon: const Icon(Icons.cleaning_services_outlined, size: 18),
                      label: const Text('Tidy memory'),
                      onPressed: () async {
                        final plan = await _hub.planTidy();
                        if (!mounted) return;
                        if (plan.isEmpty) return _say(null, plan.readBack);
                        if (await _confirm('Tidy her memory?', plan.readBack.replaceAll(' Go ahead?', ''), 'Tidy')) {
                          _say(await _hub.applyTidy(plan), 'Tidied. You can undo it.');
                        }
                      },
                    ),
                    OutlinedButton.icon(
                      icon: const Icon(Icons.undo, size: 18),
                      label: const Text('Undo tidy'),
                      onPressed: () async => _say(null, await _hub.undoTidy()),
                    ),
                    OutlinedButton.icon(
                      style: OutlinedButton.styleFrom(foregroundColor: theme.colorScheme.error),
                      icon: const Icon(Icons.delete_forever_outlined, size: 18),
                      label: const Text('Clear everything'),
                      onPressed: () async {
                        if (await _confirm(
                            'Clear everything she remembers?',
                            'Deletes all facts, preferences, personality lines, learned choices, conversations and the older notes. '
                                'Macros and workflows stay. This can not be undone.',
                            'Clear')) {
                          final why = await _hub.clearEverything();
                          if (why == null) await ConversationalMemoryService.instance.wipeAll();
                          _say(why, 'Her memory is empty.');
                          await _loadLessons();
                        }
                      },
                    ),
                  ],
                ),
              ],
            ),
    );
  }

  OwnerMemory? get _hubMemory => _hubMemoryCache;
  OwnerMemory? _hubMemoryCache;

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    _hub.memory().then((m) {
      if (mounted) setState(() => _hubMemoryCache = m);
    });
  }

  static String _source(MemoryEntry e) {
    final when = DateTime.fromMillisecondsSinceEpoch(e.updatedMs).toLocal().toString().split(' ').first;
    final how = switch (e.source) {
      'said' => 'You told her',
      'noticed' => 'Learned from conversation',
      'tidy' => 'From a tidy-up',
      _ => 'Saved earlier',
    };
    return '$how, $when';
  }
}
