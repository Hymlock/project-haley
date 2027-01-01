import 'package:flutter/services.dart';

import '../models/screen_node.dart';
import 'haley_owner_check.dart';
import 'haley_switch_watch.dart';

/// Thin, safe wrapper around the `com.privateagent/accessibility`
/// MethodChannel implemented by `MainActivity` / `AgentAccessibilityService`.
///
/// Also owns the text formatting that turns the raw node list into a compact,
/// LLM-friendly screen description (minimizing token usage).
class ScreenAutomationService {
  ScreenAutomationService._();
  static final ScreenAutomationService instance = ScreenAutomationService._();

  static const MethodChannel _channel =
      MethodChannel('com.privateagent/accessibility');

  List<ScreenNode> _lastNodes = const [];

  /// Nodes from the most recent [dumpScreen] call (used to resolve
  /// `click_text` actions without re-dumping).
  List<ScreenNode> get lastNodes => _lastNodes;

  // ------------------------------------------------------------------
  // Service status / settings shortcuts
  // ------------------------------------------------------------------

  /// A packaged Android component can be off; a missing one cannot be enabled.
  Future<bool> isAccessibilityPackaged() async {
    try {
      return await _channel.invokeMethod<bool>('isAccessibilityPackaged') == true;
    } on PlatformException {
      return false;
    } on MissingPluginException {
      return false;
    }
  }

  Future<bool> isServiceEnabled() async {
    try {
      final result = await _channel.invokeMethod<bool>('isServiceEnabled');
      return result ?? false;
    } catch (_) {
      return false;
    }
  }

  Future<void> openAccessibilitySettings() =>
      _channel.invokeMethod<void>('openAccessibilitySettings');

  Future<void> openAppInfoSettings() =>
      _channel.invokeMethod<void>('openAppInfoSettings');

  Future<Size> getScreenSize() async {
    final map = await _channel
        .invokeMapMethod<String, dynamic>('getScreenSize');
    return Size(
      (map?['width'] as num?)?.toInt() ?? 0,
      (map?['height'] as num?)?.toInt() ?? 0,
    );
  }

  // ------------------------------------------------------------------
  // Screen reading
  // ------------------------------------------------------------------

  /// Dumps the current accessibility tree. Returns an empty list when the
  /// service is off or the screen is locked.
  Future<List<ScreenNode>> dumpScreen() async => _lastNodes = await readScreen();

  /// The same, without taking the place of [lastNodes]: for a look in the middle of a tap.
  Future<List<ScreenNode>> readScreen({String? formWindow}) async =>
      (await _channel.invokeListMethod<dynamic>('dumpScreen', formWindow == null ? null : {'formWindow': formWindow}))
          ?.whereType<Map>()
          .map((m) => ScreenNode.fromMap(m))
          .toList(growable: false) ??
      const [];

  /// Base64-encoded PNG of the screen (Android 11+). Null on failure.
  Future<String?> takeScreenshotBase64() async {
    try {
      return await _channel.invokeMethod<String>('takeScreenshot');
    } catch (_) {
      return null;
    }
  }

  // ------------------------------------------------------------------
  // Actions
  // ------------------------------------------------------------------

  /// The one way anything in Haley taps the screen: [HaleySwitchWatch] learns from it.
  /// [only]: the tap is left unless that app is the one in front when it would land; [within]:
  /// unless it lands that soon (checked on the phone, just before the tap).
  Future<bool> clickAt(int x, int y, {String? only, Duration? within}) async => await _mine(_labelAt(x, y)) && await HaleySwitchWatch.instance.tap(
      x, y, () async => await _channel.invokeMethod<bool>('clickAt', {
            'x': x, 'y': y,
            if (only != null) 'package': only,
            if (within != null) 'withinMs': within.inMilliseconds,
          }) ?? false);

  /// Why the last press was left: the owner's lock was asked for, and it was not them.
  String? _left;

  /// What stands at a spot, by the last look at the screen: the smallest thing there with a name.
  String _labelAt(int x, int y) {
    ScreenNode? at;
    int size(ScreenNode n) => (n.right - n.left) * (n.bottom - n.top);
    for (final n in _lastNodes) {
      if (n.label.trim().isEmpty || x < n.left || x > n.right || y < n.top || y > n.bottom) continue;
      if (at == null || size(n) < size(at)) at = n;
    }
    return at?.label ?? '';
  }

  /// A step that may spend money (a macro, a task) waits for the phone's own lock (owner, Dec 12).
  /// Nobody can say a step twice in the middle of one, so here it is always the lock.
  Future<bool> _mine(String label) async {
    _left = null;
    if (!HaleyOwnerCheck.spends(label, _lastNodes.map((n) => n.label).join(' '))) return true;
    final app = await _ask<String>('frontPackage');
    // An app's icon ("Google Pay") spends nothing.
    if ((await _ask<List<Object?>>('homePackages') ?? const []).contains(app)) return true;
    final name = label.length > 60 ? '${label.substring(0, 60)}…' : label;
    _left = await HaleyOwnerCheck.instance.buys('Tap "$name"');
    if (_left != null) return false;
    // Android's question goes away first; the app has to be the same one again.
    await Future<void>.delayed(const Duration(milliseconds: 600));
    if (app == null || await _ask<String>('frontPackage') == app) return true;
    _left = 'The app changed while your phone asked, so I left it.';
    return false;
  }

  Future<T?> _ask<T>(String method) async {
    try {
      return await _channel.invokeMethod<T>(method);
    } on Object {
      return null;
    }
  }

  /// Why nothing could be tapped or typed on the screen in front, in words; null when it is not
  /// one that is left to the owner's own hand.
  Future<String?> handsOff() async {
    final left = _left;
    _left = null;
    if (left != null) return left;
    try {
      return await _channel.invokeMethod<String>('ownerOnly');
    } on Object {
      return null;
    }
  }

  /// A number for what the screen shows; null when it cannot be told.
  Future<int?> mark() async {
    try {
      return await _channel.invokeMethod<int>('screenMark');
    } on Object {
      return null;
    }
  }

  /// Waits until the screen has changed from [before] and come to rest, so the next step starts on
  /// what it is now; [most] at the latest. A screen that does not change, cannot be read or never
  /// rests gets the whole of it.
  Future<void> settle(int? before, Duration most) async {
    const look = Duration(milliseconds: 120), least = Duration(milliseconds: 180);
    if (before == null || most <= least) return Future<void>.delayed(most);
    final clock = Stopwatch()..start();
    await Future<void>.delayed(least);
    int? last;
    while (clock.elapsed < most) {
      final now = await mark();
      if (now != null && now != before && now == last) return;
      last = now;
      final left = most - clock.elapsed;
      if (left <= Duration.zero) return;
      await Future<void>.delayed(left < look ? left : look);
    }
  }

  /// Presses [node] and watches for two seconds whether anything on the screen changed.
  /// False `pressed`: it did not go through. Null `changed`: that could not be read.
  Future<({bool pressed, bool? changed})> pressAndSee(ScreenNode node) async {
    final before = await mark();
    if (!await pressNode(node)) return (pressed: false, changed: null);
    if (before == null) return (pressed: true, changed: null);
    for (var i = 0; i < 8; i++) {
      await Future<void>.delayed(const Duration(milliseconds: 250));
      final now = await mark();
      // Another page opening, or one that cannot be read, is a change.
      if (now != before) return (pressed: true, changed: true);
    }
    return (pressed: true, changed: false);
  }

  /// Presses [node] through its own click action; a tap on the spot only when it has none.
  Future<bool> pressNode(ScreenNode node) async => await _mine(node.label) && await HaleySwitchWatch.instance.tap(node.centerX, node.centerY,
      () async => await _channel.invokeMethod<bool>('press', {'x': node.centerX, 'y': node.centerY}) ?? false);

  Future<bool> clickNode(ScreenNode node) =>
      clickAt(node.centerX, node.centerY);

  /// Finds a node by label within [nodes] (or the last dump) and taps its
  /// center. Exact matches win over partial matches. Also supports matching
  /// by node index (e.g. "#3", "[3]", "#3 \"Sign in\"") and cleans wrapping quotes.
  Future<bool> clickText(String text, {List<ScreenNode>? nodes}) async {
    final pool = nodes ?? _lastNodes;
    var q = text.trim();
    if (q.isEmpty || pool.isEmpty) return false;

    // 1. Check if model targeted by node index: e.g. "#3", "[3]", "#3 \"Sign in\"" or "3"
    final indexMatch =
        RegExp(r'^(?:#|\[)?(\d+)(?:\])?(?:\s+["\x27]?([^"\x27]+)["\x27]?)?$').firstMatch(q);
    if (indexMatch != null) {
      final idx = int.tryParse(indexMatch.group(1)!);
      if (idx != null) {
        for (final n in pool) {
          if (n.index == idx) {
            return clickNode(n);
          }
        }
      }
      final subLabel = indexMatch.group(2)?.trim();
      if (subLabel != null && subLabel.isNotEmpty) {
        q = subLabel;
      }
    }

    // 2. Clean up wrapping quotes, brackets, and prefixes: e.g. [0] (Button) Search -> Search
    q = q
        .replaceAll(RegExp(r'^\([a-zA-Z]+\)\s*'), '')
        .replaceAll(RegExp(r'^\[\d+\]\s*'), '')
        .replaceAll(RegExp(r'^["\x27\[\(]+|["\x27\]\)]+$'), '')
        .trim()
        .toLowerCase();
    if (q.isEmpty) return false;

    ScreenNode? exact;
    ScreenNode? partial;
    for (final n in pool) {
      if (!n.isEnabled) continue;
      final label = n.label.toLowerCase();
      if (label == q && (n.isClickable || n.isCheckable)) {
        exact ??= n;
      } else if (label == q) {
        exact ??= n;
      } else if (n.matches(q)) {
        partial ??= n;
      }
    }
    final target = exact ?? partial;
    if (target == null) return false;
    return clickNode(target);
  }

  /// The thing a recorded tap was on: its very label, or the first words of a recorded label
  /// that was all the words of a row. Never a label that merely holds the words: a replay of
  /// "Delete" must not press "Delete all".
  static ScreenNode? recorded(String text, List<ScreenNode> nodes) {
    String flat(String s) => s.replaceAll(RegExp(r'\s+'), ' ').trim().toLowerCase();
    final want = flat(text);
    if (want.isEmpty) return null;
    ScreenNode? same, row;
    for (final n in nodes) {
      if (!n.isEnabled) continue;
      for (final label in {flat(n.label), flat(n.text), flat(n.contentDescription)}) {
        if (label.length < 2 && label != want || label.isEmpty) continue;
        if (label == want) {
          if (same == null || !same.isInteractive && n.isInteractive) same = n;
        } else if (want.startsWith('$label ') && label.length > flat(row?.label ?? '').length) {
          row = n;
        }
      }
    }
    return same ?? row;
  }

  Future<bool> swipe({
    required int startX,
    required int startY,
    required int endX,
    required int endY,
    int durationMs = 350,
  }) async =>
      await _channel.invokeMethod<bool>('swipe', {
            'startX': startX,
            'startY': startY,
            'endX': endX,
            'endY': endY,
            'durationMs': durationMs,
          }) ??
      false;

  Future<bool> scroll(String direction) async =>
      await _channel.invokeMethod<bool>('scroll', {'direction': direction}) ??
      false;

  Future<bool> typeText(String text) async =>
      await _channel.invokeMethod<bool>('typeText', {'text': text}) ?? false;

  /// Puts [text] into the box whose middle is at that spot, and into no other.
  /// [box]: typed only while that app is in front, the box there still says and holds just this, and the
  /// words beside it are still where they were. Android looks at all of it again as it types.
  Future<bool> typeAt(int x, int y, String text,
          {({String app, String id, String hint, String about, String text, String? beside, int? besideX, int? besideY})? box, String? formWindow}) async =>
      await _channel.invokeMethod<bool>('typeText', {
        'text': text, 'x': x, 'y': y,
        if (formWindow != null) 'formWindow': formWindow,
        if (box != null)
          'box': {
            'app': box.app, 'id': box.id, 'hint': box.hint, 'about': box.about, 'text': box.text,
            'beside': ?box.beside, 'besideX': ?box.besideX, 'besideY': ?box.besideY,
          },
      }) ?? false;

  /// The app in front, or the one under Haley's card; null when that is only Haley, or cannot be seen.
  Future<String?> appInFront() => _ask<String>('appInFront');

  Future<bool> pressKey(String key) async =>
      await _channel.invokeMethod<bool>('pressKey', {'key': key}) ?? false;

  /// Takes one app, or with no names every app, off the recent apps page; true when it is gone from there.
  Future<bool> closeRecent({String? package, String? label}) async =>
      await _channel.invokeMethod<bool>('closeRecent', {'package': package, 'label': label}) ?? false;

  Future<bool> pressBack() => pressKey('back');
  Future<bool> pressHome() => pressKey('home');
  Future<bool> pressEnter() => pressKey('enter');

  // ------------------------------------------------------------------
  // LLM-oriented formatting
  // ------------------------------------------------------------------

  static const int _maxLabelLength = 60;
  static const int _maxNodesInDump = 150;

  static String _truncate(String value, [int max = _maxLabelLength]) {
    final clean = value.replaceAll(RegExp(r'\s+'), ' ').trim();
    if (clean.length <= max) return clean;
    return '${clean.substring(0, max - 1)}…';
  }

  /// Compacts a raw node list into a text dump for the LLM.
  ///
  /// Line format:
  /// `#3 "Sign in" [Button] @(540,1210) clickable`
  ///
  /// Nodes without any label are kept only when they are interactive
  /// (so the model can still target them by coordinates).
  String formatNodes(List<ScreenNode> nodes, {int maxNodes = _maxNodesInDump}) {
    final kept = nodes
        .where((n) => n.hasLabel || n.isInteractive)
        .take(maxNodes)
        .toList();
    if (kept.isEmpty) return '(screen is empty or not readable)';

    final buffer = StringBuffer();
    for (final n in kept) {
      buffer.write('#${n.index} ');
      if (n.hasLabel) buffer.write('"${_truncate(n.label)}" ');
      buffer.write('[${n.shortClass}] ');
      buffer.write('@(${n.centerX},${n.centerY})');
      final flags = <String>[
        if (n.isClickable) 'clickable',
        if (n.isEditable) 'editable',
        if (n.isScrollable) 'scrollable',
        if (n.isCheckable) 'checkable',
        if (!n.isEnabled) 'disabled',
      ];
      if (flags.isNotEmpty) buffer.write(' ${flags.join(' ')}');
      buffer.writeln();
    }
    return buffer.toString().trimRight();
  }

  /// Focused variant of [formatNodes]: scores each node by how relevant its
  /// label is to the user's [goal] and keeps the most relevant ones plus all
  /// editable/scrollable nodes, dramatically reducing token usage on busy
  /// screens. Falls back to the plain dump when nothing matches.
  String getCompressedScreenDescription(
    List<ScreenNode> nodes,
    String goal, {
    int maxNodes = 60,
  }) {
    if (nodes.length <= maxNodes) return formatNodes(nodes, maxNodes: maxNodes);

    final goalTokens = _tokenizeGoal(goal);

    int score(ScreenNode n) {
      var s = 0;
      final label = n.label.toLowerCase();
      for (final t in goalTokens) {
        if (t.isEmpty) continue;
        if (label == t) {
          s += 8;
        } else if (label.contains(t)) {
          s += 3;
        }
      }
      if (n.isEditable) s += 4;
      if (n.isScrollable) s += 2;
      if (n.isClickable) s += 1;
      return s;
    }

    final ranked = nodes.where((n) => n.hasLabel || n.isInteractive).toList()
      ..sort((a, b) => score(b).compareTo(score(a)));

    final top = ranked.take(maxNodes).toList()
      ..sort((a, b) => a.index.compareTo(b.index));

    return formatNodes(top, maxNodes: maxNodes);
  }

  /// Cheap tokenizer shared with the relevance scorer above.
  static Set<String> _tokenizeGoal(String text) => text
      .toLowerCase()
      .split(RegExp(r'[^a-z0-9]+'))
      .where((t) => t.length > 2)
      .toSet();
}

/// Simple 2D size holder to avoid importing dart:ui into services.
class Size {
  final int width;
  final int height;
  const Size(this.width, this.height);

  @override
  String toString() => '${width}x$height';
}
