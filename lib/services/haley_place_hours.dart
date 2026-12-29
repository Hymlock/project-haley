import 'dart:convert';
import 'dart:math' as math;

import 'package:flutter/services.dart';
import 'package:flutter/widgets.dart';
import 'package:http/http.dart' as http;
import 'package:permission_handler/permission_handler.dart';

import 'haley_web_snippets.dart';
import 'haley_experience.dart';
import 'settings_service.dart';

final class _MapRefusal implements Exception {
  const _MapRefusal(this.reason);
  final String reason;
}

final class _MapAccess {
  _MapAccess() : epoch = SettingsService.instance.onlineTurn;
  final int epoch;

  Future<void> check() async {
    final settings = SettingsService.instance;
    await settings.reloadFlags();
    if (HaleyExperience.locked) {
      throw const _MapRefusal('Unlock your phone before I look that up.');
    }
    if (!settings.onlineAllowed || settings.localFirstPrivacyMode) {
      throw const _MapRefusal('Online features are off. I did not finish the map lookup.');
    }
    if (settings.onlineTurn != epoch) {
      throw const _MapRefusal('Online permissions changed. Ask me again for a new map lookup.');
    }
  }

  Future<T> guarded<T>(Future<T> Function() operation) async {
    await check();
    try {
      return await operation();
    } finally {
      await check();
    }
  }
}

/// "Is my nearest Walmart open?" while online: finds the nearest matching place and reads
/// its listed opening hours (owner, Dec 6: "it should default to the nearest location").
///
/// Places and hours come from OpenStreetMap (Nominatim search). Where "nearest" is measured
/// from, in order: a town said in the request, the home town Haley remembers, then the rough
/// area of the internet connection. Haley has no location permission, so she always says
/// which starting point she used. Nothing here runs unless Online features are on.
final class HaleyPlaceHours {
  HaleyPlaceHours({http.Client? client, DateTime Function()? clock})
      : _providedClient = client,
        _clock = clock ?? DateTime.now;

  static final HaleyPlaceHours instance = HaleyPlaceHours();

  final http.Client? _providedClient;
  // In-memory follow-ups must not initialize a transport.
  late final http.Client _client = _providedClient ?? http.Client();
  final DateTime Function() _clock;
  static const _agent = {'User-Agent': 'HaleyAssistant/1.0 (personal offline-first assistant)'};

  /// The place (and town, when one was said) in a live-fact hours query such as
  /// "nearest walmart hours near me" or "target in denver hours". Null when it is not one.
  static ({String place, String? town})? parse(String query) {
    var q = query.toLowerCase().replaceAll(RegExp(r"[^a-z0-9'& ]"), ' ').replaceAll(RegExp(r'\s+'), ' ').trim();
    if (!RegExp(r' hours(?: near me)?$').hasMatch(q)) return null;
    q = q.replaceFirst(RegExp(r' hours(?: near me)?$'), '').replaceFirst(RegExp(r' near me$'), '').trim();
    q = q.replaceFirst(RegExp(r'^(?:(?:my|the|a|our) )?(?:(?:nearest|closest|nearby|local|neighbou?rhood) )?'), '').trim();
    q = q.replaceFirst(RegExp(r"'s$"), '').trim();
    if (q.isEmpty) return null;
    final m = RegExp(r'^(.+?) (?:in|near) (.+)$').firstMatch(q);
    if (m != null) return (place: m.group(1)!.trim(), town: m.group(2)!.trim());
    return (place: q, town: null);
  }

  /// A cheap first look: could this be about a place at all? Deliberately loose; the
  /// on-phone model decides ([question], [read]). It only saves asking the model about
  /// requests that plainly have nothing to do with places.
  static bool maybePlace(String said) {
    final t = said.toLowerCase();
    if (t.length > 160) return false;
    // An order to the phone ("open the camera", "close that app", "call Sam") is not a question about a place.
    if (RegExp(r'^(?:please |hey haley |haley )*(?:open|close|launch|start|stop|turn|set|play|call|text|send|show|go to|switch)\b').hasMatch(t)) return false;
    return RegExp(r'\b(?:near|nearest|nearby|closest|close to|around here|in town|open|opens|close|closes|closed|hours|'
            r'address|located|location of|where is|where are|where can|where do|how far|directions|way to|'
            r'phone number|telephone|call the|is there an?|are there any|find an?|find the|find me)\b')
        .hasMatch(t);
  }

  /// What the on-phone model is asked about a request that [maybePlace] let through.
  static String question(String said) =>
      'Request: "$said"\n'
      'Is this asking about a real-world place or business someone could visit or phone (any kind: shop, '
      'restaurant, pharmacy, hospital, post office, bank, park, office), such as where it is, the nearest one, '
      'its hours, address, phone number, website or how far it is?\n'
      'If yes, reply with exactly one line: PLACE | <the name or kind of place, as few words as possible> | '
      '<the town or city if one was said, else none> | <one of: hours, address, phone, distance, website, where>\n'
      'If it is about anything else (a person, a contact, the phone itself, an app, a file, general knowledge), '
      'reply with exactly: NO';

  /// The model's reply to [question] as a place request, or null for NO or anything unclear.
  static ({String place, String? town, String want})? read(String reply) {
    for (final line in reply.split('\n')) {
      final parts = line.replaceAll('*', '').split('|').map((s) => s.trim()).toList();
      if (parts.length < 2 || parts.first.toUpperCase() != 'PLACE') continue;
      final place = parts[1].toLowerCase().replaceAll(RegExp(r"[^a-z0-9'& -]"), ' ').replaceAll(RegExp(r'\s+'), ' ').trim();
      if (place.isEmpty || place.length > 60 || place == 'none') return null;
      final town = parts.length > 2 ? parts[2].trim() : '';
      final want = parts.length > 3 ? parts[3].toLowerCase().trim() : 'where';
      return (
        place: place.replaceFirst(RegExp(r'^(?:the |a |an |my )?(?:nearest |closest |nearby |local )?'), ''),
        town: town.isEmpty || RegExp(r'^(?:none|n/a|not said|unknown|near me|here)$', caseSensitive: false).hasMatch(town) ? null : town,
        want: const {'hours', 'address', 'phone', 'distance', 'website', 'where'}.contains(want) ? want : 'where',
      );
    }
    return null;
  }

  /// The spoken answer, or null when this is not an hours question or nothing was found
  /// (the caller then falls back to its ordinary web search).
  /// One fresh fix from the phone. Asks Android for location the first time (only while
  /// Haley is on screen). Null when the owner declined, location is off, or no fix came.
  static Future<({double lat, double lon})?> phoneFix() async {
    try {
      if (!await Permission.location.isGranted) {
        if (WidgetsBinding.instance.lifecycleState != AppLifecycleState.resumed) return null;
        if (!(await Permission.location.request()).isGranted) return null;
      }
      final r = await const MethodChannel('com.local.haley/location').invokeMapMethod<String, Object?>('fix');
      if (r == null || r['status'] != 'ok') return null;
      final lat = (r['lat'] as num?)?.toDouble(), lon = (r['lon'] as num?)?.toDouble();
      return lat == null || lon == null ? null : (lat: lat, lon: lon);
    } on Object {
      return null;
    }
  }

  Future<String?> answer(String query,
      {String? homeTown, bool metric = false, Future<({double lat, double lon})?> Function()? locate}) async {
    final parsed = parse(query);
    if (parsed == null) return null;
    return answerFor((place: parsed.place, town: parsed.town, want: 'hours'), homeTown: homeTown, metric: metric, locate: locate);
  }

  /// The answer for a place request however it was worded: any kind of place, and the
  /// detail that was asked for (hours, address, phone, distance, website, or just where).
  /// Null when the map has nothing that matches.
  Future<String?> answerFor(({String place, String? town, String want}) asked,
      {String? homeTown, bool metric = false, Future<({double lat, double lon})?> Function()? locate}) async {
    try {
      await SettingsService.instance.reloadFlags();
      final access = _MapAccess();
      await access.check();
      ({double lat, double lon, String from})? origin;
      // Where "nearest" is measured from: a town that was said, else the phone's own
      // location, else the remembered home town, else the connection's rough area.
      var precise = false;
      if (asked.town == null && locate != null) {
        final here = await access.guarded(locate);
        if (here != null) {
          origin = (lat: here.lat, lon: here.lon, from: 'you');
          precise = true;
        }
      }
      final town = asked.town ?? homeTown;
      if (origin == null && town != null && town.trim().isNotEmpty) {
        final at = await _geocode(access, town);
        if (at != null) origin = (lat: at.lat, lon: at.lon, from: _title(town));
      }
      final guessed = origin == null;
      origin ??= await _roughArea(access);
      if (origin == null) {
        return 'I could not work out where you are. Ask again with the town, like '
            '"is the ${asked.place} in Denver open".';
      }
      // "The nearest town": a settlement is not a business listing. The map's own list of
      // settlements around the point answers it, leaving out the one the owner is in.
      if (settlementKind(asked.place) != null) {
        return _nearestSettlement(access, settlementKind(asked.place)!, origin, metric: metric);
      }
      final near = await _nearest(access, asked.place, origin.lat, origin.lon);
      if (near.isEmpty && asked.want == 'distance') {
        // A named destination can lie outside the local business search.
        final to = await _geocode(access, asked.place);
        if (to == null) return null;
        final km = _km(origin.lat, origin.lon, to.lat, to.lon);
        final distance = metric ? '${km.toStringAsFixed(1)} kilometers' : '${(km / 1.609344).toStringAsFixed(1)} miles';
        return '${_title(asked.place)} is $distance from ${origin.from} in a straight line.';
      }
      if (near.isEmpty) return null;
      // Nearest by road, not as the crow flies: mountains and rivers change the answer.
      var found = near.first;
      var far = _km(origin.lat, origin.lon, found.lat, found.lon);
      double? minutes;
      final roads = await _drive(access, origin.lat, origin.lon, near);
      if (roads != null) {
        var best = 0;
        for (var i = 1; i < roads.length; i++) {
          if (roads[i].minutes < roads[best].minutes) best = i;
        }
        found = near[best];
        far = roads[best].km;
        minutes = roads[best].minutes;
      }
      String amount(double km) => metric ? '${_round(km)} kilometers' : '${_round(km * 0.621371)} miles';
      final distance = minutes == null
          ? 'about ${amount(far)} away in a straight line'
          : 'about ${amount(far)} by road, around ${_driveTime(minutes)}';
      // The map has gaps: when its nearest match is some way off, a web search for the same
      // place in the owner's own town is checked too, and said first when it finds a listing.
      var closer = '';
      if (far > 8 && asked.town == null && !guessed) {
        final here = await _townAt(access, origin.lat, origin.lon);
        if (here != null && here.town.toLowerCase() != found.city.toLowerCase()) {
          final local = await access.guarded(() =>
              HaleyWebSnippets.instance.search('${asked.place} in ${here.town} ${here.state} address'));
          final street = HaleyWebSnippets.listingIn(local, asked.place, here.town);
          if (street != null) {
            final exact = HaleyWebSnippets.forListing(
              local, place: asked.place, town: here.town, address: street,
            );
            final localHours = HaleyWebSnippets.hours(exact);
            final phone = HaleyWebSnippets.phone(exact);
            closer = 'A web search lists ${_title(asked.place)} in ${here.town} at $street, which the map does not have, '
                'so that is probably your nearest'
                '${localHours == null ? '' : '; it gives the hours as ${_clockTime(localHours.$1)} to ${_clockTime(localHours.$2)}'}'
                '${phone == null ? '' : ', phone $phone'}. Going by the map alone: ';
          }
        }
      }
      // A second source: web search results for this store (the map can be out of date or bare).
      final snippets = await access.guarded(() => HaleyWebSnippets.instance
          .search('${found.name} ${found.number} ${found.road} ${found.city} hours phone'.replaceAll(RegExp(r'\s+'), ' ')));
      final sameNumber = HaleyWebSnippets.forListing(
        snippets, place: found.name, town: found.city, address: found.number,
      );
      // Correct a road only when snippets establish the same business,
      // town and number. Use a full street for phone/hours, not just a number.
      final webStreet = HaleyWebSnippets.street(sameNumber, found.number);
      if (webStreet != null) found = found.withRoad(webStreet);
      final address = [found.number, found.road].where((v) => v.trim().isNotEmpty).join(' ');
      final exact = found.number.trim().isEmpty || found.road.trim().isEmpty
          ? const <String>[]
          : HaleyWebSnippets.forListing(snippets, place: found.name, town: found.city, address: address);
      final webHours = HaleyWebSnippets.hours(exact);
      if ((found.phone ?? '').isEmpty) found = found.withPhone(HaleyWebSnippets.phone(exact));
      _last = (place: found, distance: distance, webHours: webHours, at: _clock());
      final where = [
        if (found.road.isNotEmpty) 'on ${found.road}',
        if (found.city.isNotEmpty) 'in ${found.city}',
      ].join(' ');
      // Asked by kind ("pharmacy"): say the kind, then which one it is.
      final byKind = !found.name.toLowerCase().contains(asked.place.split(' ').first);
      final what = byKind ? '${asked.place} to ${origin.from} is ${found.name},' : '${found.name} to ${origin.from} is';
      final start = !guessed
          ? '${closer}The nearest $what'
          : 'I could not get your location, so going by your internet connection, which looks like ${origin.from}, the nearest ${found.name}';
      final sb = StringBuffer('$start${guessed ? ' is' : ''} ${where.isEmpty ? '' : '$where, '}$distance. ');
      final detail = switch (asked.want) {
        'hours' || 'where' => hoursFrom(found.hours, webHours, _clock()),
        'distance' => '',
        _ => _detail(asked.want, _last!) ?? '',
      };
      sb.write(detail);
      if (!precise && asked.town == null && locate != null) {
        sb.write(' Allow precise location under Permissions and I will measure from where you are.');
      }
      return sb.toString().trim();
    } on _MapRefusal catch (ended) {
      return ended.reason;
    } on Object {
      return null;
    }
  }

  static String _driveTime(double minutes) {
    final m = (minutes / 5).round() * 5;
    if (m < 60) return '${m < 5 ? 5 : m} minutes';
    final h = m ~/ 60, rest = m % 60;
    return '$h hour${h == 1 ? '' : 's'}${rest == 0 ? '' : ' $rest minutes'}';
  }

  ({HaleyPlace place, String distance, (int, int)? webHours, DateTime at})? _last;

  static final _followUp = RegExp(
      r"\b(?:its|it's|it|their|they|that store|the store|that place|that one)\b|\bthere$"
      r"|^(?:and )?(?:what(?:'s| is| about) )?(?:the |a )?(?:address|phone number|telephone number|phone|number|website|hours)$"
      r"|^(?:and )?how far(?: away)?$");

  /// The hours sentence from both sources. When the map and the web disagree she says so
  /// rather than picking one; when neither has them she says which she checked.
  static String hoursFrom(String? mapHours, (int, int)? web, DateTime now) {
    final map = (mapHours ?? '').trim();
    if (web == null) {
      return map.isEmpty
          ? 'I checked the map listing and a web search, and neither gives its hours.'
          : describe(map, now);
    }
    final webDay = web.$1 == 0 && web.$2 == 1440
        ? 'open 24 hours'
        : 'open ${_clockTime(web.$1)} to ${_clockTime(web.$2)}';
    final webTable = web.$1 == 0 && web.$2 == 1440 ? '24/7' : 'Mo-Su ${_hhmm(web.$1)}-${_hhmm(web.$2)}';
    if (map.isEmpty) {
      return '${describe(webTable, now).replaceAll(', going by the map listing', '').replaceAll('It is listed as', 'It is')} '
          'That is from a web listing ($webDay); the map has no hours for it.';
    }
    final mapTable = _table(map);
    final mapAllDay = map == '24/7';
    final same = mapAllDay
        ? webTable == '24/7'
        : mapTable != null && mapTable[now.weekday - 1].length == 1 && mapTable[now.weekday - 1].first == web;
    if (same) return describe(map, now).replaceAll('the map listing', 'the map and a web listing');
    return 'The sources disagree: the map lists it as ${mapAllDay ? 'open 24 hours' : map}, and a web listing says $webDay. '
        'The web listing is usually newer, so check before a late trip.';
  }

  static String _hhmm(int minutes) {
    final m = minutes >= 1440 && minutes % 1440 == 0 ? 1440 : minutes % 1440;
    return '${(m ~/ 60).toString().padLeft(2, '0')}:${(m % 60).toString().padLeft(2, '0')}';
  }

  /// A follow-up about the place just found ("what is its telephone number", "what's the
  /// address", "how far is it", "when does it close"), for ten minutes after the answer.
  /// Null when [said] is not one, so it goes on to its ordinary route.
  String? followUp(String said) {
    final last = _last;
    if (last == null || _clock().difference(last.at) > const Duration(minutes: 10)) return null;
    final t = said.toLowerCase().replaceAll(RegExp(r"[^a-z0-9' ]"), ' ').replaceAll(RegExp(r'\s+'), ' ').trim();
    if (t.split(' ').length > 12 || !_followUp.hasMatch(t)) return null;
    return _detail(t, last);
  }

  /// One detail of a found place, picked by the words in [t] (or a bare detail name).
  String? _detail(String t, ({HaleyPlace place, String distance, (int, int)? webHours, DateTime at}) last) {
    final p = last.place;
    if (RegExp(r'\b(?:phone|telephone|number|call)\b').hasMatch(t)) {
      final phone = p.phone;
      return phone == null || phone.isEmpty
          ? 'The map listing for ${p.name} has no phone number.'
          : 'The listed number for ${p.name} is $phone.';
    }
    if (RegExp(r'\b(?:address|street|road|located|where)\b').hasMatch(t)) {
      final street = [p.number, p.road].where((s) => s.isNotEmpty).join(' ');
      final parts = [if (street.isNotEmpty) street, if (p.city.isNotEmpty) p.city];
      return parts.isEmpty ? 'The map listing for ${p.name} has no street address.' : '${p.name} is at ${parts.join(', ')}.';
    }
    if (RegExp(r'\b(?:how far|distance|how long|drive)\b').hasMatch(t)) return 'It is ${last.distance}.';
    if (RegExp(r'\b(?:website|web site|site|online)\b').hasMatch(t)) {
      final site = p.website;
      return site == null || site.isEmpty ? 'The map listing has no website for it.' : 'Its website is $site.';
    }
    if (RegExp(r'\b(?:open|close|closes|closed|hours|opens)\b').hasMatch(t)) return hoursFrom(p.hours, last.webHours, _clock());
    return null;
  }

  // ---------------------------------------------------------------------------
  // Opening hours ("Mo-Su 06:00-24:00", "24/7", "Mo-Fr 08:00-20:00; Sa 09:00-18:00; Su off")
  // ---------------------------------------------------------------------------

  static const _days = ['mo', 'tu', 'we', 'th', 'fr', 'sa', 'su'];

  /// One sentence about the listed hours at [now]. Never guesses: hours it can not read are
  /// read out as listed, and a place without hours says so.
  static String describe(String? hours, DateTime now) {
    final raw = (hours ?? '').trim();
    if (raw.isEmpty) return 'The map listing has no hours for it, so I can not say if it is open.';
    if (raw == '24/7') return 'It is listed as open 24 hours.';
    final table = _table(raw);
    if (table == null) return 'Its listed hours are $raw.';
    final today = now.weekday - 1;
    final minute = now.hour * 60 + now.minute;
    // Open now: today's ranges, or yesterday's that run past midnight.
    for (final (day, shift) in [(today, 0), ((today + 6) % 7, 1440)]) {
      for (final r in table[day]) {
        if (minute + shift >= r.$1 && minute + shift < r.$2) {
          final allDay = table.every((d) => d.length == 1 && d.first.$1 == 0 && d.first.$2 == 1440);
          if (allDay) return 'It is listed as open 24 hours.';
          return 'It is open now and closes at ${_clockTime(r.$2)}, going by the map listing.';
        }
      }
    }
    for (var ahead = 0; ahead < 7; ahead++) {
      final day = (today + ahead) % 7;
      final next = table[day].where((r) => ahead > 0 || r.$1 > minute).toList()..sort((a, b) => a.$1.compareTo(b.$1));
      if (next.isEmpty) continue;
      final when = ahead == 0
          ? 'today'
          : ahead == 1
              ? 'tomorrow'
              : 'on ${const ['Monday', 'Tuesday', 'Wednesday', 'Thursday', 'Friday', 'Saturday', 'Sunday'][day]}';
      return 'It is closed now and opens at ${_clockTime(next.first.$1)} $when, going by the map listing.';
    }
    return 'It is listed as closed all week.';
  }

  /// Seven lists (Monday first) of open ranges in minutes; an end past 1440 runs into the
  /// next day. Null when any part is not a form this reads.
  static List<List<(int, int)>>? _table(String raw) {
    final table = List.generate(7, (_) => <(int, int)>[]);
    for (final part in raw.toLowerCase().split(';')) {
      var rule = part.trim();
      if (rule.isEmpty) continue;
      if (rule.startsWith('ph') || rule.startsWith('sh')) continue; // public and school holidays
      var days = List.generate(7, (i) => i);
      final dm = RegExp(r'^((?:mo|tu|we|th|fr|sa|su)(?:\s*[-,]\s*(?:mo|tu|we|th|fr|sa|su|ph))*)\s*(.*)$').firstMatch(rule);
      if (dm != null) {
        days = [];
        for (final piece in dm.group(1)!.split(',')) {
          final ends = piece.trim().split('-').map((s) => _days.indexOf(s.trim())).toList();
          if (ends.any((e) => e < 0)) {
            if (piece.trim() == 'ph') continue;
            return null;
          }
          if (ends.length == 1) {
            days.add(ends.first);
          } else {
            for (var d = ends.first;; d = (d + 1) % 7) {
              days.add(d);
              if (d == ends.last) break;
            }
          }
        }
        rule = dm.group(2)!.trim();
      }
      final ranges = <(int, int)>[];
      if (rule != 'off' && rule != 'closed') {
        if (rule.isEmpty) return null;
        for (final t in rule.split(',')) {
          final tm = RegExp(r'^(\d\d?):(\d\d)\s*-\s*(\d\d?):(\d\d)$').firstMatch(t.trim());
          if (tm == null) return null;
          final from = int.parse(tm.group(1)!) * 60 + int.parse(tm.group(2)!);
          var to = int.parse(tm.group(3)!) * 60 + int.parse(tm.group(4)!);
          if (to <= from) to += 1440;
          ranges.add((from, to));
        }
      }
      // A later rule replaces an earlier one for the days it names.
      for (final d in days) {
        table[d] = List.of(ranges);
      }
    }
    return table;
  }

  static String _clockTime(int minutes) {
    final m = minutes % 1440;
    if (m == 0) return 'midnight';
    if (m == 720) return 'noon';
    final h = m ~/ 60, min = m % 60;
    final h12 = h % 12 == 0 ? 12 : h % 12;
    return '$h12${min == 0 ? '' : ':${min.toString().padLeft(2, '0')}'} ${h < 12 ? 'AM' : 'PM'}';
  }

  // ---------------------------------------------------------------------------
  // Lookups
  // ---------------------------------------------------------------------------

  Future<({double lat, double lon})?> _geocode(_MapAccess access, String town) async {
    final uri = Uri.https('nominatim.openstreetmap.org', '/search', {'q': town, 'format': 'jsonv2', 'limit': '1'});
    final r = await access.guarded(() => _client.get(uri, headers: _agent).timeout(const Duration(seconds: 6)));
    if (r.statusCode != 200) return null;
    final list = jsonDecode(r.body);
    if (list is! List || list.isEmpty) return null;
    final lat = double.tryParse('${list.first['lat']}'), lon = double.tryParse('${list.first['lon']}');
    return lat == null || lon == null ? null : (lat: lat, lon: lon);
  }

  /// The town and state at a point, from the map's reverse lookup.
  Future<({String town, String state})?> _townAt(_MapAccess access, double lat, double lon) async {
    try {
      final uri = Uri.https('nominatim.openstreetmap.org', '/reverse',
          {'lat': '$lat', 'lon': '$lon', 'format': 'jsonv2', 'zoom': '12', 'addressdetails': '1'});
      final r = await access.guarded(() => _client.get(uri, headers: _agent).timeout(const Duration(seconds: 6)));
      if (r.statusCode != 200) return null;
      final d = jsonDecode(r.body);
      final a = d is Map && d['address'] is Map ? d['address'] as Map : const {};
      final town = '${a['city'] ?? a['town'] ?? a['village'] ?? a['hamlet'] ?? a['municipality'] ?? ''}'.trim();
      return town.isEmpty ? null : (town: town, state: '${a['state'] ?? ''}'.trim());
    } on _MapRefusal {
      rethrow;
    } on Object {
      return null;
    }
  }

  /// 'town', 'city' or 'village' when [place] names a kind of settlement, else null.
  static String? settlementKind(String place) {
    final m = RegExp(r'^(?:other |next |neighbou?ring )?(town|city|village)s?$').firstMatch(place.trim().toLowerCase());
    return m?[1];
  }

  /// Picks the nearest settlement that is not the one at the origin. [found] is the map's
  /// list (name, lat, lon, kind); a city also counts when a town was asked for, and so on.
  static ({String name, double km})? pickSettlement(
      List<({String name, double lat, double lon, String kind})> found, double lat, double lon, String? here, String kind) {
    const rank = {'village': 0, 'town': 1, 'city': 2};
    ({String name, double km})? best;
    for (final f in found) {
      if ((rank[f.kind] ?? -1) < (rank[kind] ?? 1)) continue;
      if (here != null && f.name.toLowerCase() == here.toLowerCase()) continue;
      final km = _km(lat, lon, f.lat, f.lon);
      if (km < 1.5 && here == null) continue; // standing in it
      if (best == null || km < best.km) best = (name: f.name, km: km);
    }
    return best;
  }

  Future<String?> _nearestSettlement(_MapAccess access, String kind, ({double lat, double lon, String from}) origin, {bool metric = false}) async {
    final here = await _townAt(access, origin.lat, origin.lon);
    final query = '[out:json][timeout:10];node(around:60000,${origin.lat},${origin.lon})[place~"^(village|town|city)\$"][name];out 60;';
    final found = <({String name, double lat, double lon, String kind})>[];
    try {
      final r = await access.guarded(() => _client
          .post(Uri.https('overpass-api.de', '/api/interpreter'), headers: _agent, body: {'data': query})
          .timeout(const Duration(seconds: 12)));
      if (r.statusCode != 200) return null;
      final d = jsonDecode(utf8.decode(r.bodyBytes));
      for (final e in (d is Map && d['elements'] is List ? d['elements'] as List : const [])) {
        if (e is! Map || e['tags'] is! Map) continue;
        final lat = (e['lat'] as num?)?.toDouble(), lon = (e['lon'] as num?)?.toDouble();
        if (lat == null || lon == null) continue;
        found.add((name: '${e['tags']['name']}', lat: lat, lon: lon, kind: '${e['tags']['place']}'));
      }
    } on _MapRefusal {
      rethrow;
    } on Object {
      return null;
    }
    final best = pickSettlement(found, origin.lat, origin.lon, here?.town, kind);
    if (best == null) return null;
    final far = metric ? '${_round(best.km)} kilometres' : '${_round(best.km * 0.621371)} miles';
    final from = here == null ? '' : 'You are in ${here.town}. ';
    return '${from}The nearest other $kind on the map is ${best.name}, about $far away in a straight line.';
  }

  /// The rough area of the internet connection (city level). No permission involved.
  Future<({double lat, double lon, String from})?> _roughArea(_MapAccess access) async {
    for (final url in const ['https://ipwho.is/', 'https://get.geojs.io/v1/ip/geo.json']) {
      try {
        final r = await access.guarded(() => _client.get(Uri.parse(url)).timeout(const Duration(seconds: 5)));
        if (r.statusCode != 200) continue;
        final d = jsonDecode(r.body);
        if (d is! Map) continue;
        final lat = double.tryParse('${d['latitude']}'), lon = double.tryParse('${d['longitude']}');
        final city = '${d['city'] ?? ''}'.trim();
        if (lat == null || lon == null) continue;
        return (lat: lat, lon: lon, from: city.isEmpty ? 'your area' : city);
      } on _MapRefusal {
        rethrow;
      } on Object {
        continue;
      }
    }
    return null;
  }

  /// Up to six matching places, nearest first in a straight line.
  Future<List<HaleyPlace>> _nearest(_MapAccess access, String place, double lat, double lon) async {
    // About 80 km each way; a second, wider look when the first finds nothing.
    for (final span in const [0.75, 2.0]) {
      final uri = Uri.https('nominatim.openstreetmap.org', '/search', {
        'q': place,
        'format': 'jsonv2',
        'limit': '40',
        'extratags': '1',
        'addressdetails': '1',
        'bounded': '1',
        'viewbox': '${lon - span},${lat + span},${lon + span},${lat - span}',
      });
      final r = await access.guarded(() => _client.get(uri, headers: _agent).timeout(const Duration(seconds: 8)));
      if (r.statusCode != 200) return const [];
      final list = jsonDecode(r.body);
      if (list is! List) return const [];
      final first = place.split(' ').first;
      final found = <(double, HaleyPlace)>[];
      for (final e in list) {
        if (e is! Map) continue;
        final name = '${e['name'] ?? ''}'.trim();
        // A match by name ("walmart") or by what the map says it is ("pharmacy", "post office").
        final kind = '${e['type'] ?? ''}'.toLowerCase().replaceAll('_', ' ');
        final plain = place.endsWith('s') ? place.substring(0, place.length - 1) : place;
        final isKind = kind.isNotEmpty && (kind == place || kind == plain);
        if (name.isEmpty || (!isKind && !name.toLowerCase().contains(first))) continue;
        // "Walmart" means the store, not its pharmacy or fuel station, unless that was asked for.
        final side = RegExp(r'\b(?:pharmacy|vision|optical|auto|tire|fuel|gas|liquor|photo|garden|pickup|atm|cafe|starbucks)\b');
        if (side.hasMatch(name.toLowerCase()) && !side.hasMatch(place)) continue;
        final la = double.tryParse('${e['lat']}'), lo = double.tryParse('${e['lon']}');
        if (la == null || lo == null) continue;
        final tagged = e['extratags'] is Map && (e['extratags'] as Map)['opening_hours'] != null;
        // A listing without hours counts as 5 km farther, so a close one with hours wins.
        final far = _km(lat, lon, la, lo) + (tagged ? 0 : 5);
        final address = e['address'] is Map ? e['address'] as Map : const {};
        final tags = e['extratags'] is Map ? e['extratags'] as Map : const {};
        found.add((
          far,
          HaleyPlace(
            name: name,
            number: '${address['house_number'] ?? ''}'.trim(),
            road: '${address['road'] ?? ''}'.trim(),
            city: '${address['city'] ?? address['town'] ?? address['village'] ?? address['suburb'] ?? ''}'.trim(),
            lat: la,
            lon: lo,
            hours: tags['opening_hours']?.toString(),
            phone: (tags['phone'] ?? tags['contact:phone'])?.toString(),
            website: (tags['website'] ?? tags['contact:website'])?.toString(),
          ),
        ));
      }
      if (found.isNotEmpty) {
        found.sort((a, b) => a.$1.compareTo(b.$1));
        // The map often holds one store twice (the building and the shop); keep one entry
        // for each spot, with whatever either listing knows.
        final spots = <HaleyPlace>[];
        for (final f in found) {
          final at = spots.indexWhere((s) => _km(s.lat, s.lon, f.$2.lat, f.$2.lon) < 0.5);
          if (at < 0) {
            spots.add(f.$2);
          } else {
            spots[at] = spots[at].filledFrom(f.$2);
          }
        }
        return spots.take(6).toList();
      }
      await Future<void>.delayed(const Duration(seconds: 1)); // the map service asks for one request a second
    }
    return const [];
  }

  /// Driving distance (km) and time (minutes) from the start to each place, in order, from
  /// the public OSRM router. Null when it can not be reached; the caller then uses straight lines.
  Future<List<({double km, double minutes})>?> _drive(_MapAccess access, double lat, double lon, List<HaleyPlace> places) async {
    try {
      final points = ['$lon,$lat', for (final p in places) '${p.lon},${p.lat}'].join(';');
      final uri = Uri.parse(
          'https://router.project-osrm.org/table/v1/driving/$points?sources=0&annotations=distance,duration');
      final r = await access.guarded(() => _client.get(uri, headers: _agent).timeout(const Duration(seconds: 8)));
      if (r.statusCode != 200) return null;
      final d = jsonDecode(r.body);
      if (d is! Map || d['code'] != 'Ok') return null;
      final km = (d['distances'] as List).first as List, sec = (d['durations'] as List).first as List;
      final out = <({double km, double minutes})>[];
      for (var i = 1; i <= places.length; i++) {
        if (km[i] == null || sec[i] == null) return null;
        out.add((km: (km[i] as num) / 1000, minutes: (sec[i] as num) / 60));
      }
      return out;
    } on _MapRefusal {
      rethrow;
    } on Object {
      return null;
    }
  }

  static double _km(double lat1, double lon1, double lat2, double lon2) {
    const rad = math.pi / 180;
    final a = math.pow(math.sin((lat2 - lat1) * rad / 2), 2) +
        math.cos(lat1 * rad) * math.cos(lat2 * rad) * math.pow(math.sin((lon2 - lon1) * rad / 2), 2);
    return 12742 * math.asin(math.sqrt(a));
  }

  static String _round(double v) => v < 10 ? v.toStringAsFixed(1).replaceFirst(RegExp(r'\.0$'), '') : v.round().toString();

  static String _title(String s) =>
      s.split(' ').where((w) => w.isNotEmpty).map((w) => w[0].toUpperCase() + w.substring(1)).join(' ');
}

/// One place from the map listing.
final class HaleyPlace {
  const HaleyPlace({
    required this.name,
    required this.number,
    required this.road,
    required this.city,
    required this.lat,
    required this.lon,
    this.hours,
    this.phone,
    this.website,
  });
  final String name, number, road, city;
  final double lat, lon;
  final String? hours, phone, website;

  static bool _has(String? s) => s != null && s.isNotEmpty;

  /// This place with the gaps filled from another listing of the same spot.
  HaleyPlace withRoad(String street) =>
      HaleyPlace(name: name, number: number, road: street, city: city, lat: lat, lon: lon, hours: hours, phone: phone, website: website);

  HaleyPlace filledFrom(HaleyPlace o) => HaleyPlace(
        name: name.length >= o.name.length ? name : o.name,
        number: number.isNotEmpty ? number : o.number,
        road: road.isNotEmpty ? road : o.road,
        city: city.isNotEmpty ? city : o.city,
        lat: lat,
        lon: lon,
        hours: _has(hours) ? hours : o.hours,
        phone: _has(phone) ? phone : o.phone,
        website: _has(website) ? website : o.website,
      );

  HaleyPlace withPhone(String? found) => found == null
      ? this
      : HaleyPlace(name: name, number: number, road: road, city: city, lat: lat, lon: lon, hours: hours, phone: found, website: website);
}
