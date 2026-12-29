import 'package:flutter/services.dart';
import 'package:flutter_contacts/flutter_contacts.dart' show Contact, Phone, Label, PhoneLabel;
import 'package:flutter_test/flutter_test.dart';
import 'package:private_agent/services/haley_sensor_desk.dart';
import 'package:private_agent/services/haley_sensor_fall.dart';
import 'package:private_agent/services/haley_sensor_insight.dart';
import 'package:private_agent/services/haley_sensor_query.dart';
import 'package:private_agent/services/haley_sensor_tracker.dart';
import 'package:private_agent/services/haley_sensor_uses.dart';
import 'package:private_agent/services/haley_sensor_gate.dart';
import 'package:shared_preferences/shared_preferences.dart';

void main() {
  var recordOn = <String, Object?>{'battery': true, 'environment': true, 'motion': true};
  TestWidgetsFlutterBinding.ensureInitialized();
  const channel = MethodChannel('haley/sensor_record');
  late List<Object?> alerts;
  var blobs = <String, String>{};
  var now = DateTime(2026, 12, 13, 18);
  var saveFails = false;

  setUp(() {
    now = DateTime(2026, 12, 13, 18);
    saveFails = false;
    SharedPreferences.setMockInitialValues({});
    HaleySensorFall.requestText = () async => true;
    HaleySensorFall.resolve = (name) async => [
      Contact(displayName:name, phones:[Phone(number:name == 'Sam' ? '+15550001' : '+15550002')]),
    ];
    var enabled = false;
    alerts = [];
    blobs = {};
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(channel, (c) async {
      final a = (c.arguments as Map?) ?? const {};
      if (c.method == 'fallConfigure') {
        enabled = a['enable'] == true;
        if (enabled) {
          final p = await SharedPreferences.getInstance();
          await p.setString(HaleySensorFall.numberKey, a['number'] as String);
          await p.setString(HaleySensorFall.contactKey, a['name'] as String);
        }
        return 'saved';
      }
      return switch (c.method) {
        'fallStatus' => enabled,
        'alerts' => alerts,
        'setAlerts' => (alerts = a['list'] as List, true).$2,
        'mayAlert' => true,
        'blob' => blobs['${a['name']}'],
        'setBlob' => saveFails ? false : (blobs['${a['name']}'] = a['text'] as String, true).$2,
        'claimBlob' => blobs['${a['name']}'] != null && blobs['${a['name']}']!.compareTo(a['text'] as String) >= 0
            ? false
            : (blobs['${a['name']}'] = a['text'] as String, true).$2,
        'status' => recordOn,
        'capabilities' => {
            for (final n in (a['needs'] as List? ?? const []))
              '$n': {'has': true},
          },
        _ => null,
      };
    });
  });

  SensorDesk desk() => SensorDesk(fetch: (_, __, ___, ____) async => {}, clock: () => now);

  test('every use watches a stream the catalog can watch, with a stable id', () {
    final ids = <String>{};
    for (final u in SensorUses.all) {
      expect(ids.add(u.id), isTrue, reason: u.id);
      expect(SensorUses.of(u.id), u);
      expect(u.entry.key, u.level.key);
    }
  });

  test('every use turns on by its own phrase, writes its own level, and turns off again (B34)', () async {
    final was = recordOn;
    recordOn = {for (final g in HaleySensorGroup.values) g.key: true};
    addTearDown(() => recordOn = was);
    final d = desk();
    for (final u in SensorUses.all) {
      alerts = [];
      expect(SensorUses.find(u.phrase), u, reason: u.id);
      final said = (await d.answer(u.phrase))!.spoken;
      expect(said, contains('${u.title} is on.'), reason: u.id);
      expect(alerts, hasLength(1), reason: '${u.id}: $said');
      final a = alerts.single as Map;
      expect((a['key'], a[u.level.over ? 'over' : 'under']), (u.level.key, u.level.level), reason: u.id);
      await d.answer('turn off ${u.id.replaceAll('-', ' ')}');
      expect(alerts, isEmpty, reason: u.id);
    }
  });

  test('a ready-made use and your own alert at the same level stay apart', () async {
    alerts = [];
    final d = desk();
    final low = SensorUses.of('battery-low')!;
    await d.answer('tell me when the battery is under 20 percent');
    expect(alerts, hasLength(1));
    expect(d.useOn(low), isFalse);
    await d.answer(low.phrase);
    expect(alerts, hasLength(2));
    expect(d.useOn(low), isTrue);
    await d.answer('turn off battery low');
    expect(alerts, hasLength(1));
    expect((alerts.single as Map)['id'], isNot(startsWith('use:')));
  });

  test('a use turned on by an earlier build is still that use; an own alert is not', () async {
    alerts = [
      {'id': '123', 'key': 'battery_pct', 'under': 20, 'coolMin': 60, 'on': true},
      {'id': '456', 'key': 'battery_pct', 'under': 20, 'coolMin': 15, 'on': true},
    ];
    final d = desk();
    expect((await d.answer('turn off battery low'))!.spoken, 'Battery low is off.');
    expect([for (final a in alerts) (a as Map)['id']], ['456']);
    expect((await d.answer('turn off battery low'))!.spoken, 'Battery low is not on.');
  });

  test('the page switch for a use whose record is off says so and sets nothing (B34)', () async {
    alerts = [];
    final said = await desk().turnOnUse(SensorUses.of('doorbell')!);
    expect(said.spoken, contains('Sensors page'));
    expect(alerts, isEmpty);
  });

  test('turning a use on by voice writes exactly its alert, and off removes only it', () async {
    final d = desk();
    expect(d.wants('turn on washer done'), isTrue);
    final on = await d.answer('turn on washer done');
    expect(on!.spoken, contains('Washer done is on'));
    expect(alerts, hasLength(1));
    expect((alerts.single as Map)['key'], 'movement_ms2');
    expect(d.useOn(SensorUses.of('washer-done')!), isTrue);

    await d.answer('turn on hot battery');
    expect(alerts, hasLength(2));
    final off = await d.answer('turn off washer done');
    expect(off!.spoken, 'Washer done is off.');
    expect(alerts, hasLength(1));
    expect((alerts.single as Map)['key'], 'battery_c');
    expect(d.useOn(SensorUses.of('washer-done')!), isFalse);
  });

  test('the button and the phrase end in the same alert list', () async {
    final d = desk();
    await d.setUse(SensorUses.of('charged-enough')!, true);
    final byButton = alerts;
    alerts = [];
    await d.answer('turn on charged enough');
    expect(alerts.map((a) => (a as Map)['key']), byButton.map((a) => (a as Map)['key']));
    expect(alerts.map((a) => (a as Map)['over']), byButton.map((a) => (a as Map)['over']));
  });

  test('the daily notice: off until on, new finding only, at most one a day', () async {
    var round = 0;
    final d = SensorDesk(
      fetch: (_, __, ___, ____) async => {},
      clock: () => now,
      mine: (_, __) async {
        round++;
        return SensorFindings([
          SensorInsight(InsightKind.together, 'f$round', 'Finding $round.', ['light_lux'], 0.9,
              const SensorQuery(['light_lux'], times: SensorTimes.week)),
        ], days: 9, tested: 12);
      },
    );
    d.noticeAllowed = () => false;
    expect(await d.dailyOffer(), isNull);
    d.noticeAllowed = () => true;
    expect((await d.dailyOffer())?.text, 'Finding 1.');
    expect(d.offered?.text, 'Finding 1.', reason: 'the page shows it');
    expect(await d.dailyOffer(), isNull, reason: 'one a day');
    now = now.add(const Duration(days: 1));
    blobs.remove('sensor_findings');
    expect((await d.dailyOffer())?.text, 'Finding 2.', reason: 'a new day offers the new finding');
  });

  test('the daily notice: the app and the wake card together still make one a day', () async {
    var round = 0;
    SensorDesk engine() => SensorDesk(
          fetch: (_, __, ___, ____) async => {},
          clock: () => now,
          mine: (_, __) async {
            round++;
            return SensorFindings([
              SensorInsight(InsightKind.together, 'f$round', 'Finding $round.', ['light_lux'], 0.9,
                  const SensorQuery(['light_lux'], times: SensorTimes.week)),
            ], days: 9, tested: 12);
          },
        )..noticeAllowed = () => true;
    // Both engines are running before either offers.
    final app = engine(), card = engine();
    expect((await app.dailyOffer())?.text, 'Finding 1.');
    expect(await card.dailyOffer(), isNull, reason: 'the other engine already offered today');
    expect(card.offered?.text, 'Finding 1.', reason: 'and its page shows that offer');
    // A look or a save by the other engine keeps the offer that was made, so no second one.
    final third = engine();
    await third.lookAgain(force: true);
    expect(await third.dailyOffer(), isNull);
    expect(await app.dailyOffer(), isNull);
    expect(third.offered?.text, 'Finding 1.');
  });

  test('two engines that both looked at an empty day at the same moment make one offer', () async {
    blobs.remove('sensor_findings');
    blobs.remove('sensor_offer_day');
    var round = 0;
    SensorDesk engine() => SensorDesk(
          fetch: (_, __, ___, ____) async => {},
          clock: () => now,
          mine: (_, __) async {
            round++;
            await Future<void>.delayed(const Duration(milliseconds: 20)); // both are mining now
            return SensorFindings([
              SensorInsight(InsightKind.together, 'f$round', 'Finding $round.', ['light_lux'], 0.9,
                  const SensorQuery(['light_lux'], times: SensorTimes.week)),
            ], days: 9, tested: 12);
          },
        )..noticeAllowed = () => true;
    final app = engine(), card = engine();
    final both = await Future.wait([app.dailyOffer(), card.dailyOffer()]);
    expect(both.whereType<SensorInsight>(), hasLength(1));
    // Notices turned off while she was looking: no offer.
    blobs.remove('sensor_offer_day');
    blobs.remove('sensor_findings');
    var allowed = true;
    final late = engine()..noticeAllowed = () => allowed;
    final going = late.dailyOffer();
    await Future<void>.delayed(const Duration(milliseconds: 5));
    allowed = false;
    expect(await going, isNull);
  });

  test('the day mark only moves forward, and a lost save or an erase keeps her quiet', () async {
    blobs.remove('sensor_findings');
    blobs['sensor_offer_day'] = '2026-12-14'; // a later day was already claimed
    var round = 0;
    SensorDesk engine() => SensorDesk(
          fetch: (_, __, ___, ____) async => {},
          clock: () => now,
          mine: (_, __) async {
            round++;
            return SensorFindings([
              SensorInsight(InsightKind.together, 'f$round', 'Finding $round.', ['light_lux'], 0.9,
                  const SensorQuery(['light_lux'], times: SensorTimes.week)),
            ], days: 9, tested: 12);
          },
        )..noticeAllowed = () => true;
    expect(await engine().dailyOffer(), isNull, reason: 'an older day cannot take the mark back');
    blobs.remove('sensor_offer_day');
    blobs.remove('sensor_findings');
    saveFails = true;
    expect(await engine().dailyOffer(), isNull, reason: 'not kept, not said');
    saveFails = false;
    expect(await engine().dailyOffer(), isNull, reason: 'and the day stays used');
  });

  test('tracker check: a device across different hours and still here is flagged as possible only', () async {
    final hours = [8, 10, 13, 17];
    final rounds = [
      for (final h in hours)
        (at: DateTime(2026, 12, 13, h), hashes: {'abc', 'def'}),
      (at: DateTime(2026, 12, 13, 18), hashes: {'abc'}),
    ];
    expect(SensorTracker.travelling(rounds, placeOf: (_) => null), 'abc');
    expect(SensorTracker.travelling(rounds, placeOf: (_) => 'home'), isNull, reason: 'always at home is a neighbour');
    expect(SensorTracker.travelling(rounds, placeOf: (at) => at.hour < 12 ? 'home' : 'work'), 'abc',
        reason: 'different places at first and last sighting');
    expect(SensorTracker.travelling(rounds, placeOf: (_) => null, paired: {'abc'}), isNull,
        reason: 'a paired device is the owner\'s own');
    expect(SensorTracker.travelling(rounds.sublist(0, 2), placeOf: (_) => null), isNull, reason: 'one hour is not travelling');
    expect(SensorTracker.answer('abc'), contains('possible match, not a certain one'));
    expect(SensorTracker.answer(null), contains('does not prove there is no tracker'));
  });

  test('fall drill: asks, an okay settles it, silence ends the test', () async {
    final e = FallEscalation(wait: const Duration(seconds: 30));
    final t0 = DateTime(2026, 12, 13, 18);
    expect(e.raise(t0, 'Sam'), allOf(contains('are you okay'), contains('only a test')));
    expect(e.over(t0.add(const Duration(seconds: 10))), isFalse);
    expect(e.answer("i'm okay", t0), isTrue);
    expect(e.state, FallState.answered);
    final e2 = FallEscalation(wait: const Duration(seconds: 30));
    e2.raise(t0, 'Sam');
    expect(e2.answer('hello?', t0), isFalse);
    expect(e2.over(t0.add(const Duration(seconds: 31))), isTrue);

    final d = desk();
    await d.answer('turn on fall check for Sam');
    var said = await d.answer('test the fall check');
    expect(said!.spoken, contains('only a test'));
    expect(d.wants('what time is it'), isFalse, reason: 'the test takes no other words');
    expect(d.wants("i'm okay"), isTrue);
    said = await d.answer("i'm okay");
    expect(said!.spoken, contains('would not be texted'));
  });

  test('one mobile wins, two mobiles ask without changing the recipient', () async {
    const home = Phone(number:'5550001',label:Label(PhoneLabel.home));
    const mobile = Phone(number:'5550002');
    await HaleySensorFall.storeAndTurnOn(const Contact(phones:[home,mobile]),'Sam');
    expect(await HaleySensorFall.number(),'5550002');
    final ask = await HaleySensorFall.storeAndTurnOn(const Contact(phones:[mobile,Phone(number:'5550003')]),'Jo');
    expect(ask,contains('0003'));
    expect(await HaleySensorFall.contact(),'Sam');
  });

  test('only complete safe answers settle a fall and contact changes replace the number', () async {
    for (final t in ['book', 'okay tomorrow', 'yes please call', 'notebook']) {
      expect(HaleySensorFall.response(t), isNull);
    }
    for (final t in ["I'm not okay", 'No!', 'help']) {
      expect(HaleySensorFall.response(t), isFalse);
    }
    final d = desk();
    HaleySensorFall.requestText = () async => false;
    expect((await d.answer('turn on fall check for Sam'))!.spoken, contains('Text permission'));
    expect(await HaleySensorFall.on(), isFalse);
    HaleySensorFall.requestText = () async => true;
    await d.answer('turn on fall check for Sam');
    await d.answer('turn on fall check for Jo');
    expect(await HaleySensorFall.contact(), 'Jo');
    expect(await HaleySensorFall.number(), '+15550002');
  });

  test('fall check: no contact, no on; named contact turns it on', () async {
    final d = desk();
    expect(d.wants('turn on fall check'), isTrue);
    var said = await d.answer('turn on fall check');
    expect(said!.spoken, contains('stays off until you name'));
    expect(await HaleySensorFall.on(), isFalse);
    said = await d.answer('turn on fall check for Sam');
    expect(said!.spoken, contains('Fall check is on'));
    expect(await HaleySensorFall.on(), isTrue);
    expect(await HaleySensorFall.contact(), 'Sam');
    said = await d.answer('turn off fall check');
    expect(said!.spoken, contains('off'));
  });

  test('a use whose stream this phone lacks is refused plainly', () async {
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(channel, (c) async {
      final a = (c.arguments as Map?) ?? const {};
      return switch (c.method) {
        'alerts' => alerts,
        'setAlerts' => (alerts = a['list'] as List, true).$2,
        'status' => {'battery': true},
        'capabilities' => {
            for (final n in (a['needs'] as List? ?? const []))
              '$n': {'has': false, 'note': 'no such sensor'},
          },
        _ => null,
      };
    });
    final r = await desk().answer('turn on hot battery');
    expect(r!.spoken, contains('cannot read'));
    expect(alerts, isEmpty);
  });
}
