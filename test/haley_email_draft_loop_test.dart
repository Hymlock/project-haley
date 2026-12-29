// Item 4, from the phone (aaf304a, over Home, tools on): right after "write a short
// document about ...", "draft an email to sam@example.com saying this is a test" went into about
// ten chat-model (planner) calls and then left HaleyAnswerActivity up.
//
// Cause: with a document open (HaleyDocumentWorkspace.source set), HaleyDocumentTools.routesGoal
// took any turn holding the word "email" as a document goal, so HaleyHeadlessTurn.run handed it
// to TaskExecutor's offline planner. The planner has no plain-email action (doc_draft only
// attaches an open photo or PDF page), so it tried step after step until a guard or maxSteps
// stopped it, while the card held Haley's see-through screen for the whole turn.
//
// Real classes; only the native bridges (offline model, folder) are stood in for. The planner
// stand-in does what a small model does with no email tool: it invents one, a new try each step.
import 'dart:convert';

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:private_agent/services/haley_artifact_store.dart';
import 'package:private_agent/services/haley_document_tools.dart';
import 'package:private_agent/services/haley_document_workspace.dart';
import 'package:private_agent/services/haley_headless_turn.dart';
import 'package:shared_preferences/shared_preferences.dart';

const _model = MethodChannel('com.local.haley/embedded_chat');
const _folder = MethodChannel('com.local.haley/folder_access');
const _said = 'draft an email to sam@example.com saying this is a test';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  final messenger = TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
  late List<String> modelCalls;
  var plans = 0;

  setUp(() {
    SharedPreferences.setMockInitialValues({'agent_step_delay_ms': 0});
    modelCalls = [];
    plans = 0;
    HaleyHeadlessTurn.askForTest = (prompt) async {
      modelCalls.add('ask');
      return 'NONE';
    };
    HaleyHeadlessTurn.restateForTest = (s, p) async {
      modelCalls.add('restate');
      return 'REQUEST: draft an email with this document to sam@example.com';
    };
    messenger.setMockMethodCallHandler(_model, (call) async {
      modelCalls.add(call.method);
      switch (call.method) {
        case 'beginPlanner':
          return 7;
        case 'endPlanner':
          return null;
        case 'plan':
          plans++;
          return {
            'reply': jsonEncode({
              'action': 'send_email',
              'params': {'to': 'sam@example.com', 'body': 'this is a test', 'try': plans},
            }),
            'timing': {},
          };
        case 'chat':
          return 'Sure.';
      }
      return null;
    });
    messenger.setMockMethodCallHandler(_folder, (call) async => {'status': 'OK', 'tree': 'content://tree/haley'});
    // The document from the turn before is still open.
    HaleyDocumentWorkspace.instance.source = const ArtifactSource(kind: 'new', name: 'Houseplant Care');
  });

  tearDown(() {
    HaleyDocumentWorkspace.instance.source = null;
    HaleyHeadlessTurn.askForTest = null;
    HaleyHeadlessTurn.restateForTest = null;
    messenger.setMockMethodCallHandler(_model, null);
    messenger.setMockMethodCallHandler(_folder, null);
  });

  test('a plain email is not a document goal, even with a document open', () {
    expect(HaleyDocumentTools.instance.routesGoal(_said), isFalse);
    expect(HaleyDocumentTools.instance.routesGoal('Draft an email to sam at example dot com saying this is a test.'), isFalse);
    // The document's own email ("email this document to ...") still is.
    expect(HaleyDocumentTools.instance.routesGoal('email this document to sam@example.com'), isTrue);
  });

  test('from the card: one answer, no planner and no model, and the mail composer opens', () async {
    // Message drafts from the card need an unlocked phone.
    HaleyHeadlessTurn.cardUnlocked = true;
    addTearDown(() => HaleyHeadlessTurn.cardUnlocked = false);
    final turn = HaleyHeadlessTurn(now: () => '6:30 AM', announce: (_) {}, pendingJobs: (_) async {});
    final out = await turn.run(_said);
    expect(plans, 0, reason: 'the offline planner never runs for a plain email (it looped $plans times)');
    expect(modelCalls, isEmpty, reason: 'no model at all: the owner\'s words are the email');
    expect(out['handled'], isTrue);
    // The card no longer reads the recipient aloud; the composer has it.
    expect(out['spoken'], isNot(contains('sam@example.com')));
    expect(out['spoken'], contains('Nothing was sent'));
    expect(out['launch'], 'mailto:sam@example.com?body=This%20is%20a%20test');
  });
}