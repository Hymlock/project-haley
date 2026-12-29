// Where I parked (Stage 5 location): saved from the phone's own fix, said back as distance and
// direction from here; walking directions only with online features on.
import 'package:flutter_test/flutter_test.dart';
import 'package:private_agent/services/haley_standard_commands.dart';
import 'package:shared_preferences/shared_preferences.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  late Map<String, Object?> fix;
  late DateTime now;
  late bool online;
  late List<String?> opened;
  late HaleyStandardCommands c;

  setUp(() {
    SharedPreferences.setMockInitialValues({});
    fix = {'status': 'ok', 'lat': 40.7128, 'lon': -74.0060, 'accuracy': 8.0};
    now = DateTime(2026, 12, 11, 9);
    online = false;
    opened = [];
    c = HaleyStandardCommands(
        locate: () async => fix, online: () => online, clock: () => now,
        launch: (s) async {
          opened.add(s.data);
          return true;
        });
  });

  test('the ways of saying it are taken, others are not', () {
    for (final t in ['I parked here', 'I just parked the car', 'remember where I parked', 'save my parking spot',
        'mark the car location', 'this is where I parked', 'where did I park', "where's my car", 'find my car',
        'take me back to my car', 'directions to the car', 'how far is my car', 'forget where I parked', 'I found my car']) {
      expect(c.wants(t), isTrue, reason: t);
    }
    for (final t in ['where am I', 'park the car', 'parking near me', 'where is the car wash', 'my car needs gas']) {
      expect(_parking(c, t), isFalse, reason: t);
    }
  });

  test('saved, then found: distance and direction from here, and how long ago', () async {
    expect((await c.answer('I parked here'))!.spoken, 'Saved where you parked, to within about 8 meters. Say where did I park to find it.');
    now = now.add(const Duration(hours: 2, minutes: 20));
    fix = {'status': 'ok', 'lat': 40.7128 - 0.0036, 'lon': -74.0060, 'accuracy': 10.0}; // ~400 m south of the car
    expect((await c.answer('where did I park'))!.spoken, 'Your car is about 400 meters north of you. You parked 2 hours 20 minutes ago.');
    expect(opened, isEmpty);
    fix = {'status': 'ok', 'lat': 40.7129, 'lon': -74.0061, 'accuracy': 5.0};
    expect((await c.answer("where's my car"))!.spoken, startsWith('Your car should be right around here'));
  });

  test('directions only with online features on; nothing saved means nothing guessed', () async {
    expect((await c.answer('where did I park'))!.spoken, startsWith('I do not have a parking spot saved.'));
    await c.answer('remember where I parked');
    fix = {'status': 'ok', 'lat': 40.73, 'lon': -74.0060, 'accuracy': 10.0};
    expect((await c.answer('take me back to my car'))!.spoken, endsWith('Walking directions need the internet, and my online features are off.'));
    expect(opened, isEmpty);
    online = true;
    expect((await c.answer('directions to the car'))!.spoken, endsWith('Starting walking directions.'));
    expect(opened.single, 'google.navigation:q=40.7128,-74.006&mode=w');
    expect((await c.answer('I found my car'))!.spoken, 'Forgot where you parked.');
    expect((await c.answer('where did I park'))!.spoken, startsWith('I do not have'));
  });

  test('no fix when parking: nothing saved; no fix when finding: said plainly', () async {
    fix = {'status': 'denied'};
    expect((await c.answer('I parked here'))!.spoken, endsWith('Nothing was saved.'));
    fix = {'status': 'ok', 'lat': 1.0, 'lon': 2.0};
    await c.answer('I parked here');
    fix = {'status': 'off'};
    expect((await c.answer('where did I park'))!.spoken, contains('Location is off'));
  });
}

// "where am I" and the like belong to other commands; only the parking words must stay out.
bool _parking(HaleyStandardCommands c, String t) =>
    RegExp(r'park|car').hasMatch(t) && c.wants(t) && !t.contains('where am i');
