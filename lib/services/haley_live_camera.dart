// Haley's live camera by voice: "open my camera and tell me what this is",
// "... and translate this", "... and take a picture", "... and start
// recording video", then "stop recording", "what about this one", "close the
// camera". Haley's own camera screen (CameraX) opens, she looks at the frame
// with the offline vision model, reads text on the phone (ML Kit) and
// translates it offline (M2M100), and writes each answer over the preview as
// well as saying it. Photos and videos are filed in the owner's Haley folder.
import 'haley_vision_requirement.dart';
import 'haley_online_photo_review.dart';
import 'haley_camera_flash_words.dart';
import 'haley_experience.dart';
import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';

import 'ai_service.dart' show JarvisIntentType;
import 'haley_filing.dart';
import 'haley_translation.dart';

/// The camera itself (Android: haley/live_camera). Every call answers a map
/// with ok, status and message, plus image, text, name or place.
abstract interface class LiveCameraEngine {
  Future<Map<String, Object?>> call(String method, [Map<String, Object?> args]);
}

final class AndroidLiveCamera implements LiveCameraEngine {
  const AndroidLiveCamera([this.name = 'haley/live_camera', this.what = "Haley's camera"]);
  final String name, what;
  static const cameraPermissionOffer = 'Camera permission is off. Turn it on in Permissions to use the camera.';

  @override
  Future<Map<String, Object?>> call(String method, [Map<String, Object?> args = const {}]) async {
    try {
      final result = await MethodChannel(name).invokeMapMethod<String, Object?>(method, args);
      if (method == 'open' && result?['status'] == 'CAMERA_PERMISSION') {
        return const {'ok': false, 'status': 'CAMERA_PERMISSION', 'message': cameraPermissionOffer};
      }
      return result ?? {'ok': false, 'message': '$what did not answer.'};
    } on PlatformException catch (e) {
      return {'ok': false, 'message': e.message ?? '$what did not answer.'};
    } on MissingPluginException {
      return {'ok': false, 'message': '$what is not in this build.'};
    }
  }
}

/// Describes a JPEG; throws with a speakable message on failure.
typedef CameraVision = Future<String> Function(Uint8List jpeg, String question);

/// Translates text between M2M100 codes; returns a speakable sentence.
typedef CameraTranslate = Future<String> Function(String text, String from, String to);

const _vision = MethodChannel('com.local.haley/vision');

Future<String> _offlineVision(Uint8List jpeg, String question) async {
  try {
    final readiness = await _vision.invokeMethod<String>('available');
    if (readiness == null) throw StateError('Photo understanding is not in this build.');
    if (readiness != 'ok') throw HaleyVisionRequirement(readiness);
    final text = await _vision.invokeMethod<String>('describe', {'image': jpeg, 'question': question});
    return (text ?? '').trim();
  } on PlatformException catch (e) {
    throw StateError(e.message ?? 'The picture could not be described.');
  }
}

enum CameraAsk { open, describe, solve, translate, read, photo, startVideo, stopVideo, turn, light, zoom, close }

final class CameraRequest {
  const CameraRequest(this.ask, {this.question = '', this.language, this.unknownLanguage, this.front, this.seconds = 0, this.shoot = false, this.on = true, this.times = 0, this.step = 1});
  final CameraAsk ask;
  final String question;

  /// Translation target (M2M100 code), when named.
  final String? language;
  final String? unknownLanguage;

  /// Which way it looks; null leaves it as it is.
  final bool? front;

  /// A self-timer, counted down on the preview.
  final int seconds;

  /// The light: on or off.
  final bool on;

  /// Zoom: to [times], or by [step] from where it is when [times] is 0.
  final double times, step;

  /// Take the picture first, then do [ask] with it: "take a picture and tell me what it is".
  final bool shoot;
}

class HaleyLiveCamera {
  HaleyLiveCamera({LiveCameraEngine? engine, CameraVision? vision, CameraTranslate? translate, this.card = false, this.tick = const Duration(seconds: 1),
      this.closer = 'Move closer or hold it steady.', this.what = 'what the camera sees'})
      : engine = engine ?? const AndroidLiveCamera(),
        vision = vision ?? _offlineVision,
        translate = translate ?? HaleyTranslation.translateCameraText;

  final LiveCameraEngine engine;
  final CameraVision vision;
  final CameraTranslate translate;

  /// The card: plain "open the camera" stays the phone's own camera app there.
  final bool card;
  final Duration tick;

  /// What helps when there are no words in the picture, and what the picture is of.
  final String closer, what;

  /// The camera may have been opened from the card, or closed by touch: it says so itself.
  void follow() {
    try {
      _follow();
    } on Object {
      // No phone side here.
    }
  }

  void _follow() {
    const MethodChannel('haley/live_camera').setMethodCallHandler((call) async {
      if (call.method == 'ask') return tapped('${call.arguments}');
      if (call.method == 'showing') {
        final visible = call.arguments == true;
        if (open != visible || !visible) _closedEpoch++;
        if (!visible) _filmEpoch++;
        open = visible;
        if (!open) recording = false;
      }
      // A video started or ended on either side or by the Record button.
      if (call.method == 'filming') {
        _filmEpoch++;
        recording = call.arguments == true;
      }
    });
    final epoch = _closedEpoch, film = _filmEpoch;
    unawaited(engine.call('status').then((s) {
      if (epoch == _closedEpoch) open = s['ok'] == true;
      // A newer word from the camera (filming, showing) wins over this older reading.
      if (film == _filmEpoch) recording = open && s['message'] == 'recording';
    }));
  }

  /// Says aloud what a tapped choice answered, where this side has a voice.
  void Function(String said)? say;

  int _closedEpoch = 0;
  int _turnEpoch = 0;
  int? _opening;

  static const _choices = {'describe': 'what is this', 'translate': 'translate this', 'read': 'read this', 'solve': 'solve this'};

  /// A choice tapped on the camera: the same answer as its words, shown there and said.
  Future<String?> tapped(String ask) async {
    final words = _choices[ask];
    if (words == null) return null;
    // A button belongs to the existing activity. Opening again after a
    // close could start another camera and answer about a different image.
    final epoch = _closedEpoch;
    var turn = _turnEpoch;
    final request = about(words);
    bool current() => epoch == _closedEpoch && turn == _turnEpoch && !HaleyExperience.locked;
    Future<bool> active() async {
      if (!current()) return false;
      final status = await engine.call('status');
      return current() && status['ok'] == true;
    }
    if (request == null || !await active() || !current()) return null;
    // A tap that belongs to the open preview is a new owner turn,
    // just like a spoken answer. An older inference cannot replace it.
    turn = ++_turnEpoch;
    final said = await heldAnswer(request, stillActive: current);
    if (!await active() || said.isEmpty) return null;
    say?.call(said);
    return said; // the native button callback displays this answer
  }

  /// True while Haley's camera screen is open (as far as this side knows).
  bool open = false;
  bool recording = false;
  int _filmEpoch = 0;

  static String _clean(String text) => text
      .toLowerCase()
      .replaceAll('’', "'")
      .replaceAll(RegExp(r"[^a-z0-9' ]"), ' ')
      .replaceAll(RegExp(r'\s+'), ' ')
      .trim()
      .replaceFirst(RegExp(r'^(?:hey |ok |okay )?(?:haley|hailey|hayley)\s+'), '')
      .replaceFirst(RegExp(r'^(?:please |can you |could you |would you )+'), '');

  static final _openCam = RegExp(r"^(?:open|start|turn on|launch|bring up|use|look (?:through|with)) (?:up )?(?:my |the |your |haley'?s )?(?:live )?(?:camera|cam)\b(?: (?:and|then|to) (.*))?$");
  static final _describe = RegExp(r"^(?:tell me )?(?:what (?:is|s) (?:this|that|it)|what am i (?:looking at|seeing)|what do you see|describe (?:this|that|it|what you see)|tell me what (?:this|that|it) is|what is in front of me|identify (?:this|that|it)|look at (?:this|that)|what about (?:this|that|now)(?: one)?|and (?:this|now|that)(?: one)?|now what)\b");
  static final _question = RegExp(r"^(?:(?:is|are|does|do|can|which|who|where|why|how|what)\b.*\b(?:this|that|it|these|those|here|there|they)\b|(?:how many|how much|what colou?r|what kind of|what brand|is there|are there)\b)");
  static const _visibleObject = r'(?:this|that|the) (?:sign|menu|label)';
  static const _target = r'(?: (?:to|into) ([a-z]+))?(?: for me)?(?: please)?';
  static final _explicitTranslation = RegExp('^translate $_visibleObject$_target\$');
  static final _translate = RegExp(
      r'^translate (?:(?:this|that)(?: (?:sign|text|menu|label|page|words?))?|it|the (?:sign|text|menu|label|page|words?))'
      '$_target\$');

  static CameraRequest? _translation(String t, {bool explicit = false}) {
    final m = (explicit ? _explicitTranslation : _translate).firstMatch(t);
    if (m == null) return null;
    final named = m[1];
    final code = named == null ? null : HaleyTranslation.languages[named];
    return CameraRequest(CameraAsk.translate, language: code,
        unknownLanguage: code == null ? named : null);
  }

  static bool requestsSignTranslation(String text) =>
      _explicitTranslation.hasMatch(_clean(text));

  static String? _languageError(CameraRequest ask) => ask.unknownLanguage == null
      ? null : 'I do not recognize ${ask.unknownLanguage} as a translation language. Try a language like French or Spanish.';
  static final _read = RegExp(r"^(?:read (?:this|that|it|the (?:sign|text|menu|label|page|words?))(?: (?:out|aloud|to me))*|what does (?:this|that|it) say)\b");
  static final _photo = RegExp(r'^(?:take|snap|grab) (?:a |me a |another )?(?:picture|photo|pic|shot|snapshot|selfie)\b');
  // With the camera closed only these whole sentences take one: "take a picture of my screen" and
  // the like belong to others.
  static final _shot = RegExp(r'^(?:take|snap|grab) (?:a |me a |another )?(?:new )?(picture|photo|pic|selfie)(?: of me)?(?: (?:with|on|using) (?:the |my )?(front |back )?camera)?'
      r'(?: (?:in|with a|with) (\w+) seconds?(?: timer)?| on a (\w+) seconds? timer)?$');
  // "Take a picture of this sign and translate it": one request for her own camera, whatever is asked of it.
  static final _shotThen = RegExp(r"^(?:take|snap|grab|get) (?:a |me a |another )?(?:new |quick )?(?:picture|photo|pic|shot|snapshot)(?: of (?!(?:my|the|this) screen\b)[a-z0-9' ]{2,40}?)?(?: with (?:the |my |your )?camera)? (?:and then|and|then|to|so you can|so i can) (.+)$");
  static const _withIt = {CameraAsk.describe, CameraAsk.translate, CameraAsk.read, CameraAsk.solve};

  static CameraRequest? _shotAnd(String t) {
    final follow = _shotThen.firstMatch(t)?[1];
    final a = follow == null ? null : _action(follow);
    return a == null || !_withIt.contains(a.ask) ? null : CameraRequest(a.ask, question: a.question, language: a.language, unknownLanguage: a.unknownLanguage, shoot: true);
  }

  static final _film = RegExp(r'^(?:record|take|shoot|film) (?:me )?(?:a )?(?:new )?video$');
  static final _turn = RegExp(r'^(?:flip|turn|switch)(?: (?:the |my )?camera)? ?(?:around|over)?$|^(?:switch|flip|turn|change) to (?:the )?(front|back) camera$|^use (?:the )?(front|back) camera$');
  static CameraRequest? _namedLens(String t) {
    final match = _turn.firstMatch(t);
    final facing = match?[1] ?? match?[2];
    return facing == null ? null : CameraRequest(CameraAsk.turn, front: facing == 'front');
  }

  static bool requestsNamedLens(String text) => _namedLens(_clean(text)) != null;
  static const _counts = {'one': 1, 'two': 2, 'three': 3, 'five': 5, 'ten': 10, 'fifteen': 15, 'twenty': 20, 'thirty': 30};

  static CameraRequest? _shotIn(String t) {
    final m = _shot.firstMatch(t);
    if (m == null) return null;
    final n = m[3] ?? m[4];
    final secs = n == null ? 0 : int.tryParse(n) ?? _counts[n] ?? -1;
    if (secs < 0 || secs > 60) return null;
    final front = m[1] == 'selfie' || t.contains(' of me') || m[2] == 'front ' ? true : m[2] == 'back ' ? false : null;
    return CameraRequest(CameraAsk.photo, front: front, seconds: secs);
  }

  // The light beside the lens and coming closer: said while her camera is open they are about it, not
  // about the flashlight, the lamps at home or the page behind it.
  static final _light = RegExp(r'^(?:turn|switch|put) (on|off) (?:the |my |your )?(?:camera )?(?:light|flash|flash ?light|torch)$'
      r'|^(?:turn|switch|put) (?:the |my |your )?(?:camera )?(?:light|flash|flash ?light|torch) (on|off)$'
      r'|^(?:the )?(?:light|flash|flash ?light|torch) (on|off)$'
      r"|^(?:it is|its|it's) too dark$");
  static final _zoom = RegExp(r'^zoom (in|out)(?: (?:a )?(?:bit|little|lot|more|closer|further|farther|all the way|a (?:bit|little|lot)(?: more)?))*(?: (?:on|at|to) (?:it|that|this|the .+))?$'
      r'|^zoom (?:in |out )?(?:to )?(\d+|two|three|four|five|ten)(?: ?x| times)?$|^(?:reset|stop|undo) (?:the )?zoom(?:ing)?$|^(?:get|go|look|come) closer$');

  static CameraRequest? _lens(String t) {
    if (cameraFlashState(t) case final on?) {
      return CameraRequest(CameraAsk.light, on: on);
    }
    final lit = _light.firstMatch(t);
    if (lit != null) return CameraRequest(CameraAsk.light, on: (lit[1] ?? lit[2] ?? lit[3]) != 'off');
    final z = _zoom.firstMatch(t);
    if (z == null) return null;
    if (z[2] case final n?) return CameraRequest(CameraAsk.zoom, times: double.tryParse(n) ?? const {'two': 2.0, 'three': 3.0, 'four': 4.0, 'five': 5.0, 'ten': 10.0}[n]!);
    if (RegExp(r'^(?:reset|stop|undo)').hasMatch(t)) return const CameraRequest(CameraAsk.zoom, times: 1);
    final out = z[1] == 'out';
    if (t.contains('all the way')) return CameraRequest(CameraAsk.zoom, times: out ? .1 : 100);
    final step = RegExp(r'\b(?:bit|little)\b').hasMatch(t) ? 1.4 : 2.0;
    return CameraRequest(CameraAsk.zoom, step: out ? 1 / step : step);
  }

  static final _startVideo = RegExp(r'^(?:start recording|record)(?: a)?(?: video| this)?\b|^(?:start|take|shoot) (?:a )?video\b');
  static final _stopVideo = RegExp(r'^(?:stop|end|finish) (?:the )?(?:recording|video)\b(?!.*\b(?:audio|sound|voice)\b)');
  // "Solve this": the old camera solver, now a mode of this camera (owner, Dec 9).
  static final _solve = RegExp(
      r'^(?:solve|work out|figure out|calculate) (?:this|that|it|the (?:problem|equation|sum|math(?: problem)?|bill))\b|^solve (?:with|using) (?:the |my |your )?(?:live )?camera$|^solve (?:this )?(?:math|equation)\b|^split (?:this|the) bill\b|^(?:analy[sz]e|check) (?:this|the) circuit\b');
  // With the camera closed these open it and look (the old "Camera look", owner, Dec 9).
  static const _outThere = '(?:plant|flower|tree|leaf|weed|mushroom|bug|insect|spider|bird|snake|rock|stone|coin|tool|part|fruit|vegetable|thing)';
  static final _closedLook = RegExp("^(?:look at this|scan this|inspect this|what do you see|what am i looking at|what am i seeing|what am i holding|what is this (?:thing )?(?:i am|i'm) holding"
      "|identify this(?: $_outThere)?|what (?:kind|type|sort) of $_outThere is (?:this|that)|what $_outThere is this"
      "|use (?:the |my |your )?camera to (?:tell me what (?:this|that|it) is|identify (?:this|that|it)))\$");
  static bool closesCamera(String text) => _close.hasMatch(_clean(text));

  static final _close = RegExp(r'^(?:close|exit|turn off|stop|put away) (?:the |my )?(?:camera|cam)\b');

  /// The camera part of a sentence: [follow] is what comes after "open my
  /// camera and" (or the whole sentence while the camera is open).
  static CameraRequest? _action(String follow) {
    final t = follow.replaceFirst(RegExp(r'^(?:please |can you |could you )+'), '');
    if (_translation(t) case final translation?) return translation;
    if (_read.hasMatch(t)) return const CameraRequest(CameraAsk.read);
    if (_shotAnd(t) case final both?) return both;
    if (_shotIn(t) case final shot?) return shot;
    if (_photo.hasMatch(t)) return CameraRequest(CameraAsk.photo, front: t.contains('selfie') ? true : null);
    if (_lens(t) case final lens?) return lens;
    if (_turn.hasMatch(t)) return _namedLens(t) ?? const CameraRequest(CameraAsk.turn);
    if (_stopVideo.hasMatch(t)) return const CameraRequest(CameraAsk.stopVideo);
    if (_startVideo.hasMatch(t)) return const CameraRequest(CameraAsk.startVideo);
    if (_close.hasMatch(t)) return const CameraRequest(CameraAsk.close);
    if (_solve.hasMatch(t)) return CameraRequest(CameraAsk.solve, question: follow);
    if (_describe.hasMatch(t)) return const CameraRequest(CameraAsk.describe);
    // "What time is it" is not about the picture.
    if (_question.hasMatch(t) && !RegExp(r'\b(?:time|date|weather|temperature|battery)\b').hasMatch(t)) return CameraRequest(CameraAsk.describe, question: follow);
    return null;
  }

  static String plain(String text) => _clean(text);

  /// This describes what is already visible, never a command to start a camera.
  static bool previewDescriptionWords(String text) =>
      RegExp(r'^(?:(?:please|can you|could you) )?describe (?:what you see|the camera preview)(?: please)?$')
          .hasMatch(_clean(text));

  Future<String> describePreview({required bool Function() active, ReviewVisiblePhoto? onlineReview}) async {
    const ended = 'The camera preview changed or the request ended.';
    bool allowed() => active() && !HaleyExperience.locked;
    if (!allowed()) return 'Unlock your phone to describe the camera preview.';
    final turn = ++_turnEpoch, epoch = _closedEpoch;
    bool current() => allowed() && turn == _turnEpoch && epoch == _closedEpoch;
    final state = await engine.call('status');
    if (!current()) return ended;
    final revision = state['previewRevision'];
    if (state['ok'] != true || revision is! int || revision <= 0) {
      return "Open Haley's camera first to describe the preview, or choose a picture and say describe this picture.";
    }
    final args = {'previewRevision': revision};
    final frame = await engine.call('frame', args);
    if (!current() || frame['status'] == 'CHANGED') return ended;
    final img = frame['image'];
    if (frame['ok'] != true || frame['previewRevision'] != revision || img is! Uint8List || img.isEmpty) {
      return 'I could not read the current camera preview.';
    }
    const question = 'Describe only what is visible in this camera image.';
    String description;
    try {
      final answer = (await vision(img, question)).trim();
      description = answer.isEmpty ? 'I could not tell what was in the preview.' : answer;
    } on HaleyVisionRequirement catch (e) {
      description = e.words;
      if (!card && onlineReview != null) {
        Future<bool> sameSource() async => current() && await _samePreview(revision) && current();
        if (!await sameSource()) return ended;
        final reply = await onlineReview(img, question, current, sameSource: sameSource);
        if (!await sameSource()) return ended;
        if (reply != null) description = reply;
      }
    } on Object {
      description = 'The on-device vision model could not describe the preview.';
    }
    if (!current()) return ended;
    // Native rechecks the same visible preview before permitting presentation.
    final shown = await engine.call('caption', {...args, 'text': description});
    return current() && shown['ok'] == true ? description : ended;
  }

  /// What [words] ask about a picture that is there: look, translate, read or solve. Null for anything else.
  static CameraRequest? about(String words) {
    final a = _action(_clean(words));
    return a == null || a.shoot || !_withIt.contains(a.ask) ? null : a;
  }

  static const _changedView = 'The camera preview changed. Ask again to use the current view.';

  // Native tags every successful frame and text result. Older bridges and test
  // doubles without a receipt retain the existing turn and lock checks.
  Future<bool> _samePreview(Object? revision) async {
    if (HaleyExperience.locked) return false;
    if (revision is! int) return true;
    final status = await engine.call('status');
    return !HaleyExperience.locked && status['ok'] == true && status['previewRevision'] == revision;
  }

  /// The answer to [ask] about the picture there is now.
  Future<String> heldAnswer(CameraRequest ask, {bool Function()? stillActive}) => switch (ask.ask) {
        CameraAsk.translate => _translateHeld(ask, active: stillActive),
        CameraAsk.read => _readNow(active: stillActive),
        _ => _look(ask.question, solve: ask.ask == CameraAsk.solve, active: stillActive),
      };

  /// What it is in a few words, to look it up by; null when that cannot be told.
  Future<String?> name({bool Function()? stillActive}) async {
    bool current() => !HaleyExperience.locked && stillActive?.call() != false;
    if (!current()) return null;
    final selected = await engine.call('frame');
    final img = selected['image'];
    if (!current() || img is! Uint8List) return null;
    try {
      final out = await vision(img, 'Name the main thing in this picture in at most six words, with its brand, maker, title or species if you can tell. Only the name.');
      if (!current() || !await _samePreview(selected['previewRevision']) || !current()) return null;
      final line = out.split('\n').first.replaceAll(RegExp(r'[."]'), '').trim();
      return line.isEmpty ? null : line;
    } on Object {
      return null;
    }
  }

  /// The parts of a request, in order; null when it is not for the camera.
  /// "open my camera and take a picture" is one goal: open, then photo.
  List<CameraRequest>? parse(String text) {
    final t = _clean(text);
    final o = _openCam.firstMatch(t);
    if (o != null) {
      final rest = (o.group(1) ?? '').trim();
      if (rest.isEmpty && card && !_ownsOpen(t, o)) return null;
      if (rest.isEmpty) return const [CameraRequest(CameraAsk.open)];
      final a = _action(rest);
      return a == null ? [CameraRequest(CameraAsk.describe, question: rest)] : [a];
    }
    if (!open) {
      if (_namedLens(t) case final lens?) return [lens];
      if (_translation(t, explicit: true) case final translation?) return [translation];
      if (cameraFlashState(t) != null) return [_lens(t)!];
      // A stop must never start a new camera or fall through to an app search.
      if (_stopVideo.hasMatch(t) && RegExp(r'\bvideo\b').hasMatch(t)) {
        return const [CameraRequest(CameraAsk.stopVideo)];
      }
      if (_close.hasMatch(t)) return const [CameraRequest(CameraAsk.close)];
      if (RegExp(r'^(?:scan|read) (?:this|the) (?:document|page|receipt|letter|form)$').hasMatch(t)) {
        return const [CameraRequest(CameraAsk.read)];
      }
      if (RegExp(r'^(?:look at|inspect) (?:this|that) and (?:tell me|explain|describe)\b').hasMatch(t)) {
        return [CameraRequest(CameraAsk.describe, question:t)];
      }
      // "start recording video" with the camera closed opens it and starts; plain
      // "start recording" stays with the audio studio.
      if (t.contains('video') && _startVideo.hasMatch(t)) return const [CameraRequest(CameraAsk.startVideo)];
      if (_film.hasMatch(t)) return const [CameraRequest(CameraAsk.startVideo)];
      // Asked for a picture, she takes it (it used to open the camera app and leave the rest to the owner).
      if (_shotAnd(t) case final both?) return [both];
      if (_shotIn(t) case final shot?) return [CameraRequest(shot.ask, front: shot.front ?? false, seconds: shot.seconds)];
      if (_solve.hasMatch(t)) return [CameraRequest(CameraAsk.solve, question: t)];
      if (_closedLook.hasMatch(t)) return [CameraRequest(CameraAsk.describe, question: t.contains(RegExp(_outThere)) ? t : '')];
      return null;
    }
    final a = _action(t);
    return a == null ? null : [a];
  }

  /// A picture, a selfie or a video asked for outright, or "open my camera and ...": it comes before the everyday commands,
  /// which could only open the phone's camera app.
  static bool _ownsOpen(String t, RegExpMatch? match) => match != null &&
      (t.startsWith('look ') || RegExp(r"\b(?:haley'?s|live)\b").hasMatch(t) || (match[1] ?? '').trim().isNotEmpty);

  static bool requestsLiveCamera(String text) {
    final t = _clean(text);
    return _ownsOpen(t, _openCam.firstMatch(t));
  }

  bool takes(String text) {
    final t = _clean(text);
    final o = _openCam.firstMatch(t);
    return _shotIn(t) != null || _shotAnd(t) != null || _ownsOpen(t, o) || _film.hasMatch(t) || requestsSignTranslation(t) || requestsNamedLens(t) || cameraFlashState(t) != null || (open && (_turn.hasMatch(t) || _lens(t) != null)) ||
        // She says "say stop recording when you are done": while she films, that stop is hers.
        (recording && _stopVideo.hasMatch(t));
  }

  bool wants(String text) => parse(text) != null;

  /// The words for this camera when the request was read as looking or solving ("scan this receipt").
  /// Null for anything else, and for her looking at the screen.
  static String? lookFor(JarvisIntentType type, String said) => switch (type) {
        JarvisIntentType.vision when !said.toLowerCase().contains('screen') => 'open my camera and tell me what this is',
        JarvisIntentType.opticalSolver => 'open my camera and solve this',
        _ => null,
      };

  Future<String?> answer(String text, {bool Function()? stillActive}) async {
    final asks = parse(text);
    if (asks == null) return null;
    final ask = asks.single;
    final stopped = ask.ask == CameraAsk.translate
        ? 'The camera closed or the request stopped. I did not show a translation.'
        : 'The camera changed or that request ended.';
    if (stillActive?.call() == false) return stopped;
    if (_languageError(ask) case final error?) return error;
    final quiet = ask.ask == CameraAsk.close || ask.ask == CameraAsk.stopVideo;
    if (!quiet && HaleyExperience.locked) return 'Unlock the phone first, then ask again.';
    final turn = ++_turnEpoch;
    bool current() => turn == _turnEpoch && stillActive?.call() != false && (quiet || !HaleyExperience.locked);
    if (ask.ask == CameraAsk.close) return open || _opening != null ? _shut() : 'My camera is already closed.';
    if (ask.ask == CameraAsk.stopVideo && !open) return 'The camera is not recording.';
    if (ask.ask == CameraAsk.light && cameraFlashState(_clean(text)) != null) {
      // Neither open the camera nor toggle Android's standalone flashlight
      // for a request limited to the current camera preview.
      if (!open) return ask.on
          ? 'Open Haley’s camera first to turn on its flash.'
          : 'Haley’s camera is closed; its flash is off.';
      return _lightIt(ask.on);
    }
    final mode = switch (ask.ask) {
      CameraAsk.translate || CameraAsk.read => 'read',
      CameraAsk.photo => 'photo',
      CameraAsk.startVideo => 'video',
      _ => 'look',
    };
    final sign = requestsSignTranslation(text);
    _opening = turn;
    final Map<String, Object?> opened;
    try {
      opened = await engine.call('open', {
        'mode': mode,
        if (ask.front != null) 'front': ask.front,
        if (sign) 'live': true, // not a previously held photo
      });
    } finally {
      if (_opening == turn) _opening = null;
    }
    if (!current()) return stopped;
    if (opened['ok'] != true) {
      open = false;
      if (opened['status'] == 'MISSING' && !sign && !(ask.ask == CameraAsk.turn && ask.front != null)) return null; // the phone's own camera app is next
      return '${opened['message'] ?? 'The camera did not open.'}';
    }
    open = true;
    final epoch = _closedEpoch;
    bool active() => current() && open && epoch == _closedEpoch;
    final receipt = opened['captureReceipt'];
    final capture = <String, Object?>{if (receipt is int) 'captureReceipt': receipt};
    // A camera that just opened is still finding its light.
    if (opened['fresh'] == true) await Future<void>.delayed(const Duration(milliseconds: 900));
    if (!active()) return stopped;
    // Opened just now, it waits a moment for the owner to aim. A picture taken by touch meanwhile is the one used.
    final aims = ask.shoot || _withIt.contains(ask.ask) || ask.ask == CameraAsk.photo;
    final wait = ask.seconds > 0 ? ask.seconds : opened['fresh'] == true && aims ? 3 : 0;
    Future<bool> taken() async => (await engine.call('held'))['status'] == 'OK';
    for (var left = wait; left > 0; left--) {
      await engine.call('caption', {'text': ask.seconds > 0 ? '$left' : 'Point me at it. $left'});
      if (!active()) return stopped;
      await Future<void>.delayed(tick);
      if (!active()) return stopped;
      if (ask.seconds == 0 && await taken()) break;
      if (!active()) return stopped;
    }
    if (!active()) return stopped;
    if (ask.shoot) {
      final ownerTookIt = wait > 0 && await taken();
      if (!active()) return stopped;
      if (!ownerTookIt) {
        final r = await engine.call('photo', capture);
        if (r['ok'] != true) return '${r['message'] ?? 'The photo was not saved.'}';
        HaleyFiling.made();
      }
    }
    if (!active()) return stopped;
    Future<String> takeThisPhoto() async {
      final ownerTookIt = ask.seconds == 0 && wait > 0 && await taken();
      if (!active()) return stopped;
      return ownerTookIt ? _kept : _snap(capture);
    }
    final said = switch (ask.ask) {
      CameraAsk.open => 'Point me at something and take the picture. Then ask what it is, or say translate it, read it or solve it.',
      CameraAsk.describe => await _look(ask.question, active: active),
      CameraAsk.solve => await _look(ask.question, solve: true, active: active),
      CameraAsk.translate => await _translateNow(ask.language, active: active),
      CameraAsk.read => await _readNow(active: active),
      CameraAsk.photo => await takeThisPhoto(),
      CameraAsk.startVideo => await _video(true),
      CameraAsk.stopVideo => await _video(false),
      CameraAsk.turn => await _turnIt(ask.front),
      CameraAsk.light => await _lightIt(ask.on),
      CameraAsk.zoom => await _zoomIt(ask),
      CameraAsk.close => await _shut(),
    };
    if (!active()) return stopped;
    if (open) await engine.call('caption', {'text': said});
    return active() ? said : stopped;
  }

  /// Opens the back camera and looks at frame after frame until [read] makes something of one.
  /// Returns what it said, or why nothing was read. [read] answers null when it saw no code.
  Future<String> findCode(Future<String?> Function(Uint8List jpeg) read, {int tries = 14}) async {
    final opened = await engine.call('open', {'mode': 'look', 'front': false, 'live': true});
    if (opened['ok'] != true) {
      open = false;
      return '${opened['message'] ?? 'The camera did not open.'}';
    }
    open = true;
    await engine.call('caption', {'text': 'Hold the code in view'});
    if (opened['fresh'] == true) await Future<void>.delayed(tick * 0.9);
    var missed = 0;
    for (var i = 0; i < tries; i++) {
      final f = await engine.call('frame');
      if (!open) return 'The camera was closed, so I read nothing.';
      final img = f['image'];
      if (f['ok'] != true || img is! Uint8List) {
        if (++missed > 2) return '${f['message'] ?? 'The camera did not give me a picture.'}';
      } else if (await read(img) case final said?) {
        final revision = f['previewRevision'];
        if (!open || !await _samePreview(revision) || !open) return _changedView;
        final caption = await engine.call('caption', {'text': said, if (revision is int) 'previewRevision': revision});
        return open && caption['ok'] == true ? said : _changedView;
      }
      await Future<void>.delayed(tick * 0.4);
    }
    const none = 'I do not see a code. Hold it flat and steady, fill more of the view with it, and ask again.';
    await engine.call('caption', {'text': none});
    return none;
  }

  Future<String> _look(String question, {bool solve = false, bool Function()? active}) async {
    bool current() => !HaleyExperience.locked && active?.call() != false;
    if (!current()) return '';
    final f = await engine.call('frame');
    if (!current()) return '';
    final img = f['image'];
    if (f['ok'] != true || img is! Uint8List) return '${f['message'] ?? 'The camera did not give me a picture.'}';
    final revision = f['previewRevision'];
    final preparing = await engine.call('caption', {'text': 'Looking...', if (revision is int) 'previewRevision': revision});
    if (preparing['status'] == 'CHANGED') return _changedView;
    if (!current()) return '';
    final q = solve
        ? 'Solve $what, in plain spoken sentences. A math problem: the answer, then the steps. '
            'A bill: the total, and the split if asked. An error on a screen: what it means and how to fix it. '
            'A circuit: what it is and anything that looks wrong. The request: $question'
        : question.trim().isEmpty
        ? 'Say what this is and what is worth knowing about it. If there is text, say what it says.'
        : 'Answer about $what: $question';
    try {
      final out = await vision(img, q);
      if (!current()) return '';
      if (!await _samePreview(revision)) return _changedView;
      if (!current()) return '';
      return out.isEmpty ? 'I could not tell what that is.' : out;
    } on Object catch (e) {
      if (!current()) return '';
      if (!await _samePreview(revision)) return _changedView;
      if (!current()) return '';
      // Fallback can only read the original preview, never the next lens.
      if (!solve) {
        try {
          final text = await _readText(revision);
          if (!current()) return '';
          if (!await _samePreview(text.revision)) return _changedView;
          if (!current()) return '';
          final words = text.words;
          if (words.isNotEmpty) {
            final lead = e is HaleyVisionRequirement ? e.words : 'I could not look at the picture itself.';
            return '$lead The words in the preview are: $words';
          }
        } on StateError {
          // None.
        }
      }
      if (e is HaleyVisionRequirement) return e.words;
      final why = e is StateError ? e.message.trim() : 'the vision model did not answer';
      // One full stop, never two (emulator, Dec 9: "...not on this phone..").
      return 'I could not look at it: ${why.endsWith('.') ? why.substring(0, why.length - 1) : why}.';
    }
  }

  Future<({String words, Object? revision})> _readText([Object? revision]) async {
    final r = await engine.call('readText', {if (revision is int) 'previewRevision': revision});
    if (r['ok'] != true) throw StateError('${r['message'] ?? 'I could not read any text.'}');
    return (words: '${r['text'] ?? ''}'.replaceAll(RegExp(r'\s+'), ' ').trim(), revision: r['previewRevision']);
  }

  Future<String> _readNow({bool Function()? active}) async {
    if (active?.call() == false || HaleyExperience.locked) return '';
    try {
      final read = await _readText();
      if (!await _samePreview(read.revision)) return _changedView;
      if (active?.call() == false || HaleyExperience.locked) return '';
      final text = read.words;
      if (text.isEmpty) return 'I do not see any text. $closer';
      return 'It says: $text';
    } on StateError catch (e) {
      return e.message;
    }
  }

  Future<String> _translateHeld(CameraRequest ask, {bool Function()? active}) async =>
      _languageError(ask) ?? await _translateNow(ask.language, active: active);

  Future<String> _translateNow(String? to, {bool Function()? active}) async {
    if (active?.call() == false || HaleyExperience.locked) return '';
    final ({String words, Object? revision}) read;
    try {
      read = await _readText();
    } on StateError catch (e) {
      return e.message;
    }
    if (active?.call() == false || HaleyExperience.locked) return '';
    if (!await _samePreview(read.revision)) return _changedView;
    if (active?.call() == false) return '';
    final text = read.words;
    if (text.isEmpty) return 'I do not see any text to translate. $closer';
    final from = guessLanguage(text);
    final target = to ?? (from == 'en' ? null : 'en');
    if (target == null) return 'That already looks like English: $text. Say translate this to a language, for example Spanish.';
    if (target == from) return 'That already looks like ${HaleyTranslation.languageName(target) ?? target}: $text';
    try {
      final translated = <String>[];
      for (final piece in _pieces(text)) {
        if (active?.call() == false || HaleyExperience.locked) return '';
        translated.add(await translate(piece, from, target));
        if (!await _samePreview(read.revision)) return _changedView;
      }
      if (active?.call() == false || HaleyExperience.locked) return '';
      final out = translated.join(' ');
      final fromName = HaleyTranslation.languageName(from) ?? from;
      return 'From $fromName: $out';
    } on StateError catch (e) {
      return e.message;
    }
  }

  /// The translator takes up to 500 letters at a time: cut at the end of a sentence, or of a word.
  static List<String> _pieces(String text) {
    final out = <String>[];
    var rest = text;
    while (rest.length > 500) {
      var at = rest.lastIndexOf(RegExp(r'[.!?。！？]'), 499);
      if (at < 150) at = rest.lastIndexOf(' ', 499);
      at = at < 150 ? 500 : at + 1;
      out.add(rest.substring(0, at).trim());
      rest = rest.substring(at).trim();
    }
    return [...out, if (rest.isNotEmpty) rest];
  }

  Future<String> _snap(Map<String, Object?> capture) async {
    final r = await engine.call('photo', capture);
    if (r['ok'] != true) return '${r['message'] ?? 'The photo was not saved.'}';
    HaleyFiling.made();
    return _kept;
  }

  static const _kept = 'Took the picture and saved it to your Haley folder. What should I do with it? Say what is it, translate it, read it or solve it.';

  Future<String> _video(bool start) async {
    final r = await engine.call(start ? 'startVideo' : 'stopVideo');
    if (r['ok'] != true) return '${r['message'] ?? (start ? 'The video did not start.' : 'The video was not saved.')}';
    recording = start;
    if (!start && r['savedVideo'] != true) return 'I could not verify the saved video.';
    if (!start) HaleyFiling.made();
    if (start && r['audioEnabled'] == false) {
      return 'Recording without sound. Microphone permission is off. Say stop recording when you are done.';
    }
    return start ? 'Recording. Say stop recording when you are done.' : 'Stopped. The video is saved to your Haley folder.';
  }

  Future<String> _turnIt(bool? front) async {
    if (front != null) {
      final state = await engine.call('status');
      if (state['ok'] == true && state['front'] == front) {
        return front ? 'This is the front camera.' : 'This is the back camera.';
      }
      return front
          ? 'I could not confirm the front camera is active.'
          : 'I could not confirm the back camera is active.';
    }
    final r = await engine.call('turn');
    return r['ok'] == true ? (r['front'] == true ? 'This is the front camera.' : 'This is the back camera.') : '${r['message'] ?? 'The camera did not turn.'}';
  }

  Future<String> _lightIt(bool on) async {
    final r = await engine.call('light', {'on': on});
    if (r['ok'] != true) return '${r['message'] ?? 'The light did not change.'}';
    return on ? 'The light is on.' : 'The light is off.';
  }

  Future<String> _zoomIt(CameraRequest ask) async {
    final r = await engine.call('zoom', {if (ask.times > 0) 'times': ask.times else 'step': ask.step});
    if (r['ok'] != true) return '${r['message'] ?? 'The camera did not zoom.'}';
    final now = (r['times'] as num?)?.toDouble() ?? 1;
    final said = now.toStringAsFixed(1).replaceFirst(RegExp(r'\.0$'), '');
    return said == '1' ? 'Back to normal, no zoom.' : 'Zoom is at $said times.';
  }

  Future<String> _shut() async {
    final was = recording;
    _closedEpoch++;
    open = false;
    recording = false;
    final result = await engine.call('close');
    if (result['ok'] != true) return '${result['message'] ?? 'I could not confirm the camera closed.'}';
    if (result['savedVideo'] == true) {
      HaleyFiling.made();
      return 'Closed the camera and saved the video.';
    }
    return was ? 'Closed the camera. I could not verify the saved video.' : 'Closed the camera.';
  }

  /// A quick offline guess at the language of text read from a picture, as an
  /// M2M100 code: the script first, then common words for Latin scripts.
  static String guessLanguage(String text) => HaleyTranslation.guessLanguage(text)!;
}

HaleyLiveCamera? _camera;

/// The one live camera the voice turn uses (built on first use).
HaleyLiveCamera get haleyLiveCamera => _camera ??= HaleyLiveCamera()..follow();

/// Her camera is what the owner is looking at.
bool get haleyCameraInFront => _camera?.open ?? false;

/// The card's, in its own engine.
HaleyLiveCamera haleyCardCamera() {
  if (_camera case final c?) return c;
  final c = _camera = HaleyLiveCamera(card: true)..follow();
  c.say = (said) => unawaited(c.engine.call('say', {'text': said})); // the card, or the phone when it is closed
  return c;
}

@visibleForTesting
set haleyLiveCameraForTest(HaleyLiveCamera? c) => _camera = c;
