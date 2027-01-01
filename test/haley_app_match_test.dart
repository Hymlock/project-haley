import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:private_agent/services/haley_app_match.dart';
import 'package:private_agent/services/haley_heard.dart';
import 'package:private_agent/services/haley_name_match.dart';
import 'package:private_agent/services/haley_skill_phone.dart';
import 'package:shared_preferences/shared_preferences.dart';

const apps = <HaleyApp>[
  (label: 'Drive', package: 'com.google.android.apps.docs'),
  (label: 'Docs', package: 'com.google.android.apps.docs.editors.docs'),
  (label: 'Sheets', package: 'com.google.android.apps.docs.editors.sheets'),
  (label: 'Maps', package: 'com.google.android.apps.maps'),
  (label: 'Photos', package: 'com.google.android.apps.photos'),
  (label: 'Calendar', package: 'com.google.android.calendar'),
  (label: 'Keep Notes', package: 'com.google.android.keep'),
  (label: 'Gmail', package: 'com.google.android.gm'),
  (label: 'Google Play Store', package: 'com.android.vending'),
  (label: 'YouTube', package: 'com.google.android.youtube'),
  (label: 'YouTube Music', package: 'com.google.android.apps.youtube.music'),
  (label: 'Microsoft Word', package: 'com.microsoft.office.word'),
  (label: 'Outlook', package: 'com.microsoft.office.outlook'),
  (label: 'Samsung Notes', package: 'com.samsung.android.app.notes'),
  (label: 'Voice Recorder', package: 'com.example.one'),
  (label: 'Easy Recorder', package: 'com.example.two'),
  (label: 'Camera', package: 'com.android.camera'),
  (label: 'VLC', package: 'org.videolan.vlc'),
  (label: 'X', package: 'com.twitter.android'),
  (label: 'Messenger', package: 'com.facebook.orca'),
  (label: 'SpotHero - Find Parking', package: 'com.spothero.spothero'),
  (label: 'Steam', package: 'com.valvesoftware.android.steam.community'),
  (label: 'Steam Link', package: 'com.valvesoftware.steamlink'),
  (label: 'ChatGPT', package: 'com.openai.chatgpt'),
  (label: 'Authenticator', package: 'com.google.android.apps.authenticator2'),
  (label: 'Authenticator', package: 'com.azure.authenticator'),
];

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  test('an app is found however people say its name', () {
    const said = {
      'Google Drive': 'Drive', 'my Google Drive please': 'Drive', 'drive': 'Drive', 'the drive app': 'Drive',
      'Google Docs': 'Docs', 'google sheets': 'Sheets', 'Google Maps': 'Maps', 'map': 'Maps', 'google photos': 'Photos',
      'Google Calendar': 'Calendar', 'google keep': 'Keep Notes', 'keep': 'Keep Notes',
      'play store': 'Google Play Store', 'the play store app': 'Google Play Store',
      'YouTube': 'YouTube', 'you tube': 'YouTube', 'yt': 'YouTube', 'YouTube Music': 'YouTube Music', 'you tube music': 'YouTube Music',
      'Word': 'Microsoft Word', 'Microsoft Word': 'Microsoft Word', 'microsoft outlook': 'Outlook', 'outlook email': 'Outlook',
      'Samsung Notes': 'Samsung Notes', 'the camera': 'Camera', 'VLC player': 'VLC', 'twitter': 'X',
      'facebook messenger': 'Messenger', 'Steam': 'Steam', 'steam link': 'Steam Link', 'chat gpt': 'ChatGPT',
      'google authenticator': 'Authenticator', 'outlok': 'Outlook', 'spothero': 'SpotHero - Find Parking',
      'com.valvesoftware.steamlink': 'Steam Link',
    };
    for (final e in said.entries) {
      expect(HaleyAppMatch.find(e.key, apps).app?.label, e.value, reason: e.key);
    }
    expect(HaleyAppMatch.find('microsoft authenticator', apps).app?.package, 'com.azure.authenticator');
  });

  test('one that is not there is never swapped for another', () {
    for (final said in ['spotify', 'Samsung Calendar', 'Microsoft Excel', 'WordPress', 'Galaxy Store', 'my budget spreadsheet', 'Sky Tube', 'tax documents']) {
      expect(HaleyAppMatch.find(said, apps).app, isNull, reason: said);
    }
    final short = [for (final a in apps) if (a.label != 'YouTube Music') a];
    final music = HaleyAppMatch.find('YouTube Music', short);
    expect(music.app, isNull);
    expect(music.near.first.label, 'YouTube');
  });

  test('only a real tie asks which one', () {
    final notes = HaleyAppMatch.find('recorder', apps);
    expect(notes.tie, isTrue);
    expect({for (final a in notes.near) a.label}, {'Voice Recorder', 'Easy Recorder'});
    // The maker's own "Notes" is called that; no question is needed.
    expect(HaleyAppMatch.find('notes', apps).app?.label, 'Samsung Notes');
    expect(HaleyAppMatch.find('authenticator', apps).tie, isTrue);
  });

  test('a request begun twice is taken once', () {
    const said = {
      'Open my open my Google Drive please': 'open my google drive',
      'open open the camera': 'open the camera',
      'open my open the gallery': 'open the gallery',
      'what is the what is the weather': 'what is the weather',
      'turn on turn on the flashlight': 'turn on the flashlight',
      'hey Haley can you can you open Maps': 'can you open maps',
      'show me show me my pictures': 'show me my pictures',
    };
    for (final e in said.entries) {
      expect(HaleyHeard.normalize(e.key), e.value);
    }
    for (final keep in ['play the play list', 'call the call center', 'call 555 555 1234', 'one two one two', 'play New York New York', 'remember that bora bora is far', 'bye bye birdie']) {
      expect(HaleyHeard.unstutter(keep), keep);
    }
  });

  test('the card opens Google Drive by its package, and asks on a tie', () async {
    SharedPreferences.setMockInitialValues({});
    const channel = MethodChannel('haley/voice_apps');
    final bus = TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
    final opened = <Object?>[];
    bus.setMockMethodCallHandler(channel, (call) async {
      if (call.method == 'apps') return [for (final a in apps) {'label': a.label, 'package': a.package}];
      opened.add(call.arguments);
      return 'Opening.';
    });
    addTearDown(() => bus.setMockMethodCallHandler(channel, null));
    expect(await HaleySkillPhone.appAnswer(HaleyHeard.normalize('Open my open my Google Drive please')), 'Opening.');
    expect(opened, ['com.google.android.apps.docs']);
    expect(await HaleySkillPhone.appAnswer('open voice check'), isNull, reason: "one of Haley's own pages, not a misheard Voice app");
    for (final said in ['show the sentry photos', 'show me the last sentry photo', 'show my newest photos', 'show me my last photo']) {
      expect(await HaleySkillPhone.appAnswer(said), isNull, reason: '$said: photos, not a misheard app');
    }
    expect(await HaleySkillPhone.appAnswer('open recorder'), startsWith('Did you mean '));
    expect(await HaleyNameMatch.instance.reply('Easy Recorder'), 'Opening.');
    expect(opened.last, 'com.example.two');
    expect(await HaleySkillPhone.appAnswer('open authenticator'), 'Did you mean Authenticator by Azure or Authenticator by Google?', reason: 'told apart by who makes them');
    expect(await HaleyNameMatch.instance.reply('the second one'), startsWith('Opening.'));
    final second = opened.last;
    expect(await HaleySkillPhone.appAnswer('open authenticator'), 'Opening.', reason: 'remembered, not asked again');
    expect(opened.last, second);
  });

  // Owner's phone, Dec 12: "open my gallery" always opened Edge Gallery, an AI-model app.
  test('"gallery" is between the photo app and the app called gallery; phone photos are the photo app', () {
    const phone = [...apps, (label: 'Edge Gallery', package: 'com.google.ai.edge.gallery')];
    for (final said in ['gallery', 'my gallery', 'the gallery app']) {
      final r = HaleyAppMatch.find(said, phone);
      expect(r.app, isNull, reason: said);
      expect(r.near.map((a) => a.label).toSet(), {'Photos', 'Edge Gallery'}, reason: said);
    }
    for (final said in ['phone photos', 'my phone photos', 'photos', 'camera roll', 'photo album']) {
      expect(HaleyAppMatch.find(said, phone).app?.label, 'Photos', reason: said);
    }
    expect(HaleyAppMatch.find('edge gallery', phone).app?.label, 'Edge Gallery');
    expect(HaleyAppMatch.find('gallery', apps).app?.label, 'Photos', reason: 'the only one that fits');
  });
}
