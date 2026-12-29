import 'dart:convert';

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:private_agent/models/task_history_entry.dart';
import 'package:private_agent/services/ai_service.dart';
import 'package:private_agent/services/haley_document_workspace.dart';
import 'package:private_agent/services/settings_service.dart';
import 'package:private_agent/services/task_executor.dart';
import 'package:shared_preferences/shared_preferences.dart';

void main() {
  final messenger =
      TestWidgetsFlutterBinding.ensureInitialized().defaultBinaryMessenger;
  test(
    'screen-enabled document task never sends an unrelated open document to online planning',
    () async {
      final online = <String>[];
      final local = <Object?>[];
      var strayRead = 0;
      var wrongFirstStep = false;
      final mockOnly = MockClient((request) async {
        online.add(request.body);
        return http.Response(
          jsonEncode({
            'choices': [
              {
                'message': {'content': '{"action":"doc_read","params":{}}'},
              },
            ],
          }),
          200,
        );
      });
      addTearDown(mockOnly.close);
      await http.runWithClient(() async {
        SharedPreferences.setMockInitialValues({});
        for (final channel in [
          'haley/secrets',
          'com.privateagent/accessibility',
          'com.local.haley/embedded_chat',
          'haley/files',
          'haley/document',
        ]) {
          addTearDown(
            () => messenger.setMockMethodCallHandler(
              MethodChannel(channel),
              null,
            ),
          );
        }
        messenger.setMockMethodCallHandler(
          const MethodChannel('haley/secrets'),
          (call) async => call.method == 'get' ? null : true,
        );
        final settings = SettingsService.instance;
        await settings.init();
        await settings.setProvider('openrouter');
        await settings.setBaseUrl('https://api.example.test/v1');
        await settings.setModel('fictional-planner');
        await settings.setApiKey('fixture-only-key');
        await settings.setOnlineAllowed(true);
        await settings.setLocalFirstPrivacyMode(false);
        await settings.setSkillsEnabled(false);
        expect(AiService.instance.cloudModelAvailable, isTrue);
        messenger.setMockMethodCallHandler(
          const MethodChannel('com.privateagent/accessibility'),
          (call) async => switch (call.method) {
            'isServiceEnabled' => true,
            'dumpScreen' => [
              {'text': 'Fixture home screen', 'isEnabled': true, 'index': 1},
            ],
            _ => null,
          },
        );
        messenger.setMockMethodCallHandler(const MethodChannel('haley/files'), (
          call,
        ) async {
          if (call.method == 'listSelectedFolder')
            throw PlatformException(code: 'REVOKED');
          return null;
        });
        messenger.setMockMethodCallHandler(
          const MethodChannel('com.local.haley/embedded_chat'),
          (call) async {
            if (call.method == 'beginPlanner') return 7;
            if (call.method == 'plan') {
              local.add(call.arguments);
              return {
                'reply': wrongFirstStep
                    ? '{"action":"doc_read","params":{}}'
                    : '{"action":"doc_open","params":{"name":"Budget.xlsx","type":"spreadsheet"}}',
                'timing': {},
              };
            }
            return null;
          },
        );
        messenger.setMockMethodCallHandler(
          const MethodChannel('haley/document'),
          (call) async {
            if (call.method == 'read') strayRead++;
            return null;
          },
        );
        final doc = HaleyDocumentWorkspace.instance;
        addTearDown(doc.close);
        await doc.newDocument(
          'Unrelated private sample',
          'Never use this unrelated draft in the budget request.',
        );
        final executor = TaskExecutor.instance;
        await executor.executeTask('open the budget spreadsheet', quiet: true);
        expect(
          online,
          isEmpty,
          reason:
              'the fake remote planner must never receive this document task or workspace state',
        );
        expect(local, hasLength(1));
        expect(
          local.single.toString(),
          isNot(contains('Never use this unrelated draft')),
        );
        expect(executor.ownerPrompt, contains('Permissions'));

        wrongFirstStep = true;
        expect(
          await executor.executeTask(
            'open the budget spreadsheet',
            quiet: true,
          ),
          TaskStatus.waitingForOwner,
        );
        expect(executor.ownerPrompt, contains('No other document was read'));
        expect(strayRead, 0);
        expect(online, isEmpty);

        // The ordinary screen task still reaches its fake planner, but that
        // request does not contain the workspace or grant document authority.
        online.clear();
        final status = await executor.executeTask(
          'go to the blue menu',
          quiet: true,
        );
        expect(status, TaskStatus.waitingForOwner);
        expect(online, hasLength(1));
        expect(online.single, contains('Fixture home screen'));
        expect(online.single, isNot(contains('Unrelated private sample')));
        expect(
          online.single,
          isNot(contains('Never use this unrelated draft')),
        );
        expect(online.single, isNot(contains('doc_read')));
        expect(strayRead, 0);
        expect(executor.ownerPrompt, contains('document action separately'));
      }, () => mockOnly);
    },
  );
}
