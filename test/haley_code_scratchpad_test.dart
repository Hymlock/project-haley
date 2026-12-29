import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:private_agent/screens/settings/haley_code_scratchpad_button.dart';
import 'package:private_agent/services/haley_code_scratchpad.dart';
import 'package:private_agent/services/haley_skill_book.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  const channel = MethodChannel('haley/code_scratchpad');
  final calls = <MethodCall>[];

  setUp(() {
    calls.clear();
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(channel, (call) async {
          calls.add(call);
          if (call.method == 'available') return true;
          if (call.method == 'open') return call.arguments == null;
          return null;
        });
  });

  tearDown(() {
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(channel, null);
  });

  test('matchOpenScratchpad accepts owner phrases only', () {
    expect(matchOpenScratchpad('open the scratchpad'), 'open');
    expect(
      matchOpenScratchpad('please open the javascript scratchpad'),
      'open',
    );
    expect(matchOpenScratchpad('run rm -rf /'), isNull);
    expect(matchOpenScratchpad('function x(){return 1}'), isNull);
    expect(matchOpenScratchpad('open the document camera'), isNull);
  });

  test('openFromOwner uses available+open with no script args', () async {
    final msg = await HaleyCodeScratchpad().openFromOwner();
    expect(msg, contains('Opening the JavaScript scratchpad'));
    expect(calls.map((c) => c.method), ['available', 'open']);
    expect(calls.every((c) => c.arguments == null), isTrue);
  });

  test('denial when native open returns false', () async {
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(channel, (call) async {
          if (call.method == 'available') return true;
          if (call.method == 'open') return false;
          return null;
        });
    final msg = await HaleyCodeScratchpad().openFromOwner();
    expect(msg, contains('Unlock the phone'));
  });

  testWidgets('settings gives the same unlock guidance for a blocked launch', (
    tester,
  ) async {
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(channel, (call) async {
          if (call.method == 'available') return true;
          if (call.method == 'open') {
            expect(call.arguments, isNull);
            return false;
          }
          return null;
        });
    await tester.pumpWidget(
      const MaterialApp(home: Scaffold(body: HaleyCodeScratchpadButton())),
    );
    await tester.pumpAndSettle();
    await tester.tap(find.text('JavaScript scratchpad'));
    await tester.pumpAndSettle();
    expect(find.textContaining('Unlock the phone'), findsOneWidget);
  });

  test('skill-book utterances are accepted by the opener', () {
    final skill = HaleySkillBook.match('open the scratchpad')!;
    expect(skill.id, 'code.scratchpad');
    for (final phrase in skill.say) {
      expect(matchOpenScratchpad(phrase), 'open', reason: phrase);
    }
  });

  test('unavailable build', () async {
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(channel, (call) async {
          if (call.method == 'available') return false;
          return null;
        });
    final msg = await HaleyCodeScratchpad().openFromOwner();
    expect(msg, contains('not available'));
  });
}
