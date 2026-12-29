import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:private_agent/services/haley_backup.dart';
import 'package:private_agent/services/haley_message_route.dart';
import 'package:private_agent/services/haley_owner_check.dart';
import 'package:private_agent/services/haley_sensor_record.dart';
import 'package:shared_preferences/shared_preferences.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  const channel = MethodChannel('haley/owner_check');
  final asked = <String>[];
  Object? answer;
  var secured = true;

  setUp(() {
    SharedPreferences.setMockInitialValues({});
    asked.clear();
    answer = 'OK';
    secured = true;
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger.setMockMethodCallHandler(channel, (call) async {
      if (call.method == 'available') return secured;
      asked.add((call.arguments as Map)['what'] as String);
      if (answer is Exception) throw PlatformException(code: 'x');
      return answer;
    });
  });

  final check = HaleyOwnerCheck.instance;

  test('off: nothing is asked; on: only the owner gets through, and every other answer stops it', () async {
    expect(await check.stops('Unlock Front Door'), isNull);
    expect(asked, isEmpty);
    expect(await check.setOn(true), isNull);
    expect(await check.stops('Unlock Front Door'), isNull);
    expect(asked.last, 'Unlock Front Door');
    for (final no in ['NO', 'NONE', 'LOCKED', 'BUSY', 'FAILED', null, Exception()]) {
      answer = no;
      expect(await check.stops('Unlock Front Door'), isNotNull, reason: '$no');
    }
  });

  test('buying: always the phone lock, unless the owner chose a second yes (owner, Dec 12)', () async {
    expect(await check.buys('Tap "Buy now"'), isNull);
    expect(asked, ['Tap "Buy now"']); // with "Check it's me" off
    answer = 'NO';
    expect(await check.buys('Use "Pay" on Shop', said: true), isNotNull);
    answer = 'NO';
    expect(await check.setFlag(HaleyOwnerCheck.twiceKey, true), isNotNull); // choosing it is the owner's own lock
    expect(await check.twice(), isFalse);
    answer = 'OK';
    expect(await check.setFlag(HaleyOwnerCheck.twiceKey, true), isNull);
    answer = 'NO';
    expect(await check.buys('Use "Pay" on Shop', said: true), isNull);
    expect(await check.buys('Tap "Buy now"'), isNotNull); // a step nobody can say twice
    expect(await check.allows(), isFalse);
    for (final yes in ['Buy now', 'Place your order', 'Pay \$4.99', 'Check out']) {
      expect(HaleyOwnerCheck.spends(yes), isTrue, reason: yes);
    }
    for (final (label, screen, yes) in [
      ('Subscribe', '1.2M views Share Download', false),
      ('Subscribe', 'Premium \$9.99 per month', true),
      ('Subscribe', 'Pro 4,99 € monthly', true),
      ('Subscribe', '', true),
      ('How to buy a house with no money down in 2026', '12K views', false),
      ('Place your order and pay with Visa ending in 1234', 'Total \$23.45', true),
      ('Buy now', 'nothing here', true),
      ('Confirm', '', true),
      ('Accept', 'Cookies. Order total \$23.45', false),
      ('Confirm and place the order', 'Your basket, 3 items', true),
      ('Are you ready to pay now?', 'Delivery Tuesday', true),
      ('Complete my purchase', 'Review', true),
      ('Confirm payment', 'Review', true),
      ('Proceed to payment', 'Review', true),
      ('Confirm', 'Order total \$23.45', true),
      ('Confirm', 'Delete this alarm?', false),
      ('Order', 'Total 12 €', true),
      ('Place on map', 'Orders', false),
      ('Why I pay for music', '12K views', false),
      ('Place your order and pay using saved card', 'Your basket, 3 items', true),
      ('I agree to the terms and want to pay now', 'Terms', true),
      ('Subscribe and pay with your saved card', 'Channel', true),
      ('Send money to the person you chose just now', 'Review', true),
      ('Save', '\$5.00', false),
    ]) {
      expect(HaleyOwnerCheck.spends(label, screen), yes, reason: '$label / $screen');
    }
    for (final no in ['Save', 'Payments history', 'Send', 'Display', 'Order history']) {
      expect(HaleyOwnerCheck.spends(no), isFalse, reason: no);
    }
  });

  test('turning it on or off needs the check itself, but a phone without a lock can turn it off', () async {
    answer = 'NO';
    expect(await check.setOn(true), isNotNull);
    expect(await check.on(), isFalse);
    answer = 'OK';
    await check.setOn(true);
    answer = 'NO';
    expect(await check.setOn(false), isNotNull);
    expect(await check.on(), isTrue);
    secured = false;
    expect(await check.setOn(false), isNull);
    expect(await check.on(), isFalse);
  });

  test('which messages are about money', () {
    for (final yes in ['I will send you the rent tomorrow, \$450', 'can you pay me 40 dollars', 'my account number is 12345678', 'venmo me the money', 'the pin is 4821', 'can you lend me two hundred', 'it cost me a grand', 'I owe you two k', 'five hundred dollars is fine', 'I will pay five thousand']) {
      expect(HaleyOwnerCheck.aboutMoney(yes), isTrue, reason: yes);
    }
    for (final no in ["I'm on my way, 10 minutes", 'happy 40th birthday', 'pay attention to the road', 'see you at 1530', 'call me when you land', 'send me the photo', 'we had a grand time', 'give me two minutes', 'there were five hundred people', 'send me two of them']) {
      expect(HaleyOwnerCheck.aboutMoney(no), isFalse, reason: no);
    }
  });

  test('which actions of a connected service move money', () {
    for (final (name, about) in [('create_payment', ''), ('refundCharge', ''), ('run', 'Sends funds to a person'), ('checkout', ''), ('do-it', 'Charge a customer'), ('place_order', '')]) {
      expect(HaleyOwnerCheck.moneyAction(name, name, about, const []), isTrue, reason: '$name $about');
    }
    expect(HaleyOwnerCheck.moneyAction('send', 'Send', 'Sends a message', const ['I will pay you 500 dollars']), isTrue);
    for (final (name, about) in [('find_page', 'Find a page'), ('charge_status', 'How full the battery is'), ('sort', 'Puts tasks in order'), ('transfer_owner', 'Gives a page to someone else')]) {
      expect(HaleyOwnerCheck.moneyAction(name, name, about, const ['rent']), isFalse, reason: '$name $about');
    }
  });

  test('a text about money waits for the check, others never ask', () async {
    final sent = <String>[];
    HaleyMessageRoute.sendForTest = (to, body) async {
      sent.add(body);
      return true;
    };
    HaleyMessageRoute.findForTest = (name) async => const [];
    addTearDown(() {
      HaleyMessageRoute.sendForTest = null;
      HaleyMessageRoute.findForTest = null;
    });
    await check.setOn(true);
    asked.clear();
    Future<String> text(String body) async {
      await HaleyMessageRoute.answer('text 555-010-0199 saying $body');
      return (await HaleyMessageRoute.answer('yes'))!.spoken;
    }

    await text('I am on my way');
    expect(asked, isEmpty);
    expect(sent, hasLength(1));
    answer = 'NO';
    expect(await text('I will send you 450 dollars'), contains('Nothing was sent'));
    expect(sent, hasLength(1));
    answer = 'OK';
    await text('I will send you 450 dollars');
    expect(sent, hasLength(2));
  });

  test('a backup neither holds the switch nor can turn it off', () {
    expect(HaleyBackup.neverBackedUp(HaleyOwnerCheck.key), isTrue);
  });

  test('the sensor record is kept when the check does not pass', () async {
    var deleted = 0;
    final record = HaleySensorRecord(status: () async => {}, forget: () async => ++deleted);
    await check.setOn(true);
    answer = 'NO';
    await record.answer('delete my sensor record');
    await record.answer('yes');
    expect(deleted, 0);
    answer = 'OK';
    await record.answer('delete my sensor record');
    await record.answer('yes');
    expect(deleted, 1);
  });
}
