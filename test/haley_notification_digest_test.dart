import 'dart:async';

import 'package:flutter/services.dart';
import 'package:private_agent/services/haley_experience.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:private_agent/services/haley_notification_digest.dart';
import 'package:private_agent/services/haley_skill_book.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'support/haley_both_ways.dart';

void main() {
  final binding = TestWidgetsFlutterBinding.ensureInitialized();
  const channel = MethodChannel('test/digest');
  final now = DateTime(2026, 12, 6, 18, 0);
  Map<String, Object> n(String pkg, String app, String title, String text, int minutesAgo, {String cat = '', String group = ''}) => {
        'pkg': pkg, 'app': app, 'title': title, 'text': text, 'category': cat, 'group': group,
        'at': now.subtract(Duration(minutes: minutesAgo)).millisecondsSinceEpoch,
      };
  final items = [
    n('com.whatsapp', 'WhatsApp', 'Sam', 'Are we still on for dinner?', 50, cat: 'msg'),
    n('com.whatsapp', 'WhatsApp', 'Sam', 'I can bring dessert', 40, cat: 'msg'),
    n('com.google.android.apps.messaging', 'Messages', 'Mum', 'Call me when you can', 30),
    n('com.google.android.dialer', 'Phone', 'Missed call', 'Dentist', 20, cat: 'missed_call'),
    n('com.google.android.gm', 'Gmail', 'Invoice 4411', 'Your invoice is ready', 15, cat: 'email'),
    n('com.google.android.youtube', 'YouTube', 'New video', 'x', 10),
    n('com.amazon.mShop', 'Amazon', 'Delivered', 'Your parcel was delivered', 5),
  ];
  Object? since;

  Future<Map<String, Object>> validateCurrent([bool reader = true]) async {
    final p = await SharedPreferences.getInstance();
    return {'reader': reader, 'on': p.getBool(HaleyNotificationDigest.keyOn) == true,
      'locked': false, 'epoch': p.getString('haley_digest_epoch') ?? ''};
  }

  setUp(() {
    SharedPreferences.setMockInitialValues({HaleyNotificationDigest.keyOn: true});
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger.setMockMethodCallHandler(channel, (call) async {
      if (call.method == 'list') {
        since = (call.arguments as Map)['since'];
        return {'reader': true, 'on': true, 'items': items};
      }
      if (call.method == 'validate') return validateCurrent();
      return null;
    });
  });

  test('what did I miss: grouped, most important first, then marks read', () async {
    final d = HaleyNotificationDigest(channel: channel, clock: () => now);
    final r = (await d.answer('what did I miss?'))!.spoken;
    expect(r, startsWith('Since 6 AM:'), reason: 'first time looks back 12 hours');
    expect(r.indexOf('3 messages'), lessThan(r.indexOf('call notice')));
    expect(r, contains('2 from Sam on WhatsApp: "I can bring dessert"'));
    expect(r, contains('Mum'));
    expect(r, contains('1 email: Invoice 4411'));
    expect(r, contains('2 other notifications from'));
    expect(since, now.subtract(const Duration(hours: 12)).millisecondsSinceEpoch);
    await d.answer('catch me up');
    expect(since, now.millisecondsSinceEpoch, reason: 'the second ask starts where the first ended');
  });

  test('from a person, off switch, and routing', () async {
    final d = HaleyNotificationDigest(channel: channel, clock: () => now);
    expect((await d.answer('did Mum message me'))!.spoken, contains('Call me when you can'));
    expect((await d.answer('any messages from Bob'))!.spoken, 'I found no message from Bob in today’s saved notifications.');
    SharedPreferences.setMockInitialValues({});
    expect((await d.answer('what did I miss'))!.spoken, contains('digest is off'));
    expect(HaleyNotificationDigest.wants('what did I miss today'), isTrue);
    expect(HaleyNotificationDigest.wants('read my notifications'), isTrue);
    expect(HaleySkillBook.match('what did I miss')?.id, 'phone.digest');
  });

  test('person lookup keeps the requested notification type and exact name', () async {
    final data = [
      n('com.google.android.apps.messaging', 'Messages', 'Sam', 'Synthetic text', 40, cat: 'msg'),
      n('com.google.android.apps.messaging', 'Messages', 'Samantha', 'Wrong person', 30, cat: 'msg'),
      n('com.google.android.dialer', 'Phone', 'Missed call', 'Sam', 20, cat: 'missed_call'),
      n('com.google.android.gm', 'Gmail', 'Sam', 'Synthetic email', 10, cat: 'email'),
    ];
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(channel, (call) async => {'reader': true, 'on': true, 'items': data});
    final d = HaleyNotificationDigest(channel: channel, clock: () => now);
    final text = (await d.answer('did Sam text me'))!.spoken;
    expect(text, contains('Synthetic text'));
    expect(text, isNot(contains('Wrong person')));
    expect(text, isNot(contains('Synthetic email')));
    expect((await d.answer('did Sam call me'))!.spoken, contains('Phone'));
    expect((await d.answer('any emails from Sam'))!.spoken, contains('Synthetic email'));
    expect((await d.answer('did Alex call me'))!.spoken, isNot(contains('Yes')));
  });

  test('catch-up does not skip an older posted notice saved after the first snapshot', () async {
    final start = now.millisecondsSinceEpoch;
    var current = now;
    // This notice arrived after the app captured the request's wall time but
    // before the native snapshot. Declaring order 3 read must include it.
    final one = {...n('com.whatsapp', 'WhatsApp', 'Sam', 'First saved notice', 10),
      'at': start + 1, 'order': 3};
    final delayed = {...n('com.whatsapp', 'WhatsApp', 'Ari', 'Delayed synthetic notice', 9), 'order': 4};
    final rows = [one];
    int? savedOrder;
    final d = HaleyNotificationDigest(channel: channel, clock: () => current);
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(channel, (call) async {
      if (call.method == 'validate') return validateCurrent();
      final args = call.arguments as Map;
      if (call.method == 'consume') {
        savedOrder = args['through'] as int;
        final prefs = await SharedPreferences.getInstance();
        await prefs.setString('haley_digest_sequence', ':$savedOrder');
        return {...await validateCurrent(), 'saved': true};
      }
      expect(call.method, 'list');
      final after = args['afterOrder'] as int?;
      return {
        'reader': true, 'on': true, 'through': rows.last['order'],
        'items': rows.where((r) => after != null ? (r['order'] as int) > after
            : (r['at'] as int) > (args['since'] as int)).toList(),
      };
    });
    expect((await d.answer('what did I miss'))!.spoken, contains('First saved notice'));
    rows.add(delayed);
    current = DateTime.fromMillisecondsSinceEpoch(start + 60000);
    final answer = (await d.answer('catch me up'))!.spoken;
    expect(answer, contains('Delayed synthetic notice'));
    expect(answer, isNot(contains('First saved notice')));
    expect(savedOrder, 4);
    expect((await d.answer('catch me up'))!.spoken, isNot(contains('Delayed synthetic notice')));
  });

  test('a catch-up snapshot that lost the native cursor race is not read twice', () async {
    final ticket = Completer<void>();
    final settle = Completer<Map<String, Object>>();
    final p = await SharedPreferences.getInstance();
    await p.setString('haley_digest_sequence', ':3');
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(channel, (call) async {
      if (call.method == 'validate') return validateCurrent();
      if (call.method == 'consume') {
        expect((call.arguments as Map)['afterOrder'], 3);
        expect((call.arguments as Map)['through'], 4);
        ticket.complete();
        return settle.future;
      }
      expect(call.method, 'list');
      return {'reader': true, 'on': true, 'through': 4,
        'items': [{...n('com.whatsapp', 'WhatsApp', 'Sam', 'A single private fixture', 10), 'order': 4}]};
    });
    final d = HaleyNotificationDigest(channel: channel, clock: () => now);
    final pending = d.answer('catch me up');
    await ticket.future;
    // The other engine has committed these same previews. The native CAS
    // rejects the old head rather than asking Flutter to mark or read again.
    await p.setString('haley_digest_sequence', ':4');
    settle.complete({...await validateCurrent(), 'saved': false});
    final reply = (await pending)!.spoken;
    expect(reply, isNot(contains('A single private fixture')));
    expect(reply, contains('Ask again for the current digest'));
    expect(p.getString('haley_digest_sequence'), ':4');
  });

  test('asking about this morning neither includes afternoon nor consumes catch-up', () async {
    final data = [
      n('com.whatsapp', 'WhatsApp', 'Sam', 'Before noon fixture', 390, cat: 'msg'),
      n('com.whatsapp', 'WhatsApp', 'Sam', 'Afternoon fixture', 30, cat: 'msg'),
    ];
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(channel, (call) async {
      if (call.method == 'validate') return validateCurrent();
      since = (call.arguments as Map)['since'];
      return {'reader': true, 'on': true, 'items': data};
    });
    final d = HaleyNotificationDigest(channel: channel, clock: () => now);
    final morning = (await d.answer('what did I miss this morning'))!.spoken;
    expect(morning, contains('Before noon fixture'));
    expect(morning, isNot(contains('Afternoon fixture')));
    expect(since, DateTime(now.year, now.month, now.day).millisecondsSinceEpoch);
    await d.answer('catch me up');
    expect(since, now.subtract(const Duration(hours: 12)).millisecondsSinceEpoch);
  });

  test('overnight includes last evening and early morning, but excludes daytime', () async {
    final data = [
      n('com.whatsapp', 'WhatsApp', 'Sam', 'Night fixture', 750, cat: 'msg'),
      n('com.whatsapp', 'WhatsApp', 'Sam', 'Six AM is not overnight', 720, cat: 'msg'),
      n('com.whatsapp', 'WhatsApp', 'Sam', 'Afternoon fixture', 30, cat: 'msg'),
    ];
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(channel, (_) async => {'reader': true, 'on': true, 'items': data});
    final d = HaleyNotificationDigest(channel: channel, clock: () => now);
    expect((await d.answer('what did I miss overnight'))!.spoken,
        'Overnight: 1 message. Sam on WhatsApp: "Night fixture".');
  });

  test('typed app and wake read the same exact notification; locked wake does not read', () async {
    final h = await HaleyBothWays.start(binding, standIn: false);
    final prefs = await SharedPreferences.getInstance();
    await prefs.setBool(HaleyNotificationDigest.keyOn, true);
    var reads = 0;
    h.answers['haley/digest.validate'] = (_) => {'reader': true, 'on': true, 'epoch': ''};
    h.answers['haley/digest.list'] = (_) {
      reads++;
      return {
        'reader': true,
        'on': true,
        'items': [
          {'pkg': 'com.whatsapp', 'app': 'WhatsApp', 'title': 'Sam',
            'category': 'msg', 'text': 'Synthetic compare fixture',
            'at': DateTime.now().millisecondsSinceEpoch - 50},
        ],
      };
    };
    for (final run in [h.screen, h.card]) {
      await run('did Sam text me');
      expect(h.spoken, contains('Synthetic compare fixture'));
      expect(h.asked, isEmpty);
    }
    expect(reads, 2);
    await h.card('did Sam text me', unlocked: false);
    expect(h.spoken, contains('Unlock'));
    expect(h.spoken, isNot(contains('Synthetic compare fixture')));
    expect(reads, 2);
  });

  test('a reply that finishes after lock does not expose private previews', () async {
    var locked = false;
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(channel, (_) async {
      locked = true;
      return {'reader': true, 'on': true, 'items': items};
    });
    final d = HaleyNotificationDigest(channel: channel, clock: () => now);
    final answer = await runZoned(() => d.answer('what did I miss'),
        zoneValues: {HaleyExperience.lockedZoneKey: () => locked});
    expect(answer!.spoken, contains('Unlock'));
    expect(answer.spoken, isNot(contains('4411')));
  });

  test('an off-on cycle cannot reuse a preview from before the owner cleared it', () async {
    final prefs = await SharedPreferences.getInstance();
    await prefs.setString('haley_digest_epoch', 'fixture-before');
    final running = Completer<void>();
    final reply = Completer<Map<String, Object>>();
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(channel, (call) async {
      expect(call.method, 'list');
      running.complete();
      return reply.future;
    });
    final d = HaleyNotificationDigest(channel: channel, clock: () => now);
    final pending = d.answer('what did I miss');
    await running.future;
    await prefs.setBool(HaleyNotificationDigest.keyOn, false);
    await prefs.setString('haley_digest_epoch', 'fixture-after');
    await prefs.setBool(HaleyNotificationDigest.keyOn, true);
    reply.complete({'reader': true, 'on': true, 'epoch': 'fixture-before', 'items': items});
    final answer = (await pending)!.spoken;
    expect(answer, contains('setting changed'));
    expect(answer, isNot(contains('4411')));
    expect(prefs.containsKey('haley_digest_read_at'), isFalse);
    expect(prefs.containsKey('haley_digest_cursor'), isFalse);
    await prefs.setString('haley_digest_cursor', 'fixture-before:${now.millisecondsSinceEpoch}');
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(channel, (call) async {
      if (call.method == 'validate') return validateCurrent();
      since = (call.arguments as Map)['since'];
      return {'reader': true, 'on': true, 'epoch': 'fixture-after',
        'items': [n('com.whatsapp', 'WhatsApp', 'New', 'New-session fixture', 5)]};
    });
    final current = (await d.answer('what did I miss'))!.spoken;
    expect(current, contains('New-session fixture'));
    expect(current, isNot(contains('4411')));
    expect(since, now.subtract(const Duration(hours: 12)).millisecondsSinceEpoch);
    expect(prefs.getString('haley_digest_cursor'), 'fixture-after:${now.millisecondsSinceEpoch}');
  });

  test('unreadable digest storage cannot become an empty digest or move the read cursor', () async {
    final readable = <bool>[false, true];
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(channel, (call) async {
      if (call.method == 'validate') return validateCurrent();
      final ready = readable.removeAt(0);
      return {'reader': true, 'on': true, 'readable': ready, 'incomplete': true,
        'items': ready ? items : const []};
    });
    final d = HaleyNotificationDigest(channel: channel, clock: () => now);
    final error = (await d.answer('what did I miss'))!.spoken;
    expect(error, contains('could not read'));
    expect(error, isNot(contains('No saved')));
    final prefs = await SharedPreferences.getInstance();
    expect(prefs.containsKey('haley_digest_read_at'), isFalse);
    final success = (await d.answer('what did I miss'))!.spoken;
    expect(success, contains('Invoice 4411'));
    expect(success, contains('Some notifications could not be saved'));
  });

  test('settings do not treat a failed native switch or delete as success', () async {
    final d = HaleyNotificationDigest(channel: channel);
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(channel, (call) async {
      expect(call.method, 'setEnabled');
      expect(call.arguments, {'enabled': false});
      return {'enabled': false, 'saved': true, 'cleared': false};
    });
    final clear = await d.setOn(false);
    expect(clear.enabled, isFalse);
    expect(clear.problem, contains('could not remove'));
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(channel, (_) async => {'enabled': false, 'saved': false});
    final enable = await d.setOn(true);
    expect(enable.enabled, isFalse);
    expect(enable.problem, contains('could not save'));
  });

  test('revoking notification access after the list reply prevents disclosure and cursor advance', () async {
    final calls = <String>[];
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(channel, (call) async {
      calls.add(call.method);
      if (call.method == 'list') {
        return {'reader': true, 'on': true, 'items': items};
      }
      expect(call.method, 'validate');
      return {'reader': false, 'on': true, 'locked': false, 'epoch': ''};
    });
    final d = HaleyNotificationDigest(channel: channel, clock: () => now);
    final answer = (await d.answer('what did I miss'))!.spoken;
    expect(answer, contains('need the Haley message reader'));
    expect(answer, isNot(contains('Invoice 4411')));
    expect(calls, ['list', 'validate']);
    final p = await SharedPreferences.getInstance();
    expect(p.containsKey('haley_digest_read_at'), isFalse);
    expect(p.containsKey('haley_digest_cursor'), isFalse);
  });

  test('revoked access or digest off reads no saved previews', () async {
    for (final state in [{'reader': false, 'on': true}, {'reader': true, 'on': false}]) {
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger.setMockMethodCallHandler(channel, (call) async =>
          {...state, 'items': [n('com.whatsapp', 'WhatsApp', 'Sam', 'synthetic preview', 30)]});
      final r = (await HaleyNotificationDigest(channel: channel, clock: () => now).answer('what did I miss'))!.spoken;
      expect(r, isNot(contains('synthetic preview')));
      expect(r, state['reader'] == false ? contains('message reader') : contains('digest is off'));
    }
  });
}
