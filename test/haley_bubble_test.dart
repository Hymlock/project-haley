import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:private_agent/services/haley_bubble.dart';
import 'package:private_agent/services/haley_first_slice.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  const channel = MethodChannel('haley/bubble');
  final messenger = TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
  final calls = <String>[];
  var on = false, allowed = true, works = true;

  setUp(() {
    calls.clear();
    on = false;
    allowed = works = true;
    messenger.setMockMethodCallHandler(channel, (call) async {
      calls.add('${call.method}${call.arguments ?? ''}');
      return switch (call.method) {
        'isOn' => on,
        'allowed' => allowed,
        'show' => works && (on = true),
        'hide' => works && !(on = false),
        _ => null,
      };
    });
  });

  test('only an instruction of its own changes it', () {
    expect(HaleyBubble.voiceAction('show the floating bubble'), isTrue);
    expect(HaleyBubble.voiceAction('Please hide the bubble!'), isFalse);
    expect(HaleyBubble.voiceAction('turn on the floating Haley bubble'), isTrue);
    for (final words in ['tell me about the floating bubble', 'open the floating bubble and read the screen', "don't activate floating copilot"]) {
      expect(HaleyBubble.voiceAction(words), isNull);
    }
  });

  test('by voice a missing permission is told, never asked for', () async {
    allowed = false;
    expect(await answerFloatingBubble('what is the floating bubble?'), isNull);
    expect(calls, isEmpty);
    expect((await answerFloatingBubble('show the floating bubble'))?.spoken, contains('Permissions screen'));
    expect(calls, ['isOn', 'allowed']);
  });

  test('on, already on, off, and a refusal is never called done', () async {
    expect(await HaleyBubble.instance.change(true), contains('is on'));
    expect(await HaleyBubble.instance.change(true), contains('already on'));
    expect(await HaleyBubble.instance.change(false), contains('is off'));
    works = false;
    expect(await HaleyBubble.instance.change(true), contains('couldn’t'));
    expect(HaleyBubble.instance.on, isFalse);
  });

  test('it hears only when work starts and when all of it has ended', () async {
    HaleyBubble.instance
      ..working('talk', true)
      ..working('task', true)
      ..working('talk', false)
      ..working('talk', false)
      ..working('task', false);
    await Future<void>.delayed(Duration.zero);
    expect(calls, ['workingtrue', 'workingfalse']);
  });
}
