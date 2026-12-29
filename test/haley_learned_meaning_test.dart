// Learned meaning (owner, Dec 9): "open my photos" asks once, the pick is remembered, the
// owner can change it ("no, I meant ...") or clear it ("forget what my photos means").
import 'package:flutter_test/flutter_test.dart';
import 'package:private_agent/services/haley_app_control.dart';
import 'package:private_agent/services/haley_experience.dart';
import 'package:private_agent/services/haley_intercepts.dart' show HaleyTurnResult;
import 'package:private_agent/services/haley_learned_meaning.dart';
import 'package:private_agent/services/haley_name_match.dart';
import 'package:private_agent/services/haley_route_choice.dart';
import 'package:private_agent/services/haley_standard_commands.dart';
// ignore: depend_on_referenced_packages
import 'package:shared_preferences_platform_interface/shared_preferences_platform_interface.dart';
import 'package:shared_preferences/shared_preferences.dart';

class _FalliblePreferences extends InMemorySharedPreferencesStore {
  _FalliblePreferences(super.data) : super.withData();
  bool writeSucceeds = false;

  @override
  Future<bool> setValue(String type, String key, Object value) async {
    if (!writeSucceeds) return false;
    return super.setValue(type, key, value);
  }
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  late List<String> ran;
  Future<HaleyTurnResult?> route(String r) async {
    ran.add(r);
    // A route that verifiably presented the place reports it (learning plan v3).
    return HaleyTurnResult('ran $r', result: const {'outcome': 'done'});
  }

  setUp(() {
    SharedPreferences.setMockInitialValues({});
    ran = [];
  });

  test('asks once, remembers the pick, then opens it straight away', () async {
    final names = HaleyNameMatch();
    final lm = HaleyLearnedMeaning(names: names);
    expect(lm.wants('Open my photos'), isTrue);
    final q = await lm.answer('open my photos', route: route);
    expect(q!.spoken, contains("the phone's gallery or Haley's pictures"));
    expect(ran, isEmpty);
    expect(await names.reply('the gallery, remember it'), contains('ran open the gallery'));
    expect(ran, ['open the gallery']);
    final again = await lm.answer('show me my pictures', route: route);
    expect(again!.spoken, 'ran open the gallery');
    expect(ran, ['open the gallery', 'open the gallery']);
  });

  test('"no, I meant" changes it and "forget what my photos means" clears it', () async {
    final names = HaleyNameMatch();
    final lm = HaleyLearnedMeaning(names: names);
    await lm.answer('open my photos', route: route);
    await names.reply('the gallery, remember it');
    await lm.answer('open my photos', route: route);
    expect(ran, ['open the gallery', 'open the gallery']);
    expect(lm.wants('no, I meant Haley\'s pictures'), isTrue);
    final changed = await lm.answer("no, I meant Haley's pictures, remember it", route: route);
    expect(changed!.spoken, contains('from now on'));
    expect(ran.last, 'show my pictures');
    expect((await HaleyExperience.instance.lessons()).single.optionId, 'haley_pictures');
    final cleared = await lm.answer('forget what my photos means', route: route);
    expect(cleared!.spoken, contains('I will ask'));
    expect(await HaleyExperience.instance.lessons(), isEmpty);
    expect((await lm.answer('open my photos', route: route))!.spoken, contains('Do you mean'));
  });

  test('forget reports failed writes and retains the saved choice on reload', () async {
    final previous = SharedPreferencesStorePlatform.instance;
    final backend = _FalliblePreferences({
      'flutter.haley_name_alias_meaning':
          """{"my photos":"the phone's gallery","my music":"your music app"}""",
    });
    SharedPreferences.resetStatic();
    SharedPreferencesStorePlatform.instance = backend;
    addTearDown(() {
      SharedPreferencesStorePlatform.instance = previous;
      SharedPreferences.resetStatic();
    });

    final names = HaleyNameMatch();
    final lm = HaleyLearnedMeaning(names: names);
    await lm.answer('open my photos', route: route);
    final failed = await lm.answer('forget what my photos means', route: route);
    expect(failed!.spoken, contains('could not clear'));
    expect(await names.taught(HaleyLearnedMeaning.kind, 'my photos'),
        "the phone's gallery");
    expect(lm.wants("no, I meant Haley's pictures"), isFalse);

    backend.writeSucceeds = true;
    final cleared = await lm.answer('forget what my photos means', route: route);
    expect(cleared!.spoken, contains('I will ask'));
    expect(await names.taught(HaleyLearnedMeaning.kind, 'my photos'), isNull);
    expect(await names.taught(HaleyLearnedMeaning.kind, 'my music'), 'your music app');
  });

  test('forget dismisses the matching unanswered choice without storing it', () async {
    final names = HaleyNameMatch();
    final lm = HaleyLearnedMeaning(names: names);
    await lm.answer('open my photos', route: route);
    expect(names.waiting, isTrue);
    final reply = await lm.answer('forget what my photos means', route: route);
    expect(reply!.spoken, contains('not learned'));
    expect(await names.reply('first'), isNull);
    expect(ran, isEmpty);
    expect(await names.taught(HaleyLearnedMeaning.kind, 'my photos'), isNull);
  });
  test('reports explicit choice and cancel without calling either a completed action', () async {
    final names = HaleyNameMatch();
    final events = <HaleyChoiceEvent>[];
    final lm = HaleyLearnedMeaning(names: names, onChoice: events.add);
    await lm.answer('open my photos', route: route);
    await names.reply('cancel');
    expect(ran, isEmpty);
    await lm.answer('open my photos', route: route);
    await names.reply('first');
    expect(ran, ['open the gallery']);
    await lm.answer("no, I meant Haley's pictures", route: route);
    expect(events.map((e) => e.outcome), [
      HaleyChoiceOutcome.needsChoice,
      HaleyChoiceOutcome.cancelled,
      HaleyChoiceOutcome.needsChoice,
      HaleyChoiceOutcome.selected,
      HaleyChoiceOutcome.corrected,
    ]);
    expect(events.map((e) => e.argumentId).toSet(), {'my_photos'});
    expect(events.map((e) => e.optionId),
        [null, null, null, 'phone_gallery', 'haley_pictures']);
    expect(ran.last, 'show my pictures');
  });

  test('a late correction cannot change a previously selected destination', () async {
    var now = DateTime(2026);
    final names = HaleyNameMatch(clock: () => now);
    final lm = HaleyLearnedMeaning(names: names, clock: () => now);
    await lm.answer('open my photos', route: route);
    await names.reply('first');
    now = now.add(const Duration(minutes: 3));
    expect(await lm.answer("no, I meant Haley's pictures", route: route), isNull);
    expect(ran, ['open the gallery']);
  });

  test('photos from a date: same question, then the gallery with the date said', () async {
    final names = HaleyNameMatch();
    final lm = HaleyLearnedMeaning(names: names);
    expect(lm.wants('show me photos from last weekend'), isTrue);
    expect(lm.wants('find the photo of the red car'), isFalse);
    await lm.answer('open my photos', route: route);
    await names.reply('the gallery, remember it');
    final r = await lm.answer('show my photos from last weekend', route: route);
    expect(ran.last, 'open the gallery');
    expect(r!.spoken, contains('scroll to last weekend'));
    await lm.answer("no, I meant Haley's pictures, remember it", route: route);
    await lm.answer('show my pictures from yesterday', route: route);
    expect(ran.last, 'show my pictures from yesterday');
  });

  test('every place is a request the phone already understands', () {
    final std = HaleyStandardCommands(launch: (_) async => true);
    for (final p in ['open the gallery', 'open the music app', 'open the voice recorder']) {
      expect(std.wants(p), isTrue, reason: p);
    }
    expect(HaleyLearnedMeaning().wants('open my music'), isTrue);
    expect(HaleyLearnedMeaning().wants('show my notes'), isTrue);
    // The phone's own calendar, never asked about (owner, Dec 7).
    expect(HaleyLearnedMeaning().wants('open my calendar'), isFalse);
    expect(HaleyStandardCommands(launch: (_) async => true, findPackage: (n) async => n == 'Samsung Notes' ? 'com.samsung.notes' : null)
        .wants('open the notes app'), isTrue);
    expect(HaleyAppControl.match('open haley notes'), isNotNull);
    expect(HaleyAppControl.match('open haley calendar'), isNotNull);
  });

  test('a plain answer is remembered once the place opened; a correction changes it (owner, Dec 9 21:34 EST)', () async {
    final names = HaleyNameMatch();
    final lm = HaleyLearnedMeaning(names: names);
    final q = await lm.answer('open my music', route: route);
    expect(q!.spoken, contains('I will remember your answer'));
    expect(await names.reply('the music app'), contains('from now on'));
    expect((await lm.answer('open my music', route: route))!.spoken, 'ran open the music app');
    await lm.answer("no, I meant Haley's songs", route: route);
    expect((await lm.answer('open my music', route: route))!.spoken, 'ran show my songs');
  });
}
