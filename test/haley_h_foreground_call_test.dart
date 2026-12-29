import 'package:flutter_test/flutter_test.dart';
import 'package:private_agent/services/haley_first_slice.dart';

void main() {
  final binding = TestWidgetsFlutterBinding.ensureInitialized();

  test(
    'foreground call keeps video, contact name and screen actions distinct',
    () {
      final normal = ForegroundCall.forOrder('Call Fixture Person')!;
      expect(normal.words, 'call Fixture Person');
      expect(normal.acknowledgment, contains('Fixture Person'));
      final video = ForegroundCall.forOrder('video call Fixture Person')!;
      expect(video.video, true);
      expect(video.words, 'video call Fixture Person');
      expect(video.acknowledgment, isNot(contains('Fixture Person')));
      expect(ForegroundCall.forOrder('call screen'), isNull);
      expect(ForegroundCall.forOrder('show my contacts'), isNull);
    },
  );

  test(
    'an expired foreground call does not read contacts or start a dial',
    () async {
      final messenger = binding.defaultBinaryMessenger;
      final effects = <String>[];
      messenger.allMessagesHandler = (channel, handler, message) async {
        if (channel.startsWith('flutter_contacts') ||
            channel == 'com.privateagent/accessibility') {
          effects.add(channel);
        }
        return handler?.call(message);
      };
      addTearDown(() => messenger.allMessagesHandler = null);
      for (final phrase in ['call Fixture Person', 'video call 555 0100']) {
        final order = ForegroundCall.forOrder(phrase)!;
        final reply = await order.answerer(active: () => false).answer(phrase);
        expect(reply?.spoken, contains('call request ended'));
        expect(reply?.result?['privateRead'], true);
      }
      expect(effects, isEmpty);
    },
  );
}
