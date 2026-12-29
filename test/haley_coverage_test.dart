// Coverage harness: routes every request in test/coverage/requests.txt through
// Haley's real offline routing, in the order JarvisService uses it (document
// requests, picture and sound voice intents, the first-slice answerers, the
// multi-request splitter, then the offline Jarvis intent), and matches it in the
// skill book. No model runs. A request is a gap when nothing but chat would
// answer it, when no skill covers it, when its skill is not built or only
// partly built, or when the skill found belongs to another kind of request.
//
// The report goes to build/coverage/report.md (generated, not committed).
// The regression part: every request listed in test/coverage/covered.txt must
// keep a handler and a ready skill.
//
// Note: JarvisService's inline fast checks (torch, volume, play, call...) run
// between the answerers and the intent and cannot be called without the app;
// their requests are counted through the offline intent and the skill book.
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:private_agent/pipeline_studio/studio_voice.dart';
import 'package:private_agent/services/ai_service.dart';
import 'package:private_agent/services/explicit_media_route.dart';
import 'package:private_agent/services/haley_code_scratchpad.dart';
import 'package:private_agent/services/haley_model_vault_voice.dart';
import 'package:private_agent/services/jarvis_service.dart';
import 'package:private_agent/services/notes_knowledge_service.dart';
import 'package:private_agent/services/owner_memory.dart';
import 'package:private_agent/services/haley_audio_voice_intent.dart';
import 'package:private_agent/services/haley_document_voice.dart';
import 'package:private_agent/services/haley_first_slice.dart';
import 'package:private_agent/services/haley_heard.dart';
import 'package:private_agent/services/haley_image_voice_intent.dart';
import 'package:private_agent/services/haley_multi_request.dart';
import 'package:private_agent/services/haley_skill_book.dart';
import 'package:shared_preferences/shared_preferences.dart';

/// Skill ids (by prefix) that are the right kind of answer for each category.
const accepted = <String, List<String>>{
  'camera': ['camera.', 'phone.camera', 'phone.screenshot', 'media.ask_picture', 'media.describe', 'media.screen_look', 'pic.qr_scan', 'doc.capture', 'doc.read', 'talk.translate', 'studio.video', 'studio.record', 'phone.torch'],
  'calls': ['phone.call', 'phone.contacts', 'phone.advanced', 'phone.dnd'],
  'messages': ['phone.messages', 'phone.email', 'phone.notifications', 'phone.digest', 'phone.clipboard', 'doc.email_draft'],
  'phone': ['phone.', 'app.theme', 'voice.', 'file.space'],
  'apps': ['phone.open_app', 'phone.home_close', 'phone.do_on_screen', 'phone.navigate', 'phone.scroll', 'phone.advanced', 'media.viewer', 'media.picture_board'],
  'media': ['phone.media', 'media.music', 'media.phone_sound', 'media.sound', 'plan.timer', 'online.search'],
  'pictures': ['media.', 'pic.', 'phone.camera_shot'],
  'audio': ['media.read_aloud', 'media.sound', 'media.music', 'media.phone_sound', 'studio.', 'phone.media', 'media.screen_look', 'doc.read', 'online.read_page'],
  'documents': ['media.read_aloud', 'doc.', 'sheet.', 'slides.', 'online.form', 'pc.link'],
  'files': ['file.', 'doc.', 'backup.', 'knowledge.', 'models.'],
  'coding': ['code.'],
  'smarthome': ['online.home'],
  'local': ['near.', 'pc.link', 'phone.settings', 'phone.advanced', 'phone.media'],
  'memory': ['memory.', 'app.memory_edit', 'backup.', 'knowledge.'],
  'planning': ['plan.', 'phone.status'],
  'routines': ['workflow.', 'studio.', 'plan.'],
  'web': ['media.read_aloud', 'online.', 'phone.maps', 'talk.dictionary', 'talk.translate', 'plan.math'],
  'haley': ['talk.', 'app.', 'voice.', 'online.models', 'models.', 'phone.permission', 'phone.bubble'],
  'chat': ['talk.chat'],
  'multi': [''],
  'asr': [''],
  'sensors': ['sensor.', 'phone.status', 'phone.advanced', 'phone.maps', 'phone.dnd', 'plan.', 'workflow.', 'memory.', 'online.home'],
};

final class Routed {
  Routed(this.category, this.text, this.route, this.skill);
  final String category, text, route;
  final HaleySkill? skill;

  String get skillId => skill?.id ?? '-';
  bool get chat => route == 'chat';
  bool get rightKind => skill != null && accepted[category]!.any((p) => skill!.id.startsWith(p));

  /// Why this request is a gap, or null.
  String? get gap {
    if (category == 'chat') return null;
    if (chat && (skill == null || skill!.status == SkillStatus.notBuilt)) return 'no handler';
    if (skill == null) return 'no skill';
    if (!rightKind) return 'wrong skill';
    if (skill!.status == SkillStatus.notBuilt) return 'not built';
    if (skill!.status == SkillStatus.partial) return 'partial';
    if (chat) return 'skill but no voice route';
    return null;
  }
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  test('coverage of everyday requests', () async {
    SharedPreferences.setMockInitialValues({});
    final answerers = [modelVaultAnswerer(), ...firstSliceAnswerers()];
    final lines = File('test/coverage/requests.txt')
        .readAsLinesSync()
        .where((l) => l.trim().isNotEmpty && !l.startsWith('#'))
        .map((l) => l.split('|'))
        .toList();
    expect(lines.length, greaterThanOrEqualTo(500));

    // The voice path, in JarvisService order. A request that reaches the end goes
    // straight to the chat model on voice (no model intent step there).
    String route1(String t) {
      final lower = t.toLowerCase();
      if (JarvisService.isStopListening(t)) return 'stop listening';
      if (NotesKnowledgeService.voiceSearchSubject(t) != null) return 'notes search';
      if (matchOfficeNumericEdit(t) != null) return 'cell edit';
      if (matchOpenScratchpad(t) != null) return 'scratchpad';
      if (matchDocumentTranslation(t) != null) return 'document translation';
      if (matchDocumentEmailDraft(t) != null) return 'email draft';
      if (matchApprovedDocumentName(t) != null) return 'document by name';
      final doc = matchDocumentRequest(t);
      if (doc != null) return 'document:${doc.name}';
      if (StudioVoice.instance.wants(t)) return 'pipeline studio';
      if (HaleyImageVoiceIntent.fromOwnerTranscript(t) != null) return 'picture intent';
      if (HaleyAudioVoiceIntent.fromOwnerTranscript(t) != null) return 'sound intent';
      if (OwnerMemory.commandOf(t) != MemoryCommand.none) return 'memory';
      for (final a in answerers) {
        try {
          if (a.wants(t)) return 'answerer:${a.answerer.name}';
        } on Object {
          // An answerer that needs the app is skipped here.
        }
      }
      if (ExplicitMediaRoute.parse(t) != null) return 'media app';
      if (lower.contains('what time is it') || lower.contains('what is the date') || lower.contains('what day is it')) return 'time';
      final intent = JarvisIntent.fallback(t).type;
      return intent == JarvisIntentType.chat ? 'chat' : 'intent:${intent.name}';
    }

    String route(String said) {
      final t = HaleyHeard.normalize(said);
      final steps = HaleyMultiRequest.split(t);
      if (steps == null) return route1(t);
      final each = steps.map(route1).toList();
      return each.contains('chat') ? 'chat' : 'multi[${each.join(', ')}]';
    }

    final rows = [
      for (final l in lines) Routed(l[0].trim(), l[1].trim(), route(l[1].trim()), HaleySkillBook.match(HaleyHeard.normalize(l[1].trim()))),
    ];
    final gaps = rows.where((r) => r.gap != null).toList();

    final out = StringBuffer()
      ..writeln('# Coverage report (generated)')
      ..writeln()
      ..writeln('${rows.length} requests, ${rows.length - gaps.length} covered, ${gaps.length} gaps.')
      ..writeln();
    final byKind = <String, List<Routed>>{};
    for (final g in gaps) {
      byKind.putIfAbsent(g.gap!, () => []).add(g);
    }
    for (final e in byKind.entries) {
      out
        ..writeln('## ${e.key} (${e.value.length})')
        ..writeln()
        ..writeln('| category | request | route | skill |')
        ..writeln('|---|---|---|---|');
      for (final r in e.value) {
        out.writeln('| ${r.category} | ${r.text} | ${r.route} | ${r.skillId}${r.skill == null ? '' : ' (${r.skill!.status.name})'} |');
      }
      out.writeln();
    }
    out
      ..writeln('## Covered')
      ..writeln();
    for (final r in rows.where((r) => r.gap == null)) {
      out.writeln('- ${r.category}: ${r.text} -> ${r.route}, ${r.skillId}');
    }
    Directory('build/coverage').createSync(recursive: true);
    File('build/coverage/report.md').writeAsStringSync(out.toString());

    // Regression: what is covered stays covered.
    final keep = File('test/coverage/covered.txt');
    if (keep.existsSync()) {
      final must = keep.readAsLinesSync().where((l) => l.trim().isNotEmpty && !l.startsWith('#')).toSet();
      final lost = rows.where((r) => must.contains(r.text) && r.gap != null).map((r) => '${r.text}: ${r.gap} (${r.route}, ${r.skillId})').toList();
      expect(lost, isEmpty, reason: 'requests that used to be covered');
      // HALEY_WRITE=1 ratchets the list: everything covered now must stay covered.
      if (Platform.environment['HALEY_WRITE'] == '1') {
        final header = keep.readAsLinesSync().where((l) => l.startsWith('#')).toList();
        final now = {...must, ...rows.where((r) => r.gap == null).map((r) => r.text)}.toList()..sort();
        keep.writeAsStringSync('${[...header, ...now].join('\n')}\n');
      }
    }
  });
}
