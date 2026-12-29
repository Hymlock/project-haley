import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:private_agent/services/haley_files.dart';
import 'package:private_agent/services/haley_headless_turn.dart';
import 'package:private_agent/services/haley_document_workspace.dart';
import 'package:shared_preferences/shared_preferences.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  final messenger = TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
  const inbox = MethodChannel('haley/headless_inbox');

  setUp(() {
    SharedPreferences.setMockInitialValues({});
    HaleyHeadlessTurn.cardUnlocked = true;
    HaleyHeadlessTurn.askForTest = (_) async => 'NONE';
    HaleyHeadlessTurn.restateForTest = (_, _) async => fail('these requests must not reach the model');
  });
  tearDown(() {
    HaleyHeadlessTurn.cardUnlocked = false;
    HaleyHeadlessTurn.askForTest = null;
    HaleyHeadlessTurn.restateForTest = null;
    messenger.setMockMethodCallHandler(inbox, null);
    messenger.setMockMethodCallHandler(HaleyFiles.instance.channel, null);
  });

  test('wake message read names the permission, reads them out privately, and does not read while locked', () async {
    var payload = <String, Object>{'status': 'needs_access'};
    var calls = 0;
    messenger.setMockMethodCallHandler(inbox, (call) async {
      if (call.method == 'unlocked') return true;
      expect(call.method, 'recentMessages');
      calls++;
      return payload;
    });
    final turn = HaleyHeadlessTurn();
    final missing = await turn.run('Read my new messages.');
    expect(missing['spoken'], contains('allowed to read your texts'));
    expect(missing['privateKind'], 'notifications');
    expect(missing['privateRead'], isTrue);

    payload = {'status': 'ready', 'source': 'inbox', 'rows': [
      {'sender': 'Sample One', 'body': 'synthetic words'},
      {'sender': 'Sample Two', 'body': 'synthetic more'},
    ]};
    final ready = await turn.run('read my new messages');
    expect(ready['spoken'], contains('2 recent text messages'));
    // The same as on her own screen, and kept out of "say that again" and the next turn.
    expect(ready['spoken'], contains('synthetic words'));
    expect(ready['privateRead'], isTrue);
    expect(ready['privateKind'], isNull, reason: 'these did not come from notifications');
    expect(HaleyHeadlessTurn.lastSpoken, isEmpty);

    HaleyHeadlessTurn.cardUnlocked = false;
    final locked = await turn.run('read my new messages');
    expect(locked['spoken'], contains('Unlock'));
    expect(calls, 2);
  });

  test('named spreadsheet checks the approved folder before saying it was not found', () async {
    final calls = <String>[];
    messenger.setMockMethodCallHandler(HaleyFiles.instance.channel, (call) async {
      calls.add(call.method);
      expect(call.method, 'listSelectedFolder');
      return {'items': [
        {'name': 'Budget.docx', 'directory': false},
        {'name': 'Household.xlsx', 'directory': false},
      ]};
    });
    final result = await HaleyHeadlessTurn().run('Open the budget spreadsheet');
    expect(result['handled'], isTrue);
    expect(result['spoken'], contains('did not find "budget" in your Haley folder'));
    expect(calls, ['listSelectedFolder']);
  });

  test('similarly named spreadsheets are offered, not opened', () async {
    messenger.setMockMethodCallHandler(HaleyFiles.instance.channel, (call) async {
      expect(call.method, 'listSelectedFolder');
      return {'items': [
        {'name': 'Budget Home.xlsx', 'directory': false},
        {'name': 'Budget Travel.xlsx', 'directory': false},
      ]};
    });
    final result = await HaleyHeadlessTurn().run('open my budget workbook');
    expect(result['spoken'], contains('Did you mean '));
    expect(result['spoken'], contains('Budget Home.xlsx'));
    expect(result['spoken'], contains('Budget Travel.xlsx'));
  });

  test('the exact spreadsheet is passed to the existing office opener', () async {
    const office = MethodChannel('haley/office');
    final opened = <String>[];
    messenger.setMockMethodCallHandler(office, (call) async {
      if (call.method == 'open') {
        opened.add((call.arguments as Map)['name'] as String);
        return {'status': 'OK', 'sessionId': 7};
      }
      // The shared live session the card shows (the same snapshot native answers).
      if (call.method == 'session') {
        return {'status': 'OK', 'sessionId': 7, 'name': 'Budget.xlsx', 'kind': 'spreadsheet',
          'modified': false, 'ready': true, 'ownerHold': false};
      }
      return null;
    });
    addTearDown(() => messenger.setMockMethodCallHandler(office, null));
    // The card answers true once it shows that exact session.
    const card = MethodChannel('com.local.haley/headless_turn');
    final shown = <Object?>[];
    messenger.setMockMethodCallHandler(card, (call) async {
      if (call.method == 'announce' && (call.arguments as Map)['kind'] == 'office') {
        shown.add((call.arguments as Map)['officeSessionId']);
        return true;
      }
      return null;
    });
    addTearDown(() => messenger.setMockMethodCallHandler(card, null));
    messenger.setMockMethodCallHandler(HaleyFiles.instance.channel, (call) async {
      expect(call.method, 'listSelectedFolder');
      return {'items': [
        {'name': 'Budget.docx', 'directory': false},
        {'name': 'Budget.xlsx', 'directory': false, 'openKey': 'a' * 64},
        {'name': 'Budget Travel.xlsx', 'directory': false},
      ]};
    });
    final result = await HaleyHeadlessTurn().run('open the budget spreadsheet');
    expect(result['spoken'], contains('Budget.xlsx'));
    expect(opened, ['Budget.xlsx']);
    expect(shown, [7]);
  });

  test('a file name with its type, typed or spoken, opens that file and never an app', () async {
    const office = MethodChannel('haley/office');
    final opened = <String>[];
    messenger.setMockMethodCallHandler(office, (call) async {
      if (call.method == 'open') {
        opened.add((call.arguments as Map)['name'] as String);
        return {'status': 'OK', 'sessionId': 7};
      }
      if (call.method == 'session') {
        return {'status': 'OK', 'sessionId': 7, 'name': 'Budget.xlsx', 'kind': 'spreadsheet',
          'modified': false, 'ready': true, 'ownerHold': false};
      }
      if (call.method == 'close') return {'status': 'OK'};
      return null;
    });
    addTearDown(() => messenger.setMockMethodCallHandler(office, null));
    const card = MethodChannel('com.local.haley/headless_turn');
    messenger.setMockMethodCallHandler(card, (call) async => call.method == 'announce' ? true : null);
    addTearDown(() => messenger.setMockMethodCallHandler(card, null));
    messenger.setMockMethodCallHandler(HaleyFiles.instance.channel, (call) async => {'items': [
      {'name': 'Budget.xlsx', 'directory': false, 'openKey': 'a' * 64},
      {'name': 'Budget Travel.xlsx', 'directory': false},
    ]});
    for (final said in ['open Budget.xlsx', 'open budget xlsx', 'open the budget dot xlsx']) {
      opened.clear();
      await HaleyDocumentWorkspace.instance.close();
      final result = await HaleyHeadlessTurn().run(said);
      expect(result['spoken'], contains('Budget.xlsx'), reason: said);
      expect(result['spoken'], isNot(contains('app')), reason: said);
      expect(opened, ['Budget.xlsx'], reason: said);
    }
    await HaleyDocumentWorkspace.instance.close();
  });

  test('missing folder permission is not reported as a missing spreadsheet', () async {
    messenger.setMockMethodCallHandler(HaleyFiles.instance.channel, (call) async {
      expect(call.method, 'listSelectedFolder');
      throw PlatformException(code: 'FOLDER_REQUIRED');
    });
    final result = await HaleyHeadlessTurn().run('open the budget spreadsheet');
    expect(result['spoken'], allOf(contains('Choose a folder for Haley in Permissions'), contains('Want me to open Permissions?')));
  });
}
