// "Open Garden photos.zip" from the panel looked for an app of that name. A request that names a
// file with any ending Haley's file words know goes to her file tools, never the app opener,
// however it is heard; real app names still open their apps.
import 'dart:io';
import 'package:flutter_test/flutter_test.dart';
import 'package:flutter/services.dart';
import 'package:private_agent/services/haley_file_actions.dart';
import 'package:private_agent/services/haley_skill_phone.dart';
import 'package:shared_preferences/shared_preferences.dart';

void main() {
  final java = File('android/app/src/main/java/com/local/haley/agent/HaleyAssistantSessionService.java').readAsStringSync();
  String unjava(String s) => s.replaceAll(r'\\', '\\');
  final endings = unjava(RegExp(r'FILE_ENDINGS =\s*"([^"]+)"').firstMatch(java)![1]!);
  final head = unjava(RegExp(r'words\.matches\("\(\?i\)(\^\(\?:open\|load\|pull up\|bring up\|show\)[^"]+)" \+ FILE_ENDINGS').firstMatch(java)![1]!);
  final skip = RegExp('$head$endings[.!?]*\$', caseSensitive: false);
  // What the panel hears: lower case, no dots (HaleyAssistantSessionService line ~352).
  String heard(String s) => s.toLowerCase().replaceAll(RegExp(r"[^a-z0-9' ]"), ' ').replaceAll(RegExp(r'\s+'), ' ').trim();

  test('every file ending goes to the file tools, typed or spoken', () {
    for (final said in [
      'open Garden photos.zip', 'open garden photos zip', 'open the garden photos dot zip',
      'open Houseplant care.pdf', 'open Morning chime.wav', 'open beach.jpg', 'open clip.mp4',
      'open notes.txt', 'open Fruit stock.xlsx', 'open fruit stock xlsx', 'pull up my report.docx',
      'open song.mp3', 'show me holiday.png', 'open data.json', 'open readme.md', 'open setup.apk',
      'open backup.7z', 'open old photos.rar', 'open song mp3', 'open clip dot mp4',
    ]) {
      expect(skip.hasMatch(heard(said)), isTrue, reason: said);
      expect(FileRequest.namesFile(said.replaceFirst(RegExp(r'^(?:open|pull up|show me) (?:my |the )?'), '')), isTrue, reason: said);
    }
  });

  test('real app names still go to the app opener', () {
    for (final said in ['open Spotify', 'open Google Maps', 'open the camera', 'open Google Docs',
        'open WhatsApp', 'open Chrome', 'open YouTube Music', 'open Adobe Acrobat', 'open WinZip', 'open RAR',
        'open Booking.com', 'open example.com', 'open Clock', 'open Photos']) {
      expect(skip.hasMatch(heard(said)), isFalse, reason: said);
      expect(FileRequest.namesFile(said.substring(5)), isFalse, reason: said);
    }
  });

  test('the panel and Haley use the one list of file endings', () {
    expect(endings, '(?:${FileRequest.fileEndings})');
    expect(File('lib/services/haley_skill_phone.dart').readAsStringSync(), contains('if (FileRequest.namesFile(heard)) return null;'));
  });

  test("Haley's app opener leaves a named file to her file tools, and still opens apps", () async {
    TestWidgetsFlutterBinding.ensureInitialized();
    SharedPreferences.setMockInitialValues({});
    final messenger = TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
    const apps = MethodChannel('haley/voice_apps');
    messenger.setMockMethodCallHandler(apps, (call) async => call.method == 'apps'
        ? [{'label': 'Photos', 'package': 'com.photos'}, {'label': 'Booking.com', 'package': 'com.booking'}]
        : null);
    addTearDown(() => messenger.setMockMethodCallHandler(apps, null));
    for (final said in ['open Garden photos.zip', 'open garden photos zip', 'open Houseplant care.pdf', 'open clip.mp4', 'open backup.7z']) {
      expect(await HaleySkillPhone.appAnswer(said), isNull, reason: said);
    }
    expect(await HaleySkillPhone.appAnswer('open Booking.com'), isNot(contains("don't see an app")));
  });
}
