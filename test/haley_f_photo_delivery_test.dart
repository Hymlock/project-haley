import 'dart:async';

import 'package:flutter_test/flutter_test.dart';
import 'package:private_agent/services/haley_first_slice.dart';
import 'package:private_agent/services/haley_intercepts.dart';
import 'package:private_agent/services/haley_photo_trash.dart';
import 'package:shared_preferences/shared_preferences.dart';

class _PhotoTrashStub extends HaleyPhotoTrash {
  final result = Completer<HaleyTurnResult>();
  int calls = 0;
  int drops = 0;

  @override
  Future<HaleyTurnResult?> answer(String text) {
    calls++;
    return result.future;
  }

  @override
  void drop() { drops++; }
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  test('a late photo-trash result is private and never retried or reported as definitely unchanged', () async {
    SharedPreferences.setMockInitialValues({});
    final original = HaleyPhotoTrash.instance;
    final fake = _PhotoTrashStub();
    HaleyPhotoTrash.instance = fake;
    addTearDown(() => HaleyPhotoTrash.instance = original);

    var active = false;
    final refused = await answerSharedPhotoTrash('yes', active: () => active);
    expect(refused?.spoken, contains('Nothing was deleted'));
    expect(fake.calls, 0);
    active = true;
    final pending = answerSharedPhotoTrash('yes', active: () => active);
    expect(fake.calls, 1);
    active = false;
    fake.result.complete(const HaleyTurnResult('Private file name fixture', result: {'launch': 'fixture'}));
    final answer = await pending;
    expect(answer?.spoken, contains('Check Android Photos'));
    expect(answer?.spoken, isNot(contains('Private file name fixture')));
    expect(answer?.result, {'privateRead': true});
    expect(fake.calls, 1);
    expect(fake.drops, 1);
  });
}
