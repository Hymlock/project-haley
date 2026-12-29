import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:private_agent/services/haley_document_workspace.dart';
import 'support/haley_both_ways.dart';
import 'support/haley_register_document_fixtures.dart';

void main() {
  final binding = TestWidgetsFlutterBinding.ensureInitialized();
  final messenger =
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
  const folder = MethodChannel('test/exact-approved-folder');
  const document = MethodChannel('test/exact-approved-document');
  const office = MethodChannel('test/exact-approved-office');
  final key = 'a' * 64;
  for (final wake in [false, true]) {
    test(
      'app or wake does not retry with a replacement read after refusal: $wake',
      () async {
        final h = await HaleyBothWays.start(binding, standIn: false);
        final rejected = <Object?>[];
        var planCalls = 0;
        var listCalls = 0;
        void seed() {
          seedBudgetOpen(h, []);
          final plan = h.answers['com.local.haley/embedded_chat.plan']!;
          final list = h.answers['haley/files.listSelectedFolder']!;
          h.answers['com.local.haley/embedded_chat.plan'] = (args) {
            planCalls++;
            return plan(args);
          };
          h.answers['haley/files.listSelectedFolder'] = (args) {
            listCalls++;
            return list(args);
          };
          h.answers['haley/document.openFromFolder'] = (args) {
            rejected.add(args);
            return {'status': 'REVOKED'};
          };
        }

        const request = 'open the budget spreadsheet';
        if (wake) {
          await h.card(request, before: seed);
        } else {
          await h.screen(request, before: seed);
        }
        expect(rejected, [
          allOf(
            containsPair('name', 'Budget.csv'),
            containsPair('openKey', key),
          ),
        ]);
        expect(listCalls, 1);
        expect(planCalls, wake ? 0 : 1);
        expect(h.spoken, contains('folder selection is no longer current'));
        expect(HaleyDocumentWorkspace.instance.source, isNull);
      },
    );
  }

  for (final spreadsheet in [false, true]) {
    for (final hasReceipt in [false, true]) {
      test(
        'named read never opens a bare name, office=$spreadsheet receipt=$hasReceipt',
        () async {
          final opened = <MethodCall>[];
          addTearDown(() {
            messenger.setMockMethodCallHandler(folder, null);
            messenger.setMockMethodCallHandler(document, null);
            messenger.setMockMethodCallHandler(office, null);
          });
          messenger.setMockMethodCallHandler(
            folder,
            (call) async => {
              'items': [
                {
                  'name': spreadsheet ? 'Report.xlsx' : 'Report.pdf',
                  'directory': false,
                  if (hasReceipt) 'openKey': key,
                },
              ],
            },
          );
          Future<Map<String, Object?>> effect(MethodCall call) async {
            opened.add(call);
            return {
              'status': (call.arguments as Map)['openKey'] == key
                  ? 'REVOKED'
                  : 'NOT_DOCUMENT',
            };
          }

          messenger.setMockMethodCallHandler(document, effect);
          messenger.setMockMethodCallHandler(office, effect);
          final ws = HaleyDocumentWorkspace(
            document: document,
            folder: folder,
            office: office,
            officeEvents: const Stream<Object?>.empty(),
          );
          final result = await ws.openByName(
            'Report',
            spreadsheetOnly: spreadsheet,
          );
          expect(result, isNot(isA<DocDone>()));
          expect(ws.source, isNull);
          if (!hasReceipt) {
            expect(opened, isEmpty);
          } else {
            expect(
              opened.single.method,
              spreadsheet ? 'open' : 'openFromFolder',
            );
            expect(opened.single.arguments, containsPair('openKey', key));
          }
        },
      );
    }
  }
}
