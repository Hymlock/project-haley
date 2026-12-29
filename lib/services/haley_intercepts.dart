// One ordered dispatcher for an owner turn on the shared voice route (Jarvis
// controller). Voice-first: every answer is speakable on its own; [display] is
// optional extra for a screen, never needed to finish the turn. The five tabs
// are separate optional controls and do not go through here.
//
// Hook (inside Jarvis's existing response lifecycle, after its memory
// confirmation handling, with the owner's own transcript only; never imported
// text or model output):
//   final hit = await HaleyIntercepts.instance?.handle(text, origin);
//   if (hit != null) -> Jarvis's normal speak/show/follow-up path with hit.spoken, hit.display.
//
// Feature answerers are registered by slice ([extra]); each keeps its own
// gate. Big-model answerers run through HaleyModelManager so models never load
// side by side. Non-owner turns get nothing here.
import 'haley_document_workspace.dart';
import 'haley_document_voice.dart' show matchOfficeNumericEdit;
import 'haley_skill_run.dart';
import 'haley_app_control.dart';
import 'haley_permission_offer.dart';
import 'haley_sound_removal_offer.dart';
import 'haley_fact_fallback.dart';
import 'haley_experience.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';

import 'haley_model_manager.dart';
import 'haley_model_pick_voice.dart';
import 'haley_pipeline.dart';
import 'jarvis_memory_gate.dart' show JarvisTurnOrigin;
import 'haley_name_match.dart';
import 'learned_workflows.dart';

final class HaleyTurnResult {
  const HaleyTurnResult(this.spoken, {this.display, this.audioPath, this.result});
  final String spoken;
  /// Optional on-screen extra (code, long text); the turn is complete without it.
  final String? display;
  final String? audioPath;
  final Map<String, Object?>? result;
}

/// One feature's answer for an owner turn, or null when it is not for it.
/// [model] is the big model it would load, if any.
final class TurnAnswerer {
  const TurnAnswerer(this.name, this.answer, {this.model});
  final String name;
  final Future<HaleyTurnResult?> Function(String text) answer;
  /// When set, [answer] must return null fast for turns it does not own and
  /// only then is run inside HaleyModelManager. Use [wants] for that check.
  final ModelKind? model;
}

final class HaleyIntercepts {
  HaleyIntercepts({
    required this.models,
    required this.workflows,
    required this.pipeline,
    required this.runWorkflow,
    this.extra = const [],
  });

  /// Set once at startup by the app.
  static HaleyIntercepts? instance;

  final HaleyModelManager models;
  final LearnedWorkflows workflows;
  final HaleyPipelineVoice pipeline;
  /// Runs an approved saved workflow by name (after the owner's yes).
  final Future<String> Function(String name) runWorkflow;
  /// Further features, tried in order after the built-ins (slice-dependent).
  final List<({bool Function(String text) wants, TurnAnswerer answerer})> extra;

  /// The shared answerers by their ids, for a skill that was picked by its id.
  List<OpAnswerer> get byId => [
        for (final e in extra)
          (op: e.answerer.name, wants: e.wants, answer: (t) => e.answerer.model == null ? e.answerer.answer(t) : models.run(e.answerer.model!, () => e.answerer.answer(t), voice: true)),
      ];

  static bool _owner(JarvisTurnOrigin o) => o == JarvisTurnOrigin.ownerVoice || o == JarvisTurnOrigin.ownerTyped;

  /// Every reply passes HaleyPermissionOffer: one that names a permission or switch to turn on
  /// also offers to open Permissions, and the owner's yes opens it (owner, Dec 10).
  Future<HaleyTurnResult?> handle(String text, JarvisTurnOrigin origin) async {
    if (_owner(origin)) {
      final removal = await HaleySoundRemovalOffer.instance.answer(text);
      if (removal != null) return HaleyTurnResult(removal);
      final open = HaleyPermissionOffer.instance.answer(text);
      if (open == true) {
        final ok = await HaleyAppControl.instance.host?.openPage(AppPage.permissions) ?? false;
        return HaleyTurnResult(ok ? 'Here is Permissions.' : 'Open Haley, then Settings, then Permissions.');
      }
      if (open == false) return const HaleyTurnResult('Okay.');
      final control = await documentControl(text);
      if (control != null) return HaleyTurnResult(control);
    }
    final r = await _handle(text, origin);
    if (r == null) return null;
    final spoken = await HaleySoundRemovalOffer.instance.offer(HaleyPermissionOffer.instance.offer(r.spoken));
    return spoken == r.spoken ? r : HaleyTurnResult(spoken, display: r.display, audioPath: r.audioPath, result: r.result);
  }

  /// "Resume" hands an open document back to Haley after the owner touched it (typed or
  /// spoken, the words her own message gives). A plain "resume" counts only while the owner
  /// has control, so it still resumes music the rest of the time.
  static final _resumeDoc = RegExp(r'^(?:please )?(?:resume|continue|carry on|go on|take it back)(?: (?:with )?(?:the |this )?(?:document|editing|spreadsheet|presentation))?(?: please)?[.!]*$', caseSensitive: false);
  static final _takeDoc = RegExp(r'^(?:(?:let me |i(?: will|.ll) )?take over (?:the |this )?(?:document|spreadsheet|presentation)|let me edit(?: (?:it|the document|the spreadsheet|the presentation|this))?|edit it myself)[.!]*$', caseSensitive: false);

  static Future<String?> documentControl(String text, [HaleyDocumentWorkspace? workspace]) async {
    final ws = workspace ?? HaleyDocumentWorkspace.instance;
    if (ws.capture == null && !ws.isOffice) return null;
    final t = text.trim();
    final named = RegExp(r'document|editing|spreadsheet|presentation', caseSensitive: false).hasMatch(t);
    if (_resumeDoc.hasMatch(t) && (ws.takenOver || named)) return (await ws.resume()).spoken;
    // An explicit Edit: Haley finishes the command in flight, then hands the document over.
    if (_takeDoc.hasMatch(t)) return ws.isOffice ? (await ws.pauseForOwner()).spoken : ws.takeOver().spoken;
    // An open Word, Excel or PowerPoint document takes the plain edits at once, with no
    // model: "type ...", "change B3 to 7". Anything else goes to the planner as before.
    if (ws.isOffice) {
      final cell = matchOfficeNumericEdit(t);
      if (cell != null) return (await ws.officeSetCell(cell.cell, cell.value)).spoken;
      final typed = _typeDoc.firstMatch(t)?[1]?.trim();
      // Typing goes into the document only while the owner is working in it; otherwise a
      // focused text box elsewhere keeps "type ...", as before.
      if (typed != null && typed.isNotEmpty && typed.length <= 1000 && HaleyDocumentWorkspace.inFront()) {
        return (await ws.officeType(typed)).spoken;
      }
    }
    return null;
  }

  /// "type Hello", "write Hello in the document", "add the text Hello".
  static final _typeDoc = RegExp(
      r'^(?:please |can you |could you )?(?:type|write|add the (?:text|words?|line|sentence))[:,]?\s+(.+?)(?:\s+(?:in(?:to)?|at the end of|on) (?:the |this )?(?:document|spreadsheet|presentation|slide|cell))?[.!]?$',
      caseSensitive: false);

  Future<HaleyTurnResult?> _handle(String text, JarvisTurnOrigin origin) async {
    // 0. Hard owner gate first: a non-owner turn (proactive, external, unknown),
    // even a synthetic "yes", reaches no handler and cancels any pending offer.
    if (!_owner(origin)) {
      workflows.cancelOffer();
      return null;
    }
    final t = text.trim();
    if (t.isEmpty || t.length > 2000) {
      workflows.cancelOffer();
      return null;
    }

    Future<String?> nativeFact() => const MethodChannel('com.local.haley/device_facts').invokeMethod<String>('answer', t);
    if (HaleyFactFallback.asksLocalIp(t)) {
      workflows.cancelOffer();
      return HaleyTurnResult(await HaleyFactFallback.localIpReply(t, nativeFact, allowed: () => !HaleyExperience.locked),
          result: const {'privateRead': true});
    }
    final fact = await HaleyFactFallback.answer(t, nativeFact);
    if (fact != null) {
      workflows.cancelOffer();
      return HaleyTurnResult(fact);
    }

    final pick = await HaleyModelPickVoice.instance.answer(t);
    if (pick != null) {
      workflows.cancelOffer();
      return HaleyTurnResult(pick);
    }

    // 1. A pending "Run X? Say yes." is answered by the very next owner turn
    // on the same route within 60 s; any other turn cancels it.
    final wf = workflows.intercept(t, origin);
    if (wf != null) {
      if (wf.several.isNotEmpty) {
        return HaleyTurnResult(await HaleyNameMatch.instance.choose('workflow', wf.heard, wf.several,
            (pick) async => workflows.intercept('run $pick', origin)?.text ?? 'That workflow is gone now.'));
      }
      if (wf.run == null) return HaleyTurnResult(wf.text);
      final String out;
      try {
        out = await runWorkflow(wf.run!);
      } catch (_) {
        return HaleyTurnResult('${wf.run} stopped with an error.');
      }
      workflows.ranByOwner(wf.run!);
      return HaleyTurnResult(out);
    }

    try {
      // 2. Explicit "run workflow X with Y" (model nodes serialise themselves).
      final p = await pipeline.answer(t);
      if (p != null) return HaleyTurnResult(p);

      // 3. Slice features in order.
      for (final e in extra) {
        if (!e.wants(t)) continue;
        final kind = e.answerer.model;
        final r = kind == null
            ? await e.answerer.answer(t)
            : await models.run(kind, () => e.answerer.answer(t), voice: true);
        if (r != null) return r;
      }
    } on ModelBusy catch (e) {
      return HaleyTurnResult(e.message);
    } catch (e, st) {
      // An exception can arrive after a write was dispatched. Don't claim nothing
      // changed, retry it, or expose arguments from the exception to this surface.
      debugPrint('[Haley] a direct answer failed: ${e.runtimeType}\n$st');
      return const HaleyTurnResult('I could not confirm the result. Check what happened before trying again.');
    }
    return null;
  }
}
