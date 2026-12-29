// Circle to search: "circle to search", "what's this on my screen", "translate this part of my
// screen". The screen stands still under a glow, the owner circles or taps what they mean, and
// Haley does what was asked, or says what it is. While it stands still the same words as with her
// camera work on that part ("translate this", "read it"), and it can be looked up, copied, saved or
// shared. The picture of the screen is kept nowhere unless the owner saves it.
import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';

import 'ai_service.dart';
import 'haley_experience.dart';
import 'haley_knowledge.dart';
import 'haley_live_camera.dart';
import 'haley_look_up.dart';
import 'haley_questions.dart';
import 'haley_screenshot.dart';
import 'settings_service.dart';

enum CirclePart { look, lookUp, webLookup, copy, save, share, close }

final class CircleRequest {
  const CircleRequest(this.part, {this.camera, this.start = false});
  final CirclePart part;

  /// What to do with it when [part] is look; null: say what it is.
  final CameraRequest? camera;

  /// The words ask for the screen to stand still, whatever is circled now.
  final bool start;
}

final class HaleyCircle {
  HaleyCircle({LiveCameraEngine? engine, CameraVision? vision, CameraTranslate? translate, HaleyScreenshot? shots,
      Future<String> Function(String query)? web, Future<List<KnowledgeHit>> Function(String query)? local,
      bool Function()? online, void Function(String said)? say})
      : _shots = shots ?? HaleyScreenshot.instance,
        _local = local ?? ((q) => HaleyKnowledge.instance.search(q, limit: 10)),
        _web = web ?? ((q) => HaleyLookUp.answer(JarvisIntent(type: JarvisIntentType.webSearch, spoken: '', toolArg: q), 'What is $q?')),
        _online = online ?? (() => SettingsService.instance.onlineAllowed),
        _eyes = HaleyLiveCamera(engine: engine ?? const AndroidLiveCamera('haley/circle', 'Circle to search'), vision: vision, translate: translate,
            closer: 'Circle a bigger part, or just the words.', what: 'this part of the screen') {
    this.say = say ?? (said) => unawaited(_engine.call('say', {'text': said}));
  }

  final HaleyLiveCamera _eyes;
  final HaleyScreenshot _shots;
  final Future<String> Function(String query) _web;
  final Future<List<KnowledgeHit>> Function(String query) _local;
  final bool Function() _online;
  LiveCameraEngine get _engine => _eyes.engine;

  /// Says aloud what something tapped there answered.
  late void Function(String said) say;

  /// The screen stands still (as far as this side knows).
  bool open = false;
  int _request = 0;
  int? _opening;
  ({int turn, String query, DateTime until})? _webReview;
  static const _webOwner = 'circle-web';
  static const _webVerbs = {'search', 'look it up'};
  static const _ended = 'That selection closed or the request ended.';

  /// What to do with the next part that is circled.
  CircleRequest? _next;

  void follow() {
    try {
      const MethodChannel('haley/circle').setMethodCallHandler((call) async {
        if (call.method == 'ask') return tapped('${call.arguments}');
        // A new region beats the previous OCR/model result even though
        // the overlay itself stayed open on both surfaces.
        if (call.method == 'selectionChanged') _request++;
        if (call.method == 'showing') {
          open = call.arguments == true;
          if (!open) {
            _request++;
            _next = null;
          }
        }
      });
      final old = _request;
      unawaited(_engine.call('status').then((s) {
        if (_request == old) open = s['ok'] == true;
      }));
    } on Object {
      // No phone side here.
    }
  }

  static const _look = CircleRequest(CirclePart.look);
  static const _choices = {
    'describe': _look,
    'translate': CircleRequest(CirclePart.look, camera: CameraRequest(CameraAsk.translate)),
    'read': CircleRequest(CirclePart.look, camera: CameraRequest(CameraAsk.read)),
    'lookup': CircleRequest(CirclePart.lookUp),
    'copy': CircleRequest(CirclePart.copy),
    'save': CircleRequest(CirclePart.save),
    'share': CircleRequest(CirclePart.share),
  };

  /// A button there, or ("asked") the first part circled: what was asked for with words, or what it is.
  Future<String?> tapped(String ask) async {
    final request = ask == 'asked' ? _next ?? _look : _choices[ask];
    if (request == null || !open || HaleyExperience.locked) return null;
    final turn = ++_request;
    bool active() => turn == _request && open && !HaleyExperience.locked;
    _next = null;
    final said = await _do(request, active);
    if (!active() || said.isEmpty) return null;
    say(said);
    return said;
  }

  static const _mine = r'(?:my|the|this) screen';
  static const _bit = r'(?:this|that|it|something|a part|part|this part|that part|the part i circle|what i circle|something here)';
  static final _start = RegExp('^(?:circle to search|(?:let me |i want to |i will )?(?:circle|point at|select|highlight) $_bit(?: (?:on|of|from) $_mine)?'
      '|(?:freeze|hold) $_mine(?: still)?|search (?:with a circle|$_mine)|what am i (?:circling|pointing at)(?: on $_mine)?)\$');
  static final _onScreen = RegExp('^(.+?)(?: (?:part|bit|thing|word|picture))? (?:on|of|from) $_mine\$');
  static final _shotFirst = RegExp(r'^(?:take|grab) (?:a )?(?:screenshot|screen shot) and (?:then )?(?:let me )?(?=circle )');
  static final _lookUp = RegExp(r'^look (?:this|that|it) up(?: online| on the web)?$|^look up (?:this|that|it)(?: online| on the web)?$'
      r'|^(?:google|search)(?: for)? (?:this|that|it)(?: online| on the web)?$|^find (?:this|that|it) online$|^(?:tell me )?more about (?:this|that|it)$');
  static final _explicitWeb = RegExp(
      r'\b(?:online|on the web|google)\b');
  static final _copy = RegExp(r'^copy (?:this|that|it|the (?:text|words?))(?: text)?$');
  static final _save = RegExp(r'^(?:save|keep) (?:this|that|it|the picture)(?: to my (?:pictures|photos))?$');
  static final _share = RegExp(r'^(?:share|send) (?:this|that|it|the picture)$');
  static final _close = RegExp(r'^(?:close|exit|stop|done|never ?mind|cancel|go back|unfreeze)(?: (?:this|that|it|the screen|circling|circle to search))?$');

  static CircleRequest? _about(String t) {
    if (_lookUp.hasMatch(t)) return CircleRequest(
        _explicitWeb.hasMatch(t) ? CirclePart.webLookup : CirclePart.lookUp);
    if (_copy.hasMatch(t)) return const CircleRequest(CirclePart.copy);
    if (_save.hasMatch(t)) return const CircleRequest(CirclePart.save);
    if (_share.hasMatch(t)) return const CircleRequest(CirclePart.share);
    final camera = HaleyLiveCamera.about(t);
    return camera == null ? null : CircleRequest(CirclePart.look, camera: camera);
  }

  CircleRequest? parse(String text) {
    final t = HaleyLiveCamera.plain(text).replaceFirst(_shotFirst, '').replaceFirst(RegExp(r' please$'), '');
    if (_start.hasMatch(t)) return const CircleRequest(CirclePart.look, start: true);
    // "Translate this on my screen", "what's that thing on my screen": one thing on it is meant,
    // where "what's on my screen" means all of it.
    final part = _onScreen.firstMatch(t)?[1];
    if (part != null && RegExp(r'\b(?:this|that)\b').hasMatch(part)) {
      if (_about(part) case final a?) return CircleRequest(a.part, camera: a.camera, start: true);
    }
    // "That" usually points back at what she just said: only "this" opens the picker.
    if (!open && !haleyCameraInFront) {
      if (RegExp(r"^(?:(?:what is|what's|whats|identify) this|tell me what this is)$").hasMatch(t)) {
        return const CircleRequest(CirclePart.look,start:true);
      }
      if (RegExp(r'^(?:search|look up|google) (?:for )?this(?: online| on the web)?$|^look this up online$').hasMatch(t)) {
        return CircleRequest(_explicitWeb.hasMatch(t) ? CirclePart.webLookup : CirclePart.lookUp, start: true);
      }
    }
    if ((open || _opening != null) && _close.hasMatch(t)) return const CircleRequest(CirclePart.close);
    if (!open) return null;
    return _about(t);
  }

  bool _freshWeb() {
    final review = _webReview;
    return review != null && review.turn == _request && open &&
        !HaleyExperience.locked && DateTime.now().isBefore(review.until);
  }

  HaleyReply? _webReply(String text) => _freshWeb() &&
      HaleyQuestions.instance.current?.owner == _webOwner
      ? HaleyReply.read(text, verbs: _webVerbs) : null;

  bool wants(String text) => _webReply(text) != null || parse(text) != null;

  Future<String?> answer(String text, {bool Function()? stillActive}) async {
    final reply = _webReply(text);
    if (reply != null) {
      final review = _webReview!;
      _webReview = null;
      if (reply == HaleyReply.no) return 'Okay, nothing was sent.';
      final turn = ++_request;
      bool active() => turn == _request && open && !HaleyExperience.locked &&
          stillActive?.call() != false;
      if (!active()) return _ended;
      if (!_online()) return 'Online features are off. Nothing was sent.';
      final said = await _web(review.query);
      if (!active()) return _ended;
      await _engine.call('caption', {'text': said});
      return active() ? said : _ended;
    }
    final r = parse(text);
    if (r == null) return null;
    if (r.part == CirclePart.close) {
      _request++;
      _next = null;
      _opening = null;
      open = false;
      await _engine.call('close');
      return 'Closed.';
    }
    final turn = ++_request;
    bool current() => turn == _request && !HaleyExperience.locked && stillActive?.call() != false;
    bool active() => current() && open;
    if (!current()) return 'Unlock your phone to select part of the screen.';
    if (!open) {
      _opening = turn;
      try {
        final opened = await _engine.call('open');
        if (!current()) return _ended;
        if (opened['ok'] != true) return '${opened['message'] ?? 'I could not hold the screen still.'}';
        open = true;
        return _wait(r, active);
      } finally {
        if (_opening == turn) _opening = null;
      }
    }
    final held = await _engine.call('held');
    if (!active()) return _ended;
    if (held['status'] != 'OK') return _wait(r, active);
    final said = await _do(r, active);
    if (!active() || said.isEmpty) return _ended;
    await _engine.call('caption', {'text': said});
    return active() ? said : _ended;
  }

  Future<String> _wait(CircleRequest r, bool Function() active) async {
    if (!active()) return _ended;
    _next = r;
    final then = switch ((r.part, r.camera?.ask)) {
      (CirclePart.lookUp, _) => ', and I will look it up on this phone.',
      (CirclePart.webLookup, _) => ', and I will show you the words before searching the web.',
      (CirclePart.copy, _) => ', and I will copy the words.',
      (CirclePart.save, _) => ', and I will save it.',
      (CirclePart.share, _) => ', and I will share it.',
      (_, CameraAsk.translate) => ', and I will translate it.',
      (_, CameraAsk.read) => ', and I will read it.',
      (_, CameraAsk.solve) => ', and I will work it out.',
      _ => ', and I will tell you about it.',
    };
    final line = 'Circle or tap what you mean$then';
    await _engine.call('caption', {'text': line});
    return active() ? line : _ended;
  }

  Future<String> _do(CircleRequest r, bool Function() active) async {
    if (!active()) return '';
    switch (r.part) {
      case CirclePart.look:
        return _eyes.heldAnswer(r.camera ?? const CameraRequest(CameraAsk.describe), stillActive: active);
      case CirclePart.lookUp:
        return _lookItUp(active);
      case CirclePart.webLookup:
        return _reviewWeb(active);
      case CirclePart.copy:
        final got = await _engine.call('copy');
        if (!active()) return '';
        if (got['ok'] != true) return '${got['message'] ?? 'I could not read the words there.'}';
        return '${got['text'] ?? ''}'.trim().isEmpty ? 'There are no words in that part to copy.' : 'Copied the words.';
      case CirclePart.save || CirclePart.share:
        final got = await _engine.call('frame');
        if (!active()) return '';
        final picture = got['image'];
        if (got['ok'] != true || picture is! Uint8List) return '${got['message'] ?? 'I could not get that part of the screen.'}';
        if (r.part == CirclePart.share) {
          return await _shots.hand(picture) ? 'Pick where to send it.' : 'I could not open the share sheet.';
        }
        return await _shots.file(picture, 'Part of my screen') ? 'Saved it in your Haley pictures.' : 'I could not save it.';
      case CirclePart.close:
        return 'Closed.';
    }
  }

  Future<String> _query(bool Function() active) async {
    if (!active()) return '';
    final read = await _engine.call('readText');
    if (!active()) return '';
    final words = '${read['text'] ?? ''}'.replaceAll(RegExp(r'\s+'), ' ').trim();
    if (words.isNotEmpty && words.runes.length <= 120) return words;
    final name = await _eyes.name(stillActive: active);
    return active() ? String.fromCharCodes((name ?? words).runes.take(120)) : '';
  }

  static final _token = RegExp(r'[\p{L}\p{N}]+', unicode: true);
  static Set<String> _terms(String text) => _token.allMatches(text.toLowerCase())
      .map((m) => m[0]!).where((w) => w.length > 1 && !const {
        'the', 'a', 'an', 'of', 'for', 'to', 'and', 'in', 'is', 'on', 'this', 'that',
      }.contains(w)).take(8).toSet();
  static const _knowledgeKinds = {'note', 'scan', 'pdf', 'document', 'spreadsheet', 'slides', 'file'};

  /// Check the existing on-phone document/notes index and then local vision.
  /// A global Online switch does not turn a local selection into permission to share it.
  Future<String> _lookItUp(bool Function() active) async {
    final query = await _query(active);
    if (!active()) return '';
    final terms = _terms(query);
    if (terms.isNotEmpty) {
      final hits = await _local(query);
      if (!active()) return '';
      final exact = hits.where((h) => _knowledgeKinds.contains(h.kind) &&
          _terms('${h.name} ${h.snippet}').containsAll(terms)).take(2).toList();
      if (exact.isNotEmpty) {
        return 'On this phone I found ${exact.map((h) => h.line).join('; ')}.';
      }
    }
    final known = await _eyes.heldAnswer(
        const CameraRequest(CameraAsk.describe, question: 'what is this and what is it known for?'),
        stillActive: active);
    if (!active()) return '';
    return '$known That is from the phone alone.${_online() ? ' To search the web, say "Look this up online".' : ''}';
  }

  /// To send any words from the crop away, preview the exact bounded query
  /// and keep its approval bound to this still-current selection.
  Future<String> _reviewWeb(bool Function() active) async {
    if (!_online()) return 'Online features are off. Nothing was sent.';
    final query = await _query(active);
    if (!active()) return '';
    if (!_online()) return 'Online features are off. Nothing was sent.';
    if (query.isEmpty) return 'I could not tell what to search for. Circle a bigger part.';
    _webReview = (turn: _request, query: query, until: DateTime.now().add(const Duration(minutes: 2)));
    return HaleyQuestions.instance.ask(_webOwner, 'Send these words to web search: "$query"?',
        waiting: _freshWeb, drop: () => _webReview = null, verbs: _webVerbs);
  }
}

HaleyCircle? _circle;

/// Haley's own screen's.
HaleyCircle get haleyCircle => _circle ??= HaleyCircle()..follow();

/// The card's, in its own engine.
HaleyCircle haleyCardCircle() => _circle ??= HaleyCircle(shots: HaleyScreenshot.onCard)..follow();

@visibleForTesting
set haleyCircleForTest(HaleyCircle? c) => _circle = c;
