import 'dart:typed_data';

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:private_agent/services/haley_photo_search.dart';
import 'package:private_agent/services/haley_run.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'support/haley_both_ways.dart';

void main() {
  final binding = TestWidgetsFlutterBinding.ensureInitialized();
  test('an Android photo search cannot save an album name in a compound task row', () async {
    final h = await HaleyBothWays.start(binding, standIn: false);
    final prefs = await SharedPreferences.getInstance();
    await prefs.setBool(HaleyPhotoSearch.keyOn, true);
    const album = 'Protected Synthetic Album';
    const knowledge = MethodChannel('haley/knowledge');
    const library = MethodChannel('haley/media_library');
    final messenger = binding.defaultBinaryMessenger;
    final previous = HaleyPhotoSearch.instance;
    var shown = 0;
    var reads = 0;
    HaleyPhotoSearch.instance = HaleyPhotoSearch(show: (_) async { shown++; });
    messenger.setMockMethodCallHandler(knowledge, (call) async {
      if (call.method == 'photoIndexState') return {'status': 'OK', 'epoch': 'fake', 'count': 1,
          'verified': (call.arguments as Map)['verifyVersions'] != null};
      if (call.method == 'search') {
        return {'status': 'OK', 'hits': [
          {'kind': 'photo', 'key': 'photo:30', 'name': 'fixture.jpg', 'folder': album, 'photoVersion': 1},
        ]};
      }
      return null;
    });
    messenger.setMockMethodCallHandler(library, (call) async {
      if (call.method == 'photo') {
        reads++;
        return {'status': 'OK', 'jpeg': Uint8List.fromList([1]), 'photoVersion': 1};
      }
      if (call.method == 'reviewPhotos') return {'status': 'OK', 'verified': true};
      return null;
    });
    addTearDown(() {
      HaleyPhotoSearch.instance = previous;
      messenger.setMockMethodCallHandler(knowledge, null);
      messenger.setMockMethodCallHandler(library, null);
    });
    HaleyRuns.instance.begin('Background synthetic task', ['Independent fixture']).show();
    await h.screen('find the photo of the garden gate', fresh: false);
    expect(h.spoken, contains(album), reason: h.trace.toString());
    expect(reads, 1);
    expect(shown, 1);
    expect(HaleyRuns.instance.runs.single.steps.single.text, 'Independent fixture');
    await h.screen('brain dump: find the photo of the garden gate; what time is it', fresh: false);
    final run = HaleyRuns.instance.runs.firstWhere((r) => r.steps.length == 2);
    expect(run.steps.last.state, RunState.done);
    String? saved;
    for (var i = 0; i < 100; i++) {
      await prefs.reload();
      saved = prefs.getString('haley_runs_v1');
      if (saved?.contains('what time is it') == true) break;
      await Future<void>.delayed(const Duration(milliseconds: 20));
    }
    expect(saved, contains('what time is it'));
    expect(saved, isNot(contains(album)));
    expect(run.toJson().toString(), isNot(contains(album)));
    expect(run.toJson().toString(), isNot(contains('garden gate')));
    expect(run.steps.first.state, RunState.failed);
    expect(reads, 1);
    expect(shown, 1);

    HaleyRuns.instance.resetForTest();
    await h.card('brain dump: find the photo of the garden gate; what time is it',
        fresh: false, dispatchFromHome: true);
    final wake = HaleyRuns.instance.runs.firstWhere((row) => row.steps.length == 2);
    for (var i = 0; !wake.over && i < 100; i++) {
      await Future<void>.delayed(const Duration(milliseconds: 20));
    }
    expect(wake.steps.map((step) => step.state), [RunState.failed, RunState.done]);
    expect(wake.toJson().toString(), isNot(contains('garden gate')));
    expect(wake.toJson().toString(), isNot(contains(album)));
    expect(reads, 1);
    expect(shown, 1);

    await h.card('find the photo of the garden gate', fresh: false, dispatchFromHome: true);
    expect(h.spoken, contains(album), reason: h.trace.toString());
    expect(h.result['privateRead'], true);
    expect(reads, 2);
    expect(shown, 2);
  });
}

