import 'dart:async';
import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter/foundation.dart' show debugDefaultTargetPlatformOverride;
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:private_agent/app.dart';
import 'package:private_agent/services/haley_pictures.dart';
import 'package:private_agent/services/haley_photo_search.dart';
import 'package:private_agent/services/haley_live_camera.dart';
import 'package:private_agent/services/haley_vision_requirement.dart';
import 'package:private_agent/services/haley_vision_provider.dart';
import 'package:private_agent/services/settings_service.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'support/haley_both_ways.dart';

final class _Preview implements LiveCameraEngine {
  _Preview(this.bytes);
  final Uint8List bytes;
  int revision = 7;
  @override
  Future<Map<String, Object?>> call(String method, [Map<String, Object?> args = const {}]) async {
    if (method == 'status') return {'ok': true, 'previewRevision': revision};
    if (args['previewRevision'] != revision) return {'ok': false, 'status': 'CHANGED'};
    return {'ok': true, 'previewRevision': revision, if (method == 'frame') 'image': bytes};
  }
}

void main() {
  testWidgets('the normal private photo question shows exact-photo review while wake does not', (tester) async {
    final h = (await tester.runAsync(() async {
      final fixture = await HaleyBothWays.start(tester.binding, standIn: false);
      final keys = <String, String>{};
      tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
        const MethodChannel('haley/secrets'), (call) async {
          final args = call.arguments as Map;
          if (call.method == 'put') {
            keys[args['name'] as String] = args['value'] as String;
            return true;
          }
          return keys[args['name']];
        },
      );
      return fixture;
    }))!;
    tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
      const MethodChannel('haley/headless_inbox'), (call) async => call.method == 'unlocked' ? true : null,
    );
    h.answers['com.local.haley/vision.available'] = (_) => 'No compatible local reader.';
    final pixels = base64Decode('iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAYAAAAfFcSJAAAACklEQVR4nGMAAQAABQABDQottAAAAABJRU5ErkJggg==');
    final board = haleyPictureBoard;
    board.closeAll();
    board.add([(bytes: pixels, label: 'Synthetic fixture')]);
    addTearDown(board.closeAll);
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
    await tester.pumpWidget(MaterialApp(navigatorKey: PrivateAgentApp.navigatorKey, home: const Scaffold(body: Text('Haley fixture'))));
    await tester.pumpAndSettle();

    final approval = find.text('Send this photo to OpenRouter?');
    Future<void> waitForApproval() async {
      // Engine image conversion completes outside the fake widget clock.
      // Pump the navigator while waiting, rather than guessing one delay.
      for (var attempt = 0; attempt < 75; attempt++) {
        await tester.pump();
        if (approval.evaluate().isNotEmpty) {
          await tester.pumpAndSettle();
          return;
        }
        await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 20)));
      }
      expect(approval, findsOneWidget, reason: 'Reply: ${h.spoken}; calls: ${h.trace}');
    }

    late Future<void> answer;
    await tester.runAsync(() async {
      answer = http.runWithClient(() => h.screen('describe this photo', before: () async {
        final settings = SettingsService.instance;
        await settings.setProvider('deepseek');
        final visionBase = SettingsService.providers['openrouter']!.baseUrl;
        await settings.setChoice('openrouter', baseUrl: visionBase, model: 'regular-chat-stays');
        expect(await settings.setProviderKey('openrouter', 'synthetic-key'), true);
        await settings.setOnlineAllowed(true);
        await settings.setLocalFirstPrivacyMode(false);
        await (await SharedPreferences.getInstance()).setStringList(
          HaleyVisionProvider.choiceKey, ['openrouter', visionBase, 'vision-only', 'fixture_revision_0000000'],
        );
      }), () => MockClient((request) async {
        fail('Cancelling this exact-photo review must not make a request: ${request.method}');
      }));
    });
    await waitForApproval();
    expect(find.text('Send this photo to OpenRouter?'), findsOneWidget, reason: h.spoken);
    expect(find.textContaining('vision-only'), findsOneWidget);
    expect(find.byType(Image), findsOneWidget);
    await tester.tap(find.text('Keep on phone'));
    await tester.pumpAndSettle();
    await tester.runAsync(() => answer);
    expect(h.spoken, contains('Kept the picture on this phone'));
    expect(h.asked, isEmpty);

    var posts = 0;
    await tester.runAsync(() async {
      answer = http.runWithClient(() => h.screen('describe this photo'), () => MockClient((request) async {
        expect(request.method, 'POST');
        expect(request.url.path, endsWith('/chat/completions'));
        expect(request.followRedirects, false);
        expect((jsonDecode(request.body) as Map)['model'], 'vision-only');
        posts++;
        return http.Response('{"choices":[{"message":{"content":"Synthetic review answer."}}]}', 200);
      }));
    });
    await waitForApproval();
    expect(posts, 0);
    await tester.tap(find.text('Send this photo'));
    await tester.pumpAndSettle();
    await tester.runAsync(() => answer);
    expect(posts, 1);
    expect(h.spoken, contains('Synthetic review answer.'));
    expect(h.asked, isEmpty);

    await tester.runAsync(() => h.card('describe this photo'));
    expect(h.spoken, contains('Photo and camera understanding'));
    expect(find.text('Send this photo to OpenRouter?'), findsNothing);
    final priorShow = HaleyPhotoSearch.showOnTable;
    HaleyPhotoSearch.showOnTable = (photos) async { board.add(photos); };
    addTearDown(() => HaleyPhotoSearch.showOnTable = priorShow);
    var libraryAllowed = true;
    final libraryPixels = Uint8List.fromList(pixels);
    h.answers['haley/media_library.photos'] = (_) => {
      'status': 'OK', 'items': [
        {'id': 9, 'name': 'Selected library fixture', 'taken': 20, 'photoVersion': 21, 'album': 'Fixture'},
      ],
    };
    h.answers['haley/media_library.photo'] = (_) =>
        {'status': 'OK', 'jpeg': libraryPixels, 'photoVersion': 21, 'stamp': 'fixture'};
    h.answers['haley/media_library.reviewPhotos'] = (args) {
      expect((args as Map)['versions'], {'9': 21});
      return libraryAllowed ? {'status': 'OK', 'verified': true} : {'status': 'GONE'};
    };
    await tester.runAsync(() => h.screen('show my phone photos'));
    expect(board.front?.label, 'Selected library fixture');
    var stalePosts = 0;
    await tester.runAsync(() async {
      answer = http.runWithClient(() => h.screen('describe this photo'), () => MockClient((request) async {
        stalePosts++;
        return http.Response('{"choices":[]}', 200);
      }));
    });
    await waitForApproval();
    expect(find.text('Send this photo to OpenRouter?'), findsOneWidget);
    libraryAllowed = false;
    await tester.tap(find.text('Send this photo'));
    await tester.pumpAndSettle();
    await tester.runAsync(() => answer);
    expect(stalePosts, 0, reason: 'a late permission loss invalidates the visible review');
    expect(h.spoken, contains('current access'));

    final preview = _Preview(pixels);
    haleyLiveCameraForTest = HaleyLiveCamera(engine: preview, vision: (_, _) async {
      throw const HaleyVisionRequirement('No local model.');
    })..open = true;
    addTearDown(() => haleyLiveCameraForTest = null);
    board.closeAll();
    await tester.runAsync(() async {
      answer = http.runWithClient(() => h.screen('describe the camera preview'), () => MockClient((request) async {
        fail('Changing the camera preview invalidates approval before sending.');
      }));
    });
    await waitForApproval();
    expect(find.text('Send this photo to OpenRouter?'), findsOneWidget);
    expect(find.text('Describe only what is visible in this camera image.'), findsOneWidget);
    preview.revision++;
    await tester.tap(find.text('Send this photo'));
    await tester.pumpAndSettle();
    await tester.runAsync(() => answer);
    expect(h.spoken, contains('preview changed'));
    debugDefaultTargetPlatformOverride = null;
  }, timeout: const Timeout(Duration(seconds: 18)));
}
