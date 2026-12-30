// Guard: the Office card keyboard-after-Edit fixes (Dec 28-29) were made on
// a branch that never reached the published build. This fails if they are lost again.
import 'dart:io';
import 'package:flutter_test/flutter_test.dart';

void main() {
  final bridge = File('android/app/src/haleyOffice/kotlin/com/privateagent/private_agent/HaleyOfficeBridge.kt').readAsStringSync();
  final typing = File('android/haley-office/src/main/java/dev/offlineoffice/office/OfficeTypingView.kt').readAsStringSync();

  test('a tap while the surfaces swap is replayed once the page surface is ready, within 3 s', () {
    expect(bridge, contains('tapWhileSwapping'));
    expect(bridge, contains('SWAP_TAP_MS = 3000L'));
  });

  test('the replay is pinned to the touch count, so a newer touch, lock or close cancels it', () {
    expect(bridge, contains('val pinned = touches'));
    expect(bridge, contains('touches == pinned && !suspended'));
  });

  test('the keyboard check keeps going through a moment without focus', () {
    expect(typing, contains('confirm(forTap, tries + 1)'));
    expect(typing, contains('lostToNobody()'));
  });
}
