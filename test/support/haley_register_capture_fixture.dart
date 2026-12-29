import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:private_agent/services/haley_captures.dart';
import 'package:private_agent/services/haley_name_match.dart';

import 'haley_both_ways.dart';

const capturedPhotoQuestion = 'what is in this picture';
const capturedPhotoAnswer = 'A yellow toy boat with a white sail.';

Future<void> seedCapturedPhoto(HaleyBothWays h, List<Uint8List> seen) async {
  const id = 'aaaaaaaaaaaa';
  final photo = Uint8List.fromList([0xff, 0xd8, 0xff, 0xd9]);
  final capture = HaleyCaptures.instance;
  capture.drop();
  seen.clear();
  h.answers.addAll({
    'haley/files.inbox/list': (_) => [{
      'id': id, 'name': 'Test boat.jpg', 'mime': 'image/jpeg', 'size': photo.length,
      'at': DateTime.now().millisecondsSinceEpoch,
    }],
    'haley/files.inbox/bytes': (raw) => (raw as Map)['id'] == id ? photo : null,
    'haley/memory.info': (_) => {'available': 12 << 30, 'low': false},
    'com.local.haley/vision.available': (_) => 'ok',
    'com.local.haley/vision.describe': (raw) {
      final img = (raw as Map)['image'] as Uint8List;
      expect(img, photo);
      expect(raw['question'], contains(capturedPhotoQuestion));
      seen.add(img);
      return capturedPhotoAnswer;
    },
  });
  await capture.given(1);
  expect(capture.front?.file.id, id);
  HaleyNameMatch.instance.clear();
}
