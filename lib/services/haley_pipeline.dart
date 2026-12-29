// Pipeline Studio execution, ported from Studio TextGraph (version 2 JSON):
// a small text DAG (max 12 nodes) from "input" to one output node.
// Pure nodes: trim, normalize-line-endings, uppercase, lowercase, number-lines,
// character-count, concat, if-contains. Model nodes run through the caller's
// own gated services: javascript (isolated QuickJS), local-chat, translate.
// Image and audio nodes need the visible Studio screen and are refused by voice.
// The graph decides only text flow; it can not choose files, permissions or
// device actions.
import 'dart:convert';

typedef NodeAction = Future<String> Function(String op, String text, String parameter);

final class PipelineError implements Exception {
  PipelineError(this.message);
  final String message;
  @override
  String toString() => message;
}

final class PipelineNode {
  PipelineNode(this.id, this.op, this.inputs, this.contains);
  final String id;
  final String op;
  final List<String> inputs;
  final String contains;
}

final class HaleyPipeline {
  HaleyPipeline._(this.name, this.output, this.nodes);
  final String name;
  final String output;
  final Map<String, PipelineNode> nodes;

  static const maxNodes = 12, maxChars = 200000;
  static const pure = {'trim', 'normalize-line-endings', 'uppercase', 'lowercase', 'number-lines', 'character-count', 'concat', 'if-contains'};
  static const voiceModel = {'javascript', 'local-chat', 'translate'};
  static const screenOnly = {'image-ocr', 'image-vision', 'generate-image', 'generate-audio'};
  static final _id = RegExp(r'^n[1-9][0-9]{0,3}$');

  static int arity(String op) => op == 'if-contains' ? 3 : op == 'concat' ? 2 : 1;

  /// Strict decode, same rules as Studio TextGraph.decode.
  static HaleyPipeline decode(String wire) {
    if (wire.length > 16384) throw PipelineError('That workflow is too large.');
    final Object? j;
    try {
      j = jsonDecode(wire);
    } on FormatException {
      throw PipelineError('That workflow is not readable.');
    }
    if (j is! Map || (j.length != 4 && j.length != 5) || j['version'] != 2) throw PipelineError('Invalid workflow format.');
    final name = j['name'], output = j['output'], list = j['nodes'];
    if (name is! String || name.trim().isEmpty || name.length > 60 || output is! String || list is! List || list.length > maxNodes) {
      throw PipelineError('Invalid workflow format.');
    }
    final nodes = <String, PipelineNode>{};
    for (final n in list) {
      if (n is! Map || n.length != 4) throw PipelineError('Invalid node.');
      final id = n['id'], op = n['operation'], inputs = n['inputs'], contains = n['contains'];
      if (id is! String || !_id.hasMatch(id) || nodes.containsKey(id) || op is! String ||
          !(pure.contains(op) || voiceModel.contains(op) || screenOnly.contains(op)) ||
          inputs is! List || inputs.length != arity(op) || inputs.any((i) => i is! String) ||
          contains is! String || contains.length > (op == 'javascript' ? 4000 : 120)) {
        throw PipelineError('Invalid node.');
      }
      nodes[id] = PipelineNode(id, op, inputs.cast<String>(), contains);
    }
    final p = HaleyPipeline._(name, output, nodes);
    p._validate();
    return p;
  }

  void _validate() {
    bool known(String id) => id == 'input' || nodes.containsKey(id);
    if (!known(output)) throw PipelineError('Choose an existing output node.');
    final done = <String>{};
    void visit(String id, Set<String> path) {
      if (id == 'input' || done.contains(id)) return;
      final n = nodes[id];
      if (n == null) throw PipelineError('A node references an unknown input.');
      if (!path.add(id)) throw PipelineError('A node can not feed itself through a cycle.');
      for (final i in n.inputs) {
        visit(i, path);
      }
      path.remove(id);
      done.add(id);
    }
    for (final id in nodes.keys) {
      visit(id, <String>{});
    }
  }

  /// Runs by voice. Fails closed if ANY node (even unreachable) needs the screen.
  Future<String> run(String input, NodeAction modelAction) async {
    if (nodes.values.any((n) => screenOnly.contains(n.op))) {
      throw PipelineError('That workflow has image or audio steps. Run it from Pipeline Studio.');
    }
    final memo = <String, String>{'input': input};
    Future<String> eval(String id) async {
      final hit = memo[id];
      if (hit != null) return hit;
      final n = nodes[id]!;
      final a = await eval(n.inputs[0]);
      final String r;
      switch (n.op) {
        case 'concat':
          r = a + await eval(n.inputs[1]);
        case 'if-contains':
          r = await eval(a.toLowerCase().contains(n.contains.toLowerCase()) ? n.inputs[1] : n.inputs[2]);
        case 'trim':
          r = a.trim();
        case 'normalize-line-endings':
          r = a.replaceAll('\r\n', '\n').replaceAll('\r', '\n');
        case 'uppercase':
          r = a.toUpperCase();
        case 'lowercase':
          r = a.toLowerCase();
        case 'character-count':
          r = '${a.runes.length}';
        case 'number-lines':
          final lines = a.split('\n');
          r = [for (var i = 0; i < lines.length; i++) '${i + 1}. ${lines[i]}'].join('\n');
        default:
          r = await modelAction(n.op, a, n.contains);
      }
      if (r.length > maxChars) throw PipelineError('The workflow output is too long.');
      memo[id] = r;
      return r;
    }
    return eval(output);
  }
}

/// "Run workflow X with Y" by voice over the owner's saved Pipeline Studio graphs.
final class HaleyPipelineVoice {
  // ignore: prefer_initializing_formals
  HaleyPipelineVoice({required Map<String, String> Function() saved, required NodeAction modelAction}) : _saved = saved, _action = modelAction;
  final Map<String, String> Function() _saved;
  final NodeAction _action;

  static final _run = RegExp(r'^(?:haley[, ]+)?(?:please )?run (?:the )?workflow (?!(?:with|on) )(.+?)(?: (?:with|on) (.+))?[.!]?$', caseSensitive: false);

  static bool hasExplicitInput(String said) => _run.firstMatch(said.trim())?.group(2) != null;

  Future<String?> answer(String transcript, {bool onlySaved = false}) async {
    final m = _run.firstMatch(transcript.trim());
    if (m == null) return null;
    final want = m.group(1)!.trim().toLowerCase();
    final matches = _saved().entries.where((e) => e.key.toLowerCase() == want).take(2).toList();
    if (matches.isEmpty) return onlySaved ? null : 'I have no workflow called ${m.group(1)}.';
    if (matches.length > 1) return 'More than one saved workflow has that name. Rename one in Pipeline Studio; nothing ran.';
    final entry = matches.single;
    final input = m.group(2) ?? '';
    if (input.length > 1200) return 'That input is too long for voice.';
    try {
      final out = await HaleyPipeline.decode(entry.value).run(input, _action);
      if (out.trim().isEmpty) return 'The workflow finished without any text.';
      return out.length <= 420 ? 'Workflow result: $out' : 'Workflow result: ${out.substring(0, 420)}… The rest is in Pipeline Studio.';
    } on PipelineError catch (e) {
      return e.message;
    }
  }
}
