import 'dart:async';

import 'package:flutter/foundation.dart';

import '../models/screen_node.dart';
import 'screen_automation_service.dart';

/// After she opens an app on a place in it (a tab: "Timer", "Alarm", "Stopwatch"), she looks at
/// where she ended up before saying it is done; if she is not there, she selects that place with
/// her screen control and looks again (RedMagic, Dec 30: ZTE's clock takes "show timers" and
/// stays on Alarm). By names and the selected state only, never by an app's ids or positions,
/// so it holds for any app with tabs.
class HaleyLanding {
  /// Injected in tests: what is on the screen now, and a tap at a place.
  static Future<List<ScreenNode>?> Function()? readForTest;
  static Future<bool> Function(int x, int y)? tapForTest;
  static Future<String?> Function()? frontForTest;
  static Duration step = const Duration(milliseconds: 300);

  /// The most the whole look may take, reads and tap included (RedMagic, Dec 31: 20 s from the
  /// words to the answer); one read, and the tap, each have their own limit inside it.
  static Duration whole = const Duration(seconds: 5);
  static Duration oneRead = const Duration(milliseconds: 1500);
  static Duration oneTap = const Duration(milliseconds: 2500);

  /// The same, within [whole]: past it she cannot tell, and claims nothing. Times only are logged,
  /// never what is on the screen.
  static Future<bool?> reach(List<String> names, {Duration coldStart = const Duration(seconds: 4)}) async {
    final clock = Stopwatch()..start();
    final took = <String>[];
    bool? out;
    var why = 'done';
    // Past the limit the look is over: nothing it was doing goes on, above all no tap.
    final look = _Look(clock, whole, await _front());
    try {
      out = await _reach(names, coldStart, took, look).timeout(whole);
    } on TimeoutException {
      why = 'limit';
      out = null;
    } finally {
      look.over = true;
    }
    debugPrint('[HaleyPanel] landing ${out == null ? 'unknown' : out ? 'there' : 'missed'} $why ms=${clock.elapsedMilliseconds} ${took.join(' ')}');
    return out;
  }

  /// True: she is on one of [names]. False: she saw the place, selected it, and it did not take.
  /// Null: she cannot tell (screen control off, nothing to read, or no place by these names, as
  /// with a phone in another language), so nothing is claimed either way.
  /// [coldStart]: the longest an app just started may take to show its tabs; a screen that has
  /// stopped changing without any of [names] ends the look sooner.
  static Future<bool?> _reach(List<String> names, Duration coldStart, List<String> took, _Look look) async {
    final want = {for (final n in names) _flat(n)};
    final until = DateTime.now().add(coldStart);
    var taps = 0;
    var sinceTap = 0;
    String? seen;
    (int, int)? last;
    var same = 0;
    while (true) {
      if (look.over) return null;
      final read = Stopwatch()..start();
      List<ScreenNode>? got;
      try {
        got = await _read().timeout(oneRead);
      } on TimeoutException {
        got = const []; // a slow look counts as nothing seen yet
      }
      took.add('read=${read.elapsedMilliseconds}');
      if (got == null) return null;
      final nodes = got;
      final place = [for (final n in nodes) if (want.contains(_flat(n.text)) || want.contains(_flat(n.contentDescription))) n];
      if (place.any((n) => _selected(n, nodes))) return true;
      // A tap only on a screen that has settled (the same as the read before): an app just
      // started is still drawing its first frame, and a tap then goes nowhere (RedMagic, Dec 31:
      // tapped 0.2 s after Clock started, and it stayed on Alarm). One more tap if the first did
      // not take after two settled reads.
      // Where the place to tap is, not the rest of the screen or what it says: an app still
      // opening moves and grows it, while a list, a carousel or a clock's seconds elsewhere never
      // stop changing (review Dec 31).
      final aim = place.isEmpty ? null : _target(place, nodes);
      final settled = aim != null && aim == last;
      last = aim;
      if (taps > 0) sinceTap++;
      // No second tap on something that switches (a toggle, a play button): a tap that took and
      // shows it another way would be undone.
      final again = taps == 1 && sinceTap >= 2 && !_switches(aim, place, nodes);
      if (aim != null && settled && (taps == 0 || again)) {
        // The place shown with its name, tapped through the tab that holds it.
        final (x, y) = aim;
        // Just before the tap: the look still on, and the same app in front as when it began.
        if (look.over || look.app != await _front()) return null;
        final left = look.left;
        if (left <= Duration.zero) return null;
        final tap = Stopwatch()..start();
        bool done;
        try {
          done = await _tap(x, y, look.app, left < oneTap ? left : oneTap).timeout(oneTap);
        } on TimeoutException {
          done = true; // sent, no answer in time: looked at again like any tap
        }
        took.add('tap=${tap.elapsedMilliseconds}');
        if (!done) return false;
        taps++;
        sinceTap = 0;
        last = null; // after a tap, settled again before anything else
      } else if (DateTime.now().isAfter(until) &&
          !(taps == 1 && sinceTap < 2 && look.left > const Duration(milliseconds: 900) && !_switches(aim, place, nodes))) {
        // Past the cold start, with no second tap still to come in time: what she found.
        return taps > 0 ? false : null;
      } else if (place.isEmpty && nodes.isNotEmpty) {
        // A settled screen with no such place: she cannot tell, and says only what she asked.
        final now = nodes.map((n) => '${n.text}|${n.contentDescription}').join('\n');
        same = now == seen ? same + 1 : 0;
        seen = now;
        if (same >= 3) return null;
      }
      await Future<void>.delayed(step);
    }
  }

  /// Whether what would be tapped switches something on and off.
  static bool _switches((int, int)? aim, List<ScreenNode> place, List<ScreenNode> all) {
    if (aim == null) return false;
    final (x, y) = aim;
    return place.any((n) => n.isCheckable) ||
        all.any((o) => o.isCheckable && o.left <= x && o.right >= x && o.top <= y && o.bottom >= y);
  }

  /// Where to tap: a name inside a tab (something that takes a tap) goes through that tab;
  /// otherwise the name itself. The bottom-most wins, as tab bars hold the names a page repeats.
  static (int, int) _target(List<ScreenNode> place, List<ScreenNode> all) {
    ScreenNode? holder(ScreenNode n) => n.isClickable ? n : all.where((o) => o.isClickable && _holds(o, n)).fold<ScreenNode?>(
        null, (best, o) => best == null || _area(o) < _area(best) ? o : best);
    final tabs = [for (final n in place) if (holder(n) case final h?) h]..sort((a, b) => b.top.compareTo(a.top));
    final pick = tabs.isNotEmpty ? tabs.first : (place.toList()..sort((a, b) => b.top.compareTo(a.top))).first;
    return (pick.centerX, pick.centerY);
  }

  /// Selected itself, or inside a selected tab that holds it (tab bars put the state on either),
  /// never a whole selected page that happens to hold the name.
  static bool _selected(ScreenNode n, List<ScreenNode> all) => n.isSelected ||
      all.any((o) => o.isSelected && o != n && _holds(o, n) && (o.isClickable || _area(o) < 20 * _area(n)));

  static bool _holds(ScreenNode o, ScreenNode n) => o.left <= n.left && o.top <= n.top && o.right >= n.right && o.bottom >= n.bottom;
  static int _area(ScreenNode n) => (n.right - n.left + 1) * (n.bottom - n.top + 1);

  static String _flat(String s) => s.toLowerCase().replaceAll(RegExp(r'\s+'), ' ').trim();

  static Future<List<ScreenNode>?> _read() async {
    final test = readForTest;
    if (test != null) return test();
    try {
      final screen = ScreenAutomationService.instance;
      if (!await screen.isServiceEnabled()) return null;
      // dumpScreen keeps this look as the one its owner check reads before a tap.
      return await screen.dumpScreen();
    } on Object {
      return null;
    }
  }

  /// The app in front (under her card), or null when it cannot be told.
  static Future<String?> _front() async {
    final test = frontForTest;
    if (test != null) return test();
    if (readForTest != null) return null;
    try {
      return await ScreenAutomationService.instance.appInFront();
    } on Object {
      return null;
    }
  }

  /// The phone itself leaves the tap if [app] is no longer in front, or [within] has gone by,
  /// when it would land, so one that answers late can never hit anything else.
  static Future<bool> _tap(int x, int y, String? app, Duration within) async {
    final test = tapForTest;
    if (test != null) return test(x, y);
    try {
      return await ScreenAutomationService.instance.clickAt(x, y, only: app, within: within);
    } on Object {
      return false;
    }
  }
}

/// One look: when it began, how long it may take, and the app it is about.
class _Look {
  _Look(this.clock, this.whole, this.app);
  final Stopwatch clock;
  final Duration whole;
  final String? app;
  bool over = false;
  Duration get left => whole - clock.elapsed;
}
