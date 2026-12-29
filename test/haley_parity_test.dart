// The parity record (W3.2). Every request in the coverage list goes through both real ways in, her
// own screen (JarvisService.processCommand, typed) and the wake card (HaleyHeadlessTurn.run), with
// every shared answerer and every phone channel standing in. What is compared is what took the
// request and what the phone was asked to do, never the wording of the reply.
//
// test/coverage/parity.txt holds the requests the two treat differently. It may only get shorter:
// a new difference fails, and so does a line that is no longer true. Document
// verified foreground-only handoffs separately from regressions. Write it again with
// HALEY_WRITE=1 after a change that was meant.
import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:private_agent/services/haley_ask.dart';
import 'package:private_agent/services/haley_fact_fallback.dart';
import 'package:private_agent/services/haley_saved_workflow_inventory.dart';
import 'package:private_agent/services/haley_live_camera.dart';
import 'package:private_agent/services/haley_first_slice.dart';
import 'package:private_agent/services/haley_headless_turn.dart';
import 'package:private_agent/services/jarvis_service.dart';
import 'support/haley_both_ways.dart';

void main() {
  final binding = TestWidgetsFlutterBinding.ensureInitialized();

  test(
    'the screen and the card take a request the same way',
    () async {
      final harness = await HaleyBothWays.start(binding);
      final requests = [
        for (final l in File('test/coverage/requests.txt').readAsLinesSync())
          if (l.trim().isNotEmpty && !l.startsWith('#'))
            l.split('|').sublist(1).join('|'),
      ];
      final differ = <String>[];
      var same = 0;
      final tracePath = Platform.environment['HALEY_PARITY_TRACE'];
      final blocks = tracePath == null || tracePath.isEmpty
          ? null
          : StringBuffer();
      void reportBlock(List<Object?> event) =>
          blocks?.writeln(jsonEncode(event));

      String? screenBlock;
      String? cardBlock;
      JarvisService.parityBlockForTest = (block) => screenBlock = block;
      HaleyHeadlessTurn.parityBlockForTest = (block) => cardBlock = block;
      addTearDown(() {
        JarvisService.parityBlockForTest = null;
        HaleyHeadlessTurn.parityBlockForTest = null;
      });
      final clock = Stopwatch()..start();
      for (final said in requests) {
        reportBlock(['start-card', said]);
        cardBlock = null;
        // Native wake sends multi-step requests through dispatchFromHome.
        // Only this checked case uses it here: haley_timer_pair_test proves
        // one real timer and one torch action through both Dart entry points.
        // Native wake provides owner identity for these private reads.
        final card = HaleyFactFallback.asksSpeed(said) || HaleySavedWorkflowInventory.wants(said) || HaleyHeadlessTurn.macroListWords(said) || HaleyLiveCamera.previewDescriptionWords(said)
            ? await HaleyAsk.nativeCard(said, source: AskSource.ownerTyped, locked: false, nativeTurnId: null)
                .take(() => harness.card(said, dispatchFromHome: true))
            : await harness.card(said, dispatchFromHome:
                said == 'set a timer for 10 minutes and turn on the flashlight');
        final wakeResult = harness.result;
        final wakeSpoken = blocks == null ? '' : harness.spoken;
        final wakeTrace = blocks == null ? const <String>[] : harness.trace;
        reportBlock([
          'start-screen',
          said,
          cardBlock ?? 'outside-card-try',
          card,
        ]);
        screenBlock = null;
        final screen = await harness.screen(said);
        reportBlock([
          'done',
          said,
          screenBlock ?? 'pre-legacy',
          screen,
          cardBlock ?? 'outside-card-try',
          card,
        ]);
        const privateReviewWords = {
          'change the wake word': 'open wake phrase settings',
          'edit my memory': 'open memory',
          'show our conversation history': 'open conversation history',
        };
        if (privateReviewWords[said] case final destination?) {
          // These private forms need a foreground Activity. Check the exact
          // handoff rather than counting a spoken reply as an open.
          expect(screen, 'app control', reason: said);
          expect(wakeResult['launch'], 'haley-app', reason: said);
          expect(wakeResult['words'], destination, reason: said);
          same++;
        } else if (screen == card) {
          same++;
        } else {
          differ.add('$said | $screen | $card');
          if (blocks != null) {
            reportBlock([
              'different-effects',
              said,
              {'spoken': wakeSpoken, 'calls': wakeTrace,
                'launch': wakeResult['launch'], 'words': wakeResult['words'],
                'handled': wakeResult['handled']},
              {'spoken': harness.spoken, 'calls': harness.trace},
            ]);
          }
        }
      }
      // ignore: avoid_print
      print(
        'PARITY same $same differ ${differ.length} in ${clock.elapsed.inSeconds} s',
      );
      if (blocks != null) File(tracePath!).writeAsStringSync(blocks.toString());
      // These six deliberate old aliases are not in the parity corpus. They must
      // explain the queue the same way, never acknowledge opening a dead screen.
      answererForTest = null;
      harness.installHandlers();
      const legacyAliases = [
        'open brain dump',
        'show brain dump',
        'open multitask',
        'show multitask',
        'multitask dialog',
        'decoupler dialog',
      ];
      final shared = firstSliceAnswerers().singleWhere(
        (r) => r.answerer.name == 'multitask_help',
      );
      for (final alias in legacyAliases) {
        final expected = (await shared.answerer.answer(alias))!.spoken;
        expect(expected, contains('queue card'));
        await harness.card(alias);
        expect(harness.result['handled'], true, reason: alias);
        expect(harness.result['launch'], isNull, reason: alias);
        expect(harness.trace, isEmpty, reason: alias);
        expect(harness.spoken, expected, reason: alias);
        await harness.screen(alias);
        expect(harness.spoken, expected, reason: alias);
        expect(harness.trace, isEmpty, reason: alias);
      }
      for (final literalOther in [
        'open the queue',
        'show my tasks',
        'skip step two',
        'do two things',
      ]) {
        expect(shared.wants(literalOther), false, reason: literalOther);
      }

      final file = File('test/coverage/parity.txt');
      if (Platform.environment['HALEY_WRITE'] == '1') {
        file.writeAsStringSync(
          '# Requests her screen and the wake card still take differently: words | screen | card.\n'
          '# Route labels miss replies and handoffs. See parity-review.md for evidence and open gaps.\n'
            '# Written by test/haley_parity_test.dart with HALEY_WRITE=1. This list may only get shorter.\n${differ.join('\n')}\n',
        );
      }
      final known = [
        for (final l in file.readAsLinesSync())
          if (l.trim().isNotEmpty && !l.startsWith('#')) l,
      ];
      expect(
        differ.where((l) => !known.contains(l)),
        isEmpty,
        reason: 'the screen and the card now differ here',
      );
      expect(
        known.where((l) => !differ.contains(l)),
        isEmpty,
        reason: 'these no longer differ: take them off the list',
      );
    },
    timeout: const Timeout(Duration(minutes: 30)),
  );
}
