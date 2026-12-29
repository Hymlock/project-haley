// Register rows the phone's own side answers: the wake panel's words are read from its source, and
// readings and model files come through the real channel calls with made-up values.
import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:private_agent/services/haley_ask.dart';
import 'package:private_agent/services/haley_model_vault_voice.dart';
import 'package:private_agent/services/jarvis_service.dart';

import 'haley_both_ways.dart';

/// A pattern of the wake panel, read from its own source.
RegExp panelPattern(String name, [String file = 'HaleyAssistantSessionService']) {
  final src = File('android/app/src/main/java/com/local/haley/agent/$file.java').readAsStringSync();
  final body = RegExp('Pattern $name = Pattern\\.compile\\(([\\s\\S]*?),\\s*Pattern\\.CASE_INSENSITIVE\\)').firstMatch(src)![1]!;
  // Quoted examples in Java comments are not pieces of the regex.
  var code = const LineSplitter().convert(body)
      .where((line) => !line.trimLeft().startsWith('//')).join('\n');
  // UTTERANCE includes a shared Java constant rather than an inline literal.
  // Read that declaration too; otherwise the fixture drops the false-wake words.
  if (file == 'HaleyFalseWake' && name == 'UTTERANCE') {
    final javaConstant = RegExp(r'\bString FALSE\s*=\s*("(?:[^"\\]|\\.)*")\s*;').firstMatch(src);
    expect(javaConstant, isNotNull, reason: 'HaleyFalseWake.FALSE declaration');
    expect(code, contains(RegExp(r'\+\s*FALSE\s*\+')));
    code = code.replaceFirst(RegExp(r'\+\s*FALSE\s*\+'), '+ ${javaConstant![1]} +');
  }
  final text = [for (final m in RegExp(r'"((?:[^"\\]|\\.)*)"').allMatches(code)) m[1]!].join();
  return RegExp(jsonDecode('"$text"') as String, caseSensitive: false);
}

const phoneRows = {
  'voice.panel_input', 'voice.stop_listening', 'voice.false_wake', 'voice.start_listening', 'phone.sensors', 'phone.sonar', 'phone.type_field', 'models.status',
};

/// Runs [words] on her screen and proves the wake card's end; returns what both reached.
Future<String> verifyPhoneRow(HaleyBothWays h, String id, String words) async {
  switch (id) {
    case 'voice.panel_input':
      expect(panelPattern('TYPE_INSTEAD').hasMatch(words), isTrue);
      var opened = 0;
      JarvisService.instance.onTypeHere = () => opened++;
      await h.screen(words);
      JarvisService.instance.onTypeHere = null;
      expect(opened, 1);
      return 'typing-box';
    case 'voice.stop_listening':
      expect(panelPattern('STOP_LISTENING').hasMatch(words), isTrue);
      await h.screen(words);
      expect(h.spoken, contains('only listen for my name'));
      return 'conversation-ended';
    case 'voice.false_wake':
      // Taken natively before any route on the wake card and on her screen (HaleyWakeLearning.isFalseWake):
      // the words never reach a Dart route, so the proof is the native pattern and its two callers.
      final matcher = panelPattern('UTTERANCE', 'HaleyFalseWake');
      bool whole(String s) => matcher.matchAsPrefix(s)?.end == s.length;
      expect(whole(words), isTrue);
      expect(whole('tell me about a false wake'), isFalse);
      expect(whole('false wake is a phrase'), isFalse);
      expect(File('android/app/src/main/java/com/local/haley/agent/HaleyAssistantSessionService.java').readAsStringSync(),
          contains('if (HaleyWakeLearning.isFalseWake(raw)) { falseWake(); return; }'));
      expect(File('android/app/src/main/java/com/local/haley/agent/HaleyVisibleVoice.java').readAsStringSync(),
          allOf(contains('if (consumeFalseWake(value)) return;'),
              contains('if (consumeFalseWake(said)) return;'),
              contains('said == null || consumeFalseWake(said)')));
      return 'false-wake-closed-silently';
    case 'voice.start_listening':
      expect(panelPattern('START_LISTENING').hasMatch(words), isTrue);
      await h.screen(words);
      expect(h.spoken, 'Listening for Haley.');
      return 'wake-phrase-on';
    case 'phone.type_field':
      // Prove the named-target refusal without treating it as successful typing.
      await h.screen(words);
      expect(h.spoken, contains('just the text'));
      await HaleyAsk.nativeCard(words, source: AskSource.ownerTyped, locked: false, nativeTurnId: null)
          .take(() => h.card(words, dispatchFromHome: true));
      expect(h.spoken, contains('just the text'));
      expect(h.trace.where((call) => call.startsWith('haley/companion.')), isEmpty);
      return 'focused-typing-refuses-named-target';
    case 'models.status':
      final asked = <String>[];
      Object vault(String call) {
        asked.add(call);
        return {'items': [{'id': 'm', 'title': 'Sample model', 'present': true, 'verified': true}]};
      }
      h.answers['com.local.haley/model_vault.inventory'] = (_) => vault('inventory');
      h.answers['com.local.haley/model_vault.status'] = (_) => vault('status');
      await h.card(words);
      expect(h.spoken, contains('Sample model'));
      // Her screen's list of answerers (haley_voice_runtime.dart) has this one ahead of the shared ones.
      final screen = modelVaultAnswerer();
      expect(screen.wants(words), isTrue);
      expect((await screen.answerer.answer(words))?.spoken, contains('Sample model'));
      h.answers.removeWhere((k, _) => k.startsWith('com.local.haley/model_vault'));
      expect(asked, ['inventory', 'status']);
      return 'model-vault-files';
    default: // a reading of the phone's own sensors
      const reading = 'A made-up reading.';
      final asked = <Object?>[];
      h.answers['com.local.haley/device_facts.answer'] = (a) {
        asked.add(a);
        return reading;
      };
      h.facts = (m, [a]) async {
        asked.add(a);
        return m == 'answer' ? reading : null;
      };
      await h.card(words);
      expect(h.spoken, reading);
      await h.screen(words);
      expect(h.spoken, reading);
      h.facts = null;
      h.answers.remove('com.local.haley/device_facts.answer');
      expect(asked.length, greaterThanOrEqualTo(2));
      return 'phone-reading';
  }
}
