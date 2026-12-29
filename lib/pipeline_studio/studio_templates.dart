// Starting points, like ComfyUI's workflow templates. Each one is built with
// the same session calls the owner and Haley use, so it is an ordinary
// workflow afterwards: change it, save it under a name, give it a voice phrase.
import 'dart:ui';

import 'studio_session.dart';

final class StudioTemplate {
  const StudioTemplate(this.name, this.description, this.build);
  final String name, description;
  final void Function(StudioSession s) build;
}

/// Adds the nodes left to right on one row and wires each into the next.
List<String> _chain(StudioSession s, List<(String, Map<String, Object?>)> nodes, {double y = 0, double x0 = 0}) {
  final ids = <String>[];
  for (var i = 0; i < nodes.length; i++) {
    final id = s.addNode(nodes[i].$1, at: Offset(x0 + i * 260.0, y), data: nodes[i].$2);
    if (id == null) break;
    if (ids.isNotEmpty) s.connect(ids.last, id);
    ids.add(id);
  }
  return ids;
}

final studioTemplates = <StudioTemplate>[
  StudioTemplate('Picture from my words', 'Start → Make picture → Open pictures. Say or type what to draw.', (s) {
    _chain(s, [('trigger.manual', {}), ('ai.image', {}), ('out.view', {})]);
  }),
  StudioTemplate('Poster batch from a list', 'A list of ideas → a template → one picture per idea → viewer.', (s) {
    _chain(s, [
      ('in.list', {'items': 'a red fox in snow\na blue whale at dawn\na lighthouse in a storm'}),
      ('text.template', {'template': 'A bold poster of {a}, clean shapes'}),
      ('ai.image', {}),
      ('out.view', {}),
    ]);
  }),
  StudioTemplate('Captioned picture', 'Draws your words and writes them along the bottom.', (s) {
    final ids = _chain(s, [('trigger.manual', {}), ('ai.image', {}), ('pic.caption', {}), ('out.view', {})]);
    if (ids.length == 4) s.connect(ids[0], ids[2], inPort: 'text');
  }),
  StudioTemplate('Describe a camera photo', 'Takes a photo, Gemma describes it, Haley says it aloud.', (s) {
    final ids = _chain(s, [('in.camera', {}), ('ai.describe', {}), ('out.speak', {})]);
    if (ids.length == 3) {
      final show = s.addNode('out.show', at: const Offset(520, 200));
      if (show != null) s.connect(ids[1], show);
    }
  }),
  StudioTemplate('Photo text to clipboard', 'Takes a photo, reads the words in it, shows them and copies them.', (s) {
    final ids = _chain(s, [('in.camera', {}), ('ai.ocr', {}), ('out.copy', {})]);
    if (ids.length == 3) {
      final show = s.addNode('out.show', at: const Offset(520, 200));
      if (show != null) s.connect(ids[1], show);
    }
  }),
  StudioTemplate('Translate the clipboard', 'Clipboard → Translate → Show and Copy.', (s) {
    final ids = _chain(s, [('in.clipboard', {}), ('ai.translate', {}), ('out.show', {})]);
    if (ids.length == 3) {
      final copy = s.addNode('out.copy', at: const Offset(520, 200));
      if (copy != null) s.connect(ids[1], copy);
    }
  }),
  StudioTemplate('Summarize a document to a note', 'Say the file name; Haley summarizes it and keeps a note.', (s) {
    final ids = _chain(s, [('trigger.manual', {}), ('in.document', {}), ('ai.chat', {}), ('out.note', {'title': 'Summary'})]);
    if (ids.length == 4) {
      final show = s.addNode('out.show', at: const Offset(780, 200));
      if (show != null) s.connect(ids[2], show);
    }
  }),
  StudioTemplate('Ask my notes', 'Searches your notes for the words, then Haley answers from them.', (s) {
    final start = s.addNode('trigger.manual', at: const Offset(0, 0));
    final notes = s.addNode('tool.notes', at: const Offset(260, 160));
    final ids = _chain(s, [
      ('text.template', {'template': 'Question: {a}\n\nNotes:\n{b}'}),
      ('ai.chat', {'instruction': 'Answer the question using only these notes. Say so if they do not answer it.'}),
      ('out.speak', {}),
    ], x0: 520);
    if (start != null && notes != null && ids.isNotEmpty) {
      s.connect(start, notes);
      s.connect(start, ids.first, inPort: 'a');
      s.connect(notes, ids.first, inPort: 'b');
    }
  }),
  StudioTemplate('Sound effect', 'Start → Make sound → Play sound.', (s) {
    _chain(s, [('trigger.manual', {}), ('ai.audio', {}), ('out.play', {})]);
  }),
];

StudioTemplate? findTemplate(String spoken) {
  final w = spoken.trim().toLowerCase();
  for (final t in studioTemplates) {
    if (t.name.toLowerCase() == w) return t;
  }
  final close = studioTemplates.where((t) => t.name.toLowerCase().contains(w) || w.contains(t.name.toLowerCase())).toList();
  return close.length == 1 ? close.single : null;
}

/// Replaces the open workflow with a template (unsaved, named after it).
String applyTemplate(StudioSession s, StudioTemplate t) {
  s.newWorkflow();
  t.build(s);
  s.name = t.name;
  s.fit();
  s.status = 'Loaded the ${t.name} template. Save it to keep it.';
  s.refresh();
  return 'Loaded the ${t.name} template with ${s.ordered.length} steps.';
}
