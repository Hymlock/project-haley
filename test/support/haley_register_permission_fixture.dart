import 'package:flutter_test/flutter_test.dart';
import 'package:private_agent/services/haley_app_control.dart';
import 'package:private_agent/services/haley_first_slice.dart';

import 'haley_both_ways.dart';

const samplePermissionRequest = 'allow the camera permission';

final class RegisterPermissionFixture implements HaleyAppHost {
  final opened = <AppPage>[];
  HaleyAppHost? _previous;
  void Function() _restoreStandIn = () {};

  void seed(HaleyBothWays h) {
    opened.clear();
    final standIn = answererForTest;
    _restoreStandIn = () {
      answererForTest = standIn;
    };
    answererForTest = null;
    _previous = HaleyAppControl.instance.host;
    HaleyAppControl.instance.host = this;
    h.installHandlers();
  }

  void restore() {
    HaleyAppControl.instance.host = _previous;
    _restoreStandIn();
  }

  @override
  Future<bool> openPage(AppPage page) async {
    opened.add(page);
    return true;
  }

  String verify(HaleyBothWays h, {required bool wake}) {
    if (wake) {
      expect(h.result['launch'], 'haley-app');
      expect(h.result['words'], samplePermissionRequest);
      expect(
        opened,
        isEmpty,
        reason: 'wake hands off before changing anything',
      );
    } else {
      expect(h.spoken, 'Opened Permissions.');
      expect(opened, [AppPage.permissions]);
    }
    restore();
    h.installHandlers();
    return 'permissions-page';
  }
}
