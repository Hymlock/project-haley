// Photo search (assistant gap, owner switch, off by default): Haley looks at the phone's own
// photos with the offline vision model while it charges, writes one short description of each
// into the knowledge index (haley/knowledge, kind "photo", folder "Photos/<album>"), and finds
// them by what is in them: "find the photo of the red car", "search my photos for the beach".
// Hits show on the picture work table. Nothing leaves the phone; photos are only read.
// Reuse: HaleyMediaLibrary (MediaStore read, Android Photos grant), LocalVision
// (com.local.haley/vision), HaleyKnowledge (the one search index), haleyPictureBoard (the one
// picture viewer).
import 'dart:async';
import 'dart:typed_data';

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'charging_telemetry_service.dart';
import 'device_semantic_scorer.dart';
import 'haley_experience.dart';
import 'haley_heard.dart';
import 'haley_intercepts.dart' show HaleyTurnResult;

typedef PhotoShow = Future<void> Function(List<({Uint8List bytes, String label})> pictures);

class HaleyPhotoSearch {
  HaleyPhotoSearch({
    MethodChannel? library,
    MethodChannel? vision,
    MethodChannel? knowledge,
    Future<SharedPreferences> Function()? prefs,
    PhotoShow? show,
    SemanticBatch? photoMeaning,
  })  : _photoMeaning = photoMeaning ?? _localPhotoMeaning,
        _library = library ?? const MethodChannel('haley/media_library'),
        _vision = vision ?? const MethodChannel('com.local.haley/vision'),
        _knowledge = knowledge ?? const MethodChannel('haley/knowledge'),
        _prefs = prefs ?? SharedPreferences.getInstance,
        _show = show;

  static HaleyPhotoSearch instance = HaleyPhotoSearch();
  /// Which phone photo a picture on the table is, by its bytes: an edited copy is no longer one.
  static final source = Expando<({int id, String name, String stamp})>('phone photo');
  static final _sourceVersion = Expando<int>('phone photo version');

  /// A photo card retains its pixels for display, not permission to do
  /// another read after Android narrows the selected-photo grant.
  static Future<bool> mayReadDisplayedPhoto(Uint8List pixels) async {
    final origin = source[pixels];
    if (origin == null) return true; // an app-owned picture, not an external MediaStore item
    final version = _sourceVersion[pixels];
    if (version == null || HaleyExperience.locked) return false;
    final review = await _call<Map<Object?, Object?>>(instance._library, 'reviewPhotos', {
      'versions': {'${origin.id}': version},
    });
    return !HaleyExperience.locked && review?['status'] == 'OK' && review?['verified'] == true;
  }


  static const keyOn = 'haley_photo_search';
  static const privateQueueLabel = 'Private phone photo request';
  static const privateQueueNote = 'I cannot look through private photos in the queue. Ask separately.';

  static bool privateLookupWords(String words) =>
      instance.looksOnly(HaleyHeard.normalize(words));

  static const folder = 'Photos';
  static const question = 'Describe this photo in one or two plain sentences for finding it later: '
      'the people, animals and objects, their colours, the place, and any words written in it.';

  final MethodChannel _library, _vision, _knowledge;
  final Future<SharedPreferences> Function() _prefs;
  final PhotoShow? _show;
  final SemanticBatch _photoMeaning;
  static Future<List<double>> _localPhotoMeaning(String q, List<String> keys, List<String> captions) =>
      DeviceSemanticScorer.batch(q, keys, captions, budgetMs: 340);

  /// Set by the picture work table's owner (haley_pictures.dart) so hits show as cards.
  static PhotoShow? showOnTable;

  bool _running = false;
  bool _stop = false;
  bool _wasCharging = false;
  Timer? _chargeBatch;
  ChargingTelemetryService? _power;
  static const _betweenBatches = Duration(seconds: 45);
  static const _scanPages = 8, _captionAttempts = 30;
  ({String epoch, int id, int taken})? _scanCursor;
  ({String epoch, String query, String? key, int? modified, DateTime until,
    Set<String> shownByWords, Set<String> shownOnPage, String? pageStamp})? _captionCursor;

  static bool _older(int id, int taken, int before, int beforeTaken) =>
      taken < beforeTaken || taken == beforeTaken && id < before;

  Future<bool> on() async {
    final prefs = await _prefs();
    await prefs.reload();
    return prefs.getBool(keyOn) ?? false;
  }

  Future<void> setOn(bool on) async {
    if (!on) {
      _stop = true;
      _viewEpoch++;
      _scanCursor = null;
      _captionCursor = null;
      _cancelChargeBatch();
    }
    final changed = await _call<Map<Object?, Object?>>(_knowledge, 'setPhotoIndex', {'enabled': on});
    await (await _prefs()).reload();
    if (on && changed?['status'] == 'OK') _queueChargeBatch(Duration.zero);
  }

  Future<Map<Object?, Object?>?> _indexState({bool count = false, List<String>? ids}) =>
      _call(_knowledge, 'photoIndexState', {if (count) 'includeCount': true, if (ids != null) 'ids': ids});

  /// MediaStore validates the exact staged revisions at the impending
  /// private effect: caption inference or display. Reading bytes is not a
  /// reusable grant after an edit, selected-photo change, lock or revoke.
  Future<String?> _verifyCurrentPhotos(String epoch, Map<String, int> versions) async {
    final proof = await _call<Map<Object?, Object?>>(_knowledge, 'photoIndexState',
        {'photoFence': epoch, 'verifyVersions': versions});
    final status = proof?['status'];
    if (status == 'OK' && proof?['epoch'] == epoch && proof?['verified'] == true) return null;
    return status is String && status != 'OK' ? status : 'FAILED';
  }

  /// Count confirmed by the index itself, not by an optimistic cache.
  Future<int> described() async => ((await _indexState(count: true))?['count'] as num?)?.toInt() ?? 0;

  /// Forgets every photo description (the photos themselves are untouched).
  Future<bool> forget() async {
    _stop = true;
    _cancelChargeBatch();
    _viewEpoch++;
    _scanCursor = null;
    _captionCursor = null;
    return (await _call<Map<Object?, Object?>>(_knowledge, 'forgetPhotoIndex'))?['status'] == 'OK';
  }

  /// While the app is alive and charging, continue only productive batches.
  Future<void> attach() async {
    if (_power != null) return;
    final meter = ChargingTelemetryService.instance;
    _power = meter;
    meter.addListener(_chargeChanged);
    _chargeChanged();
    // Starting up already plugged in has no new power event. This current
    // measurement is sufficient for the first batch; later ones resample.
    final sampled = await meter.queryTelemetry();
    if (identical(_power, meter) && meter.isCharging &&
        sampled['isCharging'] == true && !_running) {
      _cancelChargeBatch();
      await describeNew(chargingOnly: true);
    }
  }

  void detach() {
    _power?.removeListener(_chargeChanged);
    _power = null;
    _wasCharging = false;
    _stop = true;
    _cancelChargeBatch();
  }

  void _chargeChanged() {
    final charging = _power?.isCharging == true;
    if (charging == _wasCharging) return;
    _wasCharging = charging;
    if (charging) {
      _queueChargeBatch(Duration.zero);
    } else {
      _stop = true;
      _cancelChargeBatch();
    }
  }

  void _cancelChargeBatch() {
    _chargeBatch?.cancel();
    _chargeBatch = null;
  }

  void _queueChargeBatch(Duration after) {
    if (_power?.isCharging != true || _chargeBatch != null) return;
    _chargeBatch = Timer(after, () async {
      _chargeBatch = null;
      final meter = _power;
      if (meter == null || !meter.isCharging || _running) return;
      final sampled = await meter.queryTelemetry();
      if (!identical(_power, meter) || !meter.isCharging || _running ||
          sampled['isCharging'] != true) return;
      await describeNew(chargingOnly: true);
    });
  }

  /// Describes up to [max] photos not described yet, newest first. Stops when told, when the
  /// phone locks or charging ends. Returns a short report.
  Future<String> describeNew({int max = 30, bool chargingOnly = false, bool Function()? stillActive}) async {
    // Claimed before the first wait: two requests arriving together once both passed the check
    // and described the same photos twice, two vision models at once.
    if (_running) return 'I am already looking through your photos.';
    _running = true;
    _stop = false;
    var count = 0, failed = 0, unsaved = 0, changed = 0;
    var canContinue = false;
    bool active() => !_stop && !HaleyExperience.locked && stillActive?.call() != false &&
        (!chargingOnly || ChargingTelemetryService.instance.isCharging);
    try {
      if (!active()) return _indexEnded();
      final state = await _indexState();
      if (!active()) return _indexEnded();
      if (state?['status'] == 'LOCKED') return _why('LOCKED');
      if (state?['status'] != 'OK') return 'I could not open the local photo index.';
      if (state?['enabled'] != true) return 'Photo search is off. Turn on "Photo search" in Permissions.';
      final epoch = state?['epoch'];
      if (epoch is! String || epoch.isEmpty) return 'I could not verify the local photo index.';
      Future<bool> current() async {
        if (!active()) return false;
        final now = await _indexState();
        return active() && now?['status'] == 'OK' && now?['epoch'] == epoch;
      }
      final ready = await _call<String>(_vision, 'available');
      if (!active()) return _indexEnded();
      if (ready != 'ok') return ready == null ? 'The offline vision model is not available here.' : ready;
      final saved = _scanCursor?.epoch == epoch ? _scanCursor : null;
      if (saved == null) _scanCursor = null;
      // After a bounded pass, check today's newest page once for edits/new
      // photos, then continue the older cursor instead of starting over.
      var peekNewest = saved != null;
      var pages = 0, attempts = 0;
      int? before, beforeTaken;
      while (count < max && active() && pages < _scanPages && attempts < _captionAttempts) {
        pages++;
        final page = await _call<Map<Object?, Object?>>(_library, 'photos',
            {if (before != null) 'before': before, if (beforeTaken != null) 'beforeTaken': beforeTaken, 'limit': 50});
        if (!active()) return _indexEnded();
        final status = page?['status'];
        if (status != 'OK') {
          if (const {'LOCKED', 'NEEDS_PERMISSION', 'PHOTO_SCOPE_CONFLICT'}.contains(status)) _scanCursor = null;
          return count > 0 ? _report(count) : _why('$status');
        }
        final items = (page!['items'] as List? ?? const []).whereType<Map>().toList();
        if (items.isEmpty) {
          _scanCursor = null; // reached the end of the selected library
          break;
        }
        var checkId = before, checkTaken = beforeTaken;
        for (final row in items) {
          final id = row['id'], taken = row['taken'];
          if (id is! int || taken is! int ||
              checkId != null && checkTaken != null && !_older(id, taken, checkId, checkTaken)) {
            _scanCursor = null;
            return 'The phone returned photos out of order. Ask me to scan again.';
          }
          checkId = id;
          checkTaken = taken;
        }
        final indexed = await _indexState(ids: [for (final p in items) '${(p['id'] as num).toInt()}']);
        if (!active() || indexed?['status'] != 'OK' || indexed?['epoch'] != epoch) return _indexEnded();
        final versions = indexed?['versions'] as Map? ?? const {};
        for (final p in items) {
          if (count >= max || !active() || attempts >= _captionAttempts) break;
          final id = p['id'] as int;
          final taken = p['taken'] as int;
          before = id;
          beforeTaken = taken;
          if (!peekNewest) _scanCursor = (epoch: epoch, id: id, taken: taken);
          final version = (p['photoVersion'] as num?)?.toInt();
          if (version == null || version <= 0 || versions['$id'] == version) continue;
          final shot = await _call<Map<Object?, Object?>>(_library, 'photo', {'id': id, 'side': 768, 'versioned': true});
          if (!active()) return _indexEnded();
          if (const {'LOCKED', 'NEEDS_PERMISSION', 'PHOTO_SCOPE_CONFLICT'}.contains(shot?['status'])) {
            return count > 0 ? _report(count) : _why('${shot!['status']}');
          }
          final jpeg = shot?['jpeg'];
          if (shot?['status'] == 'PHOTO_CHANGED' || (jpeg is Uint8List && shot?['photoVersion'] != version)) {
            changed++;
            continue;
          }
          if (jpeg is! Uint8List) continue;
          final review = await _verifyCurrentPhotos(epoch, {'$id': version});
          if (!active() || review == 'STALE') return _indexEnded();
          if (review == 'PHOTO_CHANGED' || review == 'GONE') {
            changed++;
            continue;
          }
          if (review != null) {
            return count > 0 ? _report(count) : _why(review);
          }
          attempts++;
          final caption = (await _call<String>(_vision, 'describe', {'image': jpeg, 'question': question}))?.trim();
          if (!active()) return _indexEnded();
          if (caption == null || caption.isEmpty) {
            // The model stopped answering (locked, out of memory, cancelled): try again next time.
            if (++failed >= 3) return count > 0 ? _report(count) : 'The vision model could not look at your photos just now.';
            continue;
          }
          failed = 0;
          final album = '${p['album'] ?? ''}'.trim();
          if (!await current()) return _indexEnded();
          final receipt = await _call<Map<Object?, Object?>>(_knowledge, 'put', {
            'key': 'photo:$id',
            'folder': album.isEmpty ? folder : '$folder/$album',
            'name': '${p['name'] ?? 'Photo'}',
            'kind': 'photo',
            'photoFence': epoch,
            'photoVersion': version,
            'chargingOnly': chargingOnly,
            'modified': (p['taken'] as num?)?.toInt() ?? 0,
            'chunks': [caption],
          });
          if (!active()) return _indexEnded();
          switch (receipt?['status']) {
            case 'OK':
              count++;
            case 'STALE':
              return _indexEnded();
            case 'LOCKED':
            case 'NEEDS_PERMISSION':
            case 'PHOTO_SCOPE_CONFLICT':
              return count > 0 ? _report(count) : _why('${receipt!['status']}');
            case 'GONE':
              break;
            case 'PHOTO_CHANGED':
              changed++;
            default:
              if (++unsaved == 3) return _indexWriteFailed(count);
          }
        }
        if (peekNewest) {
          before = saved!.id;
          beforeTaken = saved.taken;
          peekNewest = false;
        }
      }
      if (!active()) return _indexEnded();
      if (unsaved != 0) return _indexWriteFailed(count);
      if (changed != 0) {
        const reason = 'Some photos changed during the scan. Ask me to look through your photos again.';
        return count == 0 ? reason : '${_report(count)} $reason';
      }
      if (_scanCursor != null && (pages >= _scanPages || attempts >= _captionAttempts)) {
        canContinue = true;
        final auto = _power?.isCharging == true;
        final more = auto ? 'I will continue the scan while Haley stays open and the phone is charging.'
            : 'Photo scan paused. Say "look through my photos" to continue.';
        return count > 0 ? '${_report(count)} $more' : more;
      }
      return _report(count);
    } finally {
      _running = false;
      if (canContinue && active()) _queueChargeBatch(_betweenBatches);
    }
  }

  static String _indexEnded() => HaleyExperience.locked
      ? 'Unlock your phone first.' : 'The photo scan stopped.';
  static String _indexWriteFailed(int saved) => saved == 0
      ? 'I could not save any photo descriptions.'
      : '${_report(saved)} Some photo descriptions could not be saved.';
  static String _report(int n) => n == 0 ? 'No new photos to look at.' : 'I looked at $n new photo${n == 1 ? '' : 's'}.';

  static String _why(String status) => switch (status) {
        'LOCKED' => 'Unlock your phone first.',
        'NEEDS_PERMISSION' => 'I need access to your photos for that. Choose photo access in Haley’s Permissions → Photos.',
        'PHOTO_SCOPE_CONFLICT' => 'Photo search cannot honor Selected photos while All Files Access is on. '
          'Turn off All Files Access to search selected photos, or allow all photos in Permissions → Photos.',
        _ => 'I could not read your photos.',
      };

  // "find the photo of the red car", "search my photos for the beach", "where's the picture with the dog",
  // "photos I took of the lake". Not "show me a picture of ..." (that makes one).
  static final _find = RegExp(
      r"^(?:(?:can|could|would) you |please )?(?:(?:find|search for|look for|dig up|pull up|where(?:'s| is| are)) (?:me )?(?:the |a |that |my |all |any |all the )?(?:photos?|pictures?|pics?|shots?) (?:i took |i have )?(?:of|with|showing|where) (.{2,120})"
      r"|search (?:through )?(?:my |the )?(?:photos|pictures|gallery|camera roll) for (.{2,120})"
      r"|(?:find|show me) (?:the )?(?:photos?|pictures?) (?:i took|from my (?:gallery|camera)) (?:of|with) (.{2,120})"
      r"|(?:show|let me see|pull up|bring up)(?: me)? (?:my |the |all my |all the |some )?(?:photos?|pictures?|pics) (?:of|with) (.{2,120}))[.!?]*$",
      caseSensitive: false);
  static final _moreMeaning = RegExp(
      r"^(?:(?:can|could|would) you |please )?search (?:older|more) photo descriptions[.!?]*$",
      caseSensitive: false);
  static final _index = RegExp(
      r"^(?:(?:can|could|would) you |please )?(?:look through|go through|scan|index|describe) (?:all )?(?:of )?my (?:photos|pictures|gallery|camera roll)(?: for search(?:ing)?| so you can find them)?[.!?]*$",
      caseSensitive: false);

  // The phone's own photos, newest first, as cards on the picture table (owner, Dec 10: "navigate
  // my normal device photos by voice"). "Show my photos", "show my camera photos", "show the last
  // six photos on my phone", "open my camera roll", "show my Screenshots album"; then "next
  // photos", "older photos", "previous photos". A card in front is changed, cropped or used as
  // the source of a new picture by the picture tools that already act on the card in front.
  // "Show my last four pictures" without phone words stays Haley's own picture library.
  static const _n = r'(?:(?:the |my )?(?:last|latest|newest|recent|most recent) )?(?:(?:\d|two|three|four|five|six) )?';
  static const _verb = r'(?:show|open|pull up|bring up|let me see|browse|go through|look at)(?: me)? (?:all )?(?:of )?(?:the |my )?';
  static final _browse = RegExp(
      '^(?:(?:can|could|would) you |please )?(?:'
      '$_verb$_n(?:phone|device|camera|gallery|real|normal|actual|own) (?:photos?|pictures?|pics)'
      '|$_verb$_n(?:photos?|pictures?|pics) (?:on|from|in) (?:my |the |this )?(?:phone|device|camera|gallery|camera roll|photo (?:book|album|gallery))'
      '|$_verb$_n(?:photos?)'
      '|$_verb(?:photo (?:gallery|album|book|library|roll)|gallery|camera roll)'
      r')[.!?]*$',
      caseSensitive: false);
  // "Show me the photos I took today", "photos from yesterday", "pictures I took this week".
  static final _dated = RegExp(
      '^(?:(?:can|could|would) you |please )?$_verb$_n(?:photos?|pictures?|pics) (?:that )?(?:i took |i have taken |taken |from |i shot )(today|yesterday|this morning|tonight|this week|last week|last weekend|this month|last month)[.!?]*\$',
      caseSensitive: false);
  static final _album = RegExp(
      r"^(?:(?:can|could|would) you |please )?(?:show|open|pull up|bring up|let me see|browse)(?: me)? (?:the |my )?(?:(?:photos?|pictures?|pics) (?:from|in) (?:the |my )?)?([a-z0-9][a-z0-9 ]{1,30}?) (?:photo )?(?:album|photos folder)[.!?]*$",
      caseSensitive: false);
  static final _page = RegExp(
      r"^(?:(?:can|could|would) you |please )?(?:show (?:me )?)?(?:the )?(next|more|older|earlier|previous|newer|back|go back)(?: (?:\d|two|three|four|five|six|few))?(?: (?:photos?|pictures?|pics|ones?|page))?[.!?]*$",
      caseSensitive: false);
  static final _count = RegExp(r'\b(\d|two|three|four|five|six)\b', caseSensitive: false);
  static final _appGallery = RegExp(r'^(?:(?:can|could|would) you |please )?(?:open|pull up|bring up|go to)(?: me)? (?:the |my )?(?:phone )?gallery(?: app)?[.!?]*$', caseSensitive: false);

  static bool namesDate(String text) => _dated.hasMatch(text.trim());

  /// Asks to see the phone's own photos (not to find one by what is in it).
  bool browses(String text) {
    final t = text.trim();
    if (_appGallery.hasMatch(t)) return false; // the Gallery app itself
    return _browse.hasMatch(t) || _dated.hasMatch(t) || _album.hasMatch(t) || (_page.hasMatch(t) && (_browsing() || _pictureWord.hasMatch(t)));
  }

  // "Next picture" with nothing open still names photos; a bare "next" does not.
  static final _pictureWord = RegExp(r'\b(?:photos?|pictures?|pics)\b', caseSensitive: false);

  /// The phone's clock; a test sets it.
  DateTime Function() clock = DateTime.now;
  final List<({int id, int taken})?> _pages = [];
  String? _pageAlbum, _pageWhen;
  int? _pageFrom, _pageTo;
  int _pageSize = 4;
  ({int id, int taken})? _oldest;
  DateTime? _browsedAt;
  bool _browsing() => _browsedAt != null && clock().difference(_browsedAt!) < const Duration(minutes: 10);

  static int _sayCount(String t) {
    final m = _count.firstMatch(t.toLowerCase());
    // "My last photo" is one; "my photos" is a page of four.
    if (m == null && RegExp(r'\b(?:photo|picture|pic)\b').hasMatch(t.toLowerCase()) && !RegExp(r'\b(?:photos|pictures|pics|album|gallery|book|roll)\b').hasMatch(t.toLowerCase())) return 1;
    return switch (m?[1]) { null => 4, 'two' => 2, 'three' => 3, 'four' => 4, 'five' => 5, 'six' => 6, final d => (int.tryParse(d) ?? 4).clamp(1, 6) };
  }

  int _viewEpoch = 0;
  Future<List<Map>?> _rankCaptionPage(String query, Map raw, String epoch, bool Function() active,
      {Set<String> exclude = const {}}) async {
    if (!active() || raw['status'] != 'OK' || raw['epoch'] != epoch) return null;
    final candidates = [
      for (final row in (raw['hits'] as List? ?? const []).whereType<Map>())
        if (row['kind'] == 'photo' && '${row['key']}'.startsWith('photo:') &&
            !exclude.contains(row['key']) &&
            row['photoVersion'] is int && row['caption'] is String &&
            (row['caption'] as String).trim().isNotEmpty) row,
    ].take(12).toList();
    if (candidates.isEmpty) return const [];
    try {
      final keys = [
        for (final row in candidates) 'photo-ephemeral:$epoch:${row['key']}:${row['photoVersion']}',
      ];
      final scores = await _photoMeaning(query, keys, [
        for (final row in candidates) row['caption'] as String,
      ]).timeout(const Duration(milliseconds: 450));
      if (!active() || scores.length != candidates.length ||
          scores.any((s) => !s.isFinite || s < -1 || s > 1)) return null;
      final order = [for (var i = 0; i < scores.length; i++) if (scores[i] >= 0.58) i]
        ..sort((a, b) {
          final byScore = scores[b].compareTo(scores[a]);
          return byScore == 0 ? a.compareTo(b) : byScore;
        });
      return [for (final i in order) candidates[i]];
    } on Object {
      return null; // never imply MiniLM ran when this build cannot use it
    }
  }

  static HaleyTurnResult _viewEnded() => HaleyExperience.locked
      ? const HaleyTurnResult('Unlock your phone to see photos.')
      : const HaleyTurnResult('That photo request ended.');

  static (DateTime, DateTime) _dateWindow(DateTime now, String when) {
    DateTime day(int delta, [int hour = 0]) => DateTime(now.year, now.month, now.day + delta, hour);
    final monday = 1 - now.weekday;
    return switch (when) {
      'yesterday' => (day(-1), day(0)),
      'this morning' => (day(0), day(0, 12)),
      'tonight' => (day(0, 18), day(1)),
      'this week' => (day(monday), now),
      'last week' => (day(monday - 7), day(monday)),
      'last weekend' => (day(monday - 2), day(monday)),
      'this month' => (DateTime(now.year, now.month), now),
      'last month' => (DateTime(now.year, now.month - 1), DateTime(now.year, now.month)),
      _ => (day(0), day(1)),
    };
  }

  Future<HaleyTurnResult> _browseAnswer(String t, bool Function() active) async {
    ({int id, int taken})? before;
    // A suspended lookup must not overwrite the cursor or range of a newer request.
    final pages = [..._pages];
    var album = _pageAlbum, when = _pageWhen;
    var from = _pageFrom, to = _pageTo;
    var limit = _pageSize;
    var cold = false;
    final paging = _page.hasMatch(t) && !_browse.hasMatch(t) && !_dated.hasMatch(t) && !_album.hasMatch(t);
    if (paging && !_browsing()) {
      cold = true;
      album = when = null;
      from = to = null;
      pages.clear();
      limit = _sayCount(t);
    } else if (paging) {
      final word = _page.firstMatch(t)![1]!.toLowerCase();
      if (const {'previous', 'newer', 'back', 'go back'}.contains(word)) {
        if (pages.length < 2) return const HaleyTurnResult('These are your newest photos.');
        pages.removeLast();
        before = pages.removeLast();
      } else {
        if (_oldest == null) return const HaleyTurnResult('There are no older photos.');
        before = _oldest;
      }
    } else {
      pages.clear();
      final a = _album.firstMatch(t);
      final d = _dated.firstMatch(t);
      album = _browse.hasMatch(t) || d != null ? null : a?[1]?.trim();
      when = d?[1]?.toLowerCase();
      from = to = null;
      if (when != null) {
        final (start, end) = _dateWindow(clock(), when);
        from = start.millisecondsSinceEpoch;
        to = end.millisecondsSinceEpoch;
      }
      limit = _sayCount(t);
    }

    final page = await _call<Map<Object?, Object?>>(_library, 'photos',
        {if (before != null) ...{'before': before.id, 'beforeTaken': before.taken}, 'limit': limit,
          if (album != null) 'album': album, if (from != null && to != null) ...{'from': from, 'to': to}});
    if (!active()) return _viewEnded();
    final status = '${page?['status'] ?? 'FAILED'}';
    if (status != 'OK') return HaleyTurnResult(_why(status));
    final items = [
      for (final row in (page?['items'] as List? ?? const []).whereType<Map>())
        if (row['id'] is int && (from == null || to == null ||
            (row['taken'] is int && (row['taken'] as int) >= from && (row['taken'] as int) < to))) row,
    ];
    if (items.isEmpty) {
      // Do not let "next photos" after an empty new search resume an unrelated old query.
      if (!paging || cold) {
        _pages.clear();
        _pageAlbum = album;
        _pageWhen = when;
        _pageFrom = from;
        _pageTo = to;
        _pageSize = limit;
        _oldest = null;
        _browsedAt = clock();
      }
      return HaleyTurnResult(before != null ? 'There are no older photos.'
          : when != null ? 'I found no photos from $when.'
          : album != null ? 'I found no photos in an album called $album.' : 'I found no photos on this phone.');
    }
    const changed = HaleyTurnResult('The photos changed before I could show them. Ask again for the current page.');
    final staged = <({Uint8List bytes, String label, int id, int version, String stamp})>[];
    for (final i in items) {
      final id = i['id'] as int, version = i['photoVersion'];
      if (version is! int || version <= 0) return changed;
      final shot = await _call<Map<Object?, Object?>>(_library, 'photo',
          {'id': id, 'side': 1280, 'versioned': true});
      if (!active()) return _viewEnded();
      if (const {'NEEDS_PERMISSION', 'LOCKED', 'PHOTO_SCOPE_CONFLICT'}.contains(shot?['status'])) {
        return HaleyTurnResult(_why('${shot!['status']}'));
      }
      final jpeg = shot?['jpeg'];
      if (shot?['status'] == 'PHOTO_CHANGED' || (jpeg is Uint8List && shot?['photoVersion'] != version)) {
        return changed;
      }
      if (jpeg is Uint8List) staged.add((bytes: jpeg, label: '${i['name']}', id: id, version: version,
          stamp: '${shot?['stamp'] ?? ''}'));
    }
    if (staged.isEmpty) return const HaleyTurnResult('I could not open those photos with the current access.');

    // Byte delivery is not a grant: a later photo can revoke the earlier
    // page's access before any of those pixels reach the work table.
    final review = await _call<Map<Object?, Object?>>(_library, 'reviewPhotos', {
      'versions': {for (final p in staged) '${p.id}': p.version},
    });
    if (!active()) return _viewEnded();
    final checked = review?['status'];
    if (checked == 'GONE' || checked == 'PHOTO_CHANGED') return changed;
    if (checked != 'OK' || review?['verified'] != true) return HaleyTurnResult(_why('$checked'));

    _pages..clear()..addAll(pages)..add(before);
    _pageAlbum = album;
    _pageWhen = when;
    _pageFrom = from;
    _pageTo = to;
    _pageSize = limit;
    final last = items.last;
    _oldest = (id: last['id'] as int, taken: (last['taken'] as num?)?.toInt() ?? 0);
    _browsedAt = clock();
    for (final p in staged) {
      source[p.bytes] = (id: p.id, name: p.label, stamp: p.stamp);
      _sourceVersion[p.bytes] = p.version;
    }
    clearTable?.call();
    final show = _show ?? showOnTable;
    if (show != null) await show([for (final p in staged) (bytes: p.bytes, label: p.label)]);
    if (!active()) return _viewEnded();
    final scope = when != null ? ' from $when' : album != null ? ' from ${items.first['album']}' : '';
    final first = before == null;
    final lead = cold ? 'No photos were open, so I started with the newest. ' : '';
    return HaleyTurnResult(lead + (staged.length == 1
        ? 'Here is ${first ? 'your newest photo' : 'the next photo'}$scope. Say next photos for older ones.'
        : 'Here are ${first ? 'your ${staged.length} newest photos' : 'the next ${staged.length} photos'}$scope. '
            'Say next photos for older ones, or tell me what to do with one.'),
        result: const {'privateRead': true});
  }
  /// Set with [showOnTable]: takes the cards of the page before off the table.
  static void Function()? clearTable;

  bool wants(String text) => _find.hasMatch(text.trim()) || _moreMeaning.hasMatch(text.trim()) ||
      _index.hasMatch(text.trim()) || browses(text);

  /// These words only find or show photos: they do not start the long look through all of them.
  bool looksOnly(String text) => wants(text) && !_index.hasMatch(text.trim());

  Future<HaleyTurnResult?> answer(String text, {bool Function()? stillActive}) async {
    final t = text.trim();
    if (!wants(t)) return null;
    final more = _moreMeaning.hasMatch(t);
    final previous = more ? _captionCursor : null;
    _captionCursor = null;
    if (HaleyExperience.locked) return _viewEnded();
    final request = ++_viewEpoch;
    bool active() => request == _viewEpoch && !HaleyExperience.locked && stillActive?.call() != false;
    if (!active()) return _viewEnded();
    if (!more && !_find.hasMatch(t) && !_index.hasMatch(t) && browses(t)) return _browseAnswer(t, active);
    if (_index.hasMatch(t)) return HaleyTurnResult(await describeNew(stillActive: active));
    const newSearch = HaleyTurnResult('Please start a new photo search before looking through older descriptions.');
    if (more && (previous == null || !clock().isBefore(previous.until))) return newSearch;
    final m = _find.firstMatch(t);
    if (!more && m == null) return null;
    final what = more ? previous!.query : (m![1] ?? m[2] ?? m[3] ?? m[4])!.trim();
    if (!await on()) {
      return const HaleyTurnResult('Photo search is off. Turn on "Photo search" in Permissions, then charge your phone '
          'with Haley open and I will look through your photos.');
    }
    final scope = await _indexState();
    if (!active()) return _viewEnded();
    final epoch = scope?['epoch'];
    if (scope?['status'] == 'LOCKED') return _viewEnded();
    if (scope?['status'] != 'OK' || epoch is! String) {
      return const HaleyTurnResult('I could not verify the local photo index.');
    }
    if (more && previous!.epoch != epoch) return newSearch;
    final r = more ? const <Object?, Object?>{'status': 'OK'} :
        await _call<Map<Object?, Object?>>(_knowledge, 'search',
            {'query': what, 'limit': 30, 'photosOnly': true, 'photoFence': epoch});
    if (!active()) return _viewEnded();
    if (r?['status'] == 'STALE') return _viewEnded();
    if (const {'LOCKED', 'NEEDS_PERMISSION', 'PHOTO_SCOPE_CONFLICT'}.contains(r?['status'])) {
      return HaleyTurnResult(_why('${r!['status']}'));
    }
    if (r?['status'] != 'OK') return const HaleyTurnResult('I could not check the local photo index.');
    List<Map> hits = [
      for (final h in (r?['hits'] as List? ?? const []).whereType<Map>())
        if (h['kind'] == 'photo' && '${h['key']}'.startsWith('photo:')) h,
    ].take(4).toList();
    var related = false;
    final partial = hits.isNotEmpty && hits.every((hit) => hit['partialMatch'] == true);
    if (!partial) hits = hits.where((hit) => hit['partialMatch'] != true).toList();
    var meaningUnavailable = false;
    var nextPage = false;
    var moreOnPage = false;
    String? candidatePageStamp;
    final beforeKey = previous?.key, beforeModified = previous?.modified;
    final shownByWords = previous?.shownByWords ?? const <String>{};
    final shownOnPage = previous?.shownOnPage ?? const <String>{};
    if (hits.isEmpty || partial) {
      final captions = await _call<Map<Object?, Object?>>(_knowledge, 'photoCandidates', {
        'photoFence': epoch,
        if (beforeKey != null && beforeModified != null) 'beforeKey': beforeKey,
        if (beforeKey != null && beforeModified != null) 'beforeModified': beforeModified,
      });
      if (!active() || captions?['status'] == 'STALE') return _viewEnded();
      if (const {'LOCKED', 'NEEDS_PERMISSION', 'PHOTO_SCOPE_CONFLICT'}.contains(captions?['status'])) {
        return HaleyTurnResult(_why('${captions!['status']}'));
      }
      if (captions?['status'] == 'OK') {
        candidatePageStamp = [
          for (final row in (captions?['hits'] as List? ?? const []).whereType<Map>().take(12))
            (row['key'], row['photoVersion']),
        ].join('|');
        if (previous?.pageStamp case final expected? when expected != candidatePageStamp) {
          return const HaleyTurnResult('Those photo descriptions changed. Start a new photo search.');
        }
      }
      final ranked = captions == null ? null :
          await _rankCaptionPage(what, captions, epoch, active, exclude: {...shownByWords, ...shownOnPage});
      if (!active()) return _viewEnded();
      if ((await _indexState())?['epoch'] != epoch || !active()) return _viewEnded();
      meaningUnavailable = ranked == null;
      if (ranked != null) {
        final next = captions?['next'];
        final key = next is Map ? next['key'] : null;
        final modified = next is Map ? next['modified'] : null;
        if (key is String && RegExp(r'^photo:[0-9]+$').hasMatch(key) && modified is int &&
            (beforeKey == null || beforeModified == null || modified < beforeModified ||
                modified == beforeModified && key.compareTo(beforeKey) < 0)) {
          nextPage = true;
          _captionCursor = (epoch: epoch, query: what, key: key, modified: modified,
              until: clock().add(const Duration(minutes: 3)), shownByWords: shownByWords, shownOnPage: const {}, pageStamp: null);
        }
        if (ranked.isNotEmpty) {
          hits = ranked.take(4).toList();
          moreOnPage = ranked.length > hits.length;
          related = true;
        }
      } else if (previous != null) {
        // A timeout or missing scorer isn't evidence the page was empty. Don't
        // silently skip it if a retry can score this same selected-photo page.
        _captionCursor = previous;
      }
    }
    const continueHint = ' Say “Search older photo descriptions” to keep looking.';
    if (hits.isEmpty) {
      if (more && meaningUnavailable) {
        return const HaleyTurnResult('I could not search older descriptions by meaning just now. Try again or search for exact words.');
      }
      if (nextPage) return HaleyTurnResult('No likely match in this set of photo descriptions.$continueHint');
      if (more) return const HaleyTurnResult('No likely match in the remaining accessible photo descriptions.');
      final n = await described();
      if ((await _indexState())?['epoch'] != epoch || !active()) return _viewEnded();
      return HaleyTurnResult(n == 0
          ? 'I have not looked at your photos yet. Say "look through my photos", or charge your phone with Haley open.'
          : 'I found no photo of $what I can open with your current access.'
              '${meaningUnavailable ? ' I could only check the words, not meaning.' : ''}');
    }
    final staged = <({Uint8List bytes, String label, int id, int version, String stamp})>[];
    String? where;
    String? blocked;
    for (final h in hits) {
      final id = int.tryParse('${h['key']}'.substring(6));
      final shot = id == null ? null : await _call<Map<Object?, Object?>>(_library, 'photo', {'id': id, 'side': 1280, 'versioned': true});
      if (!active()) return _viewEnded();
      final jpeg = shot?['jpeg'];
      final version = h['photoVersion'];
      if (jpeg is Uint8List && version is int && version == shot?['photoVersion'] && id != null) {
        staged.add((bytes: jpeg, label: '${h['name']}', id: id, version: version,
            stamp: '${shot?['stamp'] ?? ''}'));
        where ??= '${h['folder']}';
      } else if (const {'NEEDS_PERMISSION', 'LOCKED', 'PHOTO_SCOPE_CONFLICT'}.contains(shot?['status'])) {
        blocked = '${shot!['status']}';
      }
    }
    if (blocked != null || staged.isEmpty) {
      return HaleyTurnResult(blocked != null
          ? _why(blocked)
          : 'I could not open a matching photo with the current access.');
    }
    final review = await _verifyCurrentPhotos(epoch, {for (final p in staged) '${p.id}': p.version});
    if (!active() || review == 'STALE') return _viewEnded();
    if (review == 'PHOTO_CHANGED' || review == 'GONE') {
      return const HaleyTurnResult('A matching photo changed before I could show it. Ask again.');
    }
    if (review != null) return HaleyTurnResult(_why(review));
    for (final p in staged) {
      source[p.bytes] = (id: p.id, name: p.label, stamp: p.stamp);
      _sourceVersion[p.bytes] = p.version;
    }
    final show = _show ?? showOnTable;
    final shown = [for (final p in staged) (bytes: p.bytes, label: p.label)];
    if (show != null) await show(shown);
    if (!active()) return _viewEnded();
    if (related) {
      if (moreOnPage) {
        // Keep only the IDs already surfaced in this bounded candidate page.
        // Refetch under the same grant and verify current versions next turn;
        // don't keep old captions or skip unseen matches into the next page.
        _captionCursor = (epoch: epoch, query: what, key: beforeKey, modified: beforeModified,
            until: clock().add(const Duration(minutes: 3)), shownByWords: shownByWords,
            pageStamp: candidatePageStamp,
            shownOnPage: {...shownOnPage, for (final photo in staged) 'photo:${photo.id}'});
      }
      final which = beforeKey != null ? 'older' : 'recent';
      final spoken = shown.length == 1
          ? 'I found a likely match in $which photo descriptions.'
          : 'I found ${shown.length} likely matches in $which photo descriptions.';
      return HaleyTurnResult(spoken + (moreOnPage ? ' Say "Search more photo descriptions" to keep looking.' :
          nextPage ? continueHint : ''), result: const {'privateRead': true});
    }
    if (partial) {
      final spoken = shown.length == 1
          ? 'This may match only part of your description. I could not confirm a full match.'
          : 'These photos match only part of your description. I could not confirm a full match.';
      return HaleyTurnResult(spoken + (nextPage ? continueHint : ''), result: const {'privateRead': true});
    }
    final count = scope?['count'];
    final canContinue = count is! int || count > shown.length;
    if (canContinue) {
      // Keep exact-word searches cheap. The first semantic page is loaded only
      // after the owner explicitly asks to keep looking in the same photo scope.
      _captionCursor = (epoch: epoch, query: what, key: null, modified: null,
          until: clock().add(const Duration(minutes: 3)),
          shownByWords: {for (final photo in staged) 'photo:${photo.id}'}, shownOnPage: const {}, pageStamp: null);
    }
    final reply = shown.length == 1
        ? 'Here is the photo of $what, from $where.'
        : 'Here are ${shown.length} photos of $what. The best match is from $where.';
    return HaleyTurnResult(reply + (canContinue ? ' Say "Search more photo descriptions" to keep looking.' : ''),
        result: const {'privateRead': true});
  }

  static Future<T?> _call<T>(MethodChannel c, String method, [Object? args]) async {
    try {
      return await c.invokeMethod<T>(method, args);
    } on PlatformException catch (e) {
      debugPrint('photo search: ${c.name} $method ${e.code}');
      return null;
    } on MissingPluginException {
      return null;
    }
  }
}
