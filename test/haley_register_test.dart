import 'dart:io';
import 'dart:typed_data';
import 'package:private_agent/services/haley_app_control.dart';
import 'package:private_agent/services/haley_ask.dart';
import 'package:private_agent/services/haley_place_reminders.dart';
import 'package:private_agent/services/haley_standard_commands.dart';
import 'package:private_agent/services/haley_pictures.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:private_agent/screens/settings/haley_settings_index.dart';
import 'package:private_agent/services/haley_filing.dart';
import 'package:private_agent/services/haley_job_queue.dart';
import 'package:private_agent/services/haley_first_slice.dart';
import 'package:private_agent/services/haley_headless_turn.dart';
import 'package:private_agent/services/haley_permission_offer.dart';
import 'package:private_agent/services/haley_name_match.dart';

import 'package:private_agent/services/haley_shelf_catalog.dart';
import 'package:private_agent/services/haley_skill_book.dart';
import 'package:private_agent/services/settings_service.dart';
import 'haley_studio_wake_edit_test.dart' show studioWakeRows;
import 'haley_register_starter_files_test.dart' show registerStarterFilesTests;
import 'haley_online_screen_planner_test.dart' show registerOnlineScreenPlannerTests;
import 'haley_register_model_setup_test.dart' show verifyModelSetup;
import 'haley_chart_draft_route_test.dart' show verifyChartDraft;
import 'haley_chart_folder_permission_test.dart' show verifyChartFolderPermission;
import 'haley_batch_folder_permission_test.dart' show verifyWriteFolderPermission;
import 'haley_document_read_approval_test.dart' show verifyDocumentReadApproval;
import 'haley_document_read_source_test.dart' show verifyDocumentReader;
import 'haley_document_copy_permission_test.dart' show verifyEditedDocumentCopyPermission;
import 'haley_save_copy_parity_test.dart' show verifySaveCopyRoute;
import 'haley_document_translate_pdf_parity_test.dart' show verifyTranslatePdfRoute;
import 'haley_document_write_folder_offer_test.dart' show verifyDraftFolderOffer;
import 'haley_file_delete_folder_offer_test.dart' show verifyFileDeleteReview;
import 'haley_register_personality_review_test.dart' show registerPersonalityReviewTest;
import 'haley_picture_viewer_voice_test.dart' show registerMountedViewerVoiceTest;
import 'support/haley_both_ways.dart';
import 'support/haley_register_document_fixtures.dart';
import 'support/haley_register_chat_fixture.dart';
import 'support/haley_register_capture_fixture.dart';
import 'support/haley_register_web_fixture.dart';
import 'support/haley_register_book_fixture.dart';
import 'support/haley_register_folder_fixture.dart';
import 'support/haley_register_receipt_fixture.dart';
import 'support/haley_register_code_fixture.dart';
import 'support/haley_register_permission_fixture.dart';
import 'support/haley_register_phone_fixture.dart';
import 'support/haley_register_gmail_fixture.dart';
import 'support/haley_register_telegram_fixture.dart';
import 'support/haley_register_providers_fixture.dart';
import 'support/haley_register_online_chat_fixture.dart';
import 'support/haley_register_speech_variety_fixture.dart';
import 'support/haley_register_messy_table_fixture.dart';
import 'package:private_agent/services/haley_read_aloud.dart';
import 'package:private_agent/services/haley_captures.dart';
import 'support/haley_register_office_fixture.dart';
import 'support/haley_register_memory_fixture.dart';
import 'package:private_agent/services/haley_internet_offer.dart';
import 'package:private_agent/services/haley_memory.dart';
import 'package:private_agent/services/haley_document_workspace.dart';
import 'package:private_agent/services/haley_document_tools.dart';

final class _RegisterRouteHost implements HaleyAppHost {
  final opens = <AppPage>[];

  @override
  Future<bool> openPage(AppPage page) async {
    opens.add(page);
    return true;
  }
}

String beginning(String s) =>
    s.replaceAll(RegExp(r'\s+'), ' ').trim().split(' ').take(10).join(' ');

String outcome(HaleyBothWays h, HaleySkill skill, String route) {
  if (route != 'talk' && route != 'said') return route;
  if (skill.recipe.isNotEmpty && h.asked.contains(skill.title))
    return 'planner: ${skill.title}';
  final reply = beginning(h.spoken);
  if (reply.isEmpty ||
      reply.startsWith('Stand-in') ||
      reply.contains('could not finish that with the document'))
    return 'unhandled';
  return 'spoken: $reply';
}

void main() {
  final binding = TestWidgetsFlutterBinding.ensureInitialized();
  registerMountedViewerVoiceTest();
  registerPersonalityReviewTest();
  registerStarterFilesTests();
  registerOnlineScreenPlannerTests();
  test(
    'each skill has a stable screen and wake route',
    () async {
      final h = await HaleyBothWays.start(binding);
      addTearDown(() => HaleyInternetOffer.reachabilityForTest = null);

      final rows = <String>[];
      final gaps = <String>{};
      final reached = <String>{};
      final settings = <Object>{};
      final shelf = <ShelfEntry>{};
      final sources = <String>{};
      final filing = HaleyFiling.instance;
      final original = Map.of(filing.sources);
      addTearDown(
        () => filing.sources
          ..clear()
          ..addAll(original),
      );
      for (final entry in original.entries) {
        filing.sources[entry.key] = () async {
          sources.add(entry.key);
          return entry.value();
        };
      }
      final handlers = firstSliceAnswerers();
      final book = HaleySkillBook.all;
      expect(book.map((s) => s.id).toSet(), hasLength(book.length));
      for (final skill in book) {
        final words = skill.say.first;
        final id = skill.id;
        if (id == 'workflow.list') {
          await HaleyAsk.nativeCard(words, source: AskSource.ownerTyped, locked: false, nativeTurnId: null)
              .take(() => h.card(words, dispatchFromHome: true));
          final wake = h.spoken;
          expect(wake, contains('no saved Pipeline Studio workflows'));
          expect(h.result['privateRead'], true);
          expect(h.result['launch'], isNull);
          expect(h.asked, isEmpty);
          await h.screen(words);
          expect(h.spoken, wake);
          expect(h.asked, isEmpty);
          rows.add('$id | $words | private saved workflow shelf | private saved workflow shelf');
          continue;
        }
        if (phoneRows.contains(id)) {
          final proof = await verifyPhoneRow(h, id, words);
          rows.add('$id | $words | $proof | $proof');
          reached.add(proof);
          continue;
        }
        if (id == 'media.viewer') {
          // The mounted test above drives the actual typed route and wake card
          // callback; the general no-viewer fixture cannot exercise zoom.
          expect(words, 'zoom in');
          const proof = 'mounted-viewer-zoom';
          reached.add(proof);
          rows.add('$id | $words | $proof | $proof');
          continue;
        }
        if (studioWakeRows[id] case final sample?) {
          expect(words, sample.$1);
          const proof = 'headless-studio-draft';
          reached.add(proof);
          rows.add('$id | $words | $proof | $proof');
          continue;
        }
        if (id == 'memory.starter_files') {
          expect(words, 'show my starter files');
          const proof = 'starter-files-page';
          reached.addAll([proof, 'starter_files']);
          shelf.add(haleyShelf.expand((section) => section.entries)
              .singleWhere((entry) => entry.title == 'Starter files'));
          rows.add('$id | $words | $proof | $proof');
          gaps.add('$id: wake handed off to app');
          continue;
        }
        if (id == 'personality.evolve') {
          // The dedicated checked fixture replays the wake request into the
          // actual foreground review, with no save until the existing question is answered.
          expect(words, 'self evolve');
          const review = 'foreground-personality-review';
          reached.add(review);
          rows.add('$id | $words | $review | $review');
          gaps.add('$id: wake handed off to app');
          continue;
        }
        if (id == 'online.tools') {
          // The example describes the configured operating mode. Its paired
          // host tests drive actual task dispatch and the same phone planner lease.
          expect(words, 'plan the steps with the online model');
          const proof = 'configured-tool-planner-fallback';
          reached.add(proof);
          rows.add('$id | $words | $proof | $proof');
          continue;
        }

        if (id == 'online.connectors' || id == 'online.drive' || id == 'online.youtube_account') {
          // A private app reply and the wake card render differently, but
          // both must reach the same switch review before any connector launch.
          final simulated = answererForTest;
          answererForTest = null;
          h.installHandlers();
          try {
            await h.card(words);
            expect(h.spoken, allOf(contains('Online accounts'), contains(HaleyPermissionOffer.question)));
            expect(h.result['launch'], isNull);
            expect(h.asked, isEmpty);
            await h.screen(words);
            final heard = h.spoken.isEmpty ? h.spokenLocally : h.spoken;
            expect(heard, allOf(contains('Online accounts'), contains(HaleyPermissionOffer.question)));
            expect(h.asked, isEmpty);
          } finally {
            HaleyPermissionOffer.instance.offer('');
            answererForTest = simulated;
            h.installHandlers();
          }
          final proof = switch (id) {
            'online.drive' => 'drive-switch-review',
            'online.youtube_account' => 'youtube-switch-review',
            _ => 'connector-switch-review',
          };
          reached.add(proof);
          rows.add('$id | $words | $proof | $proof');
          continue;
        }
        if (id == 'online.radar' || id == 'online.search') {
          final previous = SettingsService.instance.onlineAllowed;
          final simulated = answererForTest;
          var locationReads = 0;
          h.answers['com.local.haley/location.fix'] = (_) { locationReads++; return null; };
          answererForTest = null;
          h.installHandlers();
          await SettingsService.instance.setOnlineAllowed(false);
          try {
            await h.card(words);
            expect(h.spoken, allOf(contains('online features are off'), contains('Want me to turn them on?')));
            expect(h.result['launch'], isNull);
            await h.card('no', fresh: false);
            await h.screen(words);
            expect(h.spoken, allOf(contains('online features are off'), contains('Want me to turn them on?')));
            await h.screen('no', fresh: false);
            expect(locationReads, 0);
            expect(SettingsService.instance.onlineAllowed, isFalse);
            expect(HaleyInternetOffer.instance.pending, isNull);
          } finally {
            h.answers.remove('com.local.haley/location.fix');
            answererForTest = simulated;
            h.installHandlers();
            await SettingsService.instance.setOnlineAllowed(previous);
          }
          final proof = id == 'online.radar' ? 'radar-online-review' : 'lookup-online-review';
          reached.add(proof);
          rows.add('$id | $words | $proof | $proof');
          continue;
        }
        if (id == 'online.models') {
          final simulated = answererForTest;
          answererForTest = null;
          h.installHandlers();
          try {
            await verifyModelSetup(h);
          } finally {
            answererForTest = simulated;
            h.installHandlers();
          }
          settings.add(findHaleySettings('Model Vault').singleWhere(
            (entry) => entry.title == 'Model Vault',
          ));
          reached.add('model-vault-review');
          rows.add('$id | $words | model-vault-review | model-vault-foreground-handoff');
          gaps.add('$id: wake handed off to app');
          continue;
        }
        if (id == 'online.conversation') {
          // The example describes a configured conversation route. A real
          // chat turn proves selection and fallback without changing a model by voice.
          final screen = await verifyOnlineConversation(h, wake: false);
          final card = await verifyOnlineConversation(h, wake: true);
          expect(card, screen);
          reached.addAll([card, screen]);
          rows.add('$id | $words | $screen | $card');
          continue;
        }
        if (id == 'speech.variety') {
          final screen = await verifyRegisterSpeechVariety(wake: false);
          final card = await verifyRegisterSpeechVariety(wake: true);
          expect(card, screen);
          reached.addAll([card, screen]);
          rows.add('$id | $words | $screen | $card');
          continue;
        }
        final foreground = switch (id) {
          'doc.choose_resume' => (AppPage.documents, words),
          'voice.wake_setup' => (AppPage.wake, 'open wake phrase settings'),
          'sensor.spirit_level' => (AppPage.spiritLevel, words),
          'sensor.compass_display' => (AppPage.compass, words),
          _ => null,
        };
        if (foreground != null) {
          final oldHost = HaleyAppControl.instance.host;
          final host = _RegisterRouteHost();
          final standIn = answererForTest;
          try {
            HaleyAppControl.instance.host = host;
            answererForTest = null;
            h.installHandlers();
            await h.card(words, unlocked: false);
            expect(h.result['launch'], isNull, reason: id);
            expect(h.spoken, contains('Unlock'), reason: id);
            await h.card(words);
            expect(h.result['launch'], 'haley-app', reason: id);
            expect(h.result['words'], foreground.$2, reason: id);
            expect(host.opens, isEmpty, reason: id);
            expect(h.asked, isEmpty, reason: id);
            await h.screen(h.result['words'] as String);
            await h.screen(words);
            expect(host.opens, [foreground.$1, foreground.$1], reason: id);
            expect(h.asked, isEmpty, reason: id);
            shelf.addAll(haleyShelf.expand((s) => s.entries).where((e) => e.page == foreground.$1));
            reached.add('app control');
            rows.add([id, words, foreground.$1.name, 'verified foreground handoff'].join(' | '));
            continue;
          } finally {
            HaleyAppControl.instance.host = oldHost;
            HaleyHeadlessTurn.cardUnlocked = true;
            answererForTest = standIn;
            h.installHandlers();
          }
        }
        if (id == 'doc.email_draft') {
          final standIn = answererForTest;
          answererForTest = null;
          h.installHandlers();
          try {
            await h.card(words, unlocked: false);
            expect(h.result['launch'], isNull);
            expect(h.spoken.toLowerCase(), contains('unlock'));
            await verifyChartDraft(h, wake: false);
            await verifyChartDraft(h, wake: true);
            rows.add('$id | $words | reviewed-chart-email-picker | reviewed-chart-email-picker');
            reached.add('reviewed-chart-email-picker');
          } finally {
            HaleyHeadlessTurn.cardUnlocked = true;
            answererForTest = standIn;
            h.installHandlers();
          }
          continue;
        }
        if (id == 'doc.photo_chart_draft') {
          final standIn = answererForTest;
          final saved = Map.of(h.answers);
          answererForTest = null;
          h.installHandlers();
          try {
            await h.card(words, unlocked: false);
            expect(h.result['launch'], isNull);
            expect(h.spoken, contains('Unlock'));
            await h.card('what time is it');
            final turn = HaleyHeadlessTurn();
            Future<Map<String, Object?>> wake(String said) => HaleyAsk(said,
                surface: AskSurface.card, source: AskSource.ownerVoice)
                .take(() => turn.run(said));
            final offered = await wake(words);
            expect(offered['spoken'], contains('Want me to open it?'));
            expect(offered['launch'], isNull);
            expect(h.trace.where((m) => m == 'haley/document.camera'), isEmpty);
            final accepted = await wake('yes');
            expect((accepted['launch'], accepted['words']), ('haley-app', words));
            var opened = 0;
            await h.screen(accepted['words']! as String, before: () {
              const local = 'com.local.haley/embedded_chat';
              h.answers.addAll({
                '$local.beginPlanner': (_) => 31,
                '$local.endPlanner': (_) => null,
                '$local.plan': (_) => {
                  'reply': '{"action":"doc_capture","params":{},"is_complete":false}',
                  'timing': {},
                },
                'haley/document.camera': (_) {
                  opened++;
                  return {'status': 'CAMERA_PERMISSION'};
                },
              });
            });
            expect(opened, 1);
            expect(h.spoken.toLowerCase(), contains('camera permission'));
            expect(h.trace.where((m) => m == 'haley/document.reviewOriginal' ||
                m == 'haley/document.exportFile' || m.contains('.send')), isEmpty);
            rows.add('$id | $words | document-camera-refusal | document-camera-foreground-review');
            // The correct handoff does not establish the camera switch offer or a
            // chart attachment. Neither handset nor email-draft closure is implied.
            gaps.addAll(['$id: different routes',
              '$id card: switch offer unverified for Camera',
              '$id screen: switch offer unverified for Camera']);
          } finally {
            h.answers..clear()..addAll(saved);
            answererForTest = standIn;
            HaleyHeadlessTurn.cardUnlocked = true;
            h.installHandlers();
          }
          continue;
        }
        if (id == 'code.scratchpad') {
          final standIn = answererForTest;
          answererForTest = null;
          h.installHandlers();
          try {
            await h.card(words);
            expect(h.result['launch'], 'haley-app');
            expect(h.result['words'], words);
            expect(h.trace.where((x) => x.startsWith('haley/code_scratchpad.')), isEmpty);
            final screen = await h.screen(h.result['words'] as String);
            expect(screen, 'haley/code_scratchpad.available');
            rows.add('$id | $words | $screen | scratchpad-handoff');
            reached.addAll([screen, 'scratchpad-handoff']);
            gaps.addAll(['$id: different routes', '$id: wake handed off to app']);
          } finally {
            answererForTest = standIn;
            h.installHandlers();
          }
          continue;
        }
        final isChoice = id == 'phone.name_choice';
        final onlineApproval = id == 'online.turn_on';
        var approvedChecks = 0;
        Future<void> seedOnline() async {
          await SettingsService.instance.setOnlineAllowed(false);
          HaleyInternetOffer.reachabilityForTest = () async {
            approvedChecks++;
            return true;
          };
          HaleyInternetOffer.instance.offer('what time is it');
        }

        Future<String> verifyOnline(String side, int count) async {
          expect(h.spoken, contains('Online features are on'), reason: side);
          expect(HaleyInternetOffer.instance.pending, isNull, reason: side);
          expect(approvedChecks, count, reason: side);
          expect(SettingsService.instance.onlineAllowed, isTrue, reason: side);
          if (side == 'screen') {
            // The desktop-facing entry launches its retry asynchronously. Let that
            // local-only retry settle before the next register row starts.
            final until = DateTime.now().add(const Duration(seconds: 2));
            while (!h.trace.contains('op:local_clock') &&
                DateTime.now().isBefore(until)) {
              await Future<void>.delayed(const Duration(milliseconds: 5));
            }
            expect(
              h.trace,
              contains('op:local_clock'),
              reason: 'the original request retried',
            );
          }
          await SettingsService.instance.setOnlineAllowed(false);
          HaleyInternetOffer.reachabilityForTest = null;
          // This row verifies the approval itself; the time it retries varies by surface.
          return 'online-consent';
        }

        var cancelled = 0;
        void seedChoice() {
          HaleyNameMatch.instance.ask(
            'shortcut',
            'sample shortcut',
            const ['Sample One', 'Sample Two'],
            (_) async =>
                throw StateError('A declined choice must not run a shortcut.'),
            keep: false,
            onCancelled: () => cancelled++,
          );
          expect(HaleyNameMatch.instance.choices, ['Sample One', 'Sample Two']);
        }

        final allCards = id == 'media.all_cards';
        final messyTable = id == 'media.picture_board' ? RegisterMessyTable() : null;
        void seedCards() {
          haleyPictureBoard.closeAll();
          haleyPictureBoard.show(
            Uint8List.fromList([0x89, 0x50, 0x4e, 0x47, 1]),
            'Sample canoe',
          );
          haleyPictureBoard.show(
            Uint8List.fromList([0x89, 0x50, 0x4e, 0x47, 2]),
            'Sample tree',
          );
          expect(haleyPictureBoard.cards.value, hasLength(2));
        }

        final draft = id == 'doc.write';
        final edit = id == 'doc.edit_text';
        final openBudget = id == 'doc.open';
        final newSheet = id == 'sheet.new';
        final opened = <Object?>[];
        final memory = id == 'memory.recall';
        final store = memory ? await fixtureLockerMemory() : null;
        void seedMemory() => installLockerMemory(h, store!);
        void verifyMemory(String side) {
          expect(h.spoken, contains('blue sample box'), reason: side);
          expect(store!.version, 1);
        }

        final plannerSteps = <String>[], draftWrites = <Object?>[];
        void seedSheet() {
          plannerSteps.clear();
          seedNewSheet(h, plannerSteps, draftWrites);
        }

        void verifySheet(String side) {
          expect(plannerSteps, ['sheet_create'], reason: side);
          expect(h.spoken, contains('groceries.xlsx'), reason: side);
          expect(
            HaleyDocumentTools.instance.hasPendingReply,
            isTrue,
            reason: side,
          );
          expect(draftWrites, isEmpty);
          HaleyDocumentTools.endSession();
        }

        final officeCell = id == 'sheet.set_cell';
        final cellCalls = <Map>[];
        Future<void> seedCell() => seedOfficeCell(h, cellCalls);
        String verifyCell() {
          verifyOfficeCell(h, cellCalls);
          return 'office-cell-dispatch';
        }

        final pictureDescription = id == 'media.describe';
        final seen = <Uint8List>[];
        Future<void> seedPicture() => seedCapturedPhoto(h, seen);
        String verifyPicture(String side) {
          expect(seen, hasLength(1), reason: side);
          expect('${h.spoken} ${h.spokenLocally}', contains(capturedPhotoAnswer), reason: side);
          if (side == 'wake card') expect(h.result['privateRead'], isTrue);
          HaleyCaptures.instance.drop();
          haleyPictureBoard.closeAll();
          return 'shared-picture-description';
        }

        final webReader = id == 'online.read_page';
        final pageRead = <Object?>[];
        void seedWeb() => seedWebReader(h, pageRead);
        String verifyWeb(String side) {
          expect(pageRead, [containsPair('text', 'The train museum opens at ten.')], reason: side);
          expect(h.spoken, contains('Reading the screen'), reason: side);
          return 'local-screen-reader';
        }

        final bookReader = id == 'media.read_book';
        final bookRead = <Object?>[];
        Future<void> seedBook() => seedBookReader(h, bookRead);
        String verifyBook(String side) {
          verifyBookReader(h, bookRead, side);
          return 'native-book-reader';
        }

        final providers = id == 'online.provider_keys' ? RegisterProviderSetup() : null;
        final telegram = id == 'online.telegram' ? RegisterTelegramFixture() : null;
        final gmail = id == 'online.mail_account' ? RegisterGmailFixture() : null;
        final permissions = id == 'phone.permission' ? RegisterPermissionFixture() : null;
        final codeUndo = id == 'code.web_history';
        final code = id == 'code.web_edit' || codeUndo
            ? RegisterCodeFixture(
                await Directory.systemTemp.createTemp('haley-register-code'),
                undo: codeUndo,
              )
            : null;
        if (code != null) {
          addTearDown(() async {
            code.voice.view.dispose();
            await code.root.delete(recursive: true);
          });
        }
        var codeSide = 'wake';
        final receipt = id == 'doc.chart_from_photo' ? RegisterReceiptFixture() : null;
        final batchRename = id == 'doc.batch_files';
        final fileDelete = id == 'file.delete';
        final folderReview = id == 'doc.folder_ops' || batchRename || fileDelete;
        final folderWrites = <Object?>[];
        final folderPlan = <String>[];
        void seedFolder() => seedFolderReview(h, folderWrites, folderPlan, batch: batchRename, delete: fileDelete);
        String verifyFolder(String side) {
          verifyFolderReview(h, folderWrites, folderPlan, side, batch: batchRename, delete: fileDelete);
          return fileDelete ? 'folder-delete-review' : 'folder-rename-review';
        }

        final codeWriting = id == 'code.write';
        final plainChat = id == 'talk.chat' || codeWriting;
        final expectedChat = codeWriting ? codeWritingAnswer : plainAnswer;
        final chatCalls = <String>[];
        void seedChat() {
          chatCalls.clear();
          seedPlainChat(h, chatCalls, reply: expectedChat);
        }

        String verifyChat(String reply, String side) {
          expect(reply, expectedChat, reason: side);
          expect(chatCalls, [contains(words)], reason: side);
          if (codeWriting) {
            expect(h.trace.where((call) => call.startsWith('haley/files.')), isEmpty, reason: side);
            return 'offline-code-text';
          }
          return 'offline-chat';
        }

        final hasFixture = draft || edit || openBudget || memory || newSheet ||
            plainChat || officeCell || pictureDescription || webReader || bookReader || folderReview || receipt != null;
        final savedAnswers = hasFixture ? Map.of(h.answers) : null;
        void seedOpen() {
          opened.clear();
          seedBudgetOpen(h, opened);
        }

        void verifyOpen(String side) {
          expect(opened, hasLength(1), reason: side);
          expect(
            opened.single,
            allOf(containsPair('name', 'Budget.csv'), containsPair('openKey', 'a' * 64)),
            reason: side,
          );
          expect(
            HaleyDocumentWorkspace.instance.source?.name,
            'Budget.csv',
            reason: side,
          );
        }

        void seedDraft() {
          plannerSteps.clear();
          seedPlantDraft(h, steps: plannerSteps, writes: draftWrites);
        }

        Future<void> seedEdit() async {
          plannerSteps.clear();
          await seedTextEdit(h, plannerSteps);
        }

        void verifyEdit(String side) {
          expect(plannerSteps, contains('doc_edit_text'), reason: side);
          expect(
            HaleyDocumentWorkspace.instance.text,
            'The appointment is Tuesday.',
            reason: side,
          );
          expect(
            h.trace,
            isNot(contains('haley/files.createFile')),
            reason: side,
          );
        }

        void verifyDraft(String side) {
          expect(plannerSteps, contains('doc_write'), reason: side);
          expect(h.spoken, contains('Shall I save'), reason: side);
          expect(
            HaleyDocumentWorkspace.instance.text,
            contains('Water only when'),
            reason: side,
          );
          expect(
            draftWrites,
            isEmpty,
            reason: '$side has not received save approval',
          );
        }

        final before = isChoice
            ? seedChoice
            : allCards
            ? seedCards
            : messyTable != null
            ? messyTable.seed
            : draft
            ? seedDraft
            : edit
            ? seedEdit
            : openBudget
            ? seedOpen
            : newSheet
            ? seedSheet
            : plainChat
            ? seedChat
            : officeCell
            ? seedCell
            : pictureDescription
            ? seedPicture
            : webReader
            ? seedWeb
            : bookReader
            ? seedBook
            : folderReview
            ? seedFolder
            : receipt != null
            ? () => receipt.seed(h)
            : code != null
            ? () => code.seed(h, codeSide)
            : permissions != null
            ? () => permissions.seed(h)
            : gmail != null
            ? () => gmail.seed(h)
            : telegram != null
            ? telegram.seed
            : providers != null
            ? providers.seed
            : memory
            ? seedMemory
            : onlineApproval
            ? seedOnline
            : null;
        var card = outcome(
          h,
          skill,
          await h.card(
            words,
            before: before,
            panelCards: allCards
                ? [
                    {'key': 'fixture-sound', 'kind': 'sound'},
                  ]
                : messyTable != null
                ? picturePanelFixture
                : null,
          ),
        );
        if (messyTable != null) card = messyTable.verify(h, wake: true);
        if (allCards) {
          expect(
            haleyPictureBoard.cards.value,
            isEmpty,
            reason: 'wake host closes the picture cards',
          );
          expect(
            h.result['panel'],
            contains(containsPair('key', 'fixture-sound')),
          );
        }
        if (isChoice) {
          expect(cancelled, 1, reason: 'wake card cancels the real choice');
          expect(HaleyNameMatch.instance.waiting, false);
        }
        if (onlineApproval) card = await verifyOnline('wake card', 1);
        var cardReply = h.spoken;
        if (plainChat) {
          // A consult can answer directly. Plain turns with no candidate
          // still use the full-answer fallback that Native Home invokes.
          if (h.result['handled'] != true) {
            cardReply = await HaleyHeadlessTurn.answerInPlace(words) ?? '';
          }
          card = verifyChat(cardReply, 'wake card');
        }
        if (draft) verifyDraft('wake card');
        if (edit) verifyEdit('wake card');
        if (openBudget) verifyOpen('wake card');
        if (newSheet) verifySheet('wake card');
        if (officeCell) card = verifyCell();
        if (pictureDescription) card = verifyPicture('wake card');
        if (webReader) card = verifyWeb('wake card');
        if (bookReader) card = verifyBook('wake card');
        if (folderReview) card = verifyFolder('wake card');
        if (receipt != null) card = await receipt.verify('wake card');
        if (code != null) {
          card = await code.verify(h, 'wake card');
          codeSide = 'screen';
        }
        if (permissions != null) card = permissions.verify(h, wake: true);
        if (gmail != null) card = gmail.verify(h, wake: true);
        if (telegram != null) card = telegram.verify(h, wake: true);
        if (providers != null) card = providers.verify(h, wake: true);
        if (memory) verifyMemory('wake card');
        final launch = h.result['launch'];
        if (RegExp(
          r'\bjarvis\b',
          caseSensitive: false,
        ).hasMatch('${h.result['display'] ?? ''} ${h.result['title'] ?? ''}'))
          gaps.add('$id: legacy name');
        final screenRoute = await h.screen(words, before: before);
        if (const {
          'online.accounts',
          'online.drive',
          'online.youtube_account',
          'online.connectors',
        }.contains(id)) {
          // Account safety replies are spoken privately; the screen's public transcript is
          // intentionally blank. This fixture contains no account or tokens.
          expect(h.spoken, isEmpty);
          expect(
            h.spokenLocally,
            anyOf(
              contains('Online accounts'),
              contains('Online features are off'),
            ),
          );
          h.spoken = h.spokenLocally;
        }
        final screen = onlineApproval
            ? await verifyOnline('screen', 2)
            : plainChat
            ? verifyChat(h.spoken, 'screen')
            : officeCell
            ? verifyCell()
            : pictureDescription
            ? verifyPicture('screen')
            : webReader
            ? verifyWeb('screen')
            : bookReader
            ? verifyBook('screen')
            : folderReview
            ? verifyFolder('screen')
            : receipt != null
            ? await receipt.verify('screen')
            : code != null
            ? await code.verify(h, 'screen')
            : permissions != null
            ? permissions.verify(h, wake: false)
            : gmail != null
            ? gmail.verify(h, wake: false)
            : telegram != null
            ? telegram.verify(h, wake: false)
            : providers != null
            ? providers.verify(h, wake: false)
            : messyTable != null
            ? messyTable.verify(h, wake: false)
            : outcome(h, skill, screenRoute);
        if (allCards)
          expect(
            haleyPictureBoard.cards.value,
            isEmpty,
            reason: 'screen closes the picture cards',
          );
        if (isChoice) {
          expect(cancelled, 2, reason: 'Haley screen cancels the real choice');
          expect(HaleyNameMatch.instance.waiting, false);
        }
        final screenReply = h.spoken;
        if (draft) verifyDraft('screen');
        if (edit) verifyEdit('screen');
        if (openBudget) verifyOpen('screen');
        if (newSheet) verifySheet('screen');
        if (memory) {
          verifyMemory('screen');
          HaleyMemory.instance.resetForTest();
        }
        if (officeCell) await HaleyDocumentWorkspace.instance.close();
        if (hasFixture) {
          h.answers
            ..clear()
            ..addAll(savedAnswers!);
          if (bookReader) await HaleyReadAloud.instance.refresh();
        }
        if (id == 'media.picture') {
          const probe = 'com.local.haley/generated_images.available';
          expect([screen, card], [probe, probe]);
          expect(screenReply, contains('Pictures in Model selection'));
          expect(cardReply, screenReply);
        }
        if (id == 'media.sound') {
          const probe = 'com.local.haley/generated_audio.available';
          expect([screen, card], [probe, probe]);
          expect(screenReply, contains('Sounds in Model selection'));
          expect(cardReply, screenReply);
        }
        if (id == 'media.music') {
          const probe = 'com.local.haley/generated_audio.songAvailable';
          expect([screen, card], [probe, probe]);
          expect(screenReply, contains('Songs are not included'));
          expect(cardReply, screenReply);
        }
        rows.add('$id | $words | $screen | $card');
        if (card != screen) gaps.add('$id: different routes');
        if ([card, screen].any(
          (route) =>
              route == 'unhandled' ||
              route.endsWith('Exception') ||
              route.endsWith('Error'),
        ))
          gaps.add('$id: no verified handler');
        if (launch == 'haley-app') gaps.add('$id: wake handed off to app');
        for (final reply in [cardReply, screenReply]) {
          if (RegExp(r'\bjarvis\b', caseSensitive: false).hasMatch(reply))
            gaps.add('$id: legacy name');
        }
        reached.addAll([card, screen]);
        // This setting is a timed choice, not a page title that can be opened by
        // removing "open" from the example. Count its observed both-way route.
        if (screen == 'own_settings' && card == screen &&
            words == 'set the automatic listening time to 3 seconds') {
          settings.addAll(haleySettings.where(
            (entry) => entry.title == 'Keep listening after a reply',
          ));
        }
        if (HaleyHeadlessTurn.privateWords(words) ||
            RegExp(r'^(files|memory)\.').hasMatch(id)) {
          await h.card(words, unlocked: false);
          if (!h.spoken.toLowerCase().contains('unlock'))
            gaps.add('$id: unlock reply missing');
          HaleyHeadlessTurn.cardUnlocked = true;
        }
        for (final example in skill.say) {
          for (final section in haleyShelf) {
            for (final entry in section.entries) {
              if (entry.say?.toLowerCase() == example.toLowerCase() ||
                  (entry.page != null &&
                      entry.page!.words.contains(
                        example.toLowerCase().replaceFirst(
                          RegExp(r'^(open|show) (my |the )?'),
                          '',
                        ),
                      )))
                shelf.add(entry);
            }
          }
          final title = example.replaceFirst(
            RegExp(r'^(open|show|go to) (my |the )?', caseSensitive: false),
            '',
          );
          for (final entry in findHaleySettings(title)) {
            if (entry.title.toLowerCase() == title.toLowerCase())
              settings.add(entry);
          }
        }
      }
      // Empty preferences and denied phone grants, real handlers on both surfaces.
      answererForTest = null;
      h.installHandlers();
      h.answers['haley/files.access'] = (_) => {
        'allFiles': false,
        'locked': false,
        'trees': [],
      };
      h.answers['haley/voice_apps.open'] = (_) => null;
      // HaleyCircleBridge's own words with Screen Control off.
      h.answers['haley/circle.open'] = (_) => {
        'ok': false,
        'status': 'OFF',
        'message': 'Turn on Haley Screen Control in Permissions to circle something on your screen.',
      };
      expect(SettingsService.instance.onlineAllowed, isFalse);
      HaleyJobQueue.sharedForTest = h.queue;
      try {
        sources.clear();
        await h.card(book.singleWhere((s) => s.id == 'files.export').say.first);
      } finally {
        HaleyJobQueue.sharedForTest = null;
      }
      // The first blocked switch is actionable. Compound setup notes are
      // not switch names. Probe real handlers with empty grants on each side.
      h.answers['com.privateagent/accessibility.isServiceEnabled'] = (_) => false;
      h.answers['haley/media.button'] = (_) => {'status': 'NEEDS_ACCESS'};
      h.answers['haley/media.setSleepTimer'] = (_) => {'status': 'NEEDS_ACCESS'};
      HaleyStandardCommands.placeRemindersForTest = HaleyPlaceReminders(
        places: () async => [{'name': 'Home', 'lat': 1.5, 'lon': 2.5}],
        arm: (_) async => 'needs_location',
      );
      addTearDown(() => HaleyStandardCommands.placeRemindersForTest = null);
      const denied = {
        'phone.media_modes': 'notification access',
        'phone.media_sleep_timer': 'notification access',
        'plan.place_reminder': 'precise location',
        'phone.messages': 'Notification access',
        'phone.email': 'Notification access',
        'phone.bubble': 'Display over other apps',
        'media.read_aloud': 'Haley Screen Control',
        'media.screen_look': 'Haley Screen Control',
        'phone.screenshot': 'Haley Screen Control',
        'screen.circle': 'Haley Screen Control',
        'phone.digest': 'Notification digest',
        'phone.notifications': 'Notification digest',
        'near.devices': 'Devices on my home network',
        'media.photo_search': 'Photo search',
        'file.space': 'all-files access',
      };
      // The default Home switch is on. Give the refusal test a real off state.
      final homeWasOn = SettingsService.instance.smartHomeEnabled;
      await SettingsService.instance.setSmartHomeEnabled(false);
      addTearDown(() => SettingsService.instance.setSmartHomeEnabled(homeWasOn));
      expect(book.map((s) => s.id), containsAll(denied.keys));
      for (final skill in book.where((s) => s.needs.isNotEmpty || !s.offline)) {
        final id = skill.id;
        if (id == 'online.radar' || id == 'online.search') {
          expect(reached, contains(id == 'online.radar' ? 'radar-online-review' : 'lookup-online-review'));
          continue;
        }
        if (id == 'online.telegram') {
          // Pairing starts with local Settings. The account and its token are
          // never changed by this request, even when the app is offline.
          final reg = RegisterTelegramFixture();
          final wasOnline = SettingsService.instance.onlineAllowed;
          await SettingsService.instance.setOnlineAllowed(false);
          try {
            reg.seed();
            await h.card(skill.say.first);
            expect(reg.verify(h, wake: true), 'telegram-setup-handoff');
            reg.seed();
            await h.screen(skill.say.first);
            expect(reg.verify(h, wake: false), 'telegram-setup-handoff');
            expect(SettingsService.instance.onlineAllowed, isFalse);
            expect(HaleyInternetOffer.instance.pending, isNull);
          } finally {
            await SettingsService.instance.setOnlineAllowed(wasOnline);
          }
          continue;
        }
        if (id == 'doc.edit_text') {
          await verifyEditedDocumentCopyPermission(h, wake: false);
          await verifyEditedDocumentCopyPermission(h, wake: true);
          continue;
        }
        if (id == 'file.delete') {
          await verifyFileDeleteReview(h, wake: false, state: 'READ_ONLY');
          await verifyFileDeleteReview(h, wake: true, state: 'REVOKED');
          continue;
        }
        if (id == 'doc.write') {
          await verifyDraftFolderOffer(h, wake: false, status: 'FOLDER_REQUIRED');
          await verifyDraftFolderOffer(h, wake: true, status: 'REVOKED');
          continue;
        }
        if (id == 'doc.translate_pdf') {
          await verifyTranslatePdfRoute(h, wake: false, status: 'FOLDER_REQUIRED');
          await verifyTranslatePdfRoute(h, wake: true, status: 'REVOKED');
          continue;
        }
        if (id == 'doc.save_copy') {
          await verifySaveCopyRoute(h, wake: false, state: 'FOLDER_REQUIRED');
          await verifySaveCopyRoute(h, wake: true, state: 'REVOKED');
          continue;
        }
        if (id == 'doc.read') {
          // Reading an already opened local page does not require a folder grant.
          // With no page selected, the same route asks for a source, not a switch.
          for (final wake in [false, true]) {
            for (final opened in [false, true]) {
              await verifyDocumentReader(h, wake: wake, opened: opened);
            }
          }
          continue;
        }
        if (id == 'doc.list' || id == 'doc.open') {
          final request = id == 'doc.list'
              ? 'list documents in my approved folder'
              : 'open the budget spreadsheet';
          await verifyDocumentReadApproval(h, wake: false, request: request, status: 'FOLDER_REQUIRED');
          await verifyDocumentReadApproval(h, wake: true, request: request, status: 'REVOKED');
          continue;
        }
        if (id == 'doc.folder_ops') {
          await verifyWriteFolderPermission(h, wake: false, denial: 'READ_ONLY', single: true);
          await verifyWriteFolderPermission(h, wake: true, denial: 'REVOKED', single: true);
          continue;
        }
        if (id == 'doc.batch_files') {
          await verifyWriteFolderPermission(h, wake: false, denial: 'READ_ONLY');
          await verifyWriteFolderPermission(h, wake: true, denial: 'REVOKED');
          continue;
        }
        if (id == 'doc.chart_from_photo') {
          // Reading and reviewing a chart does not need a writable folder.
          // Its explicit save is the conditional branch that requires it.
          await verifyChartFolderPermission(h, wake: false);
          await verifyChartFolderPermission(h, wake: true);
          continue;
        }
        if (const {'camera.live_look', 'camera.live_translate', 'camera.live_capture', 'doc.capture', 'phone.camera_shot'}.contains(id)) {
          final previousOpen = h.answers['haley/live_camera.open'];
          final previousStatus = h.answers['haley/live_camera.status'];
          var attempts = 0;
          h.answers['haley/live_camera.open'] = (_) {
            attempts++;
            return {'ok': false, 'status': 'CAMERA_PERMISSION'};
          };
          h.answers['haley/live_camera.status'] = (_) => {'ok': false};
          try {
            for (final wake in [false, true]) {
              if (wake) { await h.card(skill.say.first); } else { await h.screen(skill.say.first); }
              expect(h.spoken, allOf(contains('Camera permission is off'), contains(HaleyPermissionOffer.question)));
              expect(h.result['launch'], isNull);
              expect(h.asked, isEmpty);
              expect(h.trace.where((name) => name.startsWith('haley/live_camera.') &&
                  !name.endsWith('.open') && !name.endsWith('.status')), isEmpty);
            }
            expect(attempts, 2);
          } finally {
            if (previousOpen == null) { h.answers.remove('haley/live_camera.open'); }
            else { h.answers['haley/live_camera.open'] = previousOpen; }
            if (previousStatus == null) { h.answers.remove('haley/live_camera.status'); }
            else { h.answers['haley/live_camera.status'] = previousStatus; }
            HaleyPermissionOffer.instance.offer('');
          }
          continue;
        }
        if (id == 'online.turn_on') {
          // This example answers a pending offer. Without one it cannot
          // enable Online; the exact wake/app approval fixture above
          // verifies the authorized branch and the one retry.
          expect(reached, contains('online-consent'));
          final settings = SettingsService.instance;
          final previous = settings.onlineAllowed;
          await settings.setOnlineAllowed(false);
          try {
            await h.card(skill.say.first);
            expect(settings.onlineAllowed, isFalse);
            await h.screen(skill.say.first);
            expect(settings.onlineAllowed, isFalse);
            expect(HaleyInternetOffer.instance.pending, isNull);
          } finally {
            await settings.setOnlineAllowed(previous);
          }
          continue;
        }
        if (id == 'online.tools') {
          // This is a configured operating mode, not a command to change
          // permissions. The planner fixture checks Online-off fallback on both surfaces.
          expect(reached, contains('configured-tool-planner-fallback'));
          continue;
        }
        if (id == 'online.provider_keys') {
          // Credential entry is an unlocked foreground Settings review, not
          // a request to turn Online on or contact a model provider.
          final reg = RegisterProviderSetup();
          final wasOnline = SettingsService.instance.onlineAllowed;
          await SettingsService.instance.setOnlineAllowed(false);
          try {
            reg.seed();
            await h.card(skill.say.first);
            expect(reg.verify(h, wake: true), 'provider-settings-handoff');
            reg.seed();
            await h.screen(skill.say.first);
            expect(reg.verify(h, wake: false), 'provider-settings-handoff');
            expect(SettingsService.instance.onlineAllowed, isFalse);
            expect(HaleyInternetOffer.instance.pending, isNull);
          } finally {
            await SettingsService.instance.setOnlineAllowed(wasOnline);
          }
          continue;
        }
        if (id == 'online.models') {
          // Exact replay already verified the offline refusal and no download.
          expect(reached, contains('model-vault-review'));
          continue;
        }
        if (id == 'online.conversation') {
          // Configuration is not a request to switch Online on. The real
          // chat fixture above already disables Online on both surfaces and
          // requires on-device fallback with zero additional provider calls.
          expect(reached, contains('configured-online-chat'));
          continue;
        }
        final words = skill.say.first;
        await h.card(words);
        final card = h.spoken;
        await h.screen(words);
        for (final side in {'card': card, 'screen': h.spoken}.entries) {
          final reply = side.value;
          if (id == 'media.describe') {
            // Missing local input is not an OS grant and must not offer one.
            expect(reply.toLowerCase(), contains('choose a picture first'), reason: side.key);
            expect(reply, isNot(contains(HaleyPermissionOffer.question)), reason: side.key);
          } else if (id == 'online.read_page') {
            final heard = side.key == 'screen' && reply.isEmpty ? h.spokenLocally : reply;
            expect(heard, allOf(contains('Screen Control is off'), contains(HaleyPermissionOffer.question)), reason: side.key);
          } else if (id == 'online.home') {
            // A local-home command is not a request to enable internet access.
            expect(reply, allOf(contains('Smart home is off'), isNot(contains('turn them on?'))),
                reason: side.key);
            expect(h.trace, isNot(contains('haley/local_network.request')));
          } else if (id == 'online.form') {
            // Form review is local; disabled Screen Control must not read raw data.
            final heard = side.key == 'screen' && reply.isEmpty ? h.spokenLocally : reply;
            expect(heard, allOf(contains('Turn on Haley Screen Control'), isNot(contains('turn them on?'))),
                reason: side.key);
            expect(h.trace, isNot(contains('com.privateagent/accessibility.dumpScreen')));
            expect(h.trace, isNot(contains('com.privateagent/accessibility.typeText')));
          } else if (id == 'online.browse') {
            // The example hands an explicit address to Android, not an
            // internet fetch by Haley. An Online offer here is a bug.
            expect(reply, contains('wikipedia.org in your browser'), reason: side.key);
            expect(reply, isNot(contains('turn them on?')), reason: side.key);
          } else if ((id == 'online.accounts' || id == 'online.connectors' || id == 'online.drive' || id == 'online.mail_account' || id == 'online.youtube_account')) {
            // Account switches stay off until the owner changes them in Settings.
            // The app may speak this private refusal without a transcript entry.
            final heard = side.key == 'screen' && reply.isEmpty ? h.spokenLocally : reply;
            expect(heard, allOf(contains('Online accounts'), contains(HaleyPermissionOffer.question)),
                reason: side.key);
            expect(heard, isNot(contains('Want me to turn them on?')), reason: side.key);
          } else if (!skill.offline) {
            if (!reply.toLowerCase().contains('online') ||
                !reply.contains('Want me to turn them on?')) {
              gaps.add('$id ${side.key}: online offer missing');
            }
          } else if (!reply.contains(HaleyPermissionOffer.question) ||
              !reply.toLowerCase().contains((denied[id] ?? skill.needs).toLowerCase())) {
            gaps.add(
              '$id ${side.key}: switch offer unverified for ${skill.needs}',
            );
          }
        }
      }
      for (final name
          in handlers.map((a) => a.answerer.name).toSet().difference(reached)) {
        gaps.add('answerer: $name has no observed skill');
      }
      for (final section in haleyShelf) {
        for (final e in section.entries.where((e) => !shelf.contains(e))) {
          gaps.add('shelf: ${section.id}/${e.title} has no verified example');
        }
      }
      for (final e in haleySettings.where((e) => !settings.contains(e))) {
        gaps.add('setting: ${e.place.name}/${e.title} has no verified example');
      }
      for (final key in HaleyFiling.instance.sources.keys.where(
        (k) => !sources.contains(k),
      )) {
        gaps.add('filing: $key has no observed skill');
      }
      for (final base in ['lib', 'android/app/src']) {
        for (final file in Directory(
          base,
        ).listSync(recursive: true, followLinks: false).whereType<File>()) {
          final name = file.uri.pathSegments.last;
          if (!RegExp(r'\.(dart|kt|java)$').hasMatch(name) ||
              const {
                'haley_library.dart',
                'haley_filing.dart',
                'haley_files.dart',
                'HaleyFiles.kt',
                'FileWorkspace.kt',
                // Reviewed Dec 30: the owner's Save diagnostics writes one text file to Downloads, after a confirm.
                'HaleyDiagnosticsSave.kt',
              }.contains(name))
            continue;
          final source = file.readAsStringSync();
          if (RegExp(
                r'getExternalStorage(?:Public)?Directory|/storage/emulated/0|Documents/Haley',
              ).hasMatch(source) &&
              RegExp(
                r'\.(writeAsBytes|writeAsString|openWrite|writeBytes|writeText|outputStream|copyTo|createNewFile)\s*\(|FileOutputStream\(',
              ).hasMatch(source)) {
            gaps.add(
              'storage: $name references shared storage and writes files, review destination',
            );
          }
        }
      }
      final file = File('test/coverage/register.txt');
      final sorted = gaps.toList()..sort();
      final baseline = file.existsSync() ? file.readAsLinesSync() : <String>[];
      final prior = {
        for (final line in baseline)
          if (line.startsWith('! ')) line.substring(13): line,
      };
      final added = gaps.difference(prior.keys.toSet());
      if (Platform.environment['HALEY_WRITE'] == '1' &&
          (baseline.isEmpty || added.isEmpty)) {
        file.writeAsStringSync(
          [
                ...rows,
                for (final gap in sorted) prior[gap] ?? '! 2026-12-13 $gap',
              ].join('\n') +
              '\n',
        );
      }
      if (baseline.isNotEmpty)
        expect(added, isEmpty, reason: 'New feature gaps');
      final saved = file.readAsLinesSync();
      final priorRows = saved.where((s) => !s.startsWith('! ')).toSet();
      expect(
        saved.where((s) => !s.startsWith('! ')),
        rows,
        reason: rows.where((row) => !priorRows.contains(row)).join(' | '),
      );
      expect(
        saved.where((s) => s.startsWith('! ')).map((s) => s.substring(13)),
        sorted,
      );
      for (final line in saved.where((s) => s.startsWith('! '))) {
        expect(line, matches(RegExp(r'^! \d{4}-\d\d-\d\d .+: .+')));
      }
    },
    timeout: const Timeout(Duration(minutes: 30)),
  );
}
