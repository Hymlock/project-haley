import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:private_agent/services/haley_undo_doors.dart';

// Her screen and the wake card are two engines, each with its own list of phone channels. A channel
// that only one of them has fails quietly on the other: "silence my phone" never worked on the card
// (found Dec 13). Every channel and method of HaleyCalls is looked for on the card's side here.
void main() {
  /// Needs a window, a picker or her own page, or the card has its own native way.
  const screenOnly = {
    'com.local.haley/assistant_role': 'a page of Android settings, asked for on her Permissions page',
    'com.local.haley/jarvis_wake': 'her screen\'s microphone; the card has its own',
    'com.local.haley/tapped': 'Android handing her screen a tapped result while it is already in front; the card has no screen to bring up',
    'com.local.haley/permission_setup': 'the Permissions page; the card opens it',
    'com.local.haley/photo_picker': 'a picker',
    'com.local.haley/studio_script': 'the Studio page',
    'com.local.haley/studio_triggers': 'automatic starts run in her screen\'s engine only, or a workflow would start twice',
    'com.local.haley/voice_readiness': 'the voice page',
    'com.privateagent/speech': 'her screen\'s microphone',
    'haley/backup': 'the passphrase is typed on her page, never said',
    'haley/card_focus': 'the order of the card\'s own windows, registered by the card surface',
    'haley/code_scratchpad': 'the Code page',
    'haley/erase': 'ERASE is typed on her page',
    'haley/diagnostics': 'Save diagnostics is a button on her settings page; the owner picks where the file goes',
    'haley/interpreter': 'the interpreter is a page for two people to look at; the card opens it',
    'haley/move': 'the page that brings the old Haley over',
    'haley/office': 'the document editor\'s window',
    'haley/otp': 'the card does not read or type codes',
    'haley/share': 'what was shared into her screen; the card reads the inbox through haley/files',
    'haley/share_files': 'the same',
  };
  const screenMethods = {
    'com.local.haley/local_voice', // speaking and the microphone: the card's own service does them
    'com.privateagent/accessibility', // settings pages, sentry, air gestures, the visible camera
    'haley/live_camera', // the camera seen on her screen
    'haley/circle', // answered by HaleyCircle, in the document feature (haley_circle_test)
  };

  final native = {
    for (final f in Directory('android/app/src/main').listSync(recursive: true).whereType<File>())
      if (f.path.endsWith('.kt') || f.path.endsWith('.java'))
        f.uri.pathSegments.last.split('.').first: f.readAsStringSync().replaceAll(RegExp(r'(^|\s)//.*$', multiLine: true), ''),
  };
  Set<String> from(Set<String> roots, int steps) {
    var reach = roots;
    for (var i = 0; i < steps; i++) {
      final text = reach.map((n) => native[n]).join('\n');
      reach = {...reach, for (final n in native.keys) if (RegExp('\\b$n\\b(?:\\.register\\w*|\\()').hasMatch(text)) n};
    }
    return reach;
  }

  final reach = from({'HaleyHeadlessChannels', 'HaleyHeadless'}, 2);
  // Her screen's own registrars, read from what they really call: a class that only says in a
  // comment how to connect it is not connected (Studio's automatic starts, found Dec 13).
  final screen = from({'MainActivity', 'HaleyChannels'}, 2);
  List<String> onCard(String channel) => [for (final n in reach) if (native[n]!.contains('"$channel"')) native[n]!];
  bool ours(String c) => c.startsWith('haley/') || c.startsWith('com.local.haley/') || c.startsWith('com.privateagent/');

  /// Not registered by her screen, each for its own reason.
  const notOnScreen = {
    'haley/card_focus': 'the order of the card\'s own windows',
    'haley/card_host': 'how the wake panel talks to the card it draws',
    'com.local.haley/headless_turn': 'the way into the card\'s engine itself',
    'haley/office': 'the Office module, found by name and present only in builds that carry it',
  };

  test('every channel the tools use is on her screen too', () {
    final text = screen.map((n) => native[n]).join('\n');
    expect([for (final c in HaleyCalls.table.keys.where(ours)) if (!text.contains('"$c"') && !notOnScreen.containsKey(c)) c], isEmpty);
  });

  test('no phone side is written and then never connected', () {
    // Android starts JobService components by manifest name, not by a Java
    // constructor reachable from our activities. Require both declaration and
    // a scheduler reference before admitting one as an additional root.
    final manifest = File('android/app/src/main/AndroidManifest.xml').readAsStringSync();
    final jobs = <String>{};
    for (final service in RegExp(r'<service\b[^>]*>', multiLine: true).allMatches(manifest)) {
      final tag = service.group(0)!;
      if (!tag.contains('android.permission.BIND_JOB_SERVICE')) continue;
      final name = RegExp(r'android:name="([^"]+)"').firstMatch(tag)?.group(1)?.split('.').last;
      if (name != null && native.containsKey(name) &&
          native.values.any((text) => text.contains('ComponentName(') && text.contains('$name::class.java'))) {
        jobs.add(name);
      }
    }
    final all = from({'MainActivity', 'HaleyChannels', 'HaleyHeadlessChannels',
      'HaleyHeadless', 'HaleyAssistantSessionService', ...jobs}, 3);
    final loose = <String>[];
    native.forEach((name, text) {
      if (all.contains(name)) return;
      for (final m in RegExp(r'(?:MethodChannel|EventChannel)\(\s*[^,;]+,\s*"([^"]+)"').allMatches(text)) {
        loose.add('$name ${m[1]}');
      }
    });
    expect(loose, isEmpty);
  });

  test('no private phone code has lost its caller', () {
    // Her voice's volume step was left without one when the line above it moved (found Dec 13).
    const old = {'LocalVoice.java recognizer', 'LocalVoice.java finish'}; // the first recogniser; VoiceConversation hears now
    final loose = <String>[];
    for (final dir in ['android/app/src/main', 'android/app/src/haleyVoice']) {
      for (final f in Directory(dir).listSync(recursive: true).whereType<File>().where((f) => f.path.endsWith('.java') && f.path.contains('haley'))) {
        final text = f.readAsStringSync().replaceAll(RegExp(r'/\*.*?\*/', dotAll: true), '').replaceAll(RegExp(r'//.*'), '');
        for (final m in RegExp(r'private (?:static |final |synchronized )*[\w<>\[\], .?]+ (\w+)\([^;{}]*\)\s*(?:throws [\w., ]+)?\{').allMatches(text)) {
          if (RegExp('\\b${m[1]}\\b').allMatches(text).length < 2) loose.add('${f.uri.pathSegments.last} ${m[1]}');
        }
      }
    }
    expect(loose.where((l) => !old.contains(l)), isEmpty);
  });

  test('every channel the tools use is on the card too, or is listed here with why not', () {
    expect(reach.length, greaterThan(40));
    expect([for (final c in HaleyCalls.table.keys.where(ours)) if (onCard(c).isEmpty && !screenOnly.containsKey(c)) c], isEmpty);
    expect([for (final c in screenOnly.keys) if (onCard(c).isNotEmpty) c], isEmpty, reason: 'on the card now: take it off the list');
  });

  test('wake engine lifecycle calls and card window calls have distinct channels', () {
    Set<String> methods(String channel) =>
        HaleyCalls.table[channel]!.values.expand((v) => v.split(' ')).toSet();
    final source = native['HaleyHeadless']!;
    final start = source.indexOf('channel.setMethodCallHandler');
    final split = source.indexOf('cardChannel.setMethodCallHandler', start);
    final end = source.indexOf('cards = cardChannel', split);
    Set<String> actual(String handler) =>
        RegExp(r'"(\w+)"\.equals\(call.method\)').allMatches(handler).map((m) => m[1]!).toSet();
    expect(methods('com.local.haley/headless_turn'), actual(source.substring(start, split)));
    expect(methods('haley/card_host'), actual(source.substring(split, end)));
  });

  test('reflective live camera registers the real method contract on both engines', () {
    const channel = 'haley/live_camera';
    expect(onCard(channel), isNotEmpty);
    expect(screen.map((n) => native[n]).join('\n'), contains('"$channel"'));
    final camera = File('android/app/src/haleyDocument/java/com/local/haley/agent/camera/HaleyLiveCamera.java').readAsStringSync();
    final bridge = native['HaleyLiveCameraBridge']!;
    final switchLabels = RegExp(r'^\s*case\s+("[a-z]\w*"(?:\s*,\s*"[a-z]\w*")*)\s*(?::|->)', multiLine: true);
    final methodName = RegExp(r'"([a-z]\w*)"');
    final methods = {
      // Keep checking every actual label, including frame and readText in one shared arm.
      // Uppercase cases are native result statuses, not callable methods.
      for (final arm in switchLabels.allMatches(camera))
        for (final name in methodName.allMatches(arm[1]!)) name[1]!,
      if (bridge.contains('call.method == "say"')) 'say',
    };
    expect(HaleyCalls.table[channel]!.values.expand((v) => v.split(' ')).toSet(), methods);
  });

  test('notification permission status on both engines uses the same grant query', () {
    final method = RegExp(r'"isNotificationListenerEnabled"\s*->\s*\{?\s*result\.success\(com\.local\.haley\.agent\.HaleyNotificationGrant\.granted\(');
    expect(native['MainActivity'], matches(method));
    expect(onCard('com.privateagent/accessibility').any(method.hasMatch), isTrue);
  });

  test('and so is every method of those channels', () {
    final missing = <String>[];
    HaleyCalls.table.forEach((channel, kinds) {
      final sides = onCard(channel);
      // What a channel hands on to a class that answers some of its methods.
      sides.addAll([
        for (final s in [...sides])
          for (final m in RegExp(r'\b(\w+)\.handles\(').allMatches(s)) native[m[1]] ?? '',
      ]);
      if (sides.isEmpty || screenMethods.contains(channel)) return;
      for (final m in kinds.values.expand((v) => v.split(' '))) {
        if (m != '*' && !sides.any((s) => s.contains('"$m"'))) missing.add('$channel $m');
      }
    });
    expect(missing, isEmpty);
  });
}
