import 'package:flutter_test/flutter_test.dart';
import 'package:flutter/services.dart';
import 'package:private_agent/services/haley_app_control.dart';
import 'package:private_agent/services/haley_accounts.dart';
import 'package:private_agent/services/haley_permission_offer.dart';
import 'package:private_agent/services/haley_questions.dart';
import 'package:private_agent/services/haley_notification_digest.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'support/haley_both_ways.dart';

class _PermissionHost implements HaleyAppHost {
  final opened = <AppPage>[];

  @override
  Future<bool> openPage(AppPage page) async {
    opened.add(page);
    return true;
  }
}

void main() {
  final binding = TestWidgetsFlutterBinding.ensureInitialized();
  Future<void> refuseCamera(HaleyBothWays h) async {
    h.answers['haley/live_camera.open'] = (_) =>
        {'ok': false, 'status': 'CAMERA_PERMISSION'};
    for (final action in ['frame', 'readText', 'photo']) {
      h.answers['haley/live_camera.$action'] = (_) =>
          throw StateError('A denied request must not capture anything.');
    }
  }

  final gates = <({String name, String words, String label,
      Future<void> Function(HaleyBothWays) refuse})>[
    (name: 'Account connections', words: 'connect my Google account', label: 'Online accounts',
     refuse: (h) async {
       await (await SharedPreferences.getInstance()).setBool(HaleyAccounts.onlineKey, true);
     }),
    (name: 'Account internet', words: 'connect my Google account', label: 'Online features',
     refuse: (h) async {
       await (await SharedPreferences.getInstance()).setBool(HaleyAccounts.keyOn, true);
     }),
    (name: 'Location', words: 'I parked here', label: 'location',
     refuse: (h) async {
       h.answers['com.local.haley/location.fix'] = (_) => {'status': 'denied'};
     }),
    (name: 'Notification reader', words: 'read my notifications',
     label: 'notification access',
     refuse: (h) async {
       await (await SharedPreferences.getInstance()).setBool(HaleyNotificationDigest.keyOn, true);
       h.answers['haley/digest.list'] = (_) => {'reader': false, 'on': true, 'items': []};
     }),
    (name: 'Camera', words: 'open my camera and translate this',
     label: 'Camera permission',
     refuse: refuseCamera),
    (name: 'Camera look', words: 'open my camera and tell me what this is',
     label: 'Camera permission', refuse: refuseCamera),
    (name: 'Camera photo', words: 'open my camera and take a picture',
     label: 'Camera permission', refuse: refuseCamera),
    (name: 'Approved folder', words: 'show my documents in my approved folder',
     label: 'approved folder',
     refuse: (h) async {
       h.answers['haley/files.listSelectedFolder'] =
           (_) => throw PlatformException(code: 'FOLDER_REQUIRED');
     }),
    (name: 'Calendar', words: 'what is on my calendar', label: 'Calendar',
     refuse: (h) async {
       h.answers['haley/calendar.granted'] = (_) => false;
       h.answers['flutter.baseflow.com/permissions/methods.requestPermissions'] =
           (ids) => {for (final id in ids as List) id: 0};
       h.answers['haley/calendar.events'] = (_) =>
           throw StateError('A denied request must not read events.');
     }),
    (name: 'Contacts', words: 'call Fictional Example', label: 'Contacts',
     refuse: (h) async {
       h.answers['flutter_contacts.permissions.check'] = (_) => 'denied';
       h.answers['flutter_contacts.getAll'] = (_) =>
           throw StateError('A denied request must not read contacts.');
     }),
    (name: 'Screen Control', words: 'what is on my screen',
     label: 'Haley Screen Control',
     refuse: (h) async {
       h.answers['com.privateagent/accessibility.isServiceEnabled'] = (_) => false;
       h.answers['com.privateagent/accessibility.dumpScreen'] = (_) =>
           throw StateError('A denied request must not read the screen.');
     }),
  ];

  for (final gate in gates) {
    for (final wake in [false, true]) {
      test('${gate.name} denial on ${wake ? 'wake card' : 'screen'}: yes just opens Permissions', () async {
        final h = await HaleyBothWays.start(binding, standIn: false);
        final host = _PermissionHost();
        final previous = HaleyAppControl.instance.host;
        HaleyAppControl.instance.host = host;
        HaleyQuestions.instance.clear();
        HaleyPermissionOffer.instance.offer('');
        addTearDown(() {
          HaleyPermissionOffer.instance.offer('');
          HaleyQuestions.instance.clear();
          HaleyAppControl.instance.host = previous;
        });
        await gate.refuse(h);
        if (wake) {
          await h.card(gate.words);
        } else {
          await h.screen(gate.words);
        }
        final spoken = h.spoken.isEmpty ? h.spokenLocally : h.spoken;
        expect(spoken.toLowerCase(), contains(gate.label.toLowerCase()));
        expect(spoken, contains(HaleyPermissionOffer.question));
        expect(host.opened, isEmpty);
        expect(h.result['launch'], isNull);
        if (wake) {
          await h.card('yes');
          expect(h.result['launch'], 'haley-permissions');
          expect(host.opened, isEmpty);
        } else {
          await h.screen('yes');
          expect(host.opened, [AppPage.permissions]);
        }
        expect(HaleyPermissionOffer.instance.waiting, isFalse);
        final prefs = await SharedPreferences.getInstance();
        expect(prefs.containsKey('haley_parked_v1'), isFalse);
        expect(prefs.containsKey('haley_digest_read_at'), isFalse);
        expect(h.trace.any((x) => x.endsWith('.requestPermissions')), isFalse);
        if (gate.name.startsWith('Account ')) {
          expect(prefs.getBool(HaleyAccounts.keyOn) ?? false, gate.name == 'Account internet');
          expect(prefs.getBool(HaleyAccounts.onlineKey) ?? false, gate.name == 'Account connections');
          expect(h.trace.where((line) => line.startsWith('haley/google_account.') ||
            line.contains('appauth')), isEmpty, reason: 'Settings access is not sign-in');
        }
      });
    }
  }
}
