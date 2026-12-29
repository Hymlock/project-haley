// What the Sensors pages and the voice share: the chart that is up, the saved charts, what Haley
// noticed, and the alerts. The saved charts and findings are kept in the sealed sensor record, the
// alerts on the phone side (HaleySensorAlerts.java), so the card and the app see the same ones:
// each is read again before it is changed. Every change here can be undone.
import 'dart:async';
import 'dart:convert';
import 'dart:isolate';

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:permission_handler/permission_handler.dart';

import '../widgets/haley_sensor_chart.dart';
import 'haley_filing.dart';
import 'haley_library.dart' show LibraryKind;
import 'haley_intercepts.dart' show HaleyTurnResult;
import 'haley_name_match.dart';
import 'haley_photo_search.dart';
import 'haley_sensor_catalog.dart';
import 'haley_sensor_fall.dart';
import 'haley_sensor_record.dart';
import 'haley_sensor_live.dart';
import 'haley_sensor_tracker.dart';
import 'haley_sensor_gate.dart';
import 'haley_sensor_uses.dart';
import 'haley_sensor_insight.dart';
import 'haley_sensor_query.dart';
import 'haley_sensor_words.dart';
import 'haley_storage.dart' show haleyLibraryVoice;
import 'haley_undo.dart';
import 'settings_service.dart';

typedef SavedChart = ({String name, SensorQuery query});

class SensorAlert {
  const SensorAlert(this.id, this.level, {this.on = true, this.coolMinutes = 15, this.pastMinutes = 0, this.gateKey = ''});
  final String id;
  final SensorLevel level;
  final bool on;
  final int coolMinutes;

  /// Minutes it must stay past the level first, then fire on coming back (the washer).
  final int pastMinutes;

  /// Another stream that must read 1 for this alert to count (charging, for charged-enough).
  final String gateKey;

  SensorEntry get entry => SensorCatalog.of(level.key)!;
  String get said => level.key.startsWith('sound_') ? entry.label : '${entry.label} ${level.over ? 'over' : 'under'} ${SensorQueries.withUnit(level.level, entry.unit)}'
      '${level.holdMinutes > 0 ? ' for ${level.holdMinutes} minute${level.holdMinutes == 1 ? '' : 's'}' : ''}'
      '${pastMinutes > 0 ? ', after $pastMinutes minutes past it' : ''}';

  Map<String, Object?> toMap() => {
        'id': id, 'key': level.key, 'label': entry.label, 'unit': entry.unit, level.over ? 'over' : 'under': level.level,
        'holdSec': level.holdMinutes * 60, 'coolMin': coolMinutes, 'on': on, if (pastMinutes > 0) 'pastMin': pastMinutes,
        if (gateKey.isNotEmpty) 'gate': gateKey,
      };

  static SensorAlert? fromMap(Map<Object?, Object?> m) {
    final over = m['over'] is num, at = over ? m['over'] : m['under'];
    if (at is! num || SensorCatalog.of('${m['key']}') == null) return null;
    final a = SensorAlert('${m['id']}', (key: '${m['key']}', over: over, level: at.toDouble(), holdMinutes: ((m['holdSec'] as num?) ?? 0) ~/ 60),
        on: m['on'] != false, coolMinutes: (m['coolMin'] as num?)?.toInt() ?? 15, pastMinutes: (m['pastMin'] as num?)?.toInt() ?? 0,
        gateKey: '${m['gate'] ?? ''}');
    if (a.id.startsWith('use:')) return a;
    // A use turned on by an earlier build had a plain id: it is that use when everything a use
    // sets matches exactly (an owner's own alert keeps the 15-minute default, which no use has).
    for (final u in SensorUses.all) {
      if (u.level == a.level && u.coolMinutes == a.coolMinutes && u.pastMinutes == a.pastMinutes && u.gateKey == a.gateKey) {
        return SensorAlert('use:${u.id}', a.level, on: a.on, coolMinutes: a.coolMinutes, pastMinutes: a.pastMinutes, gateKey: a.gateKey);
      }
    }
    return a;
  }
}

class SensorDesk extends ChangeNotifier {
  SensorDesk({SensorFetch? fetch, MethodChannel? channel, DateTime Function()? clock,
      Stream<String>? erasedStreams, Future<void> Function(Uint8List png, String label)? show, Future<String?> Function(String csv, String about)? saveTable,
      Future<SensorFindings> Function(Map<String, List<SensorBin>> hourly, DateTime now)? mine})
      : _fetch = fetch ?? SensorQueries.native,
        _fetchExact = fetch,
        erasedStreams = erasedStreams ?? (fetch == null
            ? SensorLive.resets.where((event) => event.erased).map((event) => event.key)
            : const Stream<String>.empty()),
        _channel = channel ?? const MethodChannel('haley/sensor_record'),
        clock = clock ?? DateTime.now,
        _show = show,
        _saveTable = saveTable,
        _mine = mine ?? ((hourly, now) => Isolate.run(() => SensorMining.look(hourly, now)));

  static final instance = SensorDesk();

  final SensorFetch _fetch;
  final SensorFetch? _fetchExact;
  final Stream<String> erasedStreams;
  final MethodChannel _channel;
  final DateTime Function() clock;
  final Future<void> Function(Uint8List png, String label)? _show;
  final Future<String?> Function(String csv, String about)? _saveTable;
  final Future<SensorFindings> Function(Map<String, List<SensorBin>> hourly, DateTime now) _mine;

  /// The chart that is up, and when it was last touched: "add light" means that one, for a while.
  SensorQuery? live;
  DateTime? _liveAt;
  static const _stays = Duration(minutes: 4);
  bool get hasLive => live != null && _liveAt != null && clock().difference(_liveAt!) < _stays;

  List<SavedChart> charts = const [];
  List<SensorInsight> findings = const [];

  /// What the owner said about a finding: 'useful', or 'never' to not be told it again.
  Map<String, String> opinions = const {};
  DateTime? lookedAt;
  int lookedDays = 0, lookedTests = 0;
  List<SensorAlert> alerts = const [];
  bool loaded = false, looking = false;

  /// A fall check in its asking state (a drill, until a watcher can raise it).
  FallEscalation? _fall;

  /// The finding last spoken of, for "show me that" and "don't tell me that again".
  SensorInsight? _last;
  DateTime? _lastAt;

  List<SensorInsight> get toldFindings => [for (final f in findings) if (opinions[f.id] != 'never') f];

  /// When the one daily "I noticed" offer was last made (brief step 2).
  DateTime? offeredAt;

  /// Whether the daily offer may be made at all: off until the owner turns it
  /// on. Injected so the desk's own tests do not need the settings store.
  bool Function() noticeAllowed = () => SettingsService.instance.sensorNoticeAllowed;

  bool _offerShown = false;
  bool _offerTrying = false;

  /// The one offer of the day is for the Sensors page to show when she next
  /// looks; [dailyOffer] fills it at engine start (load), once per day.
  SensorInsight? get offered {
    final at = offeredAt, now = clock();
    if (!_offerShown || at == null || at.year != now.year || at.month != now.month || at.day != now.day) return null;
    return toldFindings.where((f) => f.id == _offeredId).firstOrNull;
  }

  String? _offeredId;

  /// The one offer of the day: a NEW finding from lookAgain, kept for
  /// [offered]. Only when the owner turned the offer on, and only once per
  /// calendar day. Asking "what have you noticed" is never limited by this.
  Future<SensorInsight?> dailyOffer() async {
    if (!noticeAllowed() || _offerTrying) return null;
    _offerTrying = true;
    try {
      final now = clock();
      if (await _offeredToday(now)) return null;
      return await _dailyOffer(now);
    } finally {
      _offerTrying = false;
    }
  }

  /// Whether today's offer is already made, by this engine or the other one (the app or the wake
  /// card): a newer stored offer is taken over whole, so the Sensors page shows it and a later
  /// save keeps it.
  Future<bool> _offeredToday(DateTime now) async {
    await _adoptStoredOffer();
    final last = offeredAt;
    return last != null && last.year == now.year && last.month == now.month && last.day == now.day;
  }

  /// Takes over a newer offer the other engine stored, so this engine's saves never write an
  /// older offer over it.
  Future<void> _adoptStoredOffer() async {
    final f = await _blob('sensor_findings');
    final stored = f['offered'];
    if (stored is num) {
      final at = DateTime.fromMillisecondsSinceEpoch(stored.toInt());
      // Not older than this engine's own: the stored offer stands, with its finding kept.
      if (offeredAt == null || !at.isBefore(offeredAt!)) {
        offeredAt = at;
        final id = f['offeredId'] as String?;
        for (final e in (f['found'] as List?) ?? const []) {
          if (e is! Map) continue;
          final insight = SensorInsight.fromJson(Map<String, Object?>.from(e));
          if (insight.id == id && !findings.any((x) => x.id == id)) findings = [...findings, insight];
        }
        _offeredId = id;
        _offerShown = id != null;
        notifyListeners();
      }
    }
  }

  Future<bool> _claimDay(DateTime now) async {
    // Zero-padded, so a later day sorts after an earlier one and an older request cannot take it back.
    String two(int n) => n.toString().padLeft(2, '0');
    final day = '${now.year.toString().padLeft(4, '0')}-${two(now.month)}-${two(now.day)}';
    try {
      return await _channel.invokeMethod<bool>('claimBlob', {'name': 'sensor_offer_day', 'text': day}) == true;
    } on Object {
      return false; // Not claimed is not offered: a missed notice beats a second one.
    }
  }

  Future<SensorInsight?> _dailyOffer(DateTime now) async {
    final known = {for (final f in findings) f.id};
    await lookAgain(force: true);
    final f = toldFindings.where((x) => !known.contains(x.id)).firstOrNull ?? (known.isEmpty ? toldFindings.firstOrNull : null);
    if (f == null) return null;
    // The other engine may have offered while this one looked: then this one stays quiet. The
    // claim is one shared, all-or-nothing mark for the day, so two engines that both looked at an
    // empty day cannot both offer; and the owner may have turned notices off meanwhile.
    if (!noticeAllowed() || await _offeredToday(now)) return null;
    if (!await _claimDay(now)) {
      await _adoptStoredOffer();
      return null;
    }
    offeredAt = now;
    _offeredId = f.id;
    _offerShown = true;
    // The day stays used whatever follows. She says it only if it was kept, the owner still
    // allows notices, and the finding was not erased meanwhile (the store drops erased ones).
    final kept = await _keepFindings();
    final stored = await _blob('sensor_findings');
    final still = (stored['found'] as List? ?? const []).any((e) => e is Map && e['id'] == f.id);
    if (!kept || !still || !noticeAllowed()) {
      _offerShown = false;
      notifyListeners();
      return null;
    }
    return f;
  }

  void touch(SensorQuery q) {
    live = q;
    _liveAt = clock();
  }

  Future<SensorView> view(SensorQuery q) =>
      SensorQueries.run(q, fetch: _fetchExact ?? SensorQueries.chartNative, now: clock());

  /// The recorded-step answer uses the same bins and counter rules as the chart.
  Future<List<SensorBin>> recordedStepBins(DateTime from, DateTime until, {bool civilDays = false}) async {
    final width = civilDays ? const Duration(minutes: 15) : SensorQuery.fine(until.difference(from));
    final buckets = await (_fetchExact == null
        ? SensorQueries.chartNative(['steps_total'], from, until, width, exact: civilDays)
        : _fetchExact(['steps_total'], from, until, width));
    return buckets['steps_total'] ?? const [];
  }

  static const allHistory = '*';
  static const exportChanged = 'This sensor history changed before export. No new CSV was saved.';
  ({bool Function() current, void Function() close}) watchHistory(SensorQuery query) {
    final keys = {...query.streams, for (final filter in query.filters) filter.key};
    final revision = historyRevision(query);
    var erased = false;
    final events = erasedStreams.listen((key) {
      if (key == allHistory || keys.contains(key)) erased = true;
    }, onError: (Object _) => erased = true);
    return (
      current: () => !erased && historyRevision(query) == revision,
      close: () => unawaited(events.cancel().catchError((Object _) {})),
    );
  }

  static const exportSourceChanged = 'The selected Bluetooth sensor changed. Open Export CSV again.';
  static const exportSourceUnavailable = 'I could not identify the selected Bluetooth sensor.';
  static const exportEnded = 'The export ended.';

  /// A Bluetooth selection belongs to this export dialog, not the next
  /// sensor someone chooses for the same metric. Blank means unassigned.
  Future<String?> exportSource(String key) async {
    if (!key.startsWith('gatt_')) return '';
    try {
      return await _channel.invokeMethod<String>('selectedSensor', {'key': key});
    } on Exception {
      return null;
    }
  }

  /// Exports a chart or an exact, single-sensor date window through the same Documents flow.
  Future<String> saveCsv(SensorQuery q, {({DateTime from, DateTime to})? dates, String? label,
      String? expectedSource, bool Function()? stillActive}) async {
    bool active() => stillActive?.call() != false;
    if (!active()) return exportEnded;
    final history = watchHistory(q);
    String? pairedKey;
    final chartSources = <String, String>{};
    Future<bool> chartSourceCurrent() async {
      for (final entry in chartSources.entries) {
        if (await exportSource(entry.key) != entry.value) return false;
      }
      return true;
    }
    try {
      final SensorView v;
      if (dates == null) {
        final keys = {...q.streams, for (final f in q.filters) if (f.key != null) f.key!};
        for (final key in keys.where((k) => k.startsWith('gatt_'))) {
          if (!active()) return exportEnded;
          final source = await exportSource(key);
          if (source == null) return exportSourceUnavailable;
          chartSources[key] = source;
        }
        if (!active()) return exportEnded;
        if (chartSources.isEmpty) {
          v = await view(q);
        } else {
          final scoped = Map<String, String>.unmodifiable(chartSources);
          final override = _fetchExact;
          v = await SensorQueries.run(q, now: clock(), fetch: (keys, from, to, width) {
            if (!active()) throw PlatformException(code: 'EXPORT_ENDED');
            return override == null ? SensorQueries.chartNative(keys, from, to, width,
                expectedSources: scoped) : override(keys, from, to, width);
          });
        }
      } else {
        if (q.streams.length != 1 || SensorCatalog.of(q.streams.single) == null) {
          return 'Choose one sensor to export.';
        }
        if (!dates.from.isBefore(dates.to)) return 'No readings in that date range.';
        final key = q.streams.single;
        if (key.startsWith('gatt_')) {
          pairedKey = key;
          if (expectedSource == null) return exportSourceUnavailable;
          if (await exportSource(key) != expectedSource) return exportSourceChanged;
        }
        if (!active()) return exportEnded;
        final query = SensorQuery(q.streams, form: q.form);
        final width = SensorQuery.fine(dates.to.difference(dates.from));
        final override = _fetchExact;
        final parts = override == null
            ? await SensorQueries.chartNative(query.streams, dates.from, dates.to, width,
                exact: true, expectedSource: pairedKey == null ? null : expectedSource)
            : await override(query.streams, dates.from, dates.to, width);
        v = SensorQueries.shape(query, parts, dates.from, dates.to);
      }
      if (!active()) return exportEnded;
      if (pairedKey != null && await exportSource(pairedKey) != expectedSource) return exportSourceChanged;
      if (chartSources.isNotEmpty && !await chartSourceCurrent()) return exportSourceChanged;
      if (!active()) return exportEnded;
      if (!history.current()) return exportChanged;
      if (v.empty) return 'No readings in that date range.';
      final csv = SensorQueries.csv(v), title = label ?? q.title;
      final save = _saveTable;
      final name = save == null
          ? await librarySave(csv, title, stillCurrent: () => active() && history.current())
          : await save(csv, title);
      if (name != null) return 'Saved as "$name" in Documents.';
      if (!active()) return exportEnded;
      if (!history.current()) return exportChanged;
    } on Exception catch (error) {
      // Failed to read or write. Do not describe the record as empty.
      if (!active()) return exportEnded;
      if (!history.current()) return exportChanged;
      if (error is PlatformException && error.code == 'SENSOR_SOURCE_CHANGED') return exportSourceChanged;
      if (pairedKey != null && await exportSource(pairedKey) != expectedSource) return exportSourceChanged;
      if (chartSources.isNotEmpty && !await chartSourceCurrent()) return exportSourceChanged;
    } finally {
      history.close();
    }
    return 'Could not export the readings. Try again.';
  }

  // ---- what is kept -------------------------------------------------------------------------

  Future<Map<String, Object?>> _blob(String name) async {
    try {
      final text = await _channel.invokeMethod<String>('blob', {'name': name});
      return text == null ? const {} : Map<String, Object?>.from(jsonDecode(text) as Map);
    } on MissingPluginException {
      return const {};
    } on PlatformException {
      return const {};
    } on FormatException {
      return const {};
    }
  }

  Future<bool> _keep(String name, Object? json) async {
    try {
      return await _channel.invokeMethod<bool>('setBlob', {'name': name, 'text': jsonEncode(json)}) == true;
    } on MissingPluginException {
      return false;
    } on PlatformException {
      return false;
    }
  }

  StreamSubscription<String>? _historyChanges;
  int _loadSerial = 0;

  void _listenForHistory() {
    _historyChanges ??= erasedStreams.listen(_dropHistory, onError: (Object _) {});
  }

  @override
  void dispose() {
    _loadSerial++;
    unawaited(_historyChanges?.cancel());
    super.dispose();
  }

  Future<void> load() async {
    _listenForHistory();
    final load = ++_loadSerial, requested = _eraseSerial;
    final v = await _blob('sensor_charts'), f = await _blob('sensor_findings');
    final nextAlerts = await _readAlerts();
    if (load != _loadSerial) return;
    charts = [
      for (final e in (v['charts'] as List?) ?? const [])
        if (e is Map) (name: '${e['name']}', query: SensorQuery.fromJson(Map<String, Object?>.from(e['query'] as Map))),
    ];
    final loadedFindings = [
      for (final e in (f['found'] as List?) ?? const [])
        if (e is Map) SensorInsight.fromJson(Map<String, Object?>.from(e)),
    ];
    bool current(SensorInsight insight) => historyRevision(insight.query) <= requested &&
        insight.keys.every((key) => (_erasedAt[key] ?? 0) <= requested);
    final staleIds = {for (final f in loadedFindings) if (!current(f)) f.id};
    findings = [for (final f in loadedFindings) if (!staleIds.contains(f.id)) f];
    opinions = (_erasedAt[allHistory] ?? 0) > requested ? {} : {
      for (final e in ((f['opinions'] as Map?) ?? const {}).entries)
        if (!staleIds.contains('${e.key}')) '${e.key}': '${e.value}',
    };
    final at = f['at'];
    lookedAt = at is num ? DateTime.fromMillisecondsSinceEpoch(at.toInt()) : null;
    final offered = f['offered'];
    offeredAt = offered is num ? DateTime.fromMillisecondsSinceEpoch(offered.toInt()) : null;
    _offeredId = f['offeredId'] as String?;
    if (_offeredId != null && !findings.any((finding) => finding.id == _offeredId)) _offeredId = null;
    _offerShown = _offeredId != null;
    lookedDays = (f['days'] as num?)?.toInt() ?? 0;
    lookedTests = (f['tested'] as num?)?.toInt() ?? 0;
    if (_eraseSerial != requested) {
      // Aggregate coverage and an outstanding offer describe the full
      // earlier input set, even if only one stream was erased.
      lookedAt = offeredAt = null;
      lookedDays = lookedTests = 0;
      _offeredId = null;
      _offerShown = false;
    }
    alerts = nextAlerts;
    loaded = true;
    notifyListeners();
    // The native upkeep's cadence is a new UTC day; an engine start is when
    // the offer check runs (both engines load this desk).
    if (noticeAllowed()) unawaited(dailyOffer());
  }

  // Changes only on confirmed erasure, even when the chart query is unchanged.
  final _erasedAt = <String, int>{};
  int _eraseSerial = 0;
  int historyRevision(SensorQuery query) {
    var newest = _erasedAt[allHistory] ?? 0;
    for (final key in [...query.streams, for (final filter in query.filters) filter.key]) {
      final revision = _erasedAt[key] ?? 0;
      if (revision > newest) newest = revision;
    }
    return newest;
  }

  /// Hide a stale result immediately, then load the scrubbed native findings.
  Future<void> afterSensorErasure(String key) async {
    _dropHistory(key);
    await load();
  }

  void _dropHistory(String key) {
    _erasedAt[key] = ++_eraseSerial;
    bool touches(SensorInsight finding) => key == allHistory ||
        finding.keys.contains(key) || finding.query.streams.contains(key) ||
        finding.query.filters.any((filter) => filter.key == key);
    final lostIds = {for (final finding in findings) if (touches(finding)) finding.id};
    findings = [for (final finding in findings) if (!lostIds.contains(finding.id)) finding];
    opinions = key == allHistory ? {} : {
      for (final e in opinions.entries) if (!lostIds.contains(e.key)) e.key: e.value,
    };
    if (_spoken.any(touches) || (_last != null && touches(_last!))) {
      // Do not remap "the first one" to what used to be the second finding.
      _spoken = const [];
      _last = null;
      _lastAt = null;
    }
    if (_offeredId != null && !findings.any((f) => f.id == _offeredId)) _offeredId = null;
    lookedAt = offeredAt = null;
    lookedDays = lookedTests = 0;
    notifyListeners();
  }

  Future<bool> _keepCharts(List<SavedChart> next) async {
    if (!await _keep('sensor_charts', {'charts': [for (final c in next) {'name': c.name, 'query': c.query.toJson()}]})) return false;
    charts = next;
    notifyListeners();
    return true;
  }

  SavedChart? chartNamed(String name) {
    final want = name.trim().toLowerCase();
    return charts.where((c) => c.name.toLowerCase() == want).firstOrNull;
  }

  Future<void> _backTo(List<SavedChart> before, String say) async {
    HaleyUndo.instance.did(() async {
      await load();
      final now = charts;
      if (!await _keepCharts(before)) return const Undone.failed('I could not put the saved charts back just now.');
      return Undone.done(say, redo: () async =>
          await _keepCharts(now) ? const Undone.done('Done again.') : const Undone.failed('I could not do that again just now.'));
    });
  }

  /// Keeps the chart under a name; one already there by that name is replaced. False: not kept.
  Future<bool> saveChart(String name, SensorQuery q) async {
    await load();
    final before = charts, old = chartNamed(name);
    if (!await _keepCharts([for (final c in before) if (c != old) c, (name: name.trim(), query: q)])) return false;
    await _backTo(before, old == null ? 'The chart $name is no longer saved.' : 'The chart $name is as it was before.');
    return true;
  }

  Future<bool> deleteChart(String name) async {
    await load();
    final before = charts, old = chartNamed(name);
    if (old == null || !await _keepCharts([for (final c in before) if (c != old) c])) return false;
    await _backTo(before, 'The saved chart ${old.name} is back.');
    return true;
  }

  // ---- what Haley noticed -------------------------------------------------------------------

  static const every = Duration(hours: 20);

  /// Looks through the last 90 days when the last look is old, or now with [force].
  Future<void> lookAgain({bool force = false}) async {
    if (looking) return;
    looking = true;
    final keys = [for (final e in SensorCatalog.entries) if (e.shown) e.key];
    final history = watchHistory(SensorQuery(keys));
    notifyListeners();
    try {
      if (!loaded) await load();
      if (!force && lookedAt != null && clock().difference(lookedAt!).abs() < every) return;
      final now = clock();
      final hourly = await _fetch(keys, DateTime(now.year, now.month, now.day - 90), now, const Duration(hours: 1));
      if (!history.current()) return;
      final r = await _mine(hourly, now);
      if (!history.current()) return;
      final f = await _blob('sensor_findings');
      if (!history.current()) return;
      opinions = {for (final e in ((f['opinions'] as Map?) ?? const {}).entries) '${e.key}': '${e.value}'};
      findings = r.found.take(40).toList();
      lookedAt = now;
      lookedDays = r.days;
      lookedTests = r.tested;
      await _keepFindings();
    } on PlatformException {
      // The record did not answer; the findings from before stay.
    } on MissingPluginException {
      // No record on this side.
    } finally {
      history.close();
      looking = false;
      notifyListeners();
    }
  }

  Future<bool> _keepFindings() async {
    await _adoptStoredOffer();
    return _keep('sensor_findings', {
        'at': lookedAt?.millisecondsSinceEpoch, 'days': lookedDays, 'tested': lookedTests,
        'offered': offeredAt?.millisecondsSinceEpoch, 'offeredId': _offeredId,
        'found': [for (final f in findings) f.toJson()], 'opinions': opinions,
      });
  }

  /// 'useful', 'never', or null to take the opinion back.
  Future<bool> opine(SensorInsight f, String? what) async {
    final before = opinions[f.id];
    Future<bool> put(String? w) async {
      await load();
      opinions = {...opinions}..remove(f.id);
      if (w != null) opinions = {...opinions, f.id: w};
      notifyListeners();
      return _keepFindings();
    }

    if (!await put(what)) return false;
    HaleyUndo.instance.did(() async => await put(before)
        ? Undone.done(before == 'never' ? 'I will keep that one to myself again.' : 'That finding is back as it was.')
        : const Undone.failed('I could not put that back just now.'));
    return true;
  }

  // ---- alerts -------------------------------------------------------------------------------

  Future<List<SensorAlert>> _readAlerts() async {
    try {
      final l = await _channel.invokeListMethod<Object?>('alerts');
      return [for (final m in l ?? const []) if (m is Map) if (SensorAlert.fromMap(m) case final a?) a];
    } on MissingPluginException {
      return const [];
    } on PlatformException {
      return const [];
    }
  }

  Future<bool> _writeAlerts(List<SensorAlert> next) async {
    try {
      if (await _channel.invokeMethod<bool>('setAlerts', {'list': [for (final a in next) a.toMap()]}) != true) return false;
    } on MissingPluginException {
      return false;
    } on PlatformException {
      return false;
    }
    alerts = next;
    notifyListeners();
    return true;
  }

  /// The whole list of alerts as the owner wants it; undo puts back the one before.
  Future<bool> changeAlerts(List<SensorAlert> Function(List<SensorAlert> now) to, String undone) async {
    final before = await _readAlerts();
    if (!await _writeAlerts(to(before))) return false;
    HaleyUndo.instance.did(() async {
      final now = await _readAlerts();
      if (!await _writeAlerts(before)) return const Undone.failed('I could not put the sensor alerts back just now.');
      return Undone.done(undone, redo: () async =>
          await _writeAlerts(now) ? const Undone.done('Done again.') : const Undone.failed('I could not do that again just now.'));
    });
    return true;
  }

  /// An alert of the owner's own: it replaces their own alert at the same level, never a ready-made use's.
  Future<bool> addAlert(SensorLevel l) => changeAlerts(
      (now) => [for (final a in now) if (a.level != l || isUse(a)) a, SensorAlert('${clock().microsecondsSinceEpoch}', l)], 'That sensor alert is off again.');

  /// A ready-made use's alert carries the use's own id, so it is told apart from the owner's own
  /// alert at the same level.
  static String useId(SensorUse u) => 'use:${u.id}';
  static bool isUse(SensorAlert a) => a.id.startsWith('use:');

  /// Whether a ready-made use is on: its own alert is in the list and on.
  bool useOn(SensorUse u) => alerts.any((a) => a.on && a.id == useId(u));

  /// Turn a ready-made use on or off by its button or its phrase, through the
  /// same alert write (and undo) as any other alert. Off removes only its alert.
  Future<bool> setUse(SensorUse u, bool on) => on
      ? changeAlerts(
          (now) => [
                for (final a in now)
                  if (a.id != useId(u)) a,
                SensorAlert(useId(u), u.level,
                    coolMinutes: u.coolMinutes, pastMinutes: u.pastMinutes, gateKey: u.gateKey),
              ],
          'The ${u.title.toLowerCase()} use is off again.')
      : changeAlerts((now) => [for (final a in now) if (a.id != useId(u)) a], 'The ${u.title.toLowerCase()} use is on again.');

  static final _useAsk = RegExp(r'^(?:please )?(?:turn on|set up|start|enable) (?:the )?(.+)$');
  static final _useStop = RegExp(r'^(?:please )?(?:turn off|stop|disable) (?:the )?(.+)$');
  static final _fallDrill = RegExp(r'^(?:please )?(?:test|try) (?:the )?fall check[?.!]*$', caseSensitive: false);
  static final _stormAsk = RegExp(r'^(?:is (?:a )?storm coming|is the pressure (?:falling|dropping)|will it (?:storm|rain soon))[?.!]*$', caseSensitive: false);
  static final _trackerAsk = RegExp(
      r'^(?:is (?:a|an|any) (?:tracker|tag) (?:following|tracking) me|check (?:for )?(?:a )?tracker|any tracker (?:near|following) me|is something tracking me)[?.!]*$', caseSensitive: false);
  static final _fallAsk = RegExp(r'^(?:please )?(?:turn on|set up|start) (?:the )?fall (?:check|detection)(?: for (.+))?$', caseSensitive: false);
  static final _fallStop = RegExp(r'^(?:please )?(?:turn off|stop) (?:the )?fall (?:check|detection)$', caseSensitive: false);

  Future<bool> mayAlert() async {
    try {
      return await _channel.invokeMethod<bool>('mayAlert') ?? true;
    } on MissingPluginException {
      return true;
    } on PlatformException {
      return true;
    }
  }

  /// What is watched as it happens; the rest is looked at each recording round and needs its record on.
  static bool watchedLive(String key) => !const {'wifi_rssi', 'wifi_count', 'wifi_best_dbm', 'wifi_rtt_aps', 'wifi_rtt_m', 'ble_count', 'ble_best_dbm',
        'place_accuracy_m', 'speed_ms', 'screen_on', 'storage_free_gb', 'uwb_ready', 'health_steps', 'uwb_available'}.contains(key);

  // ---- the switches -------------------------------------------------------------------------

  /// One group of the record on or off, asking Android for what it needs first. False when Android
  /// refused; nothing is changed then.
  static Future<bool> setGroup(HaleySensorGroup g, bool on) async {
    if (on && g == HaleySensorGroup.soundEvents) {
      if (!await Permission.notification.isGranted && !(await Permission.notification.request()).isGranted) return false;
      try {
        if (await const MethodChannel('haley/sensor_record').invokeMethod<bool>('canTagSounds') != true) return false;
      } on Exception { return false; }
    }
    if (on && g == HaleySensorGroup.stepTracking && !await Permission.activityRecognition.isGranted) {
      if (!(await Permission.activityRecognition.request()).isGranted) return false;
    }
    final placed = g == HaleySensorGroup.preciseLocation || g == HaleySensorGroup.nearbyRadios;
    if (on && placed && !await Permission.locationWhenInUse.isGranted) {
      if (!(await Permission.locationWhenInUse.request()).isGranted) return false;
    }
    if (on && g == HaleySensorGroup.nearbyRadios) {
      await Permission.nearbyWifiDevices.request();
      await Permission.bluetoothScan.request();
    }
    // In the background Android gives a location (and Wi-Fi scan results) only with "Allow all
    // the time"; asked after the first grant, as Android requires. Declining keeps the switch on:
    // rounds then record place and Wi-Fi only while Haley is open.
    if (on && placed && !await Permission.locationAlways.isGranted) await Permission.locationAlways.request();
    await SettingsService.instance.setSensorAllowed(g, on);
    try {
      await const MethodChannel('haley/sensor_record').invokeMethod<void>('arm');
    } on Object {
      // Re-armed at the next start.
    }
    return true;
  }

  // ---- by voice -----------------------------------------------------------------------------

  static final _alertAsk = RegExp(
      r'^(?:(?:can|could|would) you |please )*(?:(?:tell|warn|alert|notify|ping|let) me(?: know)?|set (?:an? |up an? )?(?:sensor )?alert|(?:an? )?(?:sensor )?alert(?: me)?) (?:for )?(?:if|when|whenever|once|for when|as soon as) (.+)$');
  static final _alertList = RegExp(r'^(?:(?:what|which|show(?: me)?|list)(?: are)? )?(?:all )?(?:my |the )?sensor alerts?(?: (?:do i have|are (?:on|set)|have i set))?$');
  static final _alertStop = RegExp(
      r'^(?:please )?(?:stop|delete|remove|cancel|clear|turn off) (?:(all)(?: of)? )?(?:my |the |that |those )?(?:(.+?) )?(?:sensor )?alerts?$|^(?:stop|quit|don.?t) (?:telling|warning|alerting|tell|warn|alert) me (?:about|when|if) (.+)$');
  /// Asked with nothing named: what she noticed is in the record, and chat could only make it up.
  static final _noticedAny = RegExp(r"^(?:so |hey |haley,? )*(?:what (?:have|did) you notice(?:d)?|(?:have|did) you notice(?:d)? anything)(?: (?:lately|recently|today|so far|about me))?[?.!]*$");
  static final _noticed = RegExp(
      r"^(?:so |hey |haley )*(?:what (?:have|did) you notice(?:d)?|(?:have|did) you notice(?:d)? anything|anything (?:new|unusual|interesting)|what is new|what.s new)(?: (?:about|from|with|in))?(?: (?:my |the )?(?:phone.?s )?(.+))?$");
  static final _aboutSensors = RegExp(r'\b(?:sensors?|readings|sensor (?:record|data|log))\b');
  static final _save = RegExp(r'^(?:please )?(?:save|keep|call|name) (?:this|that|it)(?: (?:chart|graph|view|one))?(?: as)? (?:my |the |a )?(.+?)$');
  static final _saveTableAsk = RegExp(r'^(?:please )?(?:save|export|put|make|turn) (?:this|that|it)(?: (?:chart|graph|view))?(?: (?:as|into|to|in))?(?: an?)? (?:spreadsheet|table file|csv|excel(?: file)?)$');
  static final _open = RegExp(r'^(?:please )?(?:show|open|bring up|pull up|give)(?: me)? (?:my |the )?(?:saved )?(?:(?:chart|view|graph) (?:called |named )?(.+)|(.+?)(?: (?:chart|view|graph))?)$');
  static final _drop = RegExp(r'^(?:please )?(?:delete|remove|forget) (?:my |the )?(?:saved )?(?:(?:chart|view|graph) (?:called |named )?(.+)|(.+?) (?:chart|view|graph))$');
  static final _listCharts = RegExp(r'^(?:(?:what|which|show(?: me)?|list)(?: are)? )(?:all )?(?:of )?(?:my |the )?(?:saved )?(?:sensor )?(?:charts?|views?|graphs?)(?: (?:do i have|have i saved|are saved|did i save))?(?: saved)?$');
  static final _showThat = RegExp(r'^(?:please )?(?:show|chart|graph)(?: me)? (?:that|it|this|the (first|second|third|fourth|fifth)(?: one)?)(?: (?:one|on a chart|as a chart|finding))?$');
  static final _never = RegExp(r"^(?:(?:please )?(?:don.?t|do not|never) (?:tell|show) me (?:that|this)(?: one)?(?: again)?|(?:that|this) (?:is not|isn.t|is|was|was not|wasn.t) (not )?(?:useful|interesting|helpful))$");

  String _clean(String t) => t.trim().toLowerCase().replaceAll('’', "'").replaceAll(RegExp(r'[?.!,]+$'), '').replaceAll(RegExp(r'\s+'), ' ');

  bool get _hasLast => _last != null && _lastAt != null && clock().difference(_lastAt!) < _stays;

  bool wants(String text) {
    final t = _clean(text);
    if (_stormAsk.hasMatch(t)) return true;
    if (_trackerAsk.hasMatch(t)) return true;
    if (_fallDrill.hasMatch(t)) return true;
    // The drill takes only an answer to it; everything else the owner says goes on as usual.
    if (_fall?.over(clock()) ?? false) _fall = null;
    if (_fall?.state == FallState.asking && HaleySensorFall.response(t) != null) return true;
    if (_fallAsk.hasMatch(t) || _fallStop.hasMatch(t)) return true;
    if (_useAsk.firstMatch(t) case final m?) {
      if (SensorUses.find(m[1]!) != null) return true;
    }
    if (_useStop.firstMatch(t) case final m?) {
      if (SensorUses.find(m[1]!) != null) return true;
    }
    if (_alertAsk.firstMatch(t) case final m?) return SensorWords.level(m[1]!) != null;
    if (_alertList.hasMatch(t)) return true;
    if (_alertStop.firstMatch(t) case final m?) return t.contains('sensor alert') || SensorWords.named(m[2] ?? m[3] ?? '').isNotEmpty;
    if (_noticedAny.hasMatch(t)) return true;
    if (_noticed.firstMatch(t) case final m?) return m[1] != null && (_aboutSensors.hasMatch(t) || SensorWords.named(m[1]!).isNotEmpty);
    if (_hasLast && (_showThat.hasMatch(t) || _never.hasMatch(t))) return true;
    if (hasLive) {
      if (_saveTableAsk.hasMatch(t) || _save.hasMatch(t)) return true;
      if (SensorWords.step(t, live!, clock()) != null) return true;
    }
    if (_listCharts.hasMatch(t) && (t.contains('saved') || t.contains('sensor') || t.contains('i have'))) return true;
    for (final p in [_drop, _open]) {
      if (p.firstMatch(t) case final m?) {
        if (chartNamed(m[1] ?? m[2] ?? '') != null) return true;
      }
    }
    return SensorWords.ask(t, clock()) != null;
  }

  Future<Map<String, Object?>> _status() async {
    try {
      return await _channel.invokeMapMethod<String, Object?>('status') ?? const {};
    } on MissingPluginException {
      return const {};
    } on PlatformException {
      return const {};
    }
  }

  static const offLine = 'The sensor record is off. Turn on what to record on the Sensors page. '
      'Nothing is logged until you do, and it stays on this phone.';

  static HaleyTurnResult _private(String said, {String? display}) => HaleyTurnResult(said, display: display, result: const {'privateRead': true});

  Future<HaleyTurnResult?> answer(String text) async {
    final t = _clean(text);
    if (_fallStop.hasMatch(t)) {
      _fall = null;
      return HaleyTurnResult(await HaleySensorFall.turnOff());
    }
    final drill = _fall;
    if (drill != null && drill.state == FallState.asking && !drill.over(clock()) && HaleySensorFall.response(t) != null) {
      _fall = null;
      return HaleyTurnResult(drill.answer(text, clock())
          ? 'Good. That would have settled it, and ${drill.contact} would not be texted.'
          : 'In a real check I would text ${drill.contact} now. This was only a test, so nothing was sent.');
    }
    if (_fallDrill.hasMatch(t)) {
      if (!await HaleySensorFall.on()) return const HaleyTurnResult('The fall check is off. Turn it on with a contact first.');
      final fall = _fall = FallEscalation();
      return HaleyTurnResult(fall.raise(clock(), await HaleySensorFall.contact()));
    }
    if (_stormAsk.hasMatch(t)) {
      final now = clock();
      final bins = await _fetch(['pressure_hpa'], now.subtract(const Duration(hours: 6)), now, const Duration(hours: 1));
      final values = [for (final b in bins['pressure_hpa'] ?? const <SensorBin>[]) if (b.mean != null) b.mean!];
      if (values.length < 2) return const HaleyTurnResult('I do not have enough pressure record yet to say. It builds up as the record runs.');
      final drop = values.first - values.last;
      return HaleyTurnResult(drop >= 3
          ? 'The pressure has fallen ${drop.toStringAsFixed(1)} hPa over the last few hours. A fall like that often brings wind or rain, so bad weather may be on the way. It is a sign, not a forecast.'
          : 'No. The pressure has ${drop > 0 ? 'fallen ${drop.toStringAsFixed(1)} hPa' : drop < 0 ? 'risen ${(-drop).toStringAsFixed(1)} hPa' : 'held steady'} over the last few hours, which is not a storm sign by itself.');
    }
    if (_trackerAsk.hasMatch(t)) {
      if (await SettingsService.instance.sensorAllowed(HaleySensorGroup.nearbyRadios) != true) {
        return const HaleyTurnResult(SensorTracker.notWatching, result: {'privateRead': true});
      }
      final now = clock();
      List<Object?> rows;
      try {
        rows = await _channel.invokeListMethod<Object?>('query', {
              'streams': ['ble_fp', 'lat', 'lon'],
              'from': now.subtract(const Duration(days: 2)).millisecondsSinceEpoch,
              'to': now.millisecondsSinceEpoch,
              'limit': 500,
            }) ??
            const [];
      } on MissingPluginException {
        rows = const [];
      } on PlatformException {
        rows = const [];
      }
      List<String>? paired;
      try {
        paired = await _channel.invokeListMethod<String>('pairedHashes');
      } on Exception {
        // Missing permission or an older service. Never label an unchecked device.
      }
      if (paired == null) {
        return const HaleyTurnResult('I could not check paired devices. Check Bluetooth and Nearby devices access.',
            result: {'privateRead': true});
      }
      final places = await HaleySensorRecord.locatedPlaces();
      String? placeOf(DateTime at, num? lat, num? lon) {
        if (lat == null || lon == null) return null;
        for (final p in places) {
          final la = (p['lat'] as num).toDouble(), lo = (p['lon'] as num).toDouble();
          final dLat = (la - lat.toDouble()) * 111320, dLon = (lo - lon.toDouble()) * 111320 * 0.85;
          if (dLat * dLat + dLon * dLon < 150 * 150) return '${p['name']}';
        }
        return null;
      }

      final byTime = <int, ({DateTime at, Set<String> hashes, String? place})>{};
      for (final r in rows) {
        if (r is Map && r['t'] is num) {
          final at = DateTime.fromMillisecondsSinceEpoch((r['t'] as num).toInt());
          byTime[(r['t'] as num).toInt()] = (
            at: at,
            hashes: SensorTracker.hashesOf(r['ble_fp']),
            place: placeOf(at, r['lat'] as num?, r['lon'] as num?),
          );
        }
      }
      final rounds = byTime.values.where((r) => r.hashes.isNotEmpty).toList()
        ..sort((a,b) => a.at.compareTo(b.at));
      if (rounds.isEmpty || now.difference(rounds.last.at) > const Duration(minutes: 30)) {
        return const HaleyTurnResult('I need a recent Bluetooth reading. Check Nearby devices and try again.',
            result: {'privateRead': true});
      }
      final located = {for (final r in rows)
        if (r is Map && r['lat'] is num && r['lon'] is num) r['t']};
      if (!located.contains(rounds.last.at.millisecondsSinceEpoch)) {
        return const HaleyTurnResult('I need a Bluetooth reading with location to check whether a device travelled with you.',
            result: {'privateRead': true});
      }
      rounds.removeWhere((r) => !located.contains(r.at.millisecondsSinceEpoch));
      final atByTime = {for (final r in rounds) r.at: r.place};
      return HaleyTurnResult(
          SensorTracker.answer(SensorTracker.travelling(
            [for (final r in rounds) (at: r.at, hashes: r.hashes)],
            paired: paired.toSet(), placeOf: (at) => atByTime[at],
          )),
          result: const {'privateRead': true});
    }
    if (_fallAsk.firstMatch(text.trim()) case final m?) {
      final named = m[1]?.trim() ?? '';
      if (named.isNotEmpty) {
        // A replacement request must never leave the old recipient armed.
        if ((await HaleySensorFall.number()).isNotEmpty) {
          if (!await HaleySensorFall.disable()) return const HaleyTurnResult('I could not stop the previous fall check. Check Sensors.');
        }
        final matches = await HaleySensorFall.matchesFor(named);
        if (matches == null) return HaleyTurnResult('I need your Contacts permission to find $named. The fall check stays off.');
        if (matches.isEmpty) return HaleyTurnResult('I cannot find $named with a phone number in your contacts. The fall check stays off.');
        if (matches.length > 1) {
          final names = [for (final c in matches) c.displayName ?? ''];
          if (names.map((s) => s.toLowerCase()).toSet().length != names.length) {
            return const HaleyTurnResult('Several contacts have the same name. Give them different names in Contacts first.');
          }
          final asked = HaleyNameMatch.instance.ask('contact', named, names, (pick) async {
            final chosen = matches[names.indexOf(pick)];
            return HaleySensorFall.storeAndTurnOn(chosen, named);
          }, keep: false);
          return HaleyTurnResult(asked);
        }
        return HaleyTurnResult(await HaleySensorFall.storeAndTurnOn(matches.single, named));
      }
      return HaleyTurnResult(await HaleySensorFall.turnOn());
    }
    if (_useAsk.firstMatch(t) case final m?) {
      if (SensorUses.find(m[1]!) case final u?) {
        final r = await _alert(u.level, use: u);
        return HaleyTurnResult(r.spoken.startsWith('I will') ? '${u.title} is on. ${r.spoken}' : r.spoken, result: r.result);
      }
    }
    if (_useStop.firstMatch(t) case final m?) {
      if (SensorUses.find(m[1]!) case final u?) {
        if (!(await _readAlerts()).any((a) => a.id == useId(u))) {
          return HaleyTurnResult('${u.title} is not on.');
        }
        return HaleyTurnResult(await setUse(u, false) ? '${u.title} is off.' : 'I could not change that use just now.');
      }
    }
    if (_alertAsk.firstMatch(t) case final m?) {
      if (SensorWords.level(m[1]!) case final l?) return _alert(l);
    }
    if (_alertList.hasMatch(t)) {
      final all = await _readAlerts();
      return _private(all.isEmpty
          ? 'You have no sensor alerts. Say something like "tell me if my battery goes over 42 degrees".'
          : 'Your sensor alerts: ${[for (final a in all) '${a.said}${a.on ? '' : ' (off)'}'].join('; ')}.');
    }
    if (_alertStop.firstMatch(t) case final m?) {
      final keys = SensorWords.named(m[2] ?? m[3] ?? '');
      final all = await _readAlerts();
      final gone = [for (final a in all) if (keys.isEmpty || keys.contains(a.level.key)) a];
      if (gone.isEmpty) return const HaleyTurnResult('You have no such sensor alert.');
      if (keys.isEmpty && m[1] == null && all.length > 1) {
        // A ready-made use says so in its name, so two alerts at the same level read apart.
        String name(SensorAlert a) => isUse(a) ? '${a.said} (ready-made ${SensorUses.of(a.id.substring(4))?.title ?? 'use'})' : a.said;
        return HaleyTurnResult(await HaleyNameMatch.instance.ask('sensor_alert', 'sensor alert', [for (final a in all) name(a)], (pick) async {
          // The one alert picked, by its id: another at the same level (a ready-made use) stays.
          final id = all.firstWhere((a) => name(a) == pick).id;
          final ok = await changeAlerts((now) => [for (final a in now) if (a.id != id) a], 'That sensor alert is back.');
          return ok ? 'That alert is off: ${pick.toLowerCase()}.' : 'I could not change the sensor alerts just now.';
        }));
      }
      if (!await changeAlerts((now) => [for (final a in now) if (!gone.any((g) => g.id == a.id)) a], 'The sensor alerts are back.')) {
        return const HaleyTurnResult('I could not change the sensor alerts just now.');
      }
      return HaleyTurnResult('Stopped: ${[for (final a in gone) a.said.toLowerCase()].join('; ')}.');
    }
    if (_noticedAny.hasMatch(t)) return noticed();
    if (_noticed.firstMatch(t) case final m? when m[1] != null && (_aboutSensors.hasMatch(t) || SensorWords.named(m[1]!).isNotEmpty)) return noticed(about: SensorWords.named(m[1] ?? ''));
    if (_hasLast) {
      if (_showThat.firstMatch(t) case final m?) {
        final n = const {'first': 0, 'second': 1, 'third': 2, 'fourth': 3, 'fifth': 4}[m[1]];
        final f = n == null ? _last! : _spoken.elementAtOrNull(n);
        if (f == null) return const HaleyTurnResult('I did not say that many.');
        _last = f;
        return _chart(f.query, lead: f.text, evidence: f.keys);
      }
      if (_never.hasMatch(t)) {
        final bad = RegExp(r"\b(?:don.?t|do not|never|not|isn.t|wasn.t)\b").hasMatch(t);
        if (!await opine(_last!, bad ? 'never' : 'useful')) return const HaleyTurnResult('I could not keep that just now.');
        return HaleyTurnResult(bad ? 'I will not tell you that one again.' : 'Good to know.');
      }
    }
    if (hasLive) {
      if (_saveTableAsk.hasMatch(t)) {
        return HaleyTurnResult(await saveCsv(live!));
      }
      if (SensorWords.step(t, live!, clock()) case (final q, final said)?) {
        final before = live!;
        final r = await _chart(q, lead: said);
        HaleyUndo.instance.did(() async {
          final back = await _chart(before);
          return Undone.done('Back to ${before.title}. ${back.spoken}');
        });
        return r;
      }
      if (_save.firstMatch(t) case final m?) {
        final name = m[1]!;
        if (!await saveChart(name, live!)) return const HaleyTurnResult('I could not save that chart just now.');
        return HaleyTurnResult('Saved as $name. Say "show my $name chart" to see it with fresh readings.');
      }
    }
    if (_listCharts.hasMatch(t) && (t.contains('saved') || t.contains('sensor') || t.contains('i have'))) {
      await load();
      return HaleyTurnResult(charts.isEmpty
          ? 'You have no saved sensor charts. Ask for a chart, then say "save this as" and a name.'
          : 'Your saved charts: ${[for (final c in charts) c.name].join(', ')}.');
    }
    if (_drop.firstMatch(t) case final m?) {
      if (chartNamed(m[1] ?? m[2] ?? '') case final c?) {
        return HaleyTurnResult(await deleteChart(c.name) ? 'Deleted the saved chart ${c.name}. The readings are kept.' : 'I could not delete that chart just now.');
      }
    }
    if (_open.firstMatch(t) case final m?) {
      if (chartNamed(m[1] ?? m[2] ?? '') case final c?) return _chart(c.query);
    }
    if (SensorWords.ask(t, clock()) case final q?) return _ask(q);
    return null;
  }

  /// A ready-made use turned on from its switch: the same checks and words as saying its phrase,
  /// so a use whose record is off is refused there too instead of showing on and never firing.
  Future<HaleyTurnResult> turnOnUse(SensorUse u) => _alert(u.level, use: u);

  Future<HaleyTurnResult> soundAlert(SensorEntry entry) =>
      _alert((key: entry.key, over: true, level: 0.5, holdMinutes: 0));

  Future<HaleyTurnResult> _alert(SensorLevel l, {SensorUse? use}) async {
    final a = SensorAlert('', l);
    final has = (await SensorCatalog.onThisPhone())[l.key];
    if (has?.has == SensorHas.no) return HaleyTurnResult('This phone cannot read ${a.entry.label.toLowerCase()}, so I cannot watch it.');
    final sound = l.key.startsWith('sound_');
    if ((sound || !watchedLive(l.key)) && (await _status())[a.entry.group.key] != true) {
      return HaleyTurnResult('${a.entry.label} is only read while it is being recorded. Turn on ${groupName(a.entry.group)} on the Sensors page, then ask me again.');
    }
    if (!(use == null ? await addAlert(l) : await setUse(use, true))) return const HaleyTurnResult('I could not set that alert just now.');
    if (sound) return HaleyTurnResult(await mayAlert()
        ? 'I will notify you of a possible ' + a.entry.label.toLowerCase() + ' while wake listening runs.'
        : 'The alert is saved. Allow notifications in Settings to hear from me.');
    final how = l.key == 'health_steps' ? ' Checked only when you import steps.' : watchedLive(l.key) ? '' : ' It is looked at about every 15 minutes.';
    return HaleyTurnResult(await mayAlert()
        ? 'I will send you a notification the next time ${a.said[0].toLowerCase()}${a.said.substring(1)} happens.$how'
        : 'The alert is set, but Android is not letting Haley show notifications. Turn them on for Haley in the phone\'s settings, or you will not see it.');
  }

  /// A fresh question: what is off is said, and left out.
  Future<HaleyTurnResult> _ask(SensorQuery q) async {
    final status = await _status();
    bool on(String k) => status[SensorCatalog.of(k)!.group.key] == true;
    if (!HaleySensorGroup.values.any((g) => status[g.key] == true)) return const HaleyTurnResult(offLine);
    final off = [for (final k in q.streams) if (!on(k)) SensorCatalog.of(k)!];
    final kept = [for (final k in q.streams) if (on(k)) k];
    if (kept.isEmpty) {
      return HaleyTurnResult('${off.map((e) => e.label).join(' and ')} ${off.length == 1 ? 'is' : 'are'} not being recorded. '
          'Turn on ${off.map((e) => groupName(e.group)).toSet().join(' and ')} on the Sensors page.');
    }
    final r = await _chart(q.but(streams: kept));
    return off.isEmpty ? r : HaleyTurnResult('${r.spoken} ${off.map((e) => e.label).join(' and ')} ${off.length == 1 ? 'is' : 'are'} not being recorded.', display: r.display, result: r.result);
  }

  Future<HaleyTurnResult> _chart(SensorQuery q, {String? lead, List<String> evidence = const []}) async {
    final history = watchHistory(SensorQuery({...q.streams, ...evidence}.toList(), filters: q.filters));
    const changed = HaleyTurnResult('This sensor history changed before I could show that chart.');
    try {
      final v = await view(q);
      if (!history.current()) return changed;
      touch(q);
      notifyListeners();
      final said = SensorQueries.describe(v);
      final pair = _pairWords(v);
      if (!v.empty) await _put(v, history.current);
      if (!history.current()) return changed;
      return _private([if (lead != null) lead, said, if (pair != null) pair].join(' '), display: v.empty ? null : SensorQueries.csv(v));
    } finally {
      history.close();
    }
  }

  /// Two streams side by side: whether they moved together in this very chart.
  static String? _pairWords(SensorView v) {
    final lines = [for (final l in v.lines) if (!l.faint && l.entry.roll != SensorRoll.direction) l];
    if (lines.length != 2) return null;
    final x = <double>[], y = <double>[];
    for (var i = 0; i < v.labels.length; i++) {
      if (lines[0].values[i] case final a?) {
        if (lines[1].values[i] case final b?) {
          x.add(a);
          y.add(b);
        }
      }
    }
    if (x.length < 8) return null;
    final r = SensorMining.spearman(x, y);
    if (r == null) return null;
    final a = lines[0].name, b = lines[1].name.toLowerCase();
    if (r.abs() < 0.3) return '$a and $b did not clearly move together here.';
    return '$a and $b ${r > 0 ? 'mostly rose and fell together' : 'mostly moved opposite ways'}${r.abs() >= 0.7 ? ', closely' : ''}. That does not say one causes the other.';
  }

  Future<void> _put(SensorView v, bool Function() current) async {
    final show = _show ?? (HaleyPhotoSearch.showOnTable == null ? null : (Uint8List p, String l) => HaleyPhotoSearch.showOnTable!([(bytes: p, label: l)]));
    if (show == null) return;
    try {
      final png = await sensorChartPng(v);
      if (png != null && current()) {
        HaleyFiling.made(kind: LibraryKind.charts, bytes: png, ext: 'png', title: v.query.title, source: 'Sensors', same: true);
        await show(png, v.query.title);
      }
    } on Object {
      // The words and the table still answer.
    }
  }

  List<SensorInsight> _spoken = const [];

  /// "What have you noticed": up to three findings, with how much was looked at.
  Future<HaleyTurnResult> noticed({List<String> about = const []}) async {
    await load();
    await lookAgain();
    final fits = [for (final f in toldFindings) if (about.isEmpty || f.keys.any(about.contains)) f];
    if (fits.isEmpty) {
      if (lookedDays == 0) {
        final status = await _status();
        return HaleyTurnResult(HaleySensorGroup.values.any((g) => status[g.key] == true) ? 'There is nothing in the sensor record to look through yet.' : offLine);
      }
      return _private('I looked through $lookedDays day${lookedDays == 1 ? '' : 's'} of readings and nothing stands out${about.isEmpty ? '' : ' there'}'
          '${lookedDays < 14 ? '. Most patterns need about two weeks of the record' : ''}.');
    }
    _spoken = fits.take(3).toList();
    _last = _spoken.first;
    _lastAt = clock();
    final more = fits.length - _spoken.length;
    return _private('${_spoken.map((f) => f.text).join(' ')}${more > 0 ? ' There ${more == 1 ? 'is one more' : 'are $more more'} on the Sensors page.' : ''}',
        display: fits.map((f) => f.text).join('\n'));
  }

  static String groupName(HaleySensorGroup g) => switch (g) {
        HaleySensorGroup.environment => 'light, air pressure and temperature',
        HaleySensorGroup.battery => 'battery',
        HaleySensorGroup.motion => 'movement and heading',
        HaleySensorGroup.stepTracking => 'steps',
        HaleySensorGroup.preciseLocation => 'place and speed',
        HaleySensorGroup.nearbyRadios => 'nearby Wi-Fi and Bluetooth',
        HaleySensorGroup.soundEvents => 'Sound recognition',
      HaleySensorGroup.healthConnect => 'Health Connect steps',
        HaleySensorGroup.uwbRanging => 'UWB',
        HaleySensorGroup.phoneState => 'screen and storage',
        HaleySensorGroup.biometricReview => 'biometric checks',
      };

  static Future<String?> librarySave(String csv, String about, {bool Function()? stillCurrent}) async {
    try {
      final item = await haleyLibraryVoice.lib.save(LibraryKind.documents, utf8.encode(csv), 'csv', prompt: about, source: 'sensor record', stillCurrent: stillCurrent);
      return item.name;
    } on Object {
      return null;
    }
  }
}
