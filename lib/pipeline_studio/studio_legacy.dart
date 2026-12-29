// Brings the owner's saved Studio TextGraph (version 2) workflows into the node
// Studio once, laid out left to right. "input" becomes a Start node and the
// graph's output feeds a Show result node. The old store is left untouched.
import 'dart:convert';
import 'dart:ui';

import '../services/haley_pipeline.dart';
import '../services/haley_pipeline_store.dart';
import 'studio_nodes.dart';
import 'studio_session.dart';

const legacyTypes = <String, String>{
  'trim': 'text.trim',
  'normalize-line-endings': 'text.lines',
  'uppercase': 'text.upper',
  'lowercase': 'text.lower',
  'number-lines': 'text.number',
  'character-count': 'text.count',
  'concat': 'text.join',
  'if-contains': 'text.if',
  'local-chat': 'ai.chat',
  'translate': 'ai.translate',
  'generate-image': 'ai.image',
  'generate-audio': 'ai.audio',
};

/// The field each old node's "contains" parameter lands in.
const _legacyField = <String, String>{'text.if': 'contains', 'ai.chat': 'instruction', 'ai.translate': 'language'};

/// Converts one v2 wire into the open session. Returns false when the graph
/// uses a step the node Studio does not carry (code, picture reading).
bool loadLegacyGraph(StudioSession s, String wire) {
  final Map j;
  try {
    j = jsonDecode(wire) as Map;
    HaleyPipeline.decode(wire);
  } catch (_) {
    return false;
  }
  final nodes = (j['nodes'] as List).cast<Map>();
  if (nodes.any((n) => !legacyTypes.containsKey(n['operation']))) return false;
  s.newWorkflow();
  final ids = <String, String>{};
  ids['input'] = s.addNode('trigger.manual', at: Offset.zero)!;
  var x = 260.0;
  for (final n in nodes) {
    final type = legacyTypes[n['operation']]!;
    final field = _legacyField[type];
    final id = s.addNode(type, at: Offset(x, (ids.length.isEven ? 0 : 160)), data: {?field: n['contains']});
    if (id == null) return false;
    ids[n['id'] as String] = id;
    x += 240;
  }
  for (final n in nodes) {
    final spec = studioSpecs[legacyTypes[n['operation']]]!;
    final inputs = (n['inputs'] as List).cast<String>();
    for (var k = 0; k < inputs.length && k < spec.inputs.length; k++) {
      s.connect(ids[inputs[k]]!, ids[n['id']]!, inPort: spec.inputs[k].id);
    }
  }
  final show = s.addNode('out.show', at: Offset(x, 0))!;
  s.connect(ids[j['output']]!, show);
  s.name = j['name'] as String;
  return true;
}

Future<int> importLegacyWorkflows(StudioSession s) async {
  try {
    await HaleyPipelineStore.instance.load();
  } catch (_) {
    return 0;
  }
  var count = 0;
  for (final e in HaleyPipelineStore.instance.graphs.entries) {
    if (s.hasSaved(e.key)) continue;
    if (loadLegacyGraph(s, e.value)) {
      s.putSaved(e.key, s.encode());
      count++;
    }
  }
  if (count > 0) s.newWorkflow(starter: true);
  return count;
}

/// The saved Studio workflow [wire] is the untouched import of the old [legacy] one.
bool isLegacyImport(String wire, String legacy) {
  final fresh = StudioSession();
  try {
    return loadLegacyGraph(fresh, legacy) && _plain(fresh.encode()) == _plain(wire);
  } on Object {
    return false;
  } finally {
    fresh.dispose();
  }
}

/// A saved graph with its made-up ids numbered in order, so two of the same shape read the same.
String _plain(String wire) {
  final ids = <String>[];
  void find(Object? at) {
    if (at is Map) {
      if (at['id'] case final String id when !ids.contains(id)) ids.add(id);
      at.values.forEach(find);
    } else if (at is List) {
      at.forEach(find);
    }
  }

  Object? put(Object? at) => switch (at) {
        Map() => {for (final e in at.entries) e.key: put(e.value)},
        List() => [for (final e in at) put(e)],
        String() when ids.contains(at) => '#${ids.indexOf(at)}',
        _ => at,
      };
  final j = jsonDecode(wire);
  find(j);
  return jsonEncode(put(j));
}
