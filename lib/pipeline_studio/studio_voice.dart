// Haley's voice on the live Pipeline Studio session. Every command edits or
// runs the same controller the screen draws, so the owner watches Haley build.
// With the Studio screen closed a command must name the workflow ("add make
// picture to the workflow"), so ordinary talk never edits a graph by accident.
// Callers pass only the owner's own words (voice or typed), never model output.
import 'dart:async';

import 'package:flutter/material.dart';

import '../app.dart';
import '../services/haley_questions.dart';
import '../services/haley_sensor_uses.dart';
import 'studio_device_setting.dart';
import '../screens/pipeline_studio/pipeline_studio_screen.dart';
import 'studio_nodes.dart';
import 'studio_services.dart';
import 'studio_session.dart';
import 'studio_templates.dart';
import 'studio_triggers.dart';

final class StudioVoice {
  StudioVoice(this.s, [StudioTriggers? triggers]) : _triggers = triggers;
  final StudioSession s;
  final StudioTriggers? _triggers;
  StudioTriggers get triggers => _triggers ?? StudioTriggers.instance;

  static final StudioVoice instance = StudioVoice(StudioSession.instance);

  static final _scope = RegExp(r'\b(workflow|pipeline|studio)\b');
  static const _num = r'(\d+|one|two|three|four|five|six|seven|eight|nine|ten)';

  static int? _n(String w) => int.tryParse(w) ?? const {
        'one': 1, 'two': 2, 'three': 3, 'four': 4, 'five': 5, 'six': 6, 'seven': 7, 'eight': 8, 'nine': 9, 'ten': 10
      }[w];

  static final _triggerRequest = RegExp(
    r'^(?:please )?(?:(when i (?:get|arrive|come)(?: back)?(?: at)? [a-z][a-z0-9 -]{0,32}),?\s+(turn (?:on|off) (?:wi-fi|wifi))|'
    r'(when (?:my |the )?battery (?:is|gets) low|when (?:my |the )?battery (?:goes |falls |is )?(?:under|below) (?:[1-9]|[1-9][0-9]) (?:percent|per cent)),?\s+(turn on (?:the )?battery saver))$',
    caseSensitive: false,
  );
  static RegExpMatch? triggerRequest(String words) =>
      _triggerRequest.firstMatch(words.trim().replaceFirst(RegExp(r'[.!?]+$'), ''));
  static const _triggerQuestion = 'studio.trigger_request';
  static bool get waitingForTrigger => HaleyQuestions.instance.current?.owner == _triggerQuestion;
  static StudioVoice? triggerVoiceForTest;
  ({String name, StudioDeviceSetting setting, StudioTriggerKind kind, Map<String, Object?> fields, DateTime expires})? _draft;

  bool wantsTriggeredRequest(String words) => triggerRequest(words) != null ||
      (waitingForTrigger && _draft != null && HaleyReply.read(words, verbs: const {'save'}) != null);

  Future<String?> answerTriggeredRequest(String words, {required bool Function() active}) async {
    if (!active()) return 'Unlock your phone to set up the workflow.';
    final match = triggerRequest(words);
    if (match != null) {
      if (match[3] case final battery?) {
        final number = RegExp(r'\b\d{1,2}\b').firstMatch(battery)?[0];
        final low = SensorUses.of('battery-low')!.level;
        final fields = <String, Object?>{
          'stream': low.key, 'when': 'under', 'level': number ?? low.level.round().toString(),
          'hold': low.holdMinutes,
        };
        const kind = StudioTriggerKind.sensor;
        await triggers.load();
        const setting = StudioDeviceSetting.batterySaver;
        final canSet = await StudioDeviceSettings.available(setting);
        if (!active()) return 'The request ended before I created a workflow.';
        final name = 'Battery saver below ${fields['level']} percent';
        _draft = (name: name, setting: setting, kind: kind, fields: fields,
            expires: DateTime.now().add(const Duration(minutes: 2)));
        final blocked = [
          if (!triggers.isOn(kind)) 'Sensor workflows are off in Studio.',
          if (!canSet) 'Battery saver must be verified as a direct setting on this phone before the workflow can change it.',
        ];
        return HaleyQuestions.instance.ask(_triggerQuestion,
            'Workflow: turn on battery saver when the battery is below ${fields['level']} percent. '
            '${blocked.isEmpty ? "" : "${blocked.join(' ')} "}Save this workflow?',
            waiting: () => _draft != null, drop: () => _draft = null,
            verbs: const {'save'});
      }
      final event = StudioTriggers.fromWords(match[1]!);
      if (event == null || event.kind != StudioTriggerKind.place) return null;
      final place = event.fields['place'];
      await triggers.load();
      final places = (await triggers.placeNames())
          .where((name) => name.toLowerCase() == place).toList();
      if (!active()) return 'The request ended before I created a workflow.';
      if (places.length != 1) return 'Name that place in Haley first. No workflow was saved.';
      final setting = match[2]!.toLowerCase().startsWith('turn on ')
          ? StudioDeviceSetting.wifiOn : StudioDeviceSetting.wifiOff;
      final action = 'turn ${setting.value ? 'on' : 'off'} Wi-Fi';
      final canSet = await StudioDeviceSettings.available(setting);
      if (!active()) return 'The request ended before I created a workflow.';
      final fields = {...event.fields, 'place': places.single};
      final name = '$action at ${places.single}';
      final desc = StudioTriggers.describe(event.kind, fields);
      _draft = (name: name, setting: setting, kind: event.kind, fields: fields,
          expires: DateTime.now().add(const Duration(minutes: 2)));
      final disabled = triggers.isOn(event.kind) ? '' :
          ' The Places trigger is off, so this will not run until you enable it in Studio.';
      return HaleyQuestions.instance.ask(_triggerQuestion,
          'Workflow: $action. Start: $desc.$disabled '
          '${canSet ? "" : "Wi-Fi must be verified as a direct setting on this phone before this can change it. "}'
          "${setting.value ? 'The approved connection must still work while Wi-Fi is off. ' : 'Switching Wi-Fi off can disconnect the control connection. '}"
          'Save this workflow?',
          waiting: () => _draft != null, drop: () => _draft = null,
          verbs: const {'save'});
    }
    if (!wantsTriggeredRequest(words)) return null;
    final draft = _draft;
    if (draft == null || !waitingForTrigger) return null;
    _draft = null;
    HaleyQuestions.instance.clear();
    if (!HaleyReply.isYes(words, verbs: const {'save'})) return 'Nothing was saved.';
    if (DateTime.now().isAfter(draft.expires)) return 'That offer expired. Nothing was saved.';
    final battery = draft.kind == StudioTriggerKind.sensor;
    if (!battery) {
      final places = await triggers.placeNames();
      if (!places.contains(draft.fields['place'])) return 'The named place changed. Nothing was saved.';
    }
    final saved = await s.saveTriggeredRequest(
      draft.name, draft.kind, draft.fields, draft.setting, active: active);
    if (!saved) return 'I could not save that new workflow. Check for an existing name or a full list.';
    if (battery) {
      final blocked = [
        if (!triggers.isOn(draft.kind)) 'Sensor workflows are off in Studio.',
        if (!await StudioDeviceSettings.available(draft.setting)) 'Battery saver must be verified as a direct setting before this can change it.',
      ];
      return 'Saved ${draft.name}. ${blocked.join(' ')}'.trim();
    }
    final blocked = [
      if (!triggers.isOn(draft.kind)) 'It is inactive until you enable Places in Studio.',
      if (!await StudioDeviceSettings.available(draft.setting))
        'Wi-Fi must be verified as a direct setting before this can change it.',
    ];
    return 'Saved ${draft.name}, ${StudioTriggers.describe(draft.kind, draft.fields)}. ${blocked.join(' ')}'.trim();
  }

  /// Quick check before [handle] (cheap, no I/O).
  static final _canvas = RegExp(r'^(?:(?:add|insert|put in) .+ (?:node|step|block)|(?:connect|disconnect|bypass|unbypass|remove|delete|duplicate|move|rename|set|edit) (?:the )?(?:step|node) .+|(?:list|what are) (?:the )?(?:steps|templates)|(?:load|use|open|start from) .*template.*|(?:undo|redo) the last edit|redo every step|show the last result)[.!?]*$');

  bool wants(String text) {
    final t = text.toLowerCase();
    return s.screenOpen || _canvas.hasMatch(t) || _scope.hasMatch(t) || _phraseHit(t) != null || RegExp(r'^(?:stop|quit) (?:run|start)ning .+ automatically\W*$').hasMatch(t);
  }

  String? _nodeId(String number) {
    final i = _n(number);
    final nodes = s.ordered;
    return i == null || i < 1 || i > nodes.length ? null : nodes[i - 1].id;
  }

  /// The catalog entry whose label best matches the spoken words.
  static StudioNodeSpec? matchSpec(String words) {
    String labelWords(String text) => text.toLowerCase()
        .replaceAll(RegExp(r'\b(a|an|the|node|step|block)\b'), ' ')
        .replaceAll(RegExp(r'\s+'), ' ').trim();
    final w = labelWords(words);
    if (w.isEmpty) return null;
    const aliases = {
      'picture maker': 'ai.image', 'image': 'ai.image', 'make image': 'ai.image', 'generate picture': 'ai.image', 'generate image': 'ai.image',
      'sound maker': 'ai.audio', 'music': 'ai.audio', 'make music': 'ai.audio', 'generate sound': 'ai.audio', 'audio': 'ai.audio',
      'chat': 'ai.chat', 'ai': 'ai.chat', 'ask': 'ai.chat', 'trigger': 'trigger.manual', 'input': 'trigger.manual',
      'output': 'out.show', 'show': 'out.show', 'result': 'out.show', 'viewer': 'out.view', 'picture viewer': 'out.view',
      'say': 'out.speak', 'read aloud': 'out.speak', 'note': 'out.note', 'file': 'in.document', 'black and white': 'pic.filter',
      'concat': 'text.join', 'if': 'text.if', 'condition': 'text.if', 'voice trigger': 'trigger.voice',
      'camera': 'in.camera', 'photo': 'in.camera', 'take a photo': 'in.camera', 'list': 'in.list', 'batch': 'logic.repeat',
      'regex': 'text.regex', 'regular expression': 'text.regex', 'memory': 'tool.notes', 'notes': 'tool.notes',
      'save picture': 'out.save', 'save to device': 'out.save', 'calculator': 'logic.math', 'equals': 'logic.compare',
      'describe': 'ai.describe', 'vision': 'ai.describe', 'look at picture': 'ai.describe',
    };
    final alias = aliases[w];
    if (alias != null) return studioSpecs[alias];
    for (final sp in studioCatalog) {
      if (labelWords(sp.label) == w) return sp;
    }
    final hits = studioCatalog.where((sp) => sp.label.toLowerCase().contains(w) || w.contains(sp.label.toLowerCase())).toList();
    return hits.isEmpty ? null : hits.first;
  }

  ({String name, String rest})? _phraseHit(String t) {
    for (final e in s.voicePhrases().entries) {
      if (t == e.key || t.startsWith('${e.key} ')) return (name: e.value, rest: t.substring(e.key.length).trim());
    }
    return null;
  }

  // Reserved editing requests from the wake card. Keep the owner's words
  // after the prefix; never reinterpret these as a saved workflow or run.
  static const editHandoffPrefix = 'studio edit: ';
  static const _wakeNodes = <String, String>{
    'add a document step': 'in.document',
    'add a pick a file step': 'in.file',
    'add a scan a page step': 'in.scan',
    'add a describe picture step': 'ai.describe',
    'add a make picture step': 'ai.image',
    'add a make sound step': 'ai.audio',
    'add a play sound step': 'out.play',
    'add a search notes step': 'tool.notes',
    'add a save to folder step': 'out.file',
    'add a rotate step': 'pic.rotate',
  };

  static ({String kind, String value})? wakeEdit(String words) {
    final t = words.trim().toLowerCase().replaceAll(RegExp(r'[.!?]+$'), '')
        .replaceAll(RegExp(r'\s+'), ' ');
    if (_wakeNodes[t] case final type?) return (kind: 'add', value: type);
    if (t == 'undo the last edit' || t == 'redo the last edit') {
      return (kind: 'history', value: t.split(' ').first);
    }
    final step = RegExp('^(bypass|unbypass) step $_num\$').firstMatch(t);
    return step == null ? null : (kind: step[1]!, value: step[2]!);
  }

  static StudioVoice? wakeEditVoiceForTest;

  Future<String?> applyWakeEdit(String words, {required bool Function() active}) async {
    final edit = wakeEdit(words);
    if (edit == null) return null;
    if (!active()) return 'The Studio request ended before I changed anything.';
    final nav = PrivateAgentApp.navigatorKey.currentState;
    if (nav == null) return 'I could not bring up Studio. Nothing changed.';
    await s.load();
    if (!active() || !nav.mounted) return 'The Studio request ended before I changed anything.';
    if (!s.hasVisibleCanvas) {
      final ready = Completer<void>();
      unawaited(nav.push<void>(MaterialPageRoute<void>(
        builder: (_) => PipelineStudioScreen(session: s, onCanvasReady: () {
          if (!ready.isCompleted) ready.complete();
        }),
      )).then((_) {
        if (!ready.isCompleted) ready.complete();
      }));
      await ready.future.timeout(const Duration(seconds: 3), onTimeout: () {});
    }
    if (!active() || !s.hasVisibleCanvas) {
      return 'Studio is not in front now. Nothing changed.';
    }
    if (s.running) return 'The workflow is running. Nothing changed.';
    // Synchronous from this final visible-canvas check through the edit.
    return switch (edit.kind) {
      'add' => _addStep(studioSpecs[edit.value]!),
      'history' => _lastEdit(redo: edit.value == 'redo'),
      _ => _bypassStep(edit.value, edit.kind == 'bypass'),
    };
  }

  String _addStep(StudioNodeSpec spec) {
    final id = s.addNode(spec.type);
    if (id == null) return 'The workflow is full.';
    s.focus(id);
    return 'Added ${spec.label} as step ${s.numberOf(id)}.';
  }

  String _bypassStep(String number, bool want) {
    final id = _nodeId(number);
    if (id == null) return 'I could not find that step.';
    if (s.isBypassed(s.controller.graph.nodes[id]!) != want) s.toggleBypass(id);
    return want ? 'Step $number is bypassed; its input passes straight through.' : 'Step $number runs again.';
  }

  String _lastEdit({required bool redo}) {
    final h = s.controller.history;
    if (redo) {
      if (!h.canRedo) return 'Nothing to redo.';
      h.redo();
      return 'Redone.';
    }
    if (!h.canUndo) return 'Nothing to undo.';
    h.undo();
    return 'Undone.';
  }

  Future<bool> _openScreen() async {
    if (s.screenOpen) return true;
    final nav = PrivateAgentApp.navigatorKey.currentState;
    if (nav == null) return false;
    unawaited(nav.push(MaterialPageRoute<void>(builder: (_) => const PipelineStudioScreen())));
    return true;
  }

  /// Starts a run without blocking the voice loop (so "stop the workflow" still
  /// works), then says how it went.
  String _startRun({String input = '', bool step = false, String? savedName}) {
    if (s.running) return 'A workflow is already running.';
    Future<void> go() async {
      final String out;
      if (savedName != null) {
        out = await s.runSaved(savedName, input);
      } else {
        await s.run(input: input, step: step, headless: !s.screenOpen);
        out = s.spokenOutcome();
      }
      if (!step) await s.services.speak(out);
    }
    unawaited(go());
    if (step) return 'Stepping through ${s.name}. Say next step for each node, or continue.';
    return 'Running ${savedName == null ? s.name : (s.findSaved(savedName) ?? savedName)}.';
  }

  /// Handles one owner turn. Returns what Haley says, or null when the words
  /// are not a Studio command.
  Future<String?> handle(String text, {bool headless = false, bool Function()? active}) async {
    final orig = text.trim().replaceAll(RegExp(r'[.!?]+$'), '');
    final t = orig.toLowerCase();
    if (t.isEmpty || t.length > 400) return null;
    // The owner's own casing for names and words passed on (same length when lowercased).
    String keep(String? lowered) {
      if (lowered == null || lowered.isEmpty) return '';
      final i = t.lastIndexOf(lowered);
      return i < 0 || orig.length != t.length ? lowered : orig.substring(i, i + lowered.length);
    }
    await s.refreshShelf();
    if (active != null && !active()) return 'The workflow request ended. Nothing changed.';
    final scoped = s.screenOpen || _scope.hasMatch(t) || _canvas.hasMatch(t);
    if (s.running && _canvas.hasMatch(t) && !t.startsWith('list')) return 'The workflow is running. Nothing changed.';
    RegExpMatch? m;

    if (RegExp(r'^(open|show|launch|start) (the )?(pipeline )?studio$|^(open|show) (the )?pipelines?$').hasMatch(t)) {
      if (!await _openScreen()) return 'Open Haley to bring up Pipeline Studio. I could not open it from here.';
      return 'Pipeline Studio is open with ${s.name}.';
    }
    Future<String> start({String input = '', String? savedName, bool step = false}) async {
      if (headless && savedName != null) return s.runSavedHomeText(savedName, input);
      if (headless) {
        final refused = s.homeRestriction(s.encode(), input);
        if (refused != null) return refused;
      }
      return _startRun(input: input, savedName: savedName, step: step);
    }
    final phrase = _phraseHit(t);
    if (phrase != null) return start(savedName: phrase.name, input: keep(phrase.rest));

    // "Run my lights workflow when I get home", "when I plug in my phone, run the workflow night",
    // "stop running my lights workflow automatically".
    final named = RegExp(r'^(?:(?:my|the) )?(?:(?:workflow|pipeline) (?:called |named )?(.+)|(.+?) (?:workflow|pipeline))$');
    const starts = r'(?:when(?:ever)?|every time|each time|as soon as|once|after|if|at|every|on)';
    final auto = RegExp('^(?:please )?(?:run|start|launch|play) (.+?),? ($starts .+)\$').firstMatch(t);
    final turned = RegExp('^($starts .+?),? (?:then )?(?:please )?(?:run|start|launch|play) (.+)\$').firstMatch(t);
    for (final (what, start) in [
      if (auto != null) (auto.group(1)!, auto.group(2)!),
      if (turned != null) (turned.group(2)!, turned.group(1)!),
    ]) {
      final w = named.firstMatch(what);
      final name = w == null ? null : s.findSaved(w.group(1) ?? w.group(2)!);
      // "Run the workflow poster on a red car" passes words to it; only a real "when" sets a start.
      if (name == null || (RegExp(r'^(?:on|at|every) ').hasMatch(start) && StudioTriggers.fromWords(start) == null)) continue;
      return triggers.attach(name, start);
    }
    if ((m = RegExp(r"^(?:stop|don't|do not|quit) (?:run|running|start|starting) (.+?) (?:automatically|by itself|on its own)$").firstMatch(t)) != null) {
      final w = named.firstMatch(m!.group(1)!);
      final name = s.findSaved(w == null ? m.group(1)! : w.group(1) ?? w.group(2)!);
      if (name != null) return triggers.detach(name);
    }

    if ((m = RegExp(r'^run (?:the )?(?:workflow|pipeline) (.+?)(?: (?:with|on) (.+))?$').firstMatch(t)) != null &&
        s.findSaved(m!.group(1)!) != null) {
      return start(savedName: m.group(1)!, input: keep(m.group(2)));
    }
    if (!scoped) return null;

    if (RegExp(r'^(stop|cancel|abort) (the )?(workflow|run|pipeline|it)$').hasMatch(t) || (s.running && t == 'stop')) {
      if (!s.running) return 'Nothing is running.';
      s.cancel();
      return 'Stopping the workflow.';
    }
    if (RegExp(r'^(pause|hold) (the )?(workflow|run|pipeline|it)$').hasMatch(t)) {
      if (!s.running) return 'Nothing is running.';
      s.pause();
      return 'Paused. Say next step or continue.';
    }
    if (RegExp(r'^(next( step)?|step|do the next step|run the next (step|node))$').hasMatch(t)) {
      if (!s.stepping) return s.running ? 'It is running straight through. Say pause the workflow first.' : 'Nothing is being stepped through.';
      s.stepNext();
      return 'Next step.';
    }
    if (RegExp(r'^(continue|resume|keep going|run the rest)( the workflow)?$').hasMatch(t)) {
      if (!s.running) return 'Nothing is running.';
      s.resume();
      return 'Continuing.';
    }
    if ((m = RegExp(r'^step through (?:the )?(?:workflow|pipeline|it)(?: (?:with|on) (.+))?$').firstMatch(t)) != null) {
      return start(input: keep(m!.group(1)), step: true);
    }
    if ((m = RegExp(r'^run (?:the |this )?(?:workflow|pipeline|it)(?: (?:with|on) (.+))?$').firstMatch(t)) != null) {
      return start(input: keep(m!.group(1)));
    }
    if ((m = RegExp(r'^(?:queue|add to the queue|queue up) (?:the |this )?(?:workflow|pipeline|it|a run)(?: (?:with|on) (.+))?$').firstMatch(t)) != null) {
      final input = keep(m!.group(1));
      if (headless) {
        final refused = s.homeRestriction(s.encode(), input);
        if (refused != null) return refused;
      }
      final ahead = s.queue.length + (s.running ? 1 : 0);
      Future<void> go() async {
        await s.enqueue(input: input, headless: !s.screenOpen);
        await s.services.speak(s.spokenOutcome());
      }
      unawaited(go());
      return ahead == 0 ? 'Running ${s.name}.' : 'Queued ${s.name}. $ahead ${ahead == 1 ? 'run is' : 'runs are'} ahead of it.';
    }
    if (RegExp(r'^(clear|empty|cancel) (the )?(workflow |run )?queue$|^cancel (all|every) (the )?(runs|workflows)$').hasMatch(t)) {
      final n = s.queue.length;
      s.clearQueue(andCurrent: t.startsWith('cancel all') || t.startsWith('cancel every'));
      return n == 0 ? 'The queue is already empty.' : 'Cleared $n waiting ${n == 1 ? 'run' : 'runs'}.';
    }
    if (RegExp(r"^(what's|what is) in the queue$|^(read|list) the queue$").hasMatch(t)) {
      if (s.queue.isEmpty) return s.running ? '${s.name} is running and nothing is waiting.' : 'The queue is empty.';
      return 'Waiting: ${[for (final j in s.queue) j.name].join(', ')}.';
    }
    if (RegExp(r'^(show|open|read) (me )?(the )?(last |latest )?(results?|output|pictures?)( of the (workflow|pipeline|run))?$').hasMatch(t)) {
      final pics = s.resultImages;
      if (pics.isNotEmpty && !t.startsWith('read')) {
        unawaited(s.openPictures([for (final r in s.results) ...switch (r.value) {
              final StudioImage i => [i],
              final List l => l.whereType<StudioImage>(),
              _ => const <StudioImage>[],
            }]));
        return 'Here ${pics.length == 1 ? 'is the picture' : 'are the ${pics.length} pictures'} from the last run.';
      }
      if (s.results.isEmpty) return s.history.isEmpty ? 'There are no results yet.' : 'The last run of ${s.history.first.name}: ${s.history.first.status}';
      return s.spokenOutcome();
    }
    if (RegExp(r'^(read|what is|what\x27s) (the )?(run )?history$|^what (did|have) (the )?workflows? (run|done)$').hasMatch(t)) {
      if (s.history.isEmpty) return 'No workflow has run yet.';
      return [for (final h in s.history.take(3)) '${h.name}: ${h.status}'].join(' ');
    }
    if (s.running) return null;

    if (RegExp(r'^(list|what are) (the )?(workflow )?templates$').hasMatch(t)) {
      return 'Templates: ${studioTemplates.map((x) => x.name).join(', ')}.';
    }
    if ((m = RegExp(r'^(?:load|use|open|start from) (?:the )?(?:template )?(.+?)(?: template)?$').firstMatch(t)) != null &&
        (t.contains('template')) ) {
      final tpl = findTemplate(m!.group(1)!);
      if (tpl == null) return 'I have no template called ${m.group(1)}. Say list the templates.';
      final r = applyTemplate(s, tpl);
      if (!headless) await _openScreen();
      return r;
    }
    if ((m = RegExp(r'^rename (?:the )?(?:workflow|pipeline) (?:(.+?) )?to (.+)$').firstMatch(t)) != null) {
      final from = m!.group(1) == null ? s.name : keep(m.group(1));
      final to = keep(m.group(2));
      if (m.group(1) == null && !s.hasSaved(s.name)) {
        s.name = to;
        s.refresh();
        return 'The workflow is now called $to. Say save the workflow to keep it.';
      }
      return s.renameSaved(from, to);
    }
    if (RegExp(r'^(duplicate|copy) (the |this )?(workflow|pipeline)$').hasMatch(t)) return s.duplicate();
    if ((m = RegExp('^(?:duplicate|copy) (?:step |node )$_num\$').firstMatch(t)) != null) {
      final a = _nodeId(m!.group(1)!);
      final id = a == null ? null : s.duplicateNode(a);
      return id == null ? 'I could not copy that step.' : 'Copied it as step ${s.numberOf(id)}.';
    }
    if ((m = RegExp('^(bypass|skip|unbypass|unskip|enable|collapse|expand|fold|unfold) (?:step |node )$_num\$').firstMatch(t)) != null) {
      final a = _nodeId(m!.group(2)!);
      if (a == null) return 'I could not find that step.';
      final verb = m.group(1)!;
      final n = s.controller.graph.nodes[a]!;
      if (const {'collapse', 'expand', 'fold', 'unfold'}.contains(verb)) {
        final want = verb == 'collapse' || verb == 'fold';
        if (s.isCollapsed(n) != want) s.toggleCollapse(a);
        return want ? 'Folded step ${m.group(2)}.' : 'Opened step ${m.group(2)}.';
      }
      final want = verb == 'bypass' || verb == 'skip';
      return _bypassStep(m.group(2)!, want);
    }
    if (RegExp(r'^(export|copy|share) (the |this )?(workflow|pipeline)( as json)?( to the clipboard)?$').hasMatch(t)) {
      await s.services.copyText(s.exportJson());
      return 'Copied ${s.name} to the clipboard as a workflow file.';
    }
    if (RegExp(r'^(import|paste|load) (a |the )?(workflow|pipeline) from (the )?clipboard$').hasMatch(t)) {
      final r = s.importJson(await s.services.clipboardText());
      if (!headless && r.startsWith('Imported')) await _openScreen();
      return r;
    }
    if (RegExp(r'^(redo|run) every(thing| step)( again)?$|^forget (the )?(cached |reused )?results$').hasMatch(t)) {
      s.clearCache();
      return 'The next run will redo every step.';
    }

    if (RegExp(r'^(start |make )?(a )?new (workflow|pipeline)$|^clear (the )?(workflow|pipeline|canvas)$').hasMatch(t)) {
      s.newWorkflow(starter: true);
      return 'Started a new workflow with a Start and a Show result step.';
    }
    if ((m = RegExp(r'^save (?:the |this )?(?:workflow|pipeline|it)(?: as (.+))?$').firstMatch(t)) != null) {
      final as = keep(m!.group(1));
      return s.save(as.isEmpty ? null : as);
    }
    if ((m = RegExp(r'^open (?:the )?(?:workflow|pipeline) (.+)$').firstMatch(t)) != null) {
      final r = s.open(m!.group(1)!);
      if (!headless && r.startsWith('Opened')) await _openScreen();
      return r;
    }
    if ((m = RegExp(r'^delete (?:the )?(?:saved )?(?:workflow|pipeline) (.+)$').firstMatch(t)) != null) {
      return s.deleteSaved(m!.group(1)!);
    }
    if (RegExp(r'^(list|what are) (my )?(saved )?(workflows|pipelines)$|^which (workflows|pipelines) do i have$').hasMatch(t)) {
      final names = s.savedNames;
      return names.isEmpty ? 'You have no saved workflows yet.' : 'Your workflows: ${names.join(', ')}.';
    }
    if (RegExp(r"^(describe|read|what's in|what is in) (the |this )?(workflow|pipeline)$").hasMatch(t)) return s.describe();
    if (RegExp(r'^undo(?: that| the last edit)?$').hasMatch(t)) {
      return _lastEdit(redo: false);
    }
    if (RegExp(r'^redo(?: that| the last edit)?$').hasMatch(t)) {
      return _lastEdit(redo: true);
    }
    if (RegExp(r'^(fit|show) (the )?(whole )?(workflow|canvas|everything)$').hasMatch(t)) {
      s.fit();
      return 'Showing the whole workflow.';
    }
    if ((m = RegExp(r'^(?:add|insert|put in) (?:a |an )?(.+?)(?: (?:node|step|block))?(?: to (?:the )?(?:workflow|pipeline|canvas))?$').firstMatch(t)) != null) {
      final spec = matchSpec(m!.group(1)!);
      if (spec == null) return 'I do not have a step called ${m.group(1)}. Say list the steps to hear them.';
      return _addStep(spec);
    }
    if (RegExp(r'^(list|what are) (the )?(available )?(steps|nodes|blocks)$').hasMatch(t)) {
      return [for (final c in studioCategories) '$c: ${studioCatalog.where((x) => x.category == c).map((x) => x.label).join(', ')}'].join('. ');
    }
    if ((m = RegExp('^(?:connect|wire|link) (?:step |node )?$_num(?: (\\w+))? (?:to|into) (?:step |node )?$_num(?: (\\w+))?\$').firstMatch(t)) != null) {
      final a = _nodeId(m!.group(1)!), b = _nodeId(m.group(3)!);
      if (a == null || b == null) return 'I could not find those step numbers.';
      final why = s.connect(a, b, outPort: m.group(2), inPort: m.group(4));
      return why ?? 'Connected step ${m.group(1)} to step ${m.group(3)}.';
    }
    if ((m = RegExp('^(?:disconnect|unwire) (?:step |node )?$_num\$').firstMatch(t)) != null) {
      final a = _nodeId(m!.group(1)!);
      if (a == null) return 'I could not find that step.';
      s.controller.removeConnections(s.controller.graph.connections.values.where((c) => c.from.nodeId == a || c.to.nodeId == a).map((c) => c.id).toList());
      return 'Removed the wires on step ${m.group(1)}.';
    }
    if ((m = RegExp('^(?:remove|delete) (?:step |node )$_num\$').firstMatch(t)) != null) {
      final a = _nodeId(m!.group(1)!);
      if (a == null) return 'I could not find that step.';
      s.removeNode(a);
      return 'Removed step ${m.group(1)}. The steps after it moved up one number.';
    }
    if ((m = RegExp('^set (?:the )?(.+?) (?:of|on|for|in) (?:step |node )$_num to (.+)\$').firstMatch(t)) != null ||
        (m = RegExp('^(?:step|node) $_num (.+?) (?:is|to|should be) (.+)\$').firstMatch(t)) != null) {
      final first = _n(m!.group(1)!) == null;
      final field = first ? m.group(1)! : m.group(2)!;
      final number = first ? m.group(2)! : m.group(1)!;
      final id = _nodeId(number);
      if (id == null) return 'I could not find step $number.';
      // Keep the owner's original casing for the value.
      final value = text.trim().replaceAll(RegExp(r'[.!?]+$'), '');
      final raw = value.substring(value.length - m.group(3)!.length);
      return s.setField(id, field, raw) ?? 'Step $number ${field.trim()} is now $raw.';
    }
    return null;
  }
}
