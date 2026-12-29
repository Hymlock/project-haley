import 'dart:io';

import 'package:flutter_test/flutter_test.dart';

// The lean 32-bit download leaves out the M2M100 translator engine, not the downloaded
// Opus-MT language packs: those stay in the build and are tried first, so translation on such a
// phone is not online-only (privacy text, model fit and store copy all depend on this).
void main() {
  test('Opus language packs stay in every build and are tried before any other translator', () {
    final gradle = File('android/app/build.gradle.kts').readAsStringSync();
    expect(gradle, contains('java.srcDir("src/haleyOpus/java")'));
    final channel = File('android/app/src/main/kotlin/com/privateagent/private_agent/HaleyTranslationChannel.kt').readAsStringSync();
    expect(channel, contains('Class.forName("com.local.haley.agent.HaleyOpusTranslator")'));
    final privacy = File('assets/haley/privacy.md').readAsStringSync();
    expect(privacy, isNot(contains('translation online only')));
    expect(privacy, contains('Downloaded Opus-MT language packs can translate on the phone'));
    expect(privacy, contains('Haley follows your model order'));
    // The table names every way translation can reach the provider, including after a local miss.
    expect(privacy, contains('Haley reaches the online model in your selected order, either first or after an earlier model cannot provide a usable answer'));
    expect(privacy, isNot(contains('no compatible translator is installed on this phone |')));
  });

  test('translation screens do not call a route offline that may go online', () {
    for (final f in ['lib/widgets/haley_tools_card.dart', 'lib/screens/settings/haley_settings_index.dart', 'lib/pipeline_studio/studio_nodes.dart']) {
      final src = File(f).readAsStringSync();
      expect(src, isNot(contains('Translate (offline)')), reason: f);
      expect(src, isNot(contains('Translates the text offline')), reason: f);
    }
  });

  test('the shipped privacy policy reads as published, not as a draft', () {
    final privacy = File('assets/haley/privacy.md').readAsStringSync();
    expect(privacy, startsWith('# Haley privacy policy (updated'));
    for (final w in ['draft,', "owner's review", 'lawyer', 'to be set by the owner', 'TODO']) {
      expect(privacy, isNot(contains(w)), reason: w);
    }
  });

  test('the bundled M2M100 encoder and decoder survive packaging as .onnx.pack', () {
    final gradle = File('android/app/build.gradle.kts').readAsStringSync();
    expect(gradle, contains('!*.onnx')); // raw .onnx never packaged
    expect(gradle, contains('assets.srcDir(trStaged)'));
    expect(gradle, isNot(contains('assets.srcDir(trRoot)')));
    final java = File('android/app/src/haleyTranslation/java/com/local/haley/agent/HaleyTranslator.java').readAsStringSync();
    expect(java, contains('n.endsWith(".onnx")?n+".pack":n'));
    expect(java, isNot(contains('open(ASSET_DIR+n)')));
  });
}
