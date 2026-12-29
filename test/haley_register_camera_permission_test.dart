import 'package:flutter_test/flutter_test.dart';
import 'package:private_agent/services/haley_app_control.dart';
import 'package:private_agent/services/haley_live_camera.dart';
import 'package:private_agent/services/haley_permission_offer.dart';
import 'package:private_agent/services/haley_questions.dart';

import 'support/haley_both_ways.dart';

class _PermissionsHost implements HaleyAppHost {
  final opened = <AppPage>[];
  @override
  Future<bool> openPage(AppPage page) async {
    opened.add(page);
    return true;
  }
}

void main() {
  final binding = TestWidgetsFlutterBinding.ensureInitialized();
  for (final wake in [false, true]) {
    for (final action in [
      'tell me what this is',
      'translate this',
      'take a picture',
      'record video',
    ]) {
      test(
        'camera permission denial stops $action on ${wake ? 'wake' : 'app'}',
        () async {
          final h = await HaleyBothWays.start(binding, standIn: false);
          final previousHost = HaleyAppControl.instance.host;
          final host = _PermissionsHost();
          HaleyAppControl.instance.host = host;
          addTearDown(() {
            HaleyAppControl.instance.host = previousHost;
            HaleyPermissionOffer.instance.offer('');
            HaleyQuestions.instance.clear();
            haleyLiveCameraForTest = null;
          });
          var opens = 0;
          h.answers['haley/live_camera.open'] = (_) {
            opens++;
            return {'ok': false, 'status': 'CAMERA_PERMISSION'};
          };
          h.answers['haley/live_camera.status'] = (_) => {'ok': false};
          Future<void> ask(String words, {bool fresh = true}) async {
            if (wake) {
              await h.card(words, fresh: fresh);
            } else {
              await h.screen(words, fresh: fresh);
            }
          }

          await ask('open my camera and $action');
          expect(
            h.spoken,
            allOf(
              contains('Camera permission is off'),
              contains(HaleyPermissionOffer.question),
            ),
          );
          expect(opens, 1);
          expect(host.opened, isEmpty);
          expect(h.result['launch'], isNull);
          expect(h.asked, isEmpty);
          final deniedActions = h.trace.where(
            (x) =>
                x.startsWith('haley/live_camera.') &&
                !x.endsWith('.status') &&
                !x.endsWith('.open'),
          );
          expect(deniedActions, isEmpty);
          await ask('yes', fresh: false);
          if (wake) {
            expect(h.result['launch'], 'haley-permissions');
          } else {
            expect(host.opened, [AppPage.permissions]);
          }
          expect(
            opens,
            1,
            reason: 'opening Settings must not retry a camera operation',
          );
        },
      );
    }
  }
}
