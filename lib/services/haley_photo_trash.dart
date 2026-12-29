// Deleting the phone's own photos, videos and songs by voice (owner, Dec 11: "delete these four
// photos" became a picture edit). What goes is always on the screen or named; she says how many
// and which, waits for a yes, and then Android asks too. It all goes to Android's trash (30 days).
// Haley's own pictures stay with her picture library.
import 'dart:async';

import 'package:flutter/services.dart';

import 'haley_card_talk.dart';
import 'haley_document_tools.dart';
import 'haley_experience.dart';
import 'haley_intercepts.dart' show HaleyTurnResult;
import 'haley_output_history.dart' show HaleyOutputHistory;
import 'haley_photo_search.dart';
import 'haley_picture_board.dart';
import 'haley_questions.dart';

class HaleyPhotoTrash {
  HaleyPhotoTrash({MethodChannel? library, HaleyPhotoSearch? search, DateTime Function()? clock})
      : _channel = library ?? const MethodChannel('haley/media_library'),
        _given = search,
        _now = clock ?? DateTime.now;
  static HaleyPhotoTrash instance = HaleyPhotoTrash();

  final MethodChannel _channel;
  final HaleyPhotoSearch? _given;
  final DateTime Function() _now;
  HaleyPhotoSearch get _search => _given ?? HaleyPhotoSearch.instance;

  /// The picture table of this engine (set in haley_pictures.dart).
  HaleyPictureBoard? board;

  /// On the wake card Android's question comes up once the panel has stepped aside, so the panel asks it.
  bool fromPanel = false;

  ({List<String> uris, List<String> names, DateTime until, int session})? _pending;
  final _pick = CardTalk();

  static const _wait = Duration(seconds: 60);
  static const _images = 'content://media/external/images/media/';

  void drop() => _pending = null;
  bool get waiting => _pending != null && _now().isBefore(_pending!.until);

  static String _plain(String text) => text
      .toLowerCase()
      .replaceAll(RegExp(r"[^a-z0-9' ]"), ' ')
      .replaceAll(RegExp(r'\s+'), ' ')
      .trim()
      .replaceFirst(RegExp(r'^(?:(?:hey |ok |okay )?(?:haley|hailey|hayley) |(?:can|could|would|will) you |please |i want (?:you )?to |go ahead and )+'), '')
      .replaceFirst(RegExp(r'(?: please| for me| now)+$'), '');

  static final _verb = RegExp(r'^(?:delete|trash|erase|remove|get rid of|throw (?:away|out)|bin|move|send|put) (.+)$');
  static final _toTrash = RegExp(r' (?:to|in|into) (?:the |my )?(?:trash|bin|recycle bin)$');
  static final _fromPhone = RegExp(r' (?:from|on|off|in) (?:my |the |this )?(?:phone|device|gallery|camera roll|photos app)$');

  /// What is to go, or null when the words are not an order to delete.
  static String? _target(String t) {
    final rest = _verb.firstMatch(t)?[1];
    if (rest == null) return null;
    if (_toTrash.hasMatch(rest)) return rest.replaceFirst(_toTrash, '');
    // "Move these photos to the left" is about the cards.
    return RegExp(r'^(?:move|send|put) ').hasMatch(t) ? null : rest;
  }

  List<PictureCard> get _phoneCards => [
        for (final c in board?.inOrder ?? const <PictureCard>[])
          if (HaleyPhotoSearch.source[c.bytes] != null) c,
      ];

  String? get _front => board?.front == null ? null : 'l:${board!.front!.id}';
  static String _asClose(String rest) => 'close ${rest.replaceFirst(_fromPhone, '')}';

  /// The open cards [rest] names, by the same words every card command uses.
  bool _namesCards(String rest) => _phoneCards.isNotEmpty && _pick.wants(_asClose(rest), board!.cardRefs, _front);

  /// "The second one", after "Which one?".
  bool _picks(String t) => _pick.waiting && _phoneCards.isNotEmpty && _pick.wants(t, board!.cardRefs, _front);

  static final _page = RegExp(r'\b(?:next|more|older|previous|newer|back)\b');

  /// The request that puts the named library photos on the table first. "Photo" is the phone's,
  /// "picture" is one Haley made unless the words say phone or camera.
  String? _shown(String rest) {
    if (_page.hasMatch(rest)) return null;
    if (_search.browses('show $rest')) return 'show $rest';
    if (_fromPhone.hasMatch(rest)) {
      final on = 'show ${rest.replaceFirst(_fromPhone, '')} on my phone';
      if (_search.browses(on)) return on;
    }
    final find = 'find $rest';
    return RegExp(r'\bphotos?\b').hasMatch(rest) && _search.wants(find) ? find : null;
  }

  static final _other = RegExp(r'^(?:the |my |that |a )?(video|movie|clip|song|track)s? (?:called |named |titled )?(.{2,80})$');

  /// A video or song on the phone by name: "the video called beach day", "the song Blue from my phone".
  static (String, String)? _named(String rest) {
    final m = _other.firstMatch(rest.replaceFirst(_fromPhone, ''));
    if (m == null) return null;
    final video = const {'video', 'movie', 'clip'}.contains(m[1]);
    final called = RegExp(r'\b(?:called|named|titled)\b').hasMatch(rest);
    return _fromPhone.hasMatch(rest) || video && called ? (video ? 'video' : 'audio', m[2]!) : null;
  }

  static final _whole = RegExp(
      r'^(?:(?:all|both|every|of|these|those|this|that|the|my|phone|camera|first|second|third|last|\d+|one|two|three|four|five|six) )*photos?(?: (?:number )?(?:\d+|one|two|three|four|five|six))?$');
  static const _verbs = {'delete', 'move'};

  bool wants(String text) {
    if (HaleyOutputHistory.wantsSentry(text)) return false; // Haley's own pictures
    final t = _plain(text);
    if (_pending != null) {
      if (waiting && HaleyReply.read(text, verbs: _verbs) != null) return true;
      _pending = null; // anything else ends the question
    }
    if (_picks(t)) return true;
    final rest = _target(t);
    if (rest == null) return false;
    return _namesCards(rest) ||
        _shown(rest) != null ||
        _named(rest) != null ||
        // "Delete these photos" with none of the phone's open: said so, never an edit or a guess.
        _phoneCards.isEmpty && _whole.hasMatch(rest.replaceFirst(_fromPhone, ''));
  }

  Future<HaleyTurnResult?> answer(String text) async {
    final t = _plain(text);
    final asked = waiting ? _pending : null;
    _pending = null;
    if (Zone.current[HaleyDocumentTools.turnKey] != null) {
      return const HaleyTurnResult('Ask me to delete photos on its own. Nothing was deleted.');
    }
    if (asked != null && HaleyReply.isNo(text, verbs: _verbs)) return const HaleyTurnResult('Okay. Nothing was deleted.');
    if (asked != null && HaleyReply.isYes(text, verbs: _verbs)) {
      if (HaleyExperience.locked || asked.session != HaleyDocumentTools.sessionGeneration) {
        return const HaleyTurnResult('Nothing was deleted. Unlock your phone and ask me again.');
      }
      return _go(asked.uris, asked.names);
    }
    final picks = _picks(t);
    final rest = picks ? t : _target(t);
    if (rest == null) return null;
    if (picks || _namesCards(rest)) {
      final plan = _pick.plan(picks ? t : _asClose(rest), board!.cardRefs, _front);
      if (plan == null) return null;
      if (plan.jobs.isEmpty) return HaleyTurnResult(plan.say ?? 'Which one?');
      final keys = {for (final j in plan.jobs) for (final c in j.cards) c.key};
      return _askFor([for (final c in board!.inOrder) if (keys.contains('l:${c.id}')) c]);
    }
    final show = _shown(rest);
    if (show != null) {
      final before = {for (final c in _phoneCards) c.id};
      final r = await _search.answer(show);
      final cards = [for (final c in _phoneCards) if (!before.contains(c.id)) c];
      if (cards.isEmpty) return r;
      if (show.startsWith('find') && cards.length > 1) {
        return HaleyTurnResult('${r!.spoken} Say which to delete, like delete photo one, or delete all the photos.');
      }
      final some = cards.length > 1 && !RegExp(r'\b(?:\d|one|two|three|four|five|six|last|latest|newest)\b').hasMatch(rest);
      return _askFor(cards, lead: some ? 'I only delete photos you can see, so I opened the newest ${cards.length}. ' : '');
    }
    final named = _named(rest);
    if (named != null) return _askNamed(named.$1, named.$2);
    return const HaleyTurnResult('None of your phone photos is open. Say show my photos first, then tell me which to delete.');
  }

  HaleyTurnResult _askFor(List<PictureCard> cards, {String lead = ''}) {
    final photos = <int, String>{}, stamps = <int, String>{}, numbers = <int>[];
    var left = 0;
    for (final c in cards) {
      final p = HaleyPhotoSearch.source[c.bytes];
      if (p == null) {
        left++;
      } else {
        final prior = stamps[p.id];
        if (p.stamp.isEmpty || (prior != null && prior != p.stamp)) return _unverified;
        if (prior != null) continue;
        photos[p.id] = p.name;
        stamps[p.id] = p.stamp;
        numbers.add(board!.numberOf(c));
      }
    }
    if (photos.isEmpty) {
      return const HaleyTurnResult("That isn't a photo on your phone. Pictures I made are deleted in Generated images.");
    }
    final n = photos.length;
    final every = {for (final c in _phoneCards) HaleyPhotoSearch.source[c.bytes]!.id}.length == n;
    final which = n == 1
        ? ' It is ${photos.values.single.replaceFirst(RegExp(r'\.[a-zA-Z0-9]{2,5}$'), '').replaceAll('_', ' ')}.'
        : every ? '' : ' They are numbers ${_list([for (final x in numbers) '$x'])}.';
    final skipped = left == 0 ? '' : ' I left out ${left == 1 ? 'one that is not a photo' : '$left that are not photos'} on your phone.';
    return _ask([for (final id in photos.keys) '$_images$id'], stamps.values.toList(), n == 1 ? 'this photo' : 'these $n photos', '$which$skipped', lead: lead);
  }

  static const _unverified = HaleyTurnResult(
      'I could not verify the exact library item. Nothing was deleted. Show it again in Haley or use your gallery.');

  HaleyTurnResult _ask(List<String> uris, List<String> names, String what, String detail, {String lead = ''}) {
    _pending = (uris: uris, names: names, until: _now().add(_wait), session: HaleyDocumentTools.sessionGeneration);
    return HaleyTurnResult(HaleyQuestions.instance.ask('photos', "${lead}Move $what to your phone's trash?$detail Android will ask too, and keeps "
        '${uris.length == 1 ? 'it' : 'them'} there for 30 days. Say yes or no.',
        waiting: () => waiting, drop: drop, verbs: _verbs, always: 'photos.delete', quiet: lead.trim()));
  }

  Future<HaleyTurnResult> _askNamed(String kind, String name) async {
    final r = await _call('search', {'words': [for (final w in name.split(' ')) if (w.length > 1) w], 'kind': kind});
    final status = '${r?['status']}';
    if (status == 'NEEDS_PERMISSION') {
      return HaleyTurnResult('I need access to your ${kind == 'video' ? 'videos' : 'music'} for that. Turn it on in Permissions.');
    }
    if (status != 'OK') return HaleyTurnResult(_why(status));
    String norm(Object? s) => '${s ?? ''}'.toLowerCase().replaceAll(RegExp(r'[^a-z0-9]+'), ' ').trim();
    final wanted = norm(name);
    final hits = [
      for (final i in (r!['items'] as List? ?? const []).whereType<Map>())
        if (' ${norm(i['title'])} '.contains(' $wanted ') || ' ${norm(i['file'])} '.contains(' $wanted ')) i,
    ];
    final exact = [for (final i in hits) if (norm(i['title']) == wanted) i];
    final found = exact.length == 1 ? exact : hits;
    final noun = kind == 'video' ? 'video' : 'song';
    if (found.isEmpty) return HaleyTurnResult('I found no $noun called $name on your phone. Nothing was deleted.');
    if (found.length > 1) {
      return HaleyTurnResult('I found ${found.length} that match, including ${_list([for (final i in found.take(3)) '${i['title']}'])}. '
          'Say the full name of the one to delete.');
    }
    final stamp = found.single['stamp'];
    final uri = found.single['uri'];
    if (stamp is! String || stamp.isEmpty || uri is! String || uri.isEmpty) return _unverified;
    return _ask([uri], [stamp], 'the $noun ${found.single['title']}', '');
  }

  Future<HaleyTurnResult> _go(List<String> uris, List<String> names) async {
    if (fromPanel) {
      return HaleyTurnResult('Android will ask you now.', result: {'launch': 'media-trash', 'uris': uris, 'names': names});
    }
    final r = await _call('trash', {'uris': uris, 'names': names});
    final left = r?['status'] == 'LEFT';
    if (r?['status'] != 'OK' && !left) return HaleyTurnResult(_why('${r?['status']}'));
    final gone = [for (final u in (r!['gone'] as List? ?? const [])) '$u'];
    trashed(gone);
    if (left) {
      return HaleyTurnResult('Android took ${gone.length == uris.length ? (gone.length == 1 ? 'it' : 'them') : '${gone.length} of ${uris.length}'} out of your library. '
          'I could not look into its trash to check.');
    }
    return HaleyTurnResult(gone.length == uris.length
        ? "Done. ${gone.length == 1 ? 'It is' : 'They are'} in your phone's trash for 30 days."
        : '${gone.length} of ${uris.length} went to the trash. The rest were already gone or are still on your phone.');
  }

  /// Takes the cards of photos that really went off the table.
  void trashed(List<String> uris) {
    for (final c in _phoneCards) {
      if (uris.contains('$_images${HaleyPhotoSearch.source[c.bytes]!.id}')) board!.close(c);
    }
  }

  static String _why(String status) => switch (status) {
        'DECLINED' => 'Okay. Nothing was deleted.',
        'LOCKED' => 'Unlock your phone first. Nothing was deleted.',
        'CHANGED' => 'One of them has changed since I showed it, so nothing was deleted. Show them again first.',
        'BUSY' => 'Android is still asking about the last ones. Answer that first.',
        'GONE' => 'That is not on your phone any more.',
        'UNSURE' => 'Android said yes, but I could not check that they went to the trash. Look in your gallery.',
        'UNSUPPORTED' => 'This version of Android has no trash for photos, so I left them alone. Delete them in your gallery app.',
        _ => 'Android did not let me do that. Nothing was deleted.',
      };

  static String _list(List<String> x) => x.length < 2 ? x.join() : '${x.sublist(0, x.length - 1).join(', ')} and ${x.last}';

  Future<Map<Object?, Object?>?> _call(String method, Object args) async {
    try {
      return await _channel.invokeMethod<Map<Object?, Object?>>(method, args);
    } on PlatformException {
      return null;
    } on MissingPluginException {
      return null;
    }
  }
}
