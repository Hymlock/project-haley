import 'package:flutter/services.dart';
import 'package:flutter/widgets.dart';

import 'haley_intercepts.dart' show HaleyTurnResult;

/// "Page down", "scroll up two pages", "go to the end of the page", "next page": moves through her own
/// page when that is what is open, and otherwise through the app in front, from her screen and from
/// the wake card alike. A plain "next" or "previous" stays the song's or the picture's.
class HaleyScreenMove {
  HaleyScreenMove({this.onCard = false, MethodChannel? channel, bool Function()? ownPage})
      : _channel = channel ?? const MethodChannel('com.privateagent/accessibility'),
        _ownPage = ownPage ?? (() => WidgetsBinding.instance.lifecycleState == AppLifecycleState.resumed);

  static final instance = HaleyScreenMove();
  static final card = HaleyScreenMove(onCard: true);

  final bool onCard;
  final MethodChannel _channel;
  final bool Function() _ownPage;

  static final _polite = RegExp(r'^(?:(?:hey )?hale?y[ ,]+|please |can you |could you |would you )+|(?:,? (?:please|for me|again|some more|more|now))+$');
  static const _count = r'(?: (once|twice|(?:an?|one|two|three|four|five|six|seven|eight|nine|ten|\d{1,2}) (?:more )?(?:pages?|screens?|times?)))?';
  static const _thing = r'(?:(?:the|this|my) (?:screen|page|list) )?';
  static final _way = RegExp('^(?:keep )?(scroll|scrolling|swipe|page) $_thing(?:a (?:bit|little) )?(up|down|left|right)(?: (?:a (?:bit|little)|(?:the|this|my) (?:page|screen|list)))?$_count\$');
  static final _pages = RegExp(r'^(?:go |move |jump )?(up|down) (an?|one|two|three|four|five|six|seven|eight|nine|ten|\d{1,2}) (?:more )?(?:pages?|screens?)$');
  static final _far = RegExp('^(?:scroll|page|go) $_thing(?:all the way|to the very) (up|down)\$');
  static final _edge = RegExp(r'^(go |scroll |jump |move |take me |get )?(?:back )?(all the way )?(?:to )?(?:the )?(?:very )?(top|bottom|end|start|beginning)( of (?:the |this |my )?(?:page|screen|list|article|website|site))?$');
  static final _turn = RegExp(r'^(?:(?:go|move|turn|flip|skip|scroll) )?(?:to )?(?:the )?(next|previous) (?:page|screen|slide)$|^(?:turn|flip) the page$');
  static const _numbers = {'a': 1, 'an': 1, 'one': 1, 'two': 2, 'three': 3, 'four': 4, 'five': 5, 'six': 6, 'seven': 7, 'eight': 8, 'nine': 9, 'ten': 10};

  static int _times(String? said) {
    if (said == null || said == 'once') return 1;
    if (said == 'twice') return 2;
    final n = said.split(' ').first;
    return (_numbers[n] ?? int.tryParse(n) ?? 1).clamp(1, 20);
  }

  /// Which way and how often, or null when the words are something else.
  static ({String way, int times})? parse(String said) {
    var t = said.toLowerCase().trim().replaceAll(RegExp(r'[.!?]+$'), '').replaceAll(RegExp(r'\s+'), ' ');
    if (t.length > 80) return null;
    if (RegExp(r'^(?:stop|quit) scrolling$').hasMatch(t)) return (way: 'stop', times: 1);
    if (RegExp(r'^(?:keep scrolling|scroll(?: some)? more|scroll)$').hasMatch(t)) return (way: 'down', times: 1);
    t = t.replaceAll(_polite, '');
    final far = _far.firstMatch(t);
    if (far != null) return (way: far[1] == 'up' ? 'top' : 'end', times: 1);
    final way = _way.firstMatch(t);
    if (way != null) {
      // A finger going up shows what is further down.
      const finger = {'up': 'down', 'down': 'up', 'left': 'right', 'right': 'left'};
      return (way: way[1] == 'swipe' ? finger[way[2]]! : way[2]!, times: _times(way[3]));
    }
    final pages = _pages.firstMatch(t);
    if (pages != null) return (way: pages[1]!, times: _times(pages[2]));
    final edge = _edge.firstMatch(t);
    // "The end", "start": not an order by themselves.
    if (edge != null && (edge[1] != null || edge[2] != null || edge[4] != null)) {
      return (way: const {'top', 'start', 'beginning'}.contains(edge[3]) ? 'top' : 'end', times: 1);
    }
    final turn = _turn.firstMatch(t);
    if (turn != null) return (way: turn[1] ?? 'next', times: 1);
    return null;
  }

  static bool wants(String said) => parse(said) != null;

  Future<HaleyTurnResult?> answer(String said) async {
    final ask = parse(said);
    if (ask == null) return null;
    final slide = said.toLowerCase().contains('slide');
    if (!onCard && _ownPage()) return _said(await _own(ask.way, ask.times), ask.way, slide);
    var how = 'off';
    try {
      how = await _channel.invokeMethod<String>('move', {'way': ask.way, 'times': ask.times}) ?? 'off';
    } on Object {
      // No phone side here: said as Screen Control being off.
    }
    return _said(how, ask.way, slide);
  }

  static HaleyTurnResult _said(String how, String way, [bool slide = false]) {
    final back = const {'up', 'left', 'top', 'previous'}.contains(way);
    return switch (how) {
      'moved' => HaleyTurnResult(switch (way) {
          'top' => 'Back towards the top.',
          'end' => 'I went a long way down, and there may be more.',
          'next' => slide ? 'Next slide.' : 'Next page.',
          'previous' => slide ? 'Previous slide.' : 'Previous page.',
          _ => 'Scrolled $way.',
        }, result: const {'outcome': 'done'}),
      'end' => HaleyTurnResult(back ? 'That is the top.' : 'That is the end.', result: const {'outcome': 'done'}),
      'stopped' => const HaleyTurnResult('Stopped.', result: {'outcome': 'done'}),
      'nothing' => const HaleyTurnResult('There is nothing to scroll here.', result: {'outcome': 'failed'}),
      'changed' => const HaleyTurnResult('The page changed, so I stopped.', result: {'outcome': 'failed'}),
      'locked' => const HaleyTurnResult('Unlock your phone, then ask me again.', result: {'outcome': 'failed'}),
      'private' => const HaleyTurnResult('I leave that screen to you.', result: {'outcome': 'failed'}),
      'no_app' => const HaleyTurnResult('I can\'t see the app in front.', result: {'outcome': 'failed'}),
      _ => const HaleyTurnResult('Turn on Haley Screen Control in Permissions, and I can scroll other apps for you.', result: {'outcome': 'failed'}),
    };
  }

  int _run = 0; // the latest order; an earlier one stops

  Future<String> _own(String way, int times) async {
    final mine = ++_run;
    if (way == 'stop') return 'stopped';
    final all = _pagesInSight();
    ScrollPosition? biggest(Axis axis) {
      ScrollPosition? best;
      var size = 0.0;
      for (final p in all) {
        if (p.axis == axis && p.maxScrollExtent > p.minScrollExtent && p.viewportDimension > size) {
          best = p;
          size = p.viewportDimension;
        }
      }
      return best;
    }

    final turned = way == 'left' || way == 'right';
    final page = turned ? biggest(Axis.horizontal) : biggest(Axis.vertical) ?? biggest(Axis.horizontal);
    if (page == null) return 'nothing';
    final back = const {'up', 'left', 'top', 'previous'}.contains(way) != axisDirectionIsReversed(page.axisDirection);
    final edge = back ? page.minScrollExtent : page.maxScrollExtent;
    if ((page.pixels - edge).abs() < 1) return 'end';
    if (way == 'top' || way == 'end') {
      // A long list only learns its length as it goes.
      for (var i = 0; i < 40 && mine == _run && page.hasContentDimensions; i++) {
        final to = back ? page.minScrollExtent : page.maxScrollExtent;
        if ((page.pixels - to).abs() < 1) break;
        await page.animateTo(to, duration: const Duration(milliseconds: 250), curve: Curves.easeOut);
      }
      return mine == _run ? 'end' : 'stopped';
    }
    // A little of the old page stays in sight, except where pages turn whole.
    final step = page.viewportDimension * (page.axis == Axis.horizontal ? 1 : 0.85) * times * (back ? -1 : 1);
    await page.animateTo((page.pixels + step).clamp(page.minScrollExtent, page.maxScrollExtent),
        duration: const Duration(milliseconds: 300), curve: Curves.easeOut);
    return mine == _run ? 'moved' : 'stopped';
  }

  /// What can be scrolled on the page on top. A page or tab behind it is not drawn, and not moved.
  static List<ScrollPosition> _pagesInSight() {
    final found = <ScrollPosition>[];
    void look(Element e) {
      final w = e.widget;
      if (w is Offstage && w.offstage || w is TickerMode && !w.enabled) return;
      if (e is StatefulElement && e.state is ScrollableState) {
        final s = e.state as ScrollableState;
        // The text inside a one-line box scrolls too; that is not the page.
        final inBox = e.findAncestorWidgetOfExactType<EditableText>() != null;
        if (!inBox && (ModalRoute.of(e)?.isCurrent ?? true) && s.position.hasContentDimensions && s.position.hasViewportDimension) {
          found.add(s.position);
        }
      }
      e.visitChildElements(look);
    }

    WidgetsBinding.instance.rootElement?.visitChildElements(look);
    return found;
  }
}
