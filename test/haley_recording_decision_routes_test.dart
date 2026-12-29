import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:path_provider_platform_interface/path_provider_platform_interface.dart';
import 'package:private_agent/services/haley_headless_turn.dart';
import 'package:private_agent/services/haley_media_studio.dart' show StudioItem;
import 'package:private_agent/services/haley_recording_notes.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'support/haley_both_ways.dart';

class _StudioPaths extends PathProviderPlatform {
  _StudioPaths(this.path);
  final String path;
  @override
  Future<String?> getApplicationSupportPath() async => path;
}

void main() {
  final binding = TestWidgetsFlutterBinding.ensureInitialized();

  test('typed and wake decision recall use the checked recording, never wake repeat', () async {
    final root = await Directory.systemTemp.createTemp('haley-studio-decision-route');
    final priorPaths = PathProviderPlatform.instance;
    PathProviderPlatform.instance = _StudioPaths(root.path);
    addTearDown(() async {
      PathProviderPlatform.instance = priorPaths;
      await root.delete(recursive: true);
    });
    final h = await HaleyBothWays.start(binding, standIn: false);
    await (await SharedPreferences.getInstance()).setBool(HaleyRecordingNotes.keyOn, true);
    final studio = await Directory('${root.path}/haley/studio').create(recursive: true);
    final audio = await File('${studio.path}/synthetic.m4a').writeAsBytes([1, 2, 3]);
    final recording = StudioItem(path: audio.path, title: 'Synthetic studio recording',
      created: DateTime(2026, 12, 16), origin: 'recording');
    await File('${studio.path}/index.json').writeAsString(jsonEncode([recording.toJson()]));
    const decision = 'We decided to use the blue sample.';
    var transcriptions = 0, inference = 0;
    h.answers['haley/recording_notes.transcribe'] = (request) {
      transcriptions++;
      expect((request as Map)['path'], audio.path);
      return {'ok': true, 'text': decision};
    };
    h.answers['com.local.haley/embedded_chat.chat'] = (request) {
      inference++;
      expect((request as List).last['content'], contains(decision));
      return 'SUMMARY: A synthetic discussion.\nTODO: none\nDECISION: $decision';
    };
    const request = 'what did we decide in the meeting';
    await h.card(request);
    expect(h.spoken, contains(decision));
    expect(h.result['privateRead'], isTrue);
    expect(HaleyHeadlessTurn.lastSpoken, isEmpty);
    await h.card('say that again', unlocked: false);
    expect(h.spoken, isNot(contains(decision)));
    await h.screen(request);
    expect(h.spoken, contains(decision));
    expect(transcriptions, 1);
    expect(inference, 1, reason: 'the exact checked sidecar serves the second request');
    await h.card(request, unlocked: false);
    expect(h.spoken, contains('Unlock'));
    expect(h.spoken, isNot(contains(decision)));
    expect(transcriptions, 1);
  });
}

