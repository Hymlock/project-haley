import 'package:flutter_test/flutter_test.dart';
import 'package:private_agent/services/haley_internet_offer.dart';
import 'package:private_agent/services/haley_standard_commands.dart';

/// Owner, Dec 6: "it should offer to turn the internet on if you want, not just tell you
/// it's off and how to turn it on."
void main() {
  late bool online;
  late bool connected;
  late List<String> launched;
  var now = DateTime(2026, 12, 6, 16);

  HaleyInternetOffer make() => HaleyInternetOffer(
        setOnline: (on) async => online = on,
        reachable: () async => connected,
        launch: (s) async {
          launched.add(s.action);
          return true;
        },
        clock: () => now,
        waitForPanel: Duration.zero,
      );

  setUp(() {
    online = false;
    connected = true;
    launched = [];
    now = DateTime(2026, 12, 6, 16);
  });

  test('offers, and a yes turns online features on and runs the request again', () async {
    final o = make();
    expect(o.offer('what is the weather'), 'That needs the internet, and my online features are off. Want me to turn them on?');
    final r = await o.answer('yes please');
    expect(online, isTrue);
    expect(r!.spoken, 'Online features are on.');
    expect(r.retry, 'what is the weather');
    expect(o.pending, isNull, reason: 'one answer only');
  });

  test('no keeps Haley offline; anything else drops the offer and is handled normally', () async {
    final o = make();
    o.offer('weather');
    expect((await o.answer('no thanks'))!.spoken, 'Okay, I will stay offline.');
    expect(online, isFalse);
    o.offer('weather');
    expect(await o.answer('what time is it'), isNull);
    expect(o.pending, isNull);
    expect(online, isFalse);
  });

  test('no connection opens the internet panel for one tap; a stale offer is ignored', () async {
    connected = false;
    final o = make();
    o.offer('weather');
    final r = await o.answer('yes');
    expect(online, isTrue);
    expect(launched, ['android.settings.panel.action.INTERNET_CONNECTIVITY']);
    expect(r!.spoken, contains('connection check'));
    expect(r.retry, isNull);

    o.offer('weather');
    now = now.add(const Duration(minutes: 3));
    expect(await o.answer('yes'), isNull, reason: 'a yes minutes later is not an answer');
  });

  test('directions offer the same way', () async {
    final c = HaleyStandardCommands(
      launch: (s) async => true, online: () => false, lastReply: () => '',
      screenKey: (k) async => true, setBrightness: (v) async => true,
    );
    expect((await c.answer('navigate to the airport'))!.spoken,
        'Directions need the internet, and my online features are off. Want me to turn them on?');
    expect(HaleyInternetOffer.instance.pending, 'navigate to the airport');
  });

  test('switching Haley offline during the check neither opens Settings nor retries', () async {
    final offer = HaleyInternetOffer(
      setOnline: (on) async => online = on,
      onlineAllowed: () => online,
      reachable: () async { online = false; return true; },
      launch: (s) async { launched.add(s.action); return true; },
    );
    offer.offer('weather');
    final result = await offer.answer('yes');
    expect(result?.retry, isNull);
    expect(result?.spoken, contains('Online features are off'));
    expect(launched, isEmpty);
  });
}