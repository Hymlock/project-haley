import 'dart:async';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:private_agent/services/haley_live_camera.dart';
import 'package:private_agent/services/haley_headless_turn.dart';
import 'package:private_agent/services/haley_picture_board.dart';
import 'package:private_agent/services/haley_pictures.dart';
import 'package:private_agent/services/haley_shelf_catalog.dart';
import 'package:private_agent/services/haley_skill_phone.dart';
import 'support/haley_both_ways.dart';

void main() {
  final binding = TestWidgetsFlutterBinding.ensureInitialized();
  final section = haleyShelf.singleWhere((s) => s.title == 'Camera and pictures');
  String request(String title) => section.entries.singleWhere((e) => e.title == title).say!;

  test('one shared camera shelf entry opens the camera without capturing', () {
    expect(section.entries.where((entry) => entry.title.contains('camera')).map((e) => e.title),
        ['Look with the camera']);
    expect(HaleyLiveCamera().parse(request('Look with the camera'))!.single.ask, CameraAsk.open);
  });

  for (final card in [false, true]) {
    for (final title in ['Look with the camera', 'Solve with the camera', 'Take a picture and solve it', 'Look through my camera']) {
      test('$title reaches Haley on ${card ? "card" : "screen"} without launching an app', () async {
        final h = await HaleyBothWays.start(binding, standIn: false);
        final opens = <Object?>[];
        final frames = <String>[];
        haleyLiveCameraForTest = HaleyLiveCamera(
          card: card,
          vision: (bytes, q) async {
            frames.add(q);
            return 'Four';
          },
        );
        addTearDown(() => haleyLiveCameraForTest = null);
        h.answers['haley/live_camera.open'] = (args) {
          opens.add(args);
          return {'ok': true};
        };
        h.answers['haley/live_camera.photo'] = (_) => {'ok': true};
        h.answers['haley/live_camera.frame'] = (_) => {
          'ok': true,
          'image': Uint8List.fromList([1, 2]),
        };
        h.answers['haley/live_camera.caption'] = (_) => {'ok': true};
        final words = title == 'Look with the camera' ? request(title) : title;
        if (card) {
          await h.card(words, dispatchFromHome: true);
        } else {
          await h.screen(words);
        }
        expect(opens, hasLength(1), reason: h.spoken);
        expect(frames.length, title.toLowerCase().contains('solve') ? 1 : 0, reason: h.spoken);
        expect(h.asked, isEmpty);
      });
    }
  }

  for (final card in [false, true]) {
    test('card=$card buttons use the shot, return speech and caption together, and respect close', () async {
      final h = await HaleyBothWays.start(binding, standIn: false);
      const channel = 'haley/live_camera';
      const codec = StandardMethodCodec();
      Future<Object?> incoming(String name, Object args) async {
        Object? result;
        await binding.defaultBinaryMessenger.handlePlatformMessage(
          channel, codec.encodeMethodCall(MethodCall(name, args)), (bytes) {
            if (bytes != null) result = codec.decodeEnvelope(bytes);
          });
        return result;
      }
      var visible = false, delay = false;
      var live = 1, opens = 0;
      int? held;
      final seen = <int>[];
      final spoken = <String>[];
      final started = Completer<void>();
      final lateResult = Completer<String>();
      h.answers['$channel.status'] = (_) => {'ok': visible};
      h.answers['$channel.open'] = (_) {
        opens++;
        visible = true;
        return {'ok': true};
      };
      h.answers['$channel.photo'] = (_) {
        held = live;
        return {'ok': true};
      };
      h.answers['$channel.frame'] = (_) => {'ok': true, 'image': Uint8List.fromList([held ?? live])};
      h.answers['$channel.readText'] = (_) {
        seen.add(held ?? live);
        return {'ok': true, 'text': 'Salida de emergencia. No fumar en el edificio.'};
      };
      h.answers['$channel.caption'] = (_) => {'ok': true};
      final camera = HaleyLiveCamera(
        card: card,
        tick: Duration.zero,
        vision: (img, q) async {
          seen.add(img.first);
          if (delay) {
            started.complete();
            return lateResult.future;
          }
          return q.startsWith('Solve') ? 'Four' : 'A sign';
        },
        translate: (text, from, to) async => 'Emergency exit',
      )..say = spoken.add;
      haleyLiveCameraForTest = camera;
      camera.follow();
      addTearDown(() {
        const MethodChannel(channel).setMethodCallHandler(null);
        haleyLiveCameraForTest = null;
      });
      if (card) {
        await h.card(request('Look with the camera'), dispatchFromHome: true);
      } else {
        await h.screen(request('Look with the camera'));
      }
      expect(opens, 1);
      await incoming('showing', true);
      await camera.answer('take a picture');
      expect(held, 1);
      live = 2;
      final before = opens;
      for (final choice in {'describe': 'A sign', 'read': 'Salida', 'translate': 'Emergency exit', 'solve': 'Four'}.entries) {
        final caption = await incoming('ask', choice.key);
        expect(caption, contains(choice.value));
        expect(spoken.last, caption);
      }
      expect(seen, [1, 1, 1, 1]);
      expect(opens, before);
      await camera.answer('take another picture');
      expect(await incoming('ask', 'describe'), 'A sign');
      expect(seen.last, 2);
      final after = opens;
      delay = true;
      final pending = incoming('ask', 'describe');
      await started.future.timeout(const Duration(seconds: 2));
      visible = false;
      await incoming('showing', false);
      lateResult.complete('Stale answer');
      expect(await pending, isNull);
      expect(await incoming('ask', 'read'), isNull);
      expect(opens, after);
      expect(spoken, hasLength(5));
    });
  }

  test('an unreadable saved photo stops a chained solve before vision', () async {
    final h = await HaleyBothWays.start(binding, standIn: false);
    h.answers['haley/live_camera.open'] = (_) => {'ok': true};
    h.answers['haley/live_camera.photo'] = (_) => {
      'ok': false, 'status': 'SAVED_NO_PREVIEW', 'message': 'Please retake',
    };
    final camera = HaleyLiveCamera(tick: Duration.zero);
    expect(await camera.answer('take a picture and solve it'), 'Please retake');
    expect(h.trace, isNot(contains('haley/live_camera.frame')));
  });

  for (final card in [false, true]) {
    final surface = card ? 'wake card' : 'app';
    test('denied camera offers settings without requesting a frame on $surface', () async {
      final h = await HaleyBothWays.start(binding, standIn: false);
      haleyLiveCameraForTest = HaleyLiveCamera(card: card);
      addTearDown(() => haleyLiveCameraForTest = null);
      h.answers['haley/live_camera.open'] = (_) => {'ok': false, 'status': 'CAMERA_PERMISSION'};
      const words = 'Solve with the camera';
      if (card) {
        await h.card(words, dispatchFromHome: true);
      } else {
        await h.screen(words);
      }
      expect(h.spoken, contains('Camera permission is off'));
      expect(h.spoken, contains('open Permissions'));
      expect(h.trace, isNot(contains('haley/live_camera.frame')));
    });

    test('table shows a recent image, not a title search, on $surface', () async {
      final h = await HaleyBothWays.start(binding, standIn: false);
      addTearDown(haleyPictureBoard.closeAll);
      h.answers['com.local.haley/generated_images.list'] = (_) => [
        {'id': 'g1234567890123-0123abcd', 'version': 'a' * 64, 'label': 'Coastal path'},
      ];
      h.answers['com.local.haley/generated_images.preview'] = (_) => Uint8List.fromList([1, 2]);
      final words = request('Picture table');
      if (card) {
        await h.card(words, dispatchFromHome: true);
      } else {
        await h.screen(words);
      }
      expect(haleyPictureBoard.inOrder.map((p) => p.label), ['Coastal path'], reason: '  ');
      expect(h.asked, isEmpty);
    });
  }

  test('locked wake card never reads the picture library', () async {
    final h = await HaleyBothWays.start(binding, standIn: false);
    addTearDown(haleyPictureBoard.closeAll);
    var reads = 0;
    h.answers['com.local.haley/generated_images.list'] = (_) {
      reads++;
      return [];
    };
    await h.card(request('Picture table'), unlocked: false, dispatchFromHome: true);
    expect(h.spoken, contains('Unlock your phone'));
    expect(reads, 0);
    expect(haleyPictureBoard.inOrder, isEmpty);
  });

  test('wake card drops a picture if the phone locks during library lookup', () async {
    final h = await HaleyBothWays.start(binding, standIn: false);
    addTearDown(haleyPictureBoard.closeAll);
    addTearDown(() => HaleyHeadlessTurn.cardUnlocked = false);
    h.answers['com.local.haley/generated_images.list'] = (_) => [
      {'id': 'g1234567890123-0123abcd', 'version': 'a' * 64, 'label': 'Coastal path'},
    ];
    h.answers['com.local.haley/generated_images.preview'] = (_) {
      HaleyHeadlessTurn.cardUnlocked = false;
      return Uint8List.fromList([1, 2]);
    };
    await h.card(request('Picture table'), dispatchFromHome: true);
    expect(h.spoken, isNot(contains('Coastal path')));
    expect(haleyPictureBoard.inOrder, isEmpty);
  });

  test('plain camera, explicit shortcut and named picture retain their own routes', () {
    expect(HaleySkillPhone.shortcutAsk('open Camera'), isNotNull);
    expect(HaleySkillPhone.shortcutAsk('open the shortcut called Work Table'), isNotNull);
    expect(HaleyPictureBoard.requestsTable('open my picture called Work Table'), isFalse);
    expect(HaleyPictureBoard.requestsTable('open my picture of a work table'), isFalse);
    expect(HaleyPictureBoard.requestsTable('show me the picture table'), isTrue);
    for (final phrase in [
      "open Haley's camera",
      'open Haley’s camera',
      'open haleys camera',
      'launch the live camera',
      'look with the camera',
    ]) {
      expect(HaleySkillPhone.shortcutAsk(phrase), isNull);
      expect(HaleyLiveCamera(card: true).parse(phrase)!.single.ask, CameraAsk.open);
    }
  });
}
