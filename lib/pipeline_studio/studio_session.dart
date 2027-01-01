// The ONE live Pipeline Studio session. The Studio screen draws it, and
// Haley's voice drives the very same controller, so whatever she adds, wires
// or runs appears on screen while the owner watches, and the owner can take
// over by touch at any moment. Saved workflows live on this phone only.
import '../services/haley_work.dart';
import '../services/haley_sealed_prefs.dart';
import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:fl_nodes_v2/fl_nodes_v2.dart';
import 'package:flutter/material.dart';
import 'package:path_provider/path_provider.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../app.dart';
import '../widgets/haley_picture_viewer.dart';
import '../services/haley_filing.dart';
import '../services/haley_library.dart' show LibraryKind;
import 'studio_legacy.dart';
import 'studio_nodes.dart';
import 'studio_png.dart';
import 'studio_services.dart';
import 'studio_triggers.dart';
import 'studio_device_setting.dart';

/// One line on the run panel.
final class StudioResult {
  const StudioResult(this.nodeId, this.label, this.value);
  final String nodeId;
  final String label;
  final Object? value;

  String get spoken => switch (value) {
        null => '',
        String s => s,
        StudioImage i => 'a picture of ${i.label}',
        StudioAudio a => a.toString(),
        List l => l.isNotEmpty && l.first is StudioImage ? '${l.length} pictures' : l.join(', '),
        final v => '$v',
      };
}

/// Weaker-phone settings.
final class StudioSettings {
  const StudioSettings({this.lightCanvas = false, this.maxSteps = 256, this.maxHeavy = 12, this.minimap = true, this.reuse = true, this.scripts = false});
  final bool lightCanvas;
  final int maxSteps;
  /// Model nodes (chat, translate, pictures, sound) allowed in one run.
  final int maxHeavy;
  final bool minimap;
  /// Reuse the results of unchanged model steps instead of running them again.
  final bool reuse;
  /// Script steps may run JavaScript in the sealed QuickJS worker. Off until the owner turns it on.
  final bool scripts;

  StudioSettings copyWith({bool? lightCanvas, int? maxSteps, int? maxHeavy, bool? minimap, bool? reuse, bool? scripts}) => StudioSettings(
        lightCanvas: lightCanvas ?? this.lightCanvas,
        maxSteps: maxSteps ?? this.maxSteps,
        maxHeavy: maxHeavy ?? this.maxHeavy,
        minimap: minimap ?? this.minimap,
        reuse: reuse ?? this.reuse,
        scripts: scripts ?? this.scripts,
      );
}

/// One finished run, for the History sheet (like ComfyUI's queue history).
final class StudioHistoryEntry {
  StudioHistoryEntry(this.name, this.when, this.status, this.results, this.wire, {this.pictures = const [], this.sounds = const []});
  final String name;
  final DateTime when;
  final String status;
  /// Text of each result (pictures and sounds are kept below).
  final List<StudioResult> results;
  /// The graph exactly as it ran, so it can be loaded again.
  final String wire;
  /// Files of the pictures the run showed, in Haley's private app storage.
  final List<String> pictures;
  /// Sounds stay in Haley's generated-audio catalog; history keeps their ids.
  final List<StudioAudio> sounds;
  /// Picture bytes once read back from [pictures].
  List<Uint8List>? loaded;

  Map<String, Object?> toJson() => {
        'name': name,
        'when': when.millisecondsSinceEpoch,
        'status': status,
        'wire': wire,
        'results': [for (final r in results) {'node': r.nodeId, 'label': r.label, 'text': r.spoken}],
        'pictures': pictures,
        'sounds': [for (final a in sounds) {'id': a.id, 'version': a.version, 'label': a.label, 'by': ?a.maker}],
      };

  static StudioHistoryEntry? fromJson(Object? raw) {
    if (raw is! Map) return null;
    return StudioHistoryEntry(
      '${raw['name'] ?? 'Workflow'}',
      DateTime.fromMillisecondsSinceEpoch((raw['when'] as num?)?.toInt() ?? 0),
      '${raw['status'] ?? ''}',
      [
        for (final r in (raw['results'] as List?) ?? const [])
          if (r is Map) StudioResult('${r['node'] ?? ''}', '${r['label'] ?? 'Result'}', '${r['text'] ?? ''}'),
      ],
      '${raw['wire'] ?? ''}',
      pictures: [for (final p in (raw['pictures'] as List?) ?? const []) if (p is String) p],
      sounds: [
        for (final a in (raw['sounds'] as List?) ?? const [])
          if (a is Map && a['id'] is String && a['version'] is String) StudioAudio(a['id'] as String, a['version'] as String, '${a['label'] ?? 'sound'}', maker: a['by'] is String ? a['by'] as String : null),
      ],
    );
  }
}

/// A run waiting its turn: a snapshot of the graph when it was queued.
final class StudioJob {
  StudioJob(this.name, this.wire, this.input, {this.step = false, this.headless = false, this.fromNode, this.still, this.mayAct});
  final String name, wire, input;

  /// For a start by itself: whether it still stands when its turn comes, and whether a step that
  /// does something may run right now (the phone is unlocked).
  final bool Function()? still;
  final Future<bool> Function()? mayAct;
  final String? fromNode;
  final bool step, headless;
  final Completer<GraphRun?> done = Completer<GraphRun?>();
}

final class StudioSession extends ChangeNotifier implements StudioRuntime {
  StudioSession({StudioServices? services, Future<SharedPreferences> Function()? prefs, Future<Directory?> Function()? historyDir})
      : _services = services, // ignore: prefer_initializing_formals
        _prefs = prefs ?? SharedPreferences.getInstance,
        _historyDir = historyDir ?? _defaultHistoryDir;

  static Future<Directory?> _defaultHistoryDir() async {
    try {
      return Directory('${(await getApplicationSupportDirectory()).path}/studio_history');
    } catch (_) {
      return null;
    }
  }

  static final StudioSession instance = StudioSession();

  static const _graphsKey = 'haley.studio.graphs.v1';
  static const _settingsKey = 'haley.studio.settings.v1';
  static const _historyKey = 'haley.studio.history.v1';
  static const maxNodes = 60, maxSaved = 60, maxHistory = 30, maxQueue = 20;

  StudioServices? _services;
  final Future<SharedPreferences> Function() _prefs;
  final Future<Directory?> Function() _historyDir;

  // Built on first use, so custom nodes registered at startup are included.
  late final NodeDefinitionRegistry registry = buildStudioRegistry(() => this);
  late final NodeGraphCodec codec = NodeGraphCodec(definitions: registry);
  late final NodeEditorController controller = NodeEditorController(definitions: registry, codec: codec)
    ..runner.onEvent = _onEvent
    ..addListener(notifyListeners);

  /// Runs queued snapshots out of sight, so the owner keeps editing the live canvas meanwhile.
  late final NodeEditorController _shadow = NodeEditorController(definitions: registry, codec: codec)..runner.onEvent = _onEvent;
  NodeEditorController? _active;
  NodeGraph get _runGraph => (_active ?? controller).graph;
  int _runNumber(String id) => _runGraph.contentNodes.toList().indexWhere((n) => n.id == id) + 1;
  String _runLabel(String id) {
    final n = _runGraph.nodes[id];
    return n == null ? 'Result' : labelOf(n);
  }

  @override
  StudioServices get services => _services ??= HaleyStudioServices();

  String name = 'New workflow';
  Map<String, String> _saved = {};
  bool _loaded = false;
  Future<void>? _pendingLoad;
  StudioSettings settings = const StudioSettings();

  /// The Studio screen sets this while it is visible.
  bool screenOpen = false;
  final _canvasVisibility = <Object, bool Function()>{};
  bool get hasVisibleCanvas => _canvasVisibility.values.any((visible) => visible());

  void attachCanvas(Object view, bool Function() visible) {
    _canvasVisibility[view] = visible;
    screenOpen = true;
  }

  void detachCanvas(Object view) {
    _canvasVisibility.remove(view);
    screenOpen = _canvasVisibility.isNotEmpty;
  }

  /// The canvas size on screen, for camera moves.
  Size viewSize = const Size(400, 600);
  void fit() => controller.camera.fitToContent(viewSize);
  void focus(String id) => controller.camera.centerOnNode(id, viewSize);

  // ------------------------------------------------------------------ run
  int _resultRevision = 0;
  final List<StudioResult> results = [];
  final List<String> log = [];
  String status = 'Ready.';
  String? pausedAt;
  bool _stepping = false;
  Completer<void>? _gate;
  String _runInput = '';
  bool _headless = false;
  Future<bool> Function()? _mayAct;
  bool Function()? _stillCurrent;

  bool get running => _active != null || controller.runner.isRunning;
  bool get stepping => _stepping;
  List<String> get savedNames => _saved.keys.toList()..sort((a, b) => a.toLowerCase().compareTo(b.toLowerCase()));

  @override
  String get runInput => _runInput;
  @override
  bool get headless => _headless;

  /// Nodes in the order the owner (or Haley) added them: what "step 3" means.
  List<GraphNode> get ordered => controller.graph.contentNodes.toList();

  int numberOf(String nodeId) => ordered.indexWhere((n) => n.id == nodeId) + 1;

  String labelOf(GraphNode n) => studioSpecs[n.type]?.label ?? n.type;

  /// Redraws the Studio after outside changes (templates, voice).
  void refresh() => notifyListeners();

  // ---------------------------------------------------------- persistence

  Future<void> load() {
    if (_loaded) return Future.value();
    return _pendingLoad ??= _loadSaved().then((_) {
      _loaded = true;
    }).whenComplete(() => _pendingLoad = null);
  }

  // Each Flutter engine caches preferences independently. Refresh the saved
  // shelf without replacing the current editor graph or unsaved changes.
  String? _seenGraphs;
  Future<void> refreshShelf() async {
    await load();
    final prefs = await _prefs();
    await prefs.reload();
    final raw = await HaleySealedPrefs.read(prefs, _graphsKey);
    if (raw == _seenGraphs) return;
    _saved = {...await savedWires()};
    _seenGraphs = raw;
    _phrases = null;
  }

  Future<void> _loadSaved() async {
    final p = await _prefs();
    await p.reload();
    final raw = _seenGraphs = await HaleySealedPrefs.read(p, _graphsKey);
    if (raw != null) {
      try {
        final m = jsonDecode(raw);
        if (m is Map) _saved = {for (final e in m.entries) if (e.key is String && e.value is String) e.key as String: e.value as String};
      } on FormatException {
        _saved = {};
      }
    }
    final s = p.getString(_settingsKey);
    if (s != null) {
      try {
        final m = jsonDecode(s) as Map;
        settings = StudioSettings(
          lightCanvas: m['light'] == true,
          maxSteps: (m['steps'] as num?)?.toInt().clamp(16, 4096) ?? 256,
          maxHeavy: (m['heavy'] as num?)?.toInt().clamp(1, 50) ?? 12,
          minimap: m['minimap'] != false,
          reuse: m['reuse'] != false,
          scripts: m['scripts'] == true,
        );
      } catch (_) {}
    }
    final h = await HaleySealedPrefs.read(p, _historyKey);
    if (h != null) {
      try {
        history
          ..clear()
          ..addAll((jsonDecode(h) as List).map(StudioHistoryEntry.fromJson).whereType<StudioHistoryEntry>());
      } catch (_) {}
    }
    // Saved Studio TextGraph workflows from the old text-only screen come across once.
    if (p.getBool('haley.studio.legacyImported') != true) {
      final imported = await importLegacyWorkflows(this);
      if (imported > 0) await _persist();
      await p.setBool('haley.studio.legacyImported', true);
    }
    if (controller.graph.isEmpty) newWorkflow(starter: true);
    notifyListeners();
  }

  Future<void> saveSettings(StudioSettings next) async {
    settings = next;
    notifyListeners();
    await (await _prefs()).setString(_settingsKey,
        jsonEncode({'light': next.lightCanvas, 'steps': next.maxSteps, 'heavy': next.maxHeavy, 'minimap': next.minimap, 'reuse': next.reuse, 'scripts': next.scripts}));
    if (!next.reuse) _cache.clear();
  }

  String encode() => jsonEncode(codec.encode(GraphDocument(graph: controller.graph, meta: {'name': name})));

  void decodeInto(String wire, String asName) {
    final doc = codec.decode((jsonDecode(wire) as Map).cast<String, Object?>());
    controller.replaceGraph(doc.graph, recordHistory: false);
    name = asName;
    _resultRevision++;
    results.clear();
    nodeErrors.clear();
    status = 'Opened $asName.';
    notifyListeners();
  }

  /// Raw saved wire, for tests and the legacy import.
  void putSaved(String n, String wire) => _saved[n] = wire;
  bool hasSaved(String n) => _saved.containsKey(n);

  /// Read shelf titles without loading the editor or importing old workflows.
  static Future<List<String>?> savedNamesForInventory(SharedPreferences prefs) async {
    if (!prefs.containsKey(_graphsKey)) return const [];
    final raw = await HaleySealedPrefs.open(_graphsKey, prefs.getString(_graphsKey));
    if (raw == null) return null;
    final decoded = jsonDecode(raw);
    if (decoded is! Map || decoded.entries.any((e) => e.key is! String || e.value is! String)) return null;
    return decoded.keys.cast<String>().toList();
  }

  /// The saved workflows as files (name -> contents), read fresh: the other engine may have saved one.
  Future<Map<String, String>> savedWires() async {
    final raw = await HaleySealedPrefs.read((await _prefs()), _graphsKey);
    final m = raw == null ? null : jsonDecode(raw);
    return m is Map ? {for (final e in m.entries) if (e.key is String && e.value is String) e.key as String: e.value as String} : const {};
  }

  /// Save an explicitly approved trigger and fixed device action together.
  /// Only an unchanged legacy Wi-Fi draft can be replaced by this approval.
  Future<bool> saveTriggeredRequest(
    String name, StudioTriggerKind kind, Map<String, Object?> fields,
    StudioDeviceSetting setting, {required bool Function() active}
  ) async {
    await refreshShelf();
    final prefs = await _prefs();
    if (!active()) return false;
    String? encodeTrigger(String actionType, Map<String, Object?> actionData) {
      final edit = NodeEditorController(definitions: registry, codec: codec);
      try {
        final trigger = edit.nextId('n');
        edit.addNode(registry.instantiate(kind.nodeType,
            id: trigger, position: Offset.zero, data: fields));
        final action = edit.nextId('n');
        edit.addNode(registry.instantiate(actionType,
            id: action, position: const Offset(0, 220), data: actionData));
        if (edit.connect(PortRef(trigger, 'out'), PortRef(action, 'after')) == null) return null;
        return jsonEncode(codec.encode(GraphDocument(graph: edit.graph, meta: {'name': name})));
      } finally {
        edit.dispose();
      }
    }
    final existing = findSaved(name);
    if (existing == null) {
      if (_saved.length >= maxSaved) return false;
    } else {
      if (existing != name || kind != StudioTriggerKind.place || setting.route != 'wifi') return false;
      final old = encodeTrigger('tool.jarvis', {'command': 'turn ${setting.value ? 'on' : 'off'} Wi-Fi'});
      if (old == null || savedWire(name) != old) return false;
    }
    final wire = encodeTrigger(setting.nodeType, const {});
    if (wire == null || !active()) return false;
    final next = {..._saved, name: wire};
    if (!await StudioDeviceSettings.record(prefs, name, wire)) return false;
    if (!active() || !await HaleySealedPrefs.write(prefs, _graphsKey, jsonEncode(next))) {
      await StudioDeviceSettings.revoke(prefs, name);
      return false;
    }
    _seenGraphs = jsonEncode(next);
    _saved = next;
    _phrases = null;
    notifyListeners();
    return true;
  }

  Future<String> save([String? asName]) async {
    final n = (asName ?? name).trim();
    if (n.isEmpty || n.length > 60) return 'Give the workflow a name of up to 60 letters.';
    // From what is stored now: one saved from the wake card meanwhile is kept (review Dec 30, #1).
    await refreshShelf();
    if (!_saved.containsKey(n) && _saved.length >= maxSaved) return 'You already have $maxSaved saved workflows.';
    name = n;
    _saved[n] = encode();
    await _persist();
    status = 'Saved $n.';
    notifyListeners();
    return 'Saved the workflow as $n.';
  }

  Future<String> deleteSaved(String n) async {
    await refreshShelf();
    final key = findSaved(n);
    if (key == null) return 'I have no workflow called $n.';
    await StudioDeviceSettings.revoke(await _prefs(), key);
    _saved.remove(key);
    await _persist();
    notifyListeners();
    return 'Deleted the workflow $key.';
  }

  Future<String> renameSaved(String from, String to) async {
    final key = findSaved(from);
    final n = to.trim();
    if (key == null) return 'I have no workflow called $from.';
    if (n.isEmpty || n.length > 60) return 'Give the workflow a name of up to 60 letters.';
    if (_saved.containsKey(n) && n != key) return 'There is already a workflow called $n.';
    _saved[n] = _saved.remove(key)!;
    if (name == key) name = n;
    await _persist();
    notifyListeners();
    return 'Renamed $key to $n.';
  }

  /// Saves a copy of the open workflow under a free name and opens the copy.
  Future<String> duplicate() async {
    var n = '$name copy';
    for (var i = 2; _saved.containsKey(n); i++) {
      n = '$name copy $i';
    }
    return save(n.length > 60 ? n.substring(0, 60) : n);
  }

  /// The open workflow as a JSON file (shareable; it holds no pictures or personal data beyond node settings).
  String exportJson() => const JsonEncoder.withIndent(' ').convert({
        'haleyStudio': 1,
        'name': name,
        'graph': codec.encode(GraphDocument(graph: controller.graph, meta: {'name': name})),
      });

  /// Loads a workflow from JSON: a Studio export, a raw graph, or an old Studio TextGraph v2.
  String importJson(String text) {
    final t = text.trim();
    if (t.isEmpty || t.length > 2000000) return 'There is no workflow in that text.';
    Object? m;
    try {
      m = jsonDecode(t);
    } on FormatException {
      return 'That text is not a workflow.';
    }
    // Everything is checked before the open workflow is touched; a failed
    // import leaves it exactly as it was.
    ({NodeGraph graph, String name})? next;
    try {
      if (m is Map && m['graph'] is Map) {
        next = (graph: codec.decode((m['graph'] as Map).cast<String, Object?>()).graph, name: '${m['name'] ?? 'Imported workflow'}');
      } else if (m is Map && m['nodes'] is List && (m['nodes'] as List).every((n) => n is Map && n['operation'] != null)) {
        next = null; // an old Studio TextGraph v2, below
      } else if (m is Map && m['nodes'] != null) {
        final doc = codec.decode(m.cast<String, Object?>());
        next = (graph: doc.graph, name: '${doc.meta['name'] ?? 'Imported workflow'}');
      } else {
        return 'That text is not a workflow.';
      }
    } catch (_) {
      return 'That workflow could not be read.';
    }
    if (next != null) {
      if (next.graph.contentNodes.length > maxNodes) return 'That workflow has more than $maxNodes steps.';
      _replace(next.graph, next.name);
    } else {
      final backup = encode(), backupName = name;
      var ok = false;
      try {
        ok = loadLegacyGraph(this, t);
      } catch (_) {}
      if (!ok) {
        decodeInto(backup, backupName);
        return 'That workflow uses steps the Studio does not have.';
      }
    }
    fit();
    status = 'Imported $name. Save it to keep it.';
    notifyListeners();
    return 'Imported $name with ${ordered.length} steps.';
  }

  /// Restores the workflow kept inside a PNG the Studio saved.
  String importPicture(Uint8List bytes) {
    final json = readWorkflow(bytes);
    if (json == null) return 'That picture has no workflow inside it.';
    return importJson(json);
  }

  void _replace(NodeGraph g, String asName) {
    controller.replaceGraph(g, recordHistory: true);
    name = asName;
    _resultRevision++;
    results.clear();
    nodeErrors.clear();
  }

  Future<void> _persist() async {
    _phrases = null;
    final raw = jsonEncode(_saved);
    if (await HaleySealedPrefs.write((await _prefs()), _graphsKey, raw)) _seenGraphs = raw;
    HaleyFiling.made();
  }

  String? findSaved(String spoken) {
    final want = spoken.trim().toLowerCase();
    if (want.isEmpty) return null;
    final exact = _saved.keys.where((k) => k.toLowerCase() == want).toList();
    if (exact.isNotEmpty) return exact.singleOrNull;
    final close = _saved.keys.where((k) => k.toLowerCase().contains(want) || want.contains(k.toLowerCase())).toList();
    return close.length == 1 ? close.single : null;
  }

  String open(String spoken) {
    final key = findSaved(spoken);
    if (key == null) return 'I have no workflow called $spoken.';
    try {
      decodeInto(_saved[key]!, key);
    } catch (_) {
      return 'The workflow $key could not be read.';
    }
    fit();
    return 'Opened $key. It has ${ordered.length} steps.';
  }

  void newWorkflow({bool starter = false}) {
    controller.replaceGraph(NodeGraph.empty, recordHistory: false);
    name = 'New workflow';
    _resultRevision++;
    results.clear();
    if (starter) {
      final a = addNode('trigger.manual', at: const Offset(0, 0));
      final b = addNode('out.show', at: const Offset(300, 0));
      if (a != null && b != null) connect(a, b);
    }
    controller.history.clear();
    status = 'Ready.';
    notifyListeners();
  }

  // -------------------------------------------------------------- editing

  /// Adds a node. Returns its id, or null when the type or limit refuses.
  String? addNode(String type, {Offset? at, Map<String, Object?> data = const {}}) {
    if (!studioSpecs.containsKey(type) || ordered.length >= maxNodes) return null;
    final id = controller.nextId('n');
    final pos = at ?? _nextSpot();
    controller.addNode(registry.instantiate(type, id: id, position: pos, data: data));
    return id;
  }

  Offset _nextSpot() {
    final nodes = ordered;
    if (nodes.isEmpty) return Offset.zero;
    final last = nodes.last.position;
    return last.dx > 900 ? Offset(0, last.dy + 240) : Offset(last.dx + 240, last.dy);
  }

  /// Wires [from]'s output to [to]'s input. Ports are picked by name when given,
  /// otherwise the first compatible free pair. Returns null on success, or why not.
  String? connect(String from, String to, {String? outPort, String? inPort}) {
    final a = controller.graph.nodes[from], b = controller.graph.nodes[to];
    if (a == null || b == null) return 'I could not find those steps.';
    bool named(NodePort p, String? want) =>
        want == null || p.id == want || (p.label ?? '').toLowerCase() == want.toLowerCase();
    final outs = a.outputs.where((p) => named(p, outPort)).toList();
    final ins = b.inputs.where((p) => named(p, inPort)).toList();
    final wired = controller.graph.connections.values.map((c) => c.to).toSet();
    for (final free in [true, false]) {
      for (final i in ins) {
        final ref = PortRef(to, i.id);
        if (free && wired.contains(ref)) continue;
        for (final o in outs) {
          if (o.dataType != null && i.dataType != null && o.dataType != i.dataType) continue;
          if (!free) {
            controller.removeConnections(controller.graph.connections.values.where((c) => c.to == ref).map((c) => c.id).toList());
          }
          if (controller.connect(PortRef(from, o.id), ref) != null) return null;
        }
      }
    }
    return '${labelOf(a)} can not feed ${labelOf(b)} there.';
  }

  void removeNode(String id) => controller.removeNodes([id]);

  /// Removes the wire into [to]'s input (or every wire into [to] when no port is named).
  bool disconnectInto(String to, {String? inPort}) {
    final ids = controller.graph.connections.values
        .where((c) => c.to.nodeId == to && (inPort == null || c.to.portId == inPort))
        .map((c) => c.id)
        .toList();
    if (ids.isEmpty) return false;
    controller.removeConnections(ids);
    return true;
  }

  /// Copies a node with its settings, a little below the original.
  String? duplicateNode(String id) {
    final n = controller.graph.nodes[id];
    if (n == null) return null;
    return addNode(n.type, at: n.position + const Offset(30, 60), data: {...n.data});
  }

  bool isBypassed(GraphNode n) => n.fieldOr<bool>('_bypass', false);
  bool isCollapsed(GraphNode n) => n.fieldOr<bool>('_collapsed', false);

  /// Bypass (ComfyUI's Ctrl+B): the node passes its first input straight through.
  void toggleBypass(String id) {
    final n = controller.graph.nodes[id];
    if (n != null) controller.updateNode(id, (node) => node.withData({'_bypass': !isBypassed(n)}));
  }

  void toggleCollapse(String id) {
    final n = controller.graph.nodes[id];
    if (n != null) controller.updateNode(id, (node) => node.withData({'_collapsed': !isCollapsed(n)}));
  }

  /// Sets a widget value directly from the card (already the right type).
  void setValue(String nodeId, String key, Object value) => controller.updateNode(nodeId, (node) => node.withData({key: value}));

  /// Sets a field by key or label. Returns null on success, or why not.
  String? setField(String nodeId, String keyOrLabel, String value) {
    final n = controller.graph.nodes[nodeId];
    final spec = n == null ? null : studioSpecs[n.type];
    if (n == null || spec == null) return 'I could not find that step.';
    final want = keyOrLabel.trim().toLowerCase();
    final f = spec.fields.where((f) => f.key == want || f.label.toLowerCase() == want).firstOrNull ??
        (spec.fields.length == 1 && want.isEmpty ? spec.fields.single : null);
    if (f == null) {
      return spec.fields.isEmpty
          ? '${spec.label} has no settings.'
          : '${spec.label} has: ${spec.fields.map((f) => f.label).join(', ')}.';
    }
    Object v = value;
    if (f.kind == StudioFieldKind.toggle) {
      final w = value.trim().toLowerCase();
      if (const {'on', 'yes', 'true'}.contains(w)) {
        v = true;
      } else if (const {'off', 'no', 'false'}.contains(w)) {
        v = false;
      } else {
        return '${f.label} can be on or off.';
      }
    } else if (f.kind == StudioFieldKind.number || f.kind == StudioFieldKind.slider || f.kind == StudioFieldKind.seed) {
      final parsed = int.tryParse(value.trim()) ?? _wordNumber(value.trim());
      if (parsed == null) return '${f.label} needs a number.';
      v = parsed.clamp(f.min, f.max);
    } else if (f.kind == StudioFieldKind.choice) {
      final opt = f.options.where((o) => o.toLowerCase() == value.trim().toLowerCase()).firstOrNull;
      if (opt == null) return '${f.label} can be ${f.options.join(', ')}.';
      v = opt;
    }
    controller.updateNode(nodeId, (node) => node.withData({f.key: v}));
    return null;
  }

  static int? _wordNumber(String w) =>
      const {'one': 1, 'two': 2, 'three': 3, 'four': 4, 'five': 5, 'six': 6, 'seven': 7, 'eight': 8, 'nine': 9, 'ten': 10}[w.toLowerCase()];

  String describe() {
    final nodes = ordered;
    if (nodes.isEmpty) return '$name is empty.';
    final parts = [for (var i = 0; i < nodes.length; i++) '${i + 1} ${labelOf(nodes[i])}'];
    return '$name has ${nodes.length} steps: ${parts.join(', ')}. ${controller.graph.connections.length} wires.';
  }

  // ------------------------------------------------------------------ run

  // ---------------------------------------------------------------- queue

  /// Runs waiting their turn (ComfyUI's queue). Each is a snapshot of the graph when queued.
  final List<StudioJob> queue = [];
  final List<StudioHistoryEntry> history = [];

  /// Queues a run of the open workflow as it is now (from [fromNode] onward,
  /// when given). Starts at once when idle.
  Future<GraphRun?> enqueue({String input = '', bool step = false, bool headless = false, String? fromNode}) {
    if (!running && queue.isEmpty) return run(input: input, step: step, headless: headless, fromNode: fromNode);
    if (queue.length >= maxQueue) {
      status = 'The queue is full ($maxQueue runs).';
      notifyListeners();
      return Future.value(null);
    }
    final job = StudioJob(name, encode(), input, step: step, headless: headless, fromNode: fromNode);
    queue.add(job);
    status = 'Queued $name (${queue.length} waiting).';
    notifyListeners();
    return job.done.future;
  }

  void removeQueued(int index) {
    if (index < 0 || index >= queue.length) return;
    queue.removeAt(index).done.complete(null);
    notifyListeners();
  }

  /// Clears waiting runs; [andCurrent] also stops the one running.
  void clearQueue({bool andCurrent = false}) {
    for (final j in queue) {
      j.done.complete(null);
    }
    queue.clear();
    if (andCurrent && running) {
      cancel();
    } else {
      notifyListeners();
    }
  }

  /// Runs waiting jobs one by one. A job whose snapshot differs from the live
  /// canvas runs on a hidden copy, so the owner's edits are never replaced.
  Future<void> _drain() async {
    while (queue.isNotEmpty && !running) {
      final job = queue.removeAt(0);
      if (job.still?.call() == false) {
        job.done.complete(null);
        continue;
      }
      GraphRun? r;
      try {
        r = await run(input: job.input, step: job.step, headless: job.headless, fromNode: job.fromNode, snapshot: job, fromQueue: true);
      } catch (_) {}
      job.done.complete(r);
    }
  }

  /// Loads the graph a past run used, with its pictures, sounds and text on the run panel.
  Future<String> openHistory(int index) async {
    if (index < 0 || index >= history.length) return 'There is no such run.';
    final h = history[index];
    try {
      decodeInto(h.wire, h.name);
    } catch (_) {
      return 'That run could not be loaded.';
    }
    final revision = _resultRevision;
    final pics = await historyPictures(index);
    if (revision != _resultRevision || !history.contains(h)) {
      return 'That run is no longer open.';
    }
    results
      ..clear()
      ..addAll(h.results.where((r) => r.value is String && (r.value as String).isNotEmpty && !_isMediaText(r.value as String)))
      ..addAll([if (pics.isNotEmpty) StudioResult('', 'Pictures', [for (final b in pics) StudioImage(b, h.name)])])
      ..addAll([for (final a in h.sounds) StudioResult('', 'Sound', a)]);
    status = 'Loaded the run of ${h.name} from ${h.when.hour.toString().padLeft(2, '0')}:${h.when.minute.toString().padLeft(2, '0')}.';
    notifyListeners();
    fit();
    return 'Loaded the run of ${h.name}.';
  }

  static bool _isMediaText(String s) => RegExp(r'^(a picture of |a sound: |\d+ pictures$)').hasMatch(s);

  /// The pictures a past run showed, read back from Haley's private storage.
  Future<List<Uint8List>> historyPictures(int index) async {
    if (index < 0 || index >= history.length) return const [];
    final h = history[index];
    if (h.loaded != null) return h.loaded!;
    final out = <Uint8List>[];
    for (final p in h.pictures) {
      try {
        out.add(await File(p).readAsBytes());
      } catch (_) {}
    }
    h.loaded = out;
    return out;
  }

  /// Removes only the entries the owner reviewed, not runs added later.
  Future<void> clearHistory(Iterable<StudioHistoryEntry> reviewed) async {
    final approved = Set<StudioHistoryEntry>.identity()..addAll(reviewed);
    final prefs = await _prefs();
    final gone = history.where(approved.contains).toList();
    if (gone.isEmpty) return;
    history.removeWhere(approved.contains);
    notifyListeners();
    if (history.isEmpty) {
      await prefs.remove(_historyKey);
    } else {
      await HaleySealedPrefs.write(
        prefs,
        _historyKey,
        jsonEncode([for (final entry in history) entry.toJson()]),
      );
    }
    await _deleteFiles(gone);
  }

  Future<void> _deleteFiles(List<StudioHistoryEntry> entries) async {
    for (final e in entries) {
      for (final p in e.pictures) {
        try {
          await File(p).delete();
        } catch (_) {}
      }
    }
  }

  static const maxHistoryPictures = 8;

  Future<void> _remember(String wire, String runName) async {
    final pics = <StudioImage>[];
    final sounds = <StudioAudio>[];
    // The owner may open another workflow while the picture files are written.
    final snapshot = List<StudioResult>.of(results);
    final runStatus = status;
    for (final r in snapshot) {
      for (final v in r.value is List ? r.value as List : [r.value]) {
        if (v is StudioImage && pics.length < maxHistoryPictures) pics.add(v);
        if (v is StudioAudio) sounds.add(v);
      }
    }
    final paths = <String>[];
    if (pics.isNotEmpty) {
      try {
        final dir = await _historyDir();
        if (dir != null) {
          await dir.create(recursive: true);
          final stamp = DateTime.now().microsecondsSinceEpoch;
          for (var i = 0; i < pics.length; i++) {
            final f = File('${dir.path}/${stamp}_$i.png');
            await f.writeAsBytes(pics[i].bytes, flush: true);
            paths.add(f.path);
            HaleyFiling.made(kind: LibraryKind.pictures, bytes: pics[i].bytes, ext: 'png', title: runName, source: 'Pipeline Studio', same: true);
          }
        }
      } catch (_) {}
    }
    // A second copy of the result references used to keep pictures alive
    // even after the five-run preview cache evicted them. Keep the same text
    // as a reloaded entry, but retain anything that could not be saved.
    final saved = pics.take(paths.length).toSet();
    final summary = [
      for (final r in snapshot)
        if (saved.contains(r.value) ||
            (r.value is List && (r.value as List).isNotEmpty && (r.value as List).every(saved.contains)))
          StudioResult(r.nodeId, r.label, r.spoken)
        else
          r,
    ];
    final entry = StudioHistoryEntry(runName, DateTime.now(), runStatus, summary, wire, pictures: paths, sounds: sounds)
      ..loaded = paths.isEmpty ? null : [for (final p in pics.take(paths.length)) p.bytes];
    history.insert(0, entry);
    if (history.length > maxHistory) {
      final dropped = history.sublist(maxHistory);
      history.removeRange(maxHistory, history.length);
      await _deleteFiles(dropped);
    }
    // Only the newest few runs keep their pictures in memory.
    for (var i = 5; i < history.length; i++) {
      history[i].loaded = null;
    }
    try {
      await HaleySealedPrefs.write(await _prefs(), _historyKey, jsonEncode([for (final h in history) h.toJson()]));
    } catch (_) {}
  }

  /// Plays a sound from the run panel, a card or History.
  Future<void> play(StudioAudio a) async {
    try {
      await services.playAudio(a);
    } on StudioNodeError catch (e) {
      status = e.message;
      notifyListeners();
    }
  }

  // ------------------------------------------------------- cache and seeds

  /// Last error message of each node in the latest run, drawn on its card.
  final Map<String, String> nodeErrors = {};
  final Map<String, (String, Map<String, Object?>)> _cache = {};
  final Map<String, int> _seeds = {};

  @override
  Map<String, Object?>? cached(String nodeId, String key) {
    if (!settings.reuse) return null;
    final c = _cache[nodeId];
    return c != null && c.$1 == key ? c.$2 : null;
  }

  @override
  void store(String nodeId, String key, Map<String, Object?> outputs) {
    if (settings.reuse) _cache[nodeId] = (key, Map.of(outputs));
  }

  @override
  void noteSeed(String nodeId, int seed) => _seeds[nodeId] = seed;

  @override
  bool get scriptsAllowed => settings.scripts;

  @override
  String get workflowJson => _runWire ?? exportJson();
  String? _runWire;

  /// Each node's outputs in the current run, for deciding branches early.
  final Map<String, Map<String, Object?>> _given = {};

  @override
  void record(String nodeId, Map<String, Object?> outputs) => _given[nodeId] = Map.of(outputs);

  /// The branch an If/Switch node will take, once its condition has been given; else null.
  String? _branchOf(GraphNode n) {
    final port = studioBranchCondition[n.type];
    if (port == null) return null;
    final wire = _runGraph.connections.values.where((c) => c.to.nodeId == n.id && c.to.portId == port).firstOrNull;
    Object? value;
    if (wire != null) {
      final given = _given[wire.from.nodeId];
      if (given == null || !given.containsKey(wire.from.portId)) return null;
      value = given[wire.from.portId];
    }
    return studioBranch(n.type, n.data, value);
  }

  @override
  bool skips(String nodeId) => _dead(nodeId, <String>{});

  bool _dead(String id, Set<String> seen) {
    if (!seen.add(id)) return true;
    final outs = _runGraph.connections.values.where((c) => c.from.nodeId == id).toList();
    if (outs.isEmpty) return false;
    for (final c in outs) {
      final to = _runGraph.nodes[c.to.nodeId];
      if (to == null) continue;
      if (studioBranchCondition.containsKey(to.type) && (c.to.portId == 'then' || c.to.portId == 'else')) {
        final taken = _branchOf(to);
        if (taken == null || taken == c.to.portId) return false;
        continue;
      }
      if (!_dead(to.id, seen)) return false;
    }
    return true;
  }

  /// ComfyUI's "control after generate": randomize shows the seed just used
  /// (switch to fixed to repeat it), increment moves on by one, fixed stays.
  void _applySeeds() {
    for (final e in _seeds.entries) {
      final n = controller.graph.nodes[e.key];
      if (n == null) continue;
      final mode = n.fieldOr<String>('seedMode', 'randomize');
      if (mode == 'fixed') continue;
      controller.updateNode(e.key, (node) => node.withData({'seed': mode == 'increment' ? e.value + 1 : e.value}));
    }
    _seeds.clear();
  }

  /// Forgets reused results, so the next run does everything again.
  void clearCache() {
    _cache.clear();
    status = 'The next run will redo every step.';
    notifyListeners();
  }

  // ------------------------------------------------------------------ run

  /// Runs the open workflow. [step] pauses before each node until [stepNext].
  /// [snapshot] runs a queued copy; when it differs from the live canvas it
  /// runs on a hidden controller and the canvas is left alone.
  Future<GraphRun?> run({String input = '', bool step = false, bool headless = false, String? fromNode, bool fromQueue = false, StudioJob? snapshot}) async {
    if (running) return null;
    var ctl = controller;
    var wire = snapshot?.wire ?? encode();
    final runName = snapshot?.name ?? name;
    if (snapshot != null && snapshot.wire != encode()) {
      try {
        _shadow.replaceGraph(codec.decode((jsonDecode(snapshot.wire) as Map).cast<String, Object?>()).graph, recordHistory: false);
      } catch (_) {
        return null;
      }
      ctl = _shadow;
    } else {
      wire = encode();
    }
    final heavy = ctl.graph.contentNodes.where((n) => studioSpecs[n.type]?.heavy ?? false).length;
    if (heavy > settings.maxHeavy) {
      status = 'This workflow has $heavy model steps; your limit is ${settings.maxHeavy} (Studio settings).';
      notifyListeners();
      return null;
    }
    _resultRevision++;
    results.clear();
    log.clear();
    nodeErrors.clear();
    nodeProgress.value = const {};
    _seeds.clear();
    _given.clear();
    _active = ctl;
    _runWire = const JsonEncoder.withIndent(' ').convert({'haleyStudio': 1, 'name': runName, 'graph': jsonDecode(wire)});
    _runInput = input;
    _headless = headless;
    _mayAct = snapshot?.mayAct;
    _stillCurrent = snapshot?.still;
    _stepping = step;
    status = step ? 'Stepping. Press Step to run each node.' : 'Running $runName…';
    notifyListeners();
    final GraphRun r;
    try {
      final approvedDeviceGraph = snapshot?.still != null && snapshot?.mayAct != null &&
          ctl.graph.contentNodes.any((n) => StudioDeviceSetting.values.any((s) => s.nodeType == n.type));
      r = await StudioDeviceSettings.withWorkflow(
        () => HaleyWork.show('Running $runName', () => ctl.runner.run(
          maxSteps: settings.maxSteps,
          from: fromNode == null || ctl.graph.nodes[fromNode] == null ? null : [fromNode],
        )),
        still: !approvedDeviceGraph ? null : () async {
          if (snapshot!.still!() == false || !await snapshot.mayAct!()) return false;
          final prefs = await _prefs();
          await prefs.reload();
          return snapshot.still!() && await StudioDeviceSettings.matches(prefs, runName, wire);
        },
      );
    } finally {
      _active = null;
    }
    _active = ctl;
    _stepping = false;
    pausedAt = null;
    _gate = null;
    if (r.cancelled) {
      status = 'Stopped.';
    } else if (r.error != null) {
      final who = r.failedNodeId == null ? '' : ' at step ${_runNumber(r.failedNodeId!)} ${_runLabel(r.failedNodeId!)}';
      final e = r.error;
      final why = e is StudioNodeError ? e.message : e is GraphRunException ? e.message : 'it failed.';
      if (r.failedNodeId != null && ctl == controller) nodeErrors[r.failedNodeId!] = why;
      status = 'Stopped$who: $why';
    } else {
      status = 'Finished in ${(r.elapsed.inMilliseconds / 1000).toStringAsFixed(1)} s.';
    }
    _active = null;
    _runWire = null;
    if (ctl == controller) {
      _applySeeds();
    } else {
      _seeds.clear();
      if (snapshot != null) status = '${snapshot.name}: $status';
    }
    notifyListeners();
    await _remember(wire, runName);
    if (!fromQueue && queue.isNotEmpty) unawaited(_drain());
    return r;
  }

  /// Runs the next node while stepping.
  void stepNext() {
    _gate?.complete();
    _gate = null;
  }

  /// Leaves step mode and runs the rest straight through.
  void resume() {
    _stepping = false;
    stepNext();
    status = 'Running $name…';
    notifyListeners();
  }

  void cancel() {
    (_active ?? controller).runner.cancel();
    _stepping = false;
    stepNext();
    status = 'Stopping…';
    notifyListeners();
  }

  /// Turns step mode on mid-run (pause) so the owner can take over.
  void pause() {
    if (!running) return;
    _stepping = true;
    status = 'Paused. Press Step or Continue.';
    notifyListeners();
  }

  /// Item progress of steps working through a list: node id -> (done, total).
  final ValueNotifier<Map<String, (int, int)>> nodeProgress = ValueNotifier(const {});

  @override
  void progress(String nodeId, int done, int total) {
    if (total < 2) return; // a single item needs no counter
    nodeProgress.value = {...nodeProgress.value, nodeId: (done, total)};
  }

  @override
  Future<void> gate(String nodeId) async {
    if (_stillCurrent?.call() == false) {
      throw StudioNodeError('the event or saved workflow changed before this step.');
    }
    final may = _mayAct;
    final graph = _active?.graph;
    if (may != null && (graph == null || !harmlessIn(graph, graph.nodes[nodeId]?.type ?? '')) && !await may()) {
      throw StudioNodeError('the phone was locked.');
    }
    if (_stillCurrent?.call() == false) {
      throw StudioNodeError('the event or saved workflow changed before this step.');
    }
    final node = graph?.nodes[nodeId];
    if (may != null && node?.type == 'tool.jarvis' &&
        graph!.contentNodes.any((n) => n.type == 'trigger.place') &&
        RegExp(r'^turn (on|off) wi-?fi[.!?]*$', caseSensitive: false)
            .hasMatch(node!.fieldOr<String>('command', '').trim())) {
      throw StudioNodeError('This older Wi-Fi step cannot verify the change. Ask Haley to save the named-place Wi-Fi workflow again.');
    }
    if (!_stepping) return;
    pausedAt = nodeId;
    status = 'Next: step ${_runNumber(nodeId)} ${_runLabel(nodeId)}. Press Step.';
    notifyListeners();
    final g = _gate = Completer<void>();
    await g.future;
    pausedAt = null;
  }

  @override
  void show(String nodeId, Object? value) {
    results.add(StudioResult(nodeId, _runLabel(nodeId), value));
    notifyListeners();
  }

  @override
  Future<void> openPictures(List<StudioImage> images) async {
    final ctx = PrivateAgentApp.navigatorKey.currentContext;
    if (ctx == null || images.isEmpty) return;
    unawaited(HaleyPictureViewer.open(ctx, [for (final i in images) i.bytes], 0));
  }

  void _onEvent(GraphRunEvent e) {
    switch (e) {
      case NodeStarted(:final nodeId):
        final n = _runGraph.nodes[nodeId];
        if (n != null) log.add('▶ ${_runNumber(nodeId)} ${labelOf(n)}');
      case NodeFinished(:final nodeId, :final elapsed, :final error):
        final n = _runGraph.nodes[nodeId];
        if (n != null) {
          log.add(error == null
              ? '✓ ${_runNumber(nodeId)} ${labelOf(n)} (${elapsed.inMilliseconds} ms)'
              : '✕ ${_runNumber(nodeId)} ${labelOf(n)}: ${error is StudioNodeError ? error.message : 'failed'}');
        }
      case LogEmitted(:final entry):
        log.add('  ${entry.message}');
      default:
        break;
    }
    if (log.length > 200) log.removeRange(0, log.length - 200);
  }

  /// What Haley says after a run: the shown text results, or a summary.
  String spokenOutcome() {
    if (!status.startsWith('Finished')) return status;
    final said = results.map((r) => r.spoken).where((s) => s.trim().isNotEmpty).toList();
    if (said.isEmpty) return '$name finished.';
    final text = said.join('. ');
    return text.length <= 420 ? text : '${text.substring(0, 420)}… The rest is on the Pipeline Studio screen.';
  }

  /// Runs a saved workflow for Haley's voice. The graph loads into the live
  /// session, so an open Studio screen shows it running.
  Future<String> runSaved(String spoken, String input) async {
    await load();
    if (running) return 'A workflow is already running. Say stop the workflow first.';
    final key = findSaved(spoken);
    if (key == null) return 'I have no workflow called $spoken.';
    final opened = open(key);
    if (!opened.startsWith('Opened')) return opened;
    await run(input: input, headless: !screenOpen);
    return spokenOutcome();
  }

  static const _homeTextNodes = {
    'trigger.manual', 'in.text', 'in.number', 'text.upper', 'text.lower',
    'text.number', 'text.count', 'text.join', 'out.show',
  };
  bool _homeTextBusy = false;

  // The same card boundary applies to a draft, a queue entry or a named run.
  String? homeRestriction(String wire, String input) {
    if (input.length > 600) return 'That input is too long for a wake-card workflow.';
    try {
      if (wire.length > 24 * 1024) return 'That workflow needs the Pipeline Studio screen.';
      final graph = codec.decode((jsonDecode(wire) as Map).cast<String, Object?>()).graph;
      final nodes = graph.nodes.values;
      if (nodes.isEmpty || nodes.length > 8 || graph.connections.length > 12 ||
          !nodes.any((node) => node.type == 'out.show') ||
          nodes.any((node) => !_homeTextNodes.contains(node.type) ||
              jsonEncode(node.data).length > 768)) {
        return 'That workflow needs the Pipeline Studio screen. I did not start it.';
      }
      return null;
    } on Object {
      return 'I could not read this workflow.';
    }
  }

  /// Home can run a named, saved, bounded text graph without exposing the Studio
  /// editor, other device permissions, models, or automatic triggers there.
  Future<String> runSavedHomeText(String title, String input) async {
    if (input.length > 600) return 'That input is too long for a wake-card workflow.';
    if (_homeTextBusy || running || queue.isNotEmpty) {
      return 'Pipeline Studio is already working. Try again after it finishes.';
    }
    _homeTextBusy = true;
    try {
      await refreshShelf();
      final matches = _saved.keys.where((name) => name.toLowerCase() == title.trim().toLowerCase()).toList();
      if (matches.length != 1) {
        return matches.isEmpty ? 'No saved workflow has that exact name. Open Pipeline Studio to check.'
            : 'More than one saved workflow has that name. Choose it in Pipeline Studio.';
      }
      final key = matches.single;
      final wire = _saved[key]!;
      final refused = homeRestriction(wire, input);
      if (refused != null) return refused;
      final job = StudioJob(key, wire, input, headless: true);
      final ran = await run(input: input, headless: true, snapshot: job);
      if (ran == null) return 'I could not start that workflow from the wake card.';
      if (ran.cancelled) return 'The workflow stopped.';
      if (ran.error != null) return 'The workflow did not finish. Review it in Pipeline Studio.';
      final text = results.map((result) => result.spoken.trim()).where((text) => text.isNotEmpty).join('. ');
      if (text.isEmpty) return 'The workflow finished without showing a text result.';
      return text.length <= 420 ? text : text.substring(0, 420) + '… Open Pipeline Studio history for the rest.';
    } on Object {
      return 'I could not verify the saved workflow or its result. Open Pipeline Studio to review it.';
    } finally {
      _homeTextBusy = false;
    }
  }

  /// Runs a saved workflow on a copy, leaving the open canvas alone (an automatic start).
  Future<GraphRun?> runSavedQuietly(String key, String input, {bool Function()? still, Future<bool> Function()? mayAct}) async {
    await load();
    final wire = _saved[key];
    if (wire == null) return null;
    if (still?.call() == false) return null;
    final job = StudioJob(key, wire, input, headless: true, still: still, mayAct: mayAct);
    if (!running && queue.isEmpty) return run(input: input, headless: true, snapshot: job);
    if (queue.length >= maxQueue || queue.any((j) => j.name == key)) return null;
    queue.add(job);
    notifyListeners();
    return job.done.future;
  }

  /// Steps that only work on words, pictures and numbers already in the workflow and show or say the
  /// result. Anything else opens, asks, saves, copies, records or runs something.
  static bool harmless(String type) =>
      RegExp(r'^(?:trigger|text|logic|util|pic)\.').hasMatch(type) || const {'in.text', 'in.number', 'in.list', 'out.show', 'out.speak',
        'ai.chat', 'ai.translate', 'ai.describe', 'ai.ocr', 'ai.image', 'ai.audio'}.contains(type);

  /// Showing, saying or giving to a model also waits for the unlock when anything in the workflow can
  /// hold the owner's own things: a notification, a file, the camera, memory, notes, or a step that is
  /// not [harmless] for any other reason. Someone else may be near the locked phone.
  static bool harmlessIn(NodeGraph graph, String type) => harmless(type) &&
      !((type == 'out.speak' || type == 'out.show' || type.startsWith('ai.')) &&
          graph.nodes.values.any((n) => n.type == 'trigger.notification' || !harmless(n.type)));

  /// The saved workflow exactly as it is now, and whether every step in it is [harmless].
  String? savedWire(String key) => _saved[key];
  bool savedHarmless(String key) {
    try {
      final doc = codec.decode((jsonDecode(_saved[key]!) as Map).cast<String, Object?>());
      return doc.graph.contentNodes.every((n) => harmlessIn(doc.graph, n.type));
    } catch (_) {
      return false;
    }
  }

  static const _triggerFields = {
    'trigger.schedule': ['time', 'days'],
    'trigger.unlock': ['cooldown'],
    'trigger.notification': ['app', 'words'],
    'trigger.nfc': ['tag'],
    'trigger.wake': ['phrase'],
    'trigger.charging': ['when', 'cooldown'],
    'trigger.pocket': ['when', 'cooldown'],
    'trigger.dark': ['when', 'cooldown'],
    'trigger.walking': ['when', 'cooldown'],
    'trigger.place': ['when', 'place', 'cooldown'],
    'trigger.bluetooth': ['when', 'device', 'cooldown'],
    'trigger.sensor': ['stream', 'when', 'level', 'hold', 'cooldown'],
  };

  /// Adds one step, unwired, to a saved workflow (and to the canvas when that one is open), without
  /// saving anything else the owner has changed there. False when it is full or unknown.
  Future<bool> addStepToSaved(String key, String type, Map<String, Object?> data) async {
    final wire = _saved[key];
    if (wire == null || !studioSpecs.containsKey(type)) return false;
    final edit = NodeEditorController(definitions: registry, codec: codec);
    try {
      edit.replaceGraph(codec.decode((jsonDecode(wire) as Map).cast<String, Object?>()).graph, recordHistory: false);
      if (edit.graph.contentNodes.length >= maxNodes) return false;
      var low = Offset.zero;
      for (final n in edit.graph.nodes.values) {
        if (n.position.dy >= low.dy) low = Offset(0, n.position.dy + 240);
      }
      edit.addNode(registry.instantiate(type, id: edit.nextId('n'), position: low, data: data));
      _saved[key] = jsonEncode(codec.encode(GraphDocument(graph: edit.graph, meta: {'name': key})));
    } finally {
      edit.dispose();
    }
    if (name == key) addNode(type, data: data);
    await _persist();
    notifyListeners();
    return true;
  }

  /// Takes the automatic-start steps out of a saved workflow; returns how many there were.
  Future<int> removeSavedTriggers(String key) async {
    final wire = _saved[key];
    if (wire == null) return 0;
    final edit = NodeEditorController(definitions: registry, codec: codec);
    var n = 0;
    try {
      edit.replaceGraph(codec.decode((jsonDecode(wire) as Map).cast<String, Object?>()).graph, recordHistory: false);
      final ids = [for (final e in edit.graph.nodes.entries) if (_triggerFields.containsKey(e.value.type)) e.key];
      n = ids.length;
      if (n == 0) return 0;
      edit.removeNodes(ids);
      _saved[key] = jsonEncode(codec.encode(GraphDocument(graph: edit.graph, meta: {'name': key})));
    } finally {
      edit.dispose();
    }
    if (name == key) {
      for (final e in controller.graph.nodes.entries.toList()) {
        if (_triggerFields.containsKey(e.value.type)) removeNode(e.key);
      }
    }
    await _persist();
    notifyListeners();
    return n;
  }

  /// Every automatic-start step in the saved workflows.
  List<StudioTriggerStep> savedTriggers() {
    final out = <StudioTriggerStep>[];
    for (final e in _saved.entries) {
      try {
        final doc = codec.decode((jsonDecode(e.value) as Map).cast<String, Object?>());
        for (final n in doc.graph.nodes.values) {
          final names = _triggerFields[n.type];
          if (names == null) continue;
          final kind = StudioTriggerKind.values.firstWhere((k) => k.nodeType == n.type);
          out.add(StudioTriggerStep(e.key, kind, {for (final f in names) f: n.field<Object>(f)}));
        }
      } catch (_) {}
    }
    return out;
  }

  /// Saved workflows with a Voice phrase trigger: phrase -> workflow name.
  Map<String, String>? _phrases;
  Map<String, String> voicePhrases() => _phrases ??= _scanPhrases();

  Map<String, String> _scanPhrases() {
    final out = <String, String>{};
    for (final e in _saved.entries) {
      try {
        final doc = codec.decode((jsonDecode(e.value) as Map).cast<String, Object?>());
        for (final n in doc.graph.nodes.values) {
          final p = n.type == 'trigger.voice' ? n.field<String>('phrase')?.trim().toLowerCase() : null;
          if (p != null && p.length >= 3) out[p] = e.key;
        }
      } catch (_) {}
    }
    return out;
  }

  /// Images shown in the last run, for the picture viewer.
  List<Uint8List> get resultImages => [
        for (final r in results)
          ...switch (r.value) {
            StudioImage i => [i.bytes],
            List l => l.whereType<StudioImage>().map((i) => i.bytes),
            _ => const <Uint8List>[],
          },
      ];
}
