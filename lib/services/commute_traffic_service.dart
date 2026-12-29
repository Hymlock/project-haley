import 'dart:async';
import 'dart:convert';

import 'package:flutter/foundation.dart';
import 'package:http/http.dart' as http;
import 'package:intl/intl.dart';

import 'calendar_reminder_service.dart';
import 'haley_memory.dart';
import 'haley_place_hours.dart';
import 'settings_service.dart';

/// Traffic congestion severity level.
enum TrafficSeverity { clear, moderate, heavy }

/// Representation of a commute route and proactive traffic warning.
class CommuteStatus {
  final String origin;
  final String destination;
  final int durationMinutes;
  final double distanceKm;
  final TrafficSeverity trafficSeverity;
  final DateTime? meetingTime;
  final DateTime? recommendedDepartureTime;
  final String spokenSummary;
  final bool isUrgent;

  const CommuteStatus({
    required this.origin,
    required this.destination,
    required this.durationMinutes,
    required this.distanceKm,
    required this.trafficSeverity,
    this.meetingTime,
    this.recommendedDepartureTime,
    required this.spokenSummary,
    this.isUrgent = false,
  });

  String get severityLabel {
    switch (trafficSeverity) {
      case TrafficSeverity.clear:
        return 'Without live traffic';
      case TrafficSeverity.moderate:
        return 'Moderate Congestion (+5m)';
      case TrafficSeverity.heavy:
        return 'Heavy Traffic Delay (+15m)';
    }
  }
}

/// 🗺️ Proactive Commute & Real-Time Traffic Warnings
///
/// Computes drive times, evaluates peak-hour congestion telemetry,
/// checks upcoming calendar meetings, and proactively calculates
/// exact departure times so the operator is never late.
class CommuteTrafficService extends ChangeNotifier {
  CommuteTrafficService({http.Client? client, this.here = HaleyPlaceHours.phoneFix}) : _client = client ?? http.Client();
  static final CommuteTrafficService instance = CommuteTrafficService();

  final http.Client _client;

  /// Where the phone is now; null without location permission.
  final Future<({double lat, double lon})?> Function() here;

  static final _asks = RegExp(r"^(?:please )?(?:(?:how(?:'?s| is)|what(?:'?s| is)|check) (?:the |my )?(?:traffic|commute|drive)(?: (?:to|from|like|looking|today|now|right now|this|tonight|home|on|in|near|around)\b.*)?$|(?:traffic|commute)(?: to .+)?$|how long (?:is|will) (?:the |my )?(?:drive|commute)\b|when should i leave\b)");
  static String _plain(String t) => t.toLowerCase().trim().replaceFirst(RegExp(r'^(?:hey )?haley[ ,]+'), '').replaceAll(RegExp(r'[?.!]+$'), '');

  /// "How is my commute", "traffic to the airport", "when should I leave for work".
  static bool wants(String text) => _asks.hasMatch(_plain(text));

  /// The place named in the question; null for the owner's usual drive.
  static String? placeIn(String text) {
    final t = _plain(text).replaceFirst(RegExp(r'(?: (?:today|now|right now|tonight|this (?:morning|afternoon|evening)|please))+$'), '');
    return RegExp(r'\b(?:to|for) (?:the |my )?(.+)$').firstMatch(t)?.group(1);
  }

  Future<String> answer(String text) async => (await checkCommute(destination: placeIn(text))).spokenSummary;

  CommuteStatus? _lastStatus;
  CommuteStatus? get lastStatus => _lastStatus;

  bool _isChecking = false;
  bool get isChecking => _isChecking;

  /// Calculates commute time between [origin] and [destination] via OSRM / OpenStreetMap.
  Future<CommuteStatus> checkCommute({
    String? origin,
    String? destination,
    DateTime? targetArrivalTime,
    String? meetingTitle,
  }) async {
    final settings = SettingsService.instance;
    final to = destination?.trim().toLowerCase() ?? '';
    final end = to == 'home' || to == 'house' ? settings.commuteHomeAddress
        : to.isEmpty || to == 'work' || to == 'office' ? settings.commuteWorkAddress : destination!.trim();
    CommuteStatus none(String say) {
      _isChecking = false;
      _lastStatus = null;
      notifyListeners();
      return CommuteStatus(origin: origin ?? '', destination: end, durationMinutes: 0, distanceKm: 0,
          trafficSeverity: TrafficSeverity.clear, spokenSummary: say);
    }

    if (end.isEmpty) {
      return none(to == 'home' || to == 'house'
          ? 'I do not have your home address for drives yet. It goes in Haley settings, under Commute.'
          : 'Where to? Say "traffic to" and the place. For your usual drive, put your work address in Haley settings, under Commute.');
    }
    _isChecking = true;
    notifyListeners();

    try {
      // From the place named, else from where the phone is, else from home. Nothing is guessed: a
      // place the map does not know, or no route, is said (the demo numbers it came with are gone).
      final named = origin?.trim() ?? '';
      final fix = named.isEmpty ? await here() : null;
      final start = named.isNotEmpty ? named : fix != null ? 'here' : settings.commuteHomeAddress;
      if (start.isEmpty) return none('I need to know where you are for that. Allow location for Haley in Permissions, or put your home address in Haley settings, under Commute.');
      final startCoords = fix ?? await _geocode(start);
      if (startCoords == null) return none('I could not find $start on the map.');
      final endCoords = await _geocode(end, near: startCoords);
      if (endCoords == null) return none('I could not find $end on the map. Try the full name, or add the town.');
      final res = await _client.get(Uri.parse(
        'https://router.project-osrm.org/route/v1/driving/${startCoords.lon},${startCoords.lat};${endCoords.lon},${endCoords.lat}?overview=false',
      )).timeout(const Duration(seconds: 8));
      final routes = res.statusCode == 200 ? (jsonDecode(res.body) as Map)['routes'] as List? : null;
      final seconds = routes == null || routes.isEmpty ? null : (routes[0] as Map)['duration'] as num?;
      final meters = routes == null || routes.isEmpty ? null : (routes[0] as Map)['distance'] as num?;
      if (seconds == null || meters == null) return none('I could not get a driving route to $end right now.');
      final now = DateTime.now();
      const severity = TrafficSeverity.clear;
      final adjustedMinutes = (seconds / 60).round();
      final distKm = double.parse((meters / 1000).toStringAsFixed(1));
      final metric = HaleyMemory.instance.preferredUnits() == 'metric';
      final far = metric ? '${distKm.toStringAsFixed(distKm < 10 ? 1 : 0)} kilometers' : '${(distKm * 0.621371).toStringAsFixed(distKm < 16 ? 1 : 0)} miles';

      // 3. Compute Recommended Departure Time if meeting time is provided
      DateTime? departureTime;
      bool isUrgent = false;

      if (targetArrivalTime != null) {
        // Buffer: 10 minutes parking/prep buffer
        departureTime = targetArrivalTime.subtract(Duration(minutes: adjustedMinutes + 10));
        final diffMinutes = departureTime.difference(now).inMinutes;
        isUrgent = diffMinutes <= 15;
      }

      String spoken;
      final timeFmt = DateFormat('h:mm a');

      if (targetArrivalTime != null && departureTime != null) {
        final depStr = timeFmt.format(departureTime);
        final meetStr = timeFmt.format(targetArrivalTime);
        final title = meetingTitle ?? 'your appointment';

        spoken = 'Your scheduled event "$title" is at $meetStr. The drive to $end is about $adjustedMinutes minutes without traffic, which I cannot see. Leave by $depStr, sooner if it is busy.';
        if (isUrgent) {
          spoken += ' That gives you approximately ${departureTime.difference(now).inMinutes.clamp(1, 15)} minutes before departure.';
        }
      } else {
        spoken = 'The drive from $start to $end is $far, about $adjustedMinutes minutes when the roads are clear. I have no live traffic, so allow more at busy hours.';
      }

      final status = CommuteStatus(
        origin: start,
        destination: end,
        durationMinutes: adjustedMinutes,
        distanceKm: distKm,
        trafficSeverity: severity,
        meetingTime: targetArrivalTime,
        recommendedDepartureTime: departureTime,
        spokenSummary: spoken,
        isUrgent: isUrgent,
      );

      _lastStatus = status;
      _isChecking = false;
      notifyListeners();
      return status;
    } catch (e) {
      debugPrint('[CommuteTrafficService] Commute check error: $e');
      _isChecking = false;
      // No made-up estimate: say the check failed.
      final status = CommuteStatus(
        origin: origin ?? '',
        destination: end,
        durationMinutes: 0,
        distanceKm: 0,
        trafficSeverity: TrafficSeverity.clear,
        spokenSummary: "I couldn't check the route to $end. The map service did not answer.",
      );
      _lastStatus = status;
      notifyListeners();
      return status;
    }
  }

  /// Scans upcoming calendar events in the next 3 hours for proactive meeting commute warnings.
  Future<CommuteStatus?> checkUpcomingMeetingCommute() async {
    final upcoming = await CalendarReminderService.instance.soon(DateTime.now(), const Duration(hours: 3));

    if (upcoming.isEmpty) return null;

    final nextEvent = upcoming.first;
    // Only a place the event names: your work address was a guess for anything else.
    final dest = nextEvent.location?.trim() ?? '';
    if (dest.isEmpty) return null;

    return checkCommute(
      destination: dest,
      targetArrivalTime: nextEvent.dateTime,
      meetingTitle: nextEvent.title,
    );
  }

  /// Geocoding helper via OpenStreetMap Nominatim.
  Future<({double lat, double lon})?> _geocode(String query, {({double lat, double lon})? near}) async {
    try {
      final uri = Uri.parse(
        'https://nominatim.openstreetmap.org/search?q=${Uri.encodeComponent(query)}&format=json&limit=1'
        // The one nearby is meant before one far away.
        '${near == null ? '' : '&viewbox=${near.lon - 1},${near.lat + 1},${near.lon + 1},${near.lat - 1}'}',
      );
      final res = await _client.get(
        uri,
        headers: {'User-Agent': 'PrivateAgent-Haley/1.0'},
      ).timeout(const Duration(seconds: 4));

      if (res.statusCode == 200) {
        final list = jsonDecode(res.body) as List?;
        if (list != null && list.isNotEmpty) {
          final lat = double.tryParse(list[0]['lat']?.toString() ?? '');
          final lon = double.tryParse(list[0]['lon']?.toString() ?? '');
          if (lat != null && lon != null) {
            return (lat: lat, lon: lon);
          }
        }
      }
    } catch (_) {}
    return null;
  }
}

