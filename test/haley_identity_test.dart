// Haley's permanent identity (owner, Dec 12): one place holds the app id, a release is never signed
// with the debug key, and no password can be committed.
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:private_agent/services/haley_account_keys.dart';
import 'package:private_agent/services/haley_accounts.dart';

void main() {
  final gradle = File('android/app/build.gradle.kts').readAsStringSync();

  test('no app id is written in the app itself', () {
    final named = [
      for (final root in ['lib', 'android/app/src'])
        for (final f in Directory(root).listSync(recursive: true).whereType<File>())
          if (RegExp(r'\.(dart|java|kt|xml)$').hasMatch(f.path) && RegExp('jarvislocalarmqa7|com\\.hymlockgroves\\.haley').hasMatch(f.readAsStringSync())) f.path,
    ];
    expect(named, isEmpty);
    expect('"com.hymlockgroves.haley"'.allMatches(gradle), hasLength(1));
  });

  test('a release carries the version in pubspec.yaml, also when Gradle runs without Flutter', () {
    expect(gradle, contains('versionCode = haleyVersion'));
    expect(gradle, contains('versionName = haleyVersion'));
    expect(gradle, isNot(contains('flutter.version')));
    expect(File('pubspec.yaml').readAsStringSync(), contains(RegExp(r'^version:\s*[0-9.]+(?:-[A-Za-z0-9.]+)?\+\d+', multiLine: true)));
  });

  test('a sign-in page comes back to the copy that is running', () {
    final was = HaleyAccountKeys.package;
    addTearDown(() => HaleyAccountKeys.package = was);
    HaleyAccountKeys.package = 'a.b.c';
    expect(AccountProvider.google.redirect, 'a.b.c:/oauth2redirect');
    expect(AccountProvider.microsoft.redirect, 'a.b.c://auth');
  });

  test('a release has its own key or is not built, and the password stays out of git', () {
    // The release block alone: never the debug key.
    final release = RegExp(r'\n        release \{[^}]*\}').firstMatch(gradle)?.group(0);
    expect(release, isNotNull);
    expect(release, isNot(contains('debug')));
    expect(release, contains('signingConfig = signingConfigs.findByName("haley")'));
    // The profile build is the owner's Dev copy (Motorola, Dec 14): debug key, ".dev" id, never the release id.
    final profile = RegExp(r'getByName\("profile"\) \{[\s\S]*?\n        \}').firstMatch(gradle)?.group(0);
    expect(profile, isNotNull);
    expect(profile, contains('applicationIdSuffix = ".dev"'));
    expect(profile, contains('signingConfig = signingConfigs.getByName("debug")'));
    expect(profile, isNot(contains('"haley"')));
    expect(RegExp(r'getByName\("debug"\)').allMatches(gradle).length, 1);
    expect(gradle, contains('check(haleySigningGaps.isEmpty())'));
    final ignored = [for (final f in ['.gitignore', 'android/.gitignore']) ...File(f).readAsLinesSync()];
    expect(ignored, containsAll(['keystore.properties', '**/*.p12', '**/*.jks']));
  });
}
