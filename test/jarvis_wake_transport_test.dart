import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:crypto/crypto.dart';
import 'package:fake_async/fake_async.dart';
import 'package:flutter/services.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:private_agent/services/haley_job_queue.dart';
import 'package:private_agent/services/jarvis_service.dart';
import 'package:private_agent/services/voice_turn_timing.dart';
import 'package:shared_preferences/shared_preferences.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  test(
    'validated wake reaches Jarvis tools, local chat, and owner-confirmed memory',
    () async {
      SharedPreferences.setMockInitialValues({});
      debugDefaultTargetPlatformOverride = TargetPlatform.android;
      addTearDown(() => debugDefaultTargetPlatformOverride = null);
      final messenger =
          TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
      const wake = MethodChannel('com.local.haley/jarvis_wake');
      const voice = MethodChannel('com.local.haley/local_voice');
      const codec = StandardMethodCodec();
      Future<void> incoming(String name, [Object? args]) async {
        await messenger.handlePlatformMessage(
          wake.name,
          codec.encodeMethodCall(MethodCall(name, args)),
          (_) {},
        );
      }

      int starts = 0, replies = 0, chats = 0, version = 0, checkedCommits = 0;
      String? payload;
      String stamp() => sha256.convert(utf8.encode(jsonEncode([version, payload]))).toString();
      final spoken = <String>[];
      var cancelNext = false;
      messenger.setMockMethodCallHandler(const MethodChannel('haley/owner_memory'), (call) async {
        if (call.method == 'commit' || call.method == 'commitChecked') {
          expect(call.arguments['expected'], version);
          if (call.method == 'commitChecked') {
            expect(call.arguments['stamp'], stamp());
            checkedCommits++;
          }
          payload = call.arguments['payload'] as String;
          version++;
        } else {
          expect(call.method, anyOf('load', 'loadChecked'));
        }
        return {'status': version == 0 ? 'EMPTY' : 'OK', 'version': version,
          'payload': payload, 'stamp': stamp()};
      });
      messenger.setMockMethodCallHandler(
        const MethodChannel('com.local.haley/embedded_chat'),
        (call) async {
          expect(call.method, anyOf('chat', 'chatFull'));
          expect(
            (call.arguments as List).last['content'],
            'tell me about cats',
          );
          chats++;
          return 'Local model reply';
        },
      );
      messenger.setMockMethodCallHandler(wake, (call) async {
        if (call.method == 'start') starts++;
        return true;
      });
      for (final name in [
        'flutter_tts',
        'com.privateagent/speech',
        'haley/bubble',
      ]) {
        messenger.setMockMethodCallHandler(
          MethodChannel(name),
          (call) async => true,
        );
      }
      messenger.setMockMethodCallHandler(voice, (call) async {
        if (call.method == 'wakeStatus') return {'label': 'Hello Juniper'};
        if (call.method == 'speakTracked') {
          spoken.add(call.arguments as String);
          final id = 'reply-${++replies}';
          final end = cancelNext ? 'speechCancelled' : 'spoken';
          cancelNext = false;
          Future.microtask(() async {
            if (end == 'spoken') await incoming('event', {'playbackRequested': id});
            await incoming('event', {end: id});
          });
          return id;
        }
        return true;
      });
      final jarvis = JarvisService.instance;
      await jarvis.attachWakeTransport();
      expect(starts, 0);
      final woken = <String?>[]; // what Studio's "When woken" gets
      jarvis.onWakeWordTriggered = woken.add;
      addTearDown(() => jarvis.onWakeWordTriggered = null);
      await incoming('wake');
      expect(starts, 1);
      await incoming('event', {'transcript': 'Hello Juniper, what time is it?'});
      expect(replies, 1);
      expect(jarvis.isInFollowUp, isTrue);
      await incoming('event', {'captureEnd': ''});
      final recognitionLogs = <String>[];
      final oldLog = debugPrint;
      debugPrint = (message, {wrapWidth}) {
        if (message?.startsWith('[JarvisService] Recognized speech') == true) {
          recognitionLogs.add(message!);
        }
      };
      try {
        await incoming('event', {'transcript': 'tell me about cats'});
      } finally {
        debugPrint = oldLog;
      }
      expect(recognitionLogs, ['[JarvisService] Recognized speech']);
      expect(spoken[0], matches(RegExp(r'^It is \d{1,2}:\d{2}(?: [AP]M)?\.$')));
      expect(spoken[1], 'Local model reply.');
      expect(chats, 1);
      expect(woken, ['what time is it?'], reason: 'once, with the words, and not for the follow-up');
      final times = jarvis.localVoiceTiming.last;
      expect(times.cancelled, isFalse);
      expect(times.marks.keys, containsAll(VoicePhase.values));
      expect(times.endpointToPlaybackMs, isNotNull);
      expect(times.summary(), isNot(contains('cats')));
      Future<void> say(String text) => incoming('event', {'transcript': text});
      final v0 = version; // the chat turn about cats was kept as an episode
      cancelNext = true;
      await say('remember my car is gray');
      expect(version, v0);
      await incoming('event', {'stopped': 'Stopped'});
      await incoming('wake');
      await say('remember my car is blue');
      expect(spoken, contains(contains('blue')));
      expect(version, v0);
      await say('yes');
      expect(version, v0 + 1);
      await incoming('event', {'stopped': 'Stopped'});
      await incoming('wake');
      await say('what is my car');
      expect(woken.last, 'what is my car', reason: 'her name already taken off');
      expect(spoken.last, contains('blue'));
      await say('forget my car');
      expect(version, v0 + 1);
      final checkedBefore = checkedCommits;
      await say('yes');
      expect(version, v0 + 2);
      expect(checkedCommits, checkedBefore + 1, reason: 'spoken Forget must use the native checked write');
      await incoming('event', {'stopped': 'Stopped'});
      expect(jarvis.isInFollowUp, isFalse);
      await incoming('wake');
      await say('what is my car');
      expect(spoken.last, isNot(contains('blue')));
      expect(chats, 1); // No private memory turn called the model.
      final launched = <String>[];
      var acceptsLaunch = true;
      messenger.setMockMethodCallHandler(
        const MethodChannel('installed_apps'),
        (call) async {
          expect(call.method, 'startApp');
          launched.add(call.arguments['package_name'] as String);
          return acceptsLaunch;
        },
      );
      await say('Can you open Pandora Radio for me?');
      expect(spoken.last, 'I asked Android to open Pandora.');
      await say('open my rock station on Pandora Radio');
      expect(spoken.last, contains('verified Pandora station shortcut'));
      await say('play my rock station on Pandora');
      expect(spoken.last, contains('verified Pandora station shortcut'));
      await say('Open YouTube');
      expect(spoken.last, 'I asked Android to open YouTube.');
      expect(launched, ['com.pandora.android', 'com.google.android.youtube']);
      acceptsLaunch = false;
      await say('open Pandora Radio');
      expect(spoken.last, "I couldn't open Pandora on this device.");
      expect(launched.last, 'com.pandora.android');
      expect(chats, 1); // Explicit app commands never fall back to chat.

      const images = MethodChannel('com.local.haley/generated_images');
      const id = 'g1760000000000-1234abcd';
      final versionHash = List.filled(64, 'a').join();
      final preview = Uint8List.fromList([1, 2, 3]);
      final calls = <String>[];
      var hasPictures = true;
      var deferRender = false;
      final renderStarted = Completer<void>();
      final delayedImage = Completer<Map<String, Object?>>();
      Map<String, Object?> row() => {
        'id': id,
        'version': versionHash,
        'label': 'a white cat with blue eyes',
      };
      // A spoken picture is a job on the one shared queue (#1077 item 2).
      final jobsDir = Directory.systemTemp.createTempSync('haley-wake-jobs-');
      final queue = HaleyJobQueue(jobsDir, owner: 'app');
      HaleyJobQueue.sharedForTest = queue;
      addTearDown(() async {
        HaleyJobQueue.sharedForTest = null;
        await queue.locked(() {});
        final temp = await Directory.systemTemp.resolveSymbolicLinks();
        final target = await jobsDir.resolveSymbolicLinks();
        expect(Directory(target).parent.path.toLowerCase(), temp.toLowerCase());
        for (var attempt = 0; ; attempt++) {
          try {
            await jobsDir.delete(recursive: true);
            break;
          } on FileSystemException catch (error) {
            if (attempt == 4 || !const [32, 33].contains(error.osError?.errorCode)) rethrow;
            await Future<void>.delayed(const Duration(milliseconds: 25));
          }
        }
      });
      messenger.setMockMethodCallHandler(images, (call) async {
        calls.add(call.method);
        switch (call.method) {
          case 'available': return true;
          case 'generate':
            expect((call.arguments as Map)['prompt'], 'a white cat with blue eyes');
            if (deferRender) {
              renderStarted.complete();
              return delayedImage.future;
            }
            return {...row(), 'preview': preview};
          case 'list': return [row()];
          case 'preview':
            expect(call.arguments, {'id': id, 'version': versionHash});
            return preview;
          case 'prepareExport':
            expect(call.arguments, {...row()}..remove('label')..addAll({
              'name': row()['label'],
              'destination': 'Pictures',
            }));
            return hasPictures
                ? {'status': 'REVIEW', 'token': 'native-review', 'destination': 'Pictures'}
                : {'status': 'WRONG_FOLDER'};
          case 'confirmExport':
            expect(call.arguments, 'native-review');
            return {'status': 'OK', 'bytes': 3};
          case 'cancel':
          case 'cancelExport': return null;
        }
        fail('Unexpected image call: ${call.method}');
      });
      await say('Generate me a picture of a white cat with blue eyes.');
      expect(spoken.last, startsWith('Making your picture now'));
      var jobs = await queue.view();
      expect(jobs, hasLength(1), reason: 'one job on the shared queue');
      expect(jobs.single.kind, 'picture');
      expect(jobs.single.state, JobState.done);
      // Off screen the news says it is ready; asking shows it, as before.
      await say('Can you show me that picture we generated earlier, please?');
      expect(jarvis.wakeImages.presentation.value?.bytes, preview);
      await say('Can you save that picture to our Pictures folder?');
      expect(spoken.last, contains('Say yes'));
      expect(calls, isNot(contains('confirmExport')));
      await say('no');
      expect(calls.last, 'cancelExport');
      expect(spoken.last, 'No picture was saved.');
      hasPictures = false;
      await say('save that picture to Pictures');
      expect(spoken.last, contains('have not saved'));
      expect(calls, isNot(contains('confirmExport')));
      hasPictures = true;
      await say('save that picture to Pictures');
      await say('yes');
      expect(calls.last, 'confirmExport');
      expect(spoken.last, 'I verified a PNG copy in Pictures.');
      await incoming('event', {'stopped': 'Stopped'});
      expect(jarvis.wakeImages.presentation.value, isNull);
      await incoming('wake');
      await say('Can you show me that picture we generated earlier, please?');
      expect(calls.reversed.take(2), ['preview', 'list']);
      expect(jarvis.wakeImages.presentation.value?.bytes, preview);
      await say('list the images we have generated');
      expect(jarvis.wakeImages.presentation.value?.labels, [row()['label']]);
      await say('show image number 1');
      expect(calls.last, 'preview');
      expect(chats, 1);
      deferRender = true;
      final pending = say('generate me a picture of a white cat with blue eyes');
      await renderStarted.future;
      await incoming('event', {'stopped': 'Stopped'});
      // Ending the conversation leaves the job on the queue (its card has Cancel and Stop).
      expect(calls.last, 'generate');
      final beforeLateImage = replies;
      delayedImage.complete({...row(), 'preview': preview});
      await pending;
      expect(jarvis.wakeImages.presentation.value, isNull);
      expect(replies, beforeLateImage);
      jobs = await queue.view();
      expect(jobs.where((j) => j.kind == 'picture'), hasLength(2), reason: 'one job per request, no duplicates');
      expect(jobs.every((j) => j.state == JobState.done), isTrue);
      // Said while she is still working: done next, not dropped. A "yes" from before is no answer.
      await incoming('event', {'stopped': 'Stopped'});
      await incoming('wake');
      final slow = Completer<String>(), asked = Completer<void>();
      messenger.setMockMethodCallHandler(const MethodChannel('com.local.haley/embedded_chat'), (call) async {
        if (!asked.isCompleted) asked.complete();
        return slow.future;
      });
      final working = say('tell me about cats');
      await asked.future;
      final spokenBefore = spoken.length;
      await say('what time is it');
      expect(spoken.length, spokenBefore, reason: 'she is still working');
      slow.complete('Cats are small.');
      await working;
      expect(spoken.last, startsWith('It is '), reason: 'what was said meanwhile is done next');
      await incoming('event', {'stopped': 'Stopped'});
      final before = replies;
      await say('current time');
      expect(replies, before);
      // "Stop" while she works is for that work: at once, and nothing held is done afterwards.
      await incoming('wake');
      final never = Completer<String>(), begun = Completer<void>();
      messenger.setMockMethodCallHandler(const MethodChannel('com.local.haley/embedded_chat'), (call) async {
        if (!begun.isCompleted) begun.complete();
        return never.future;
      });
      final stopping = say('tell me about dogs');
      await begun.future;
      await say('what time is it');
      final told = spoken.length;
      await say('Haley, stop');
      never.complete('Dogs are loyal.');
      await stopping;
      expect(spoken.skip(told).where((s) => s.startsWith('It is ')), isEmpty);
      // A reason from Android is shown as it was given, and is not an account of any later moment.
      await incoming('wake');
      await incoming('event', {'stopped': 'Android muted the microphone. Check microphone access and try again.'});
      expect(jarvis.microphoneProblem, startsWith('Android muted'));
      await incoming('wake');
      expect(jarvis.microphoneProblem, isNull);
      await incoming('event', {'stopped': 'Stopped'});
    },
  );

  test(
    'local wake follow-up: bare command while active, stop at 7.5s idle, ignore late, fresh wake only',
    () {
      // Documents the current Dart follow-up boundary (7500ms in
      // JarvisService._startFollowUpListening). Native VoiceConversation
      // IDLE_MS is 30000; production mismatch is intentional to record here,
      // not to change timers.
      fakeAsync((async) {
        SharedPreferences.setMockInitialValues({});
        debugDefaultTargetPlatformOverride = TargetPlatform.android;
        addTearDown(() => debugDefaultTargetPlatformOverride = null);

        final messenger =
            TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
        const wake = MethodChannel('com.local.haley/jarvis_wake');
        const voice = MethodChannel('com.local.haley/local_voice');
        const codec = StandardMethodCodec();

        Future<void> incoming(String name, [Object? args]) {
          return messenger.handlePlatformMessage(
            wake.name,
            codec.encodeMethodCall(MethodCall(name, args)),
            (_) {},
          );
        }

        void settle([Future<void>? future]) {
          var done = future == null;
          future?.whenComplete(() => done = true);
          for (var i = 0; i < 80 && !done; i++) {
            async.flushMicrotasks();
          }
          for (var i = 0; i < 40; i++) {
            async.flushMicrotasks();
          }
          if (future != null && !done) {
            fail('async work did not finish under fakeAsync');
          }
        }

        var starts = 0;
        var replies = 0;
        var stops = 0;
        var cancelClock = false;
        final spoken = <String>[];

        messenger.setMockMethodCallHandler(
          const MethodChannel('haley/owner_memory'),
          (call) async => {'status': 'EMPTY', 'version': 0, 'payload': null},
        );
        messenger.setMockMethodCallHandler(
          const MethodChannel('com.local.haley/embedded_chat'),
          (call) async => 'unused',
        );
        messenger.setMockMethodCallHandler(wake, (call) async {
          if (call.method == 'start') starts++;
          return true;
        });
        for (final name in [
          'flutter_tts',
          'com.privateagent/speech',
          'haley/bubble',
          'com.privateagent/accessibility',
        ]) {
          messenger.setMockMethodCallHandler(
            MethodChannel(name),
            (call) async => true,
          );
        }
        messenger.setMockMethodCallHandler(voice, (call) async {
          if (call.method == 'wakeStatus') {
            return {'label': 'Hello Juniper'};
          }
          if (call.method == 'stop') {
            stops++;
            // Mirror native onStopped so Dart clears the local-wake session.
            scheduleMicrotask(() {
              incoming('event', {'stopped': 'idle boundary'});
            });
            return true;
          }
          if (call.method == 'speakTracked') {
            spoken.add(call.arguments as String);
            final id = 'follow-${++replies}';
            scheduleMicrotask(() {
              if (cancelClock) {
                cancelClock = false;
                incoming('event', {'speechCancelled': id});
              } else {
                incoming('event', {'playbackRequested': id});
                incoming('event', {'spoken': id});
              }
            });
            return id;
          }
          return true;
        });

        final jarvis = JarvisService.instance;
        settle(jarvis.attachWakeTransport());
        // Clear singleton residue from the prior test in this file.
        settle(incoming('event', {'stopped': 'reset'}));
        settle(jarvis.stopListening());

        settle(incoming('wake'));
        expect(starts, 1);

        settle(incoming('event', {
          'transcript': 'Hello Juniper, what time is it?',
        }));
        expect(replies, 1);
        expect(spoken.last, matches(RegExp(r'^It is \d{1,2}:\d{2}(?: [AP]M)?\.$')));
        expect(jarvis.isInFollowUp, isTrue);
        expect(stops, 0);

        // Bare follow-up while the window is still active (no wake phrase).
        final afterWakeReply = replies;
        settle(incoming('event', {'transcript': 'current time'}));
        expect(replies, afterWakeReply + 1);
        expect(spoken.last, matches(RegExp(r'^It is \d{1,2}:\d{2}(?: [AP]M)?\.$')));
        expect(jarvis.isInFollowUp, isTrue);

        // Still inside the current 7.5s idle boundary after the bare follow-up.
        async.elapse(const Duration(milliseconds: 7499));
        settle();
        expect(stops, 0);
        expect(jarvis.isInFollowUp, isTrue);

        // Crossing the Dart idle boundary runs _stopWake → voice stop.
        async.elapse(const Duration(milliseconds: 1));
        settle();
        expect(stops, 1);
        expect(jarvis.isInFollowUp, isFalse);

        // Late transcript after idle stop is ignored (no fresh wake).
        final frozen = replies;
        settle(incoming('event', {'transcript': 'current time'}));
        expect(replies, frozen);

        // Resume only via a fresh wake handoff.
        settle(incoming('wake'));
        expect(starts, 2);
        settle(incoming('event', {
          'transcript': 'Hello Juniper, what time is it?',
        }));
        expect(replies, frozen + 1);
        expect(jarvis.isInFollowUp, isTrue);

        // An interrupted clock answer does not arm a fresh idle window.
        cancelClock = true;
        settle(incoming('event', {'transcript': 'current time'}));
        expect(jarvis.isInFollowUp, isFalse);
        expect(stops, 1);
      });
    },
  );
}
