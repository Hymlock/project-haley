// The pull-up shelf on the Haley screen: every feature's manual home, most-used first.
// An entry opens a Haley page, pushes a screen, shows a dialog, or sends a request down the
// same route a spoken or typed request takes (so manual and voice use one gated service).
import 'package:flutter/material.dart';

import '../screens/haley_files_screen.dart';
import '../screens/haley_shared_files_screen.dart';
import '../screens/pipeline_studio/pipeline_studio_screen.dart';
import '../screens/security/code_black_screen.dart';
import '../screens/settings/haley_knowledge_screen.dart';

import '../screens/haley_nearby_screen.dart';
import '../screens/settings/haley_workflow_draft_screen.dart';
import '../widgets/airspace_radar_dialog.dart';
import '../widgets/polyglot_diplomat_dialog.dart';
import 'haley_app_control.dart';
import 'haley_move.dart';

/// One control on the shelf. Exactly one of [page], [screen], [dialog] or [say] is set.
class ShelfEntry {
  const ShelfEntry(this.title, this.subtitle, this.icon, {this.page, this.screen, this.dialog, this.say})
      : assert((page != null ? 1 : 0) + (screen != null ? 1 : 0) + (dialog != null ? 1 : 0) + (say != null ? 1 : 0) == 1);

  final String title;
  final String subtitle;
  final IconData icon;

  /// A Haley page the home screen opens (same call the voice route uses).
  final AppPage? page;

  /// A screen pushed over Haley.
  final WidgetBuilder? screen;

  /// A dialog shown over Haley.
  final WidgetBuilder? dialog;

  /// A request sent as if the owner typed it.
  final String? say;
}

class ShelfSection {
  const ShelfSection(this.id, this.title, this.icon, this.areas, this.entries);

  final String id;
  final String title;
  final IconData icon;

  /// Skill-book areas whose functions live in this section.
  final List<String> areas;
  final List<ShelfEntry> entries;
}

/// The shelf, in the owner's order (Dec 6, 2026): what is used most comes first, Settings last.
const haleyShelf = <ShelfSection>[
  ShelfSection('people', 'Messages and calls', Icons.forum_outlined, ['Device'], [
    ShelfEntry('What did I miss', 'A spoken summary of recent notifications', Icons.mark_chat_unread_outlined, say: 'what did I miss'),
    ShelfEntry('Who is calling', 'Says who the incoming call is from', Icons.ring_volume_outlined, say: 'who is calling'),
    ShelfEntry('Answer the call', 'Picks up a ringing call', Icons.call_outlined, say: 'answer the call'),
    ShelfEntry('Shared with Haley', 'Files and text other apps sent to Haley', Icons.inbox_outlined, screen: _sharedFiles),
    ShelfEntry('Call and message switches', 'Direct calls, codes from texts, notification digest', Icons.toggle_on_outlined, page: AppPage.permissions),
  ]),
  ShelfSection('pictures', 'Camera and pictures', Icons.photo_camera_outlined, ['Media'], [
    ShelfEntry('Look with the camera', 'Describe, read, translate or solve what you see. Take photos or record video', Icons.camera_outlined, say: "open Haley's camera"),
    ShelfEntry('Pictures Haley made', 'Make, view, save and share pictures', Icons.image_outlined, page: AppPage.pictures),
    ShelfEntry('Picture table', 'Recent pictures as cards you can move and size', Icons.dashboard_outlined, say: 'open my picture table'),
  ]),
  ShelfSection('documents', 'Documents', Icons.description_outlined, ['Documents'], [
    ShelfEntry('Documents', 'Open, read, edit, translate and save documents and charts', Icons.article_outlined, page: AppPage.documents),
    ShelfEntry('Search my documents', 'Find words inside your files', Icons.manage_search_outlined, screen: _knowledge),
    ShelfEntry('Translator', 'Translate what you type or say', Icons.translate_outlined, dialog: _translator),
  ]),
  ShelfSection('media', 'Music and media', Icons.music_note_outlined, ['Studio'], [
    ShelfEntry('Audio and video studio', 'Record, trim, join, convert and play', Icons.graphic_eq_outlined, say: 'open the audio studio'),
    ShelfEntry('Sounds and songs Haley made', 'Make, play, save and set as ringtone', Icons.library_music_outlined, page: AppPage.audio),
    ShelfEntry('Start recording', 'A voice memo into the studio', Icons.mic_none_outlined, say: 'start recording'),
  ]),
  ShelfSection('planning', 'Notes and reminders', Icons.event_note_outlined, ['Planning', 'Memory'], [
    ShelfEntry('Conversation history', 'What you asked and what Haley said', Icons.chat_outlined, page: AppPage.conversation),
    ShelfEntry('Tasks and to-do', 'Your list', Icons.checklist_outlined, page: AppPage.tasks),
    ShelfEntry('Calendar', 'Your schedule', Icons.calendar_month_outlined, page: AppPage.calendar),
    ShelfEntry('Notes', 'Your notes', Icons.sticky_note_2_outlined, page: AppPage.notes),
    ShelfEntry('Memory', 'What Haley remembers about you; correct or forget', Icons.psychology_outlined, page: AppPage.memory),
  ]),
  ShelfSection('files', 'Files', Icons.folder_outlined, ['Files'], [
    ShelfEntry('Files', 'Browse shared storage and the Haley library', Icons.folder_open, screen: _files),
    ShelfEntry('Output history', 'Everything Haley made, newest first', Icons.history_outlined, say: 'show my output history'),
    ShelfEntry('Haley library storage', 'Ask how much storage Haley is using', Icons.storage_outlined, say: 'how much space is Haley using'),
    ShelfEntry('Backup and restore', 'A passphrase-protected copy of Haley', Icons.backup_outlined, page: AppPage.backup),
    if (HaleyMove.ready) ShelfEntry('Bring my Haley over', 'Everything she knows, to or from another copy of Haley', Icons.move_up_rounded, page: AppPage.move),
    ShelfEntry('Folder access', 'The folder Haley may read and write', Icons.folder_shared_outlined, page: AppPage.permissions),
  ]),
  ShelfSection('workflows', 'Studio and routines', Icons.account_tree_outlined, ['Workflows', 'Pipeline Studio steps'], [
    ShelfEntry('Pipeline Studio', 'Build workflows from steps and triggers', Icons.account_tree_outlined, screen: _pipeline),
    ShelfEntry('Text workflows', 'Saved text pipelines', Icons.notes_outlined, page: AppPage.workflows),
    ShelfEntry('Workflow draft', 'Plan a workflow before saving it', Icons.edit_note_outlined, screen: _workflowDraft),
    ShelfEntry('Learned skills and macros', 'Teach Haley by showing her; replay by name', Icons.school_outlined, page: AppPage.skills),
    ShelfEntry('Task history', 'What Haley did, step by step', Icons.history_outlined, page: AppPage.history),
  ]),
  ShelfSection('coding', 'Coding', Icons.code_outlined, ['Coding'], [
    ShelfEntry('Web projects', 'Make and change a web page by asking', Icons.web_outlined, say: 'open my coding projects'),
    ShelfEntry('New web page', 'Start a page from a sentence; the editor and live preview open with it', Icons.add_box_outlined, say: 'make me a simple web page'),
  ]),
  ShelfSection('device', 'Phone and home', Icons.smartphone_outlined, ['Device', 'Online'], [
    ShelfEntry('Sensors', 'Live readings, charts, patterns and alerts from this phone', Icons.sensors_outlined, page: AppPage.sensors),
    ShelfEntry('Level', 'Check whether a surface is level', Icons.straighten_outlined, page: AppPage.spiritLevel),
    ShelfEntry('Compass', 'See your phone’s heading', Icons.explore_outlined, page: AppPage.compass),
    ShelfEntry('Smart home', 'Lights, climate and scenes through Home Assistant', Icons.home_outlined, page: AppPage.smartHome),
    ShelfEntry('Devices around me', 'TVs, speakers, printers, computers, Bluetooth and USB', Icons.devices_other_outlined, screen: _nearby),
    ShelfEntry('Aircraft overhead', 'What is flying above you (online)', Icons.flight_outlined, dialog: _radar),
    ShelfEntry('Code Black', 'Lock Haley down at once', Icons.lock_outline, screen: _codeBlack),
  ]),
  ShelfSection('settings', 'Settings', Icons.settings_outlined, ['App', 'Voice'], [
    ShelfEntry('Permissions and switches', 'Every Android permission and every Haley switch', Icons.verified_user_outlined, page: AppPage.permissions),
    ShelfEntry('Connected accounts', 'Email, Google, chat apps, AI services and your home', Icons.hub_outlined, page: AppPage.accounts),
    ShelfEntry('Models', 'The models on this phone, and which one is in use', Icons.memory_outlined, page: AppPage.models),
    ShelfEntry('Wake phrase', 'The phrase, and listening while locked', Icons.record_voice_over_outlined, page: AppPage.wake),
    ShelfEntry('Voice', 'Pick the voice Haley speaks with', Icons.spatial_audio_off_outlined, page: AppPage.voice),
    ShelfEntry('Voice check', 'Is everything the voice needs in place', Icons.fact_check_outlined, page: AppPage.readiness),
    ShelfEntry('Haley settings', 'Personality, starter files, proactive voice, privacy', Icons.tune_outlined, page: AppPage.jarvis),
    ShelfEntry('Starter files', 'Review SOUL.md, USER.md and AGENT.md', Icons.description_outlined, page: AppPage.starterFiles),
    ShelfEntry('App settings', 'Online provider, agent limits, appearance', Icons.settings_outlined, page: AppPage.settings),
  ]),
];

Widget _sharedFiles(BuildContext _) => const HaleySharedFilesScreen();
Widget _knowledge(BuildContext _) => const HaleyKnowledgeScreen();
Widget _files(BuildContext _) => const HaleyFilesScreen();
Widget _pipeline(BuildContext _) => const PipelineStudioScreen();
Widget _workflowDraft(BuildContext _) => const HaleyWorkflowDraftScreen();
Widget _codeBlack(BuildContext _) => const CodeBlackScreen();
Widget _translator(BuildContext _) => const PolyglotDiplomatDialog();
Widget _nearby(BuildContext _) => const HaleyNearbyScreen();
Widget _radar(BuildContext _) => const AirspaceRadarDialog();
