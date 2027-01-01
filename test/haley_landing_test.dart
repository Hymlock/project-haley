import 'dart:async';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:private_agent/models/screen_node.dart';
import 'package:private_agent/services/haley_landing.dart';

/// She looks at where she ended up, and selects the place by its name when she is not there
/// (RedMagic, Dec 30: ZTE's clock took "show timers" and stayed on Alarm).
void main() {
  ScreenNode node(String text, int i, {bool selected = false, bool clickable = false, String desc = ''}) => ScreenNode(
      index: i, text: text, contentDescription: desc, className: 'android.widget.TextView', viewId: '',
      isClickable: clickable, isEditable: false, isScrollable: false, isCheckable: false, isEnabled: true, isSelected: selected,
      left: i * 300, top: 2400, right: i * 300 + 290, bottom: 2600, centerX: i * 300 + 145, centerY: 2500);

  late List<String> tabs;
  late String on;
  late List<String> taps;
  // A Google-style tab bar: the tab itself has the name (as its description) and the state.
  List<ScreenNode> bar() => [for (final (i, t) in tabs.indexed) node('', i, desc: t, clickable: true, selected: t == on)];

  setUp(() {
    tabs = ['Alarm', 'Clock', 'Timer', 'Stopwatch'];
    on = 'Alarm';
    taps = [];
    HaleyLanding.step = Duration.zero;
    HaleyLanding.readForTest = () async => bar();
    HaleyLanding.tapForTest = (x, y) async {
      final hit = bar().firstWhere((n) => x >= n.left && x <= n.right);
      taps.add(hit.contentDescription);
      on = hit.contentDescription;
      return true;
    };
  });

  tearDown(() {
    HaleyLanding.readForTest = null;
    HaleyLanding.tapForTest = null;
  });

  test('already there: nothing is tapped', () async {
    on = 'Timer';
    expect(await HaleyLanding.reach(['Timer', 'Timers']), true);
    expect(taps, isEmpty);
  });

  test('somewhere else: the tab with that name is selected, then checked', () async {
    expect(await HaleyLanding.reach(['Timers', 'Timer']), true);
    expect(taps, ['Timer']);
  });

  test('a tap that does not take: she tries once more on a settled screen, then says she could not get there', () async {
    HaleyLanding.tapForTest = (x, y) async { taps.add('tap'); return true; };
    expect(await HaleyLanding.reach(['Timer'], coldStart: const Duration(milliseconds: 50)), false);
    expect(taps, ['tap', 'tap']);
  });

  test('something else on the screen that never stops moving (a list, a ticker) does not keep her from tapping', () async {
    var reads = 0;
    HaleyLanding.readForTest = () async => [
          ScreenNode(index: 99, text: 'row', contentDescription: '', className: 'android.widget.TextView', viewId: '',
              isClickable: true, isEditable: false, isScrollable: false, isCheckable: false, isEnabled: true,
              left: 0, top: (++reads) * 7, right: 1000, bottom: 300 + reads * 7, centerX: 500, centerY: 150),
          ...bar(),
        ];
    expect(await HaleyLanding.reach(['Timer']), true);
    expect(taps, ['Timer']);
  });

  test('a name on something that switches (a toggle) is never tapped twice', () async {
    HaleyLanding.readForTest = () async => [
          ScreenNode(index: 7, text: '', contentDescription: 'Timer', className: 'android.widget.Switch', viewId: '',
              isClickable: true, isEditable: false, isScrollable: false, isCheckable: true, isEnabled: true,
              left: 600, top: 2400, right: 890, bottom: 2600, centerX: 745, centerY: 2500),
        ];
    HaleyLanding.tapForTest = (x, y) async { taps.add('tap'); return true; };
    expect(await HaleyLanding.reach(['Timer'], coldStart: const Duration(milliseconds: 50)), false);
    expect(taps, ['tap']);
  });

  test('an app still opening (its tabs moving) is not tapped until it has settled (RedMagic, Dec 31)', () async {
    var reads = 0;
    final settledAt = <int>[];
    HaleyLanding.readForTest = () async {
      reads++;
      final shift = reads < 4 ? (4 - reads) * 30 : 0; // the window grows into place
      return [for (final n in bar()) ScreenNode(index: n.index, text: n.text, contentDescription: n.contentDescription,
          className: n.className, viewId: n.viewId, isClickable: n.isClickable, isEditable: false, isScrollable: false,
          isCheckable: false, isEnabled: true, isSelected: n.isSelected, left: n.left + shift, top: n.top + shift,
          right: n.right + shift, bottom: n.bottom + shift, centerX: n.centerX + shift, centerY: n.centerY + shift)];
    };
    HaleyLanding.tapForTest = (x, y) async { settledAt.add(reads); taps.add('Timer'); on = 'Timer'; return true; };
    expect(await HaleyLanding.reach(['Timer']), true);
    expect(settledAt, [5], reason: 'the first read where the tabs had not moved since the one before');
  });

  test('no place with that name (a phone in another language): she cannot tell, claims nothing, taps nothing, and stops looking once the screen settles', () async {
    tabs = ['Alarma', 'Reloj', 'Temporizador'];
    var reads = 0;
    HaleyLanding.readForTest = () async { reads++; return bar(); };
    expect(await HaleyLanding.reach(['Timer']), isNull);
    expect(taps, isEmpty);
    expect(reads, lessThan(6));
  });

  test('a page title with the same name is not tapped: the tab in the tab bar is', () async {
    HaleyLanding.readForTest = () async => [
          ScreenNode(index: 9, text: 'Timer', contentDescription: '', className: 'android.widget.TextView', viewId: '',
              isClickable: false, isEditable: false, isScrollable: false, isCheckable: false, isEnabled: true,
              left: 40, top: 100, right: 400, bottom: 180, centerX: 220, centerY: 140),
          ...bar(),
        ];
    expect(await HaleyLanding.reach(['Timer']), true);
    expect(taps, ['Timer']);
  });

  test('a cold start: the tabs come up a moment later, and she still gets there', () async {
    var reads = 0;
    HaleyLanding.readForTest = () async => ++reads < 3 ? const <ScreenNode>[] : bar();
    expect(await HaleyLanding.reach(['Timer']), true);
    expect(taps, ['Timer']);
  });

  test('one overall limit: reads that hang, or a tap that never answers, end the look in time, claiming nothing', () async {
    final before = (HaleyLanding.whole, HaleyLanding.oneRead, HaleyLanding.oneTap);
    addTearDown(() {
      HaleyLanding.whole = before.$1;
      HaleyLanding.oneRead = before.$2;
      HaleyLanding.oneTap = before.$3;
    });
    HaleyLanding.whole = const Duration(milliseconds: 400);
    HaleyLanding.oneRead = const Duration(milliseconds: 100);
    HaleyLanding.oneTap = const Duration(milliseconds: 100);
    final clock = Stopwatch()..start();
    HaleyLanding.readForTest = () => Completer<List<ScreenNode>?>().future; // never answers
    expect(await HaleyLanding.reach(['Timer']), isNull);
    HaleyLanding.readForTest = () async => bar();
    HaleyLanding.tapForTest = (x, y) => Completer<bool>().future; // never answers
    expect(await HaleyLanding.reach(['Timer']), isNot(true));
    expect(clock.elapsedMilliseconds, lessThan(2000));
  });

  test('a look past its limit taps nothing afterwards, even when its read answers late', () async {
    final before = (HaleyLanding.whole, HaleyLanding.oneRead);
    addTearDown(() {
      HaleyLanding.whole = before.$1;
      HaleyLanding.oneRead = before.$2;
    });
    HaleyLanding.whole = const Duration(milliseconds: 150);
    HaleyLanding.readForTest = () async {
      await Future<void>.delayed(const Duration(milliseconds: 250)); // answers after the limit
      return bar();
    };
    expect(await HaleyLanding.reach(['Timer']), isNull);
    await Future<void>.delayed(const Duration(milliseconds: 500));
    expect(taps, isEmpty, reason: 'the look was over before its tap');
  });

  test('another app in front by the time of the tap: nothing is tapped', () async {
    var front = 'zte.com.cn.alarmclock';
    HaleyLanding.frontForTest = () async {
      final now = front;
      front = 'com.whatsapp'; // the owner switched apps while she looked
      return now;
    };
    addTearDown(() => HaleyLanding.frontForTest = null);
    expect(await HaleyLanding.reach(['Timer']), isNull);
    expect(taps, isEmpty);
  });

  test('the phone itself checks the app and the time just before a tap lands', () {
    final channel = File('android/app/src/main/kotlin/com/privateagent/private_agent/HaleyMacroChannel.kt').readAsStringSync();
    expect(channel, contains('if (by != null && android.os.SystemClock.uptimeMillis() > by || only != null && it.packageUnderCard() != only) end.success(false)'));
  });

  test('screen control off: nothing is claimed', () async {
    HaleyLanding.readForTest = () async => null;
    expect(await HaleyLanding.reach(['Timer']), isNull);
    expect(taps, isEmpty);
  });

  test('the card sends "X and Y" to her tools\' turn, and the screen reading carries the selected state', () {
    final card = File('android/app/src/main/java/com/local/haley/agent/HaleyAssistantSessionService.java').readAsStringSync();
    expect(card, contains('if (!talk && unlocked() && HaleyHeadless.ready() && answering == null && COMPOUND.matcher(asked).find()) {'));
    expect(card, contains('HaleyHeadless.turn(steps ? HaleyHeadless.STEPS_MARK + said : said, how, turnId, draft -> {'));
    final reader = File('android/app/src/main/kotlin/com/privateagent/private_agent/AgentAccessibilityService.kt').readAsStringSync();
    expect(reader, contains('"isSelected" to node.isSelected,'));
  });

  test('a whole selected page around a name is not that tab selected', () async {
    HaleyLanding.readForTest = () async => [
          ScreenNode(index: 0, text: '', contentDescription: '', className: 'android.widget.FrameLayout', viewId: '',
              isClickable: false, isEditable: false, isScrollable: false, isCheckable: false, isEnabled: true, isSelected: true,
              left: 0, top: 0, right: 1216, bottom: 2688, centerX: 608, centerY: 1344),
          node('Timer', 2),
        ];
    HaleyLanding.tapForTest = (x, y) async { taps.add('tap'); return true; };
    expect(await HaleyLanding.reach(['Timer'], coldStart: const Duration(milliseconds: 50)), isNot(true));
  });

  test('a tab that keeps the state on itself, not on its name, counts as selected', () async {
    HaleyLanding.readForTest = () async => [
          ScreenNode(index: 0, text: '', contentDescription: '', className: 'android.widget.LinearLayout', viewId: '',
              isClickable: true, isEditable: false, isScrollable: false, isCheckable: false, isEnabled: true, isSelected: true,
              left: 900, top: 2428, right: 1190, bottom: 2623, centerX: 1045, centerY: 2525),
          ScreenNode(index: 1, text: 'Timer', contentDescription: '', className: 'android.widget.TextView', viewId: '',
              isClickable: false, isEditable: false, isScrollable: false, isCheckable: false, isEnabled: true,
              left: 1000, top: 2541, right: 1090, bottom: 2590, centerX: 1045, centerY: 2565),
        ];
    expect(await HaleyLanding.reach(['Timer']), true);
    expect(taps, isEmpty);
  });
}

