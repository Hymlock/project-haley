import 'dart:convert';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:private_agent/screens/settings/haley_move_screen.dart';
import 'package:private_agent/services/haley_move.dart';
import 'package:private_agent/services/haley_move_words.dart';
import 'package:shared_preferences/shared_preferences.dart';

void main() {
  final messenger = TestWidgetsFlutterBinding.ensureInitialized().defaultBinaryMessenger;
  const move = MethodChannel('haley/move'), check = MethodChannel('haley/owner_check');
  late List<MethodCall> calls;
  late Map<String, Object?> answers;
  var owner = 'OK';

  setUp(() {
    SharedPreferences.setMockInitialValues({});
    calls = [];
    owner = 'OK';
    answers = {
      'about': {'status': 'OK', 'files': 3, 'bytes': 5 << 20, 'keys': 2, 'telegram': false, 'ready': false},
      'pick': 'content://x/1',
      'pack': {'status': 'OK', 'name': 'My Haley.haleymove', 'missed': <String>[]},
      'unpack': {'status': 'OK'},
      'progress': {'part': '', 'done': 0, 'total': 0},
    };
    messenger.setMockMethodCallHandler(move, (c) async {
      calls.add(c);
      return answers[c.method];
    });
    messenger.setMockMethodCallHandler(const MethodChannel('haley/models'), (_) async => null);
    messenger.setMockMethodCallHandler(check, (c) async => c.method == 'available' ? true : owner);
  });

  test('every place Haley keeps settings or files is named in the move: it goes along or it stays on purpose', () {
    final native = [
      for (final f in Directory('android').listSync(recursive: true))
        if (f is File && (f.path.endsWith('.kt') || f.path.endsWith('.java')) && f.path.contains('src') && !f.path.contains('build${Platform.pathSeparator}')) f,
    ];
    final policy = native.singleWhere((f) => f.path.endsWith('MovePolicy.java')).readAsStringSync();
    final files = <String>{}, places = <String>{};
    for (final f in native) {
      final t = f.readAsStringSync();
      for (final m in RegExp(r'getSharedPreferences\(\s*"([^"]+)"|(?:PREFS|SEEN) = "([^"]+)"').allMatches(t)) {
        files.add(m[1] ?? m[2]!);
      }
      for (final m in RegExp(r'(?:[nN]oBackupFilesDir(?:\(\))?|[fF]ilesDir(?:\(\))?), ?"([^"]+)"').allMatches(t)) {
        places.add(m[1]!);
      }
    }
    expect(files.where((n) => !policy.contains('"$n"')), isEmpty, reason: 'add it to PREFS or STAYING in MovePolicy');
    // Models, caches, half-done work, the pairing, and what is made again by itself.
    const staying = {
      'haley', // haley/incoming: a file still arriving; filed once it is whole
      'captures', 'office-work', 'amy-medium-v1', 'diagnostics', 'nemotron-speech.loading', 'adb', 'haley-jobs', 'sensor-record', 'sensor-store', 'sensor-forgotten',
      'stable-audio-open-small-q4', 'language-models', 'image-sdxs', 'haley-memory', 'haley_chat_handed', 'haley-digest.json',
      'haley-digest.json.tmp', 'share-inbox', 'haley-semantic', 'haley-move', 'backups', 'haley-memory/owner_memory.sealed', 'model-', 'haley/song-jobs/',
    };
    expect(places.where((n) => !staying.contains(n) && !policy.contains('"$n"')), isEmpty, reason: 'does it go along, or stay on purpose?');
  });

  test('six plain words, and a slip is named before the long check', () {
    final w = haleyMoveWords.trim().split(RegExp(r'\s+'));
    expect(w.toSet().length, w.length);
    expect(w.length, greaterThan(500));
    expect(w.every(RegExp(r'^[a-z]{3,9}$').hasMatch), isTrue);
    final six = haleySixWords();
    expect(six.split(' '), hasLength(6));
    expect(haleyWordsWrong(six), isNull);
    expect(haleyWordsWrong(six.toUpperCase().replaceAll(' ', ',  ')), isNull);
    expect(haleyWordsWrong('apple aple'), contains('"aple"'));
    expect(haleyWordsWrong('apple river'), contains('There are six'));
  });

  Future<void> show(WidgetTester t) async {
    t.view.physicalSize = const Size(1080, 3200);
    t.view.devicePixelRatio = 2.6;
    addTearDown(t.view.reset);
    await t.pumpWidget(MaterialApp(home: HaleyMoveScreen(move: HaleyMove())));
    await t.pumpAndSettle();
  }

  testWidgets('taking her along: the owner is asked, the words are shown once, and the file is made', (t) async {
    await show(t);
    await t.tap(find.text('Make it'));
    await t.pumpAndSettle();
    final words = t.widget<SelectableText>(find.byType(SelectableText)).data!;
    expect(haleyWordsWrong(words), isNull);
    await t.tap(find.text('I have them'));
    await t.pumpAndSettle();
    await t.pump(const Duration(seconds: 1));
    final pack = calls.singleWhere((c) => c.method == 'pack').arguments as Map;
    expect(pack['words'], words);
    expect(pack['keys'], true);
    expect(pack['telegram'], false);
    expect(find.textContaining('checked from end to end'), findsOneWidget);
    expect(find.textContaining(words), findsNothing);
  });

  testWidgets('somebody else cannot take her along', (t) async {
    owner = 'NO';
    await show(t);
    await t.tap(find.text('Make it'));
    await t.pumpAndSettle();
    expect(calls.any((c) => c.method == 'pack' || c.method == 'pick'), isFalse);
    expect(find.textContaining("couldn't check it was you"), findsOneWidget);
  });

  testWidgets('bringing her in: wrong words change nothing and can be typed again; only a yes starts her again', (t) async {
    answers['unpack'] = {'status': 'WRONG_WORDS'};
    await show(t);
    await t.tap(find.text('Choose'));
    await t.pumpAndSettle();
    await t.enterText(find.byType(TextField), 'apple river stone candle forest window');
    await t.tap(find.text('Open'));
    await t.pumpAndSettle();
    expect(find.textContaining('Those six words do not open this file'), findsWidgets);
    answers['unpack'] = {'status': 'OK'};
    await t.tap(find.text('Open'));
    await t.pumpAndSettle();
    expect(calls.any((c) => c.method == 'restart'), isFalse);
    await t.tap(find.text('Put it in place').last);
    await t.pumpAndSettle();
    expect(calls.any((c) => c.method == 'restart'), isTrue);
    await t.pump(const Duration(seconds: 2));
  });

  testWidgets('after the move she opens once on what is left to do', (t) async {
    SharedPreferences.setMockInitialValues({
      'haley_move_result_v1': jsonEncode({'from': 'com.old', 'had': ['microphone'], 'memory': true, 'settings': 40, 'files': 3, 'keys': 2, 'skipped': []}),
    });
    answers['installed'] = true;
    expect(await HaleyMove.justArrived(), isTrue);
    expect(await HaleyMove.justArrived(), isFalse);
    await show(t);
    expect(find.text('She is here'), findsOneWidget);
    expect(find.text('Remove the old Haley'), findsOneWidget);
    expect(find.text('Sign in to your accounts'), findsOneWidget);
  });
}
