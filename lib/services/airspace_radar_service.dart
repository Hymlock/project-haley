import 'dart:async';
import 'dart:convert';
import 'dart:math';
import 'package:flutter/foundation.dart';
import 'package:http/http.dart' as http;

import 'haley_place_hours.dart';
import 'haley_experience.dart';
import 'settings_service.dart';

final class _RadarConsentEnded implements Exception {
  const _RadarConsentEnded(this.reason);
  final String reason;
}

/// Aircraft telemetry blip detected in overhead airspace.
class OverheadAircraft {
  final String callsign;
  final String originCountry;
  final double altitudeFeet;
  final double velocityKnots;
  final double headingDegrees;
  final double distanceMiles;
  final bool isDescending;
  final bool isClimbing;

  OverheadAircraft({
    required this.callsign,
    required this.originCountry,
    required this.altitudeFeet,
    required this.velocityKnots,
    required this.headingDegrees,
    required this.distanceMiles,
    this.isDescending = false,
    this.isClimbing = false,
  });

  String get compassDirection {
    const directions = ['N', 'NE', 'E', 'SE', 'S', 'SW', 'W', 'NW'];
    final idx = ((headingDegrees + 22.5) % 360 / 45).floor();
    return directions[idx];
  }
}

/// Satellite orbital pass telemetry.
class SatellitePass {
  final String name;
  final double latitude;
  final double longitude;
  final double altitudeKm;
  final double distanceFromUserKm;

  SatellitePass({
    required this.name,
    required this.latitude,
    required this.longitude,
    required this.altitudeKm,
    required this.distanceFromUserKm,
  });
}

/// 📡 Overhead Airspace & Satellite Radar Service ("Jarvis, what's flying above me?")
///
/// Integrates live ADS-B flight feeds from OpenSky Network and ISS orbital vectors.
/// Resolves flights passing directly above the user's location with altitude, speed, and trajectory.
class AirspaceRadarService extends ChangeNotifier {
  AirspaceRadarService({http.Client? client, this.here = HaleyPlaceHours.phoneFix}) : _client = client ?? http.Client();
  static final AirspaceRadarService instance = AirspaceRadarService();

  final http.Client _client;
  final Future<({double lat, double lon})?> Function() here;

  static bool wants(String text) => RegExp(r"\b(?:airspace|(?:plane|aircraft|flight) radar|(?:planes?|flights?|aircraft) (?:is |are )?(?:above|overhead|near|over)|overhead (?:flights?|planes?)|what(?:'?s| is) flying|flying (?:above|over) (?:me|us)|where is the (?:iss|space station))\b").hasMatch(text.toLowerCase());

  /// The phone's place was not available: nothing was scanned (it used to scan New Delhi).
  bool noPlace = false;

  List<OverheadAircraft> _nearbyFlights = [];
  SatellitePass? _issPass;

  /// True when the last scan could not reach the flight feed (nothing is invented).
  bool _scanFailed = false;
  bool get scanFailed => _scanFailed;
  bool _isScanning = false;
  DateTime? _lastScanTime;

  List<OverheadAircraft> get nearbyFlights => List.unmodifiable(_nearbyFlights);
  SatellitePass? get issPass => _issPass;
  bool get isScanning => _isScanning;
  DateTime? get lastScanTime => _lastScanTime;

  Future<List<OverheadAircraft>>? _inFlight;
  String? _refusal;

  String? get scanProblem => _refusal ??
      (noPlace ? 'Location is unavailable.' : _scanFailed ? 'The flight service did not answer.' : null);

  static Future<void> _requireOnline(int epoch) async {
    final settings = SettingsService.instance;
    await settings.reloadFlags();
    if (HaleyExperience.locked) {
      throw const _RadarConsentEnded('Unlock your phone before checking the radar.');
    }
    if (!settings.onlineAllowed || settings.localFirstPrivacyMode) {
      throw const _RadarConsentEnded('Online features are off. Radar needs a live connection.');
    }
    if (settings.onlineTurn != epoch) {
      throw const _RadarConsentEnded('Online permissions changed. Ask again for a new radar scan.');
    }
  }

  /// The foreground dialog and spoken report share a single lookup.
  Future<List<OverheadAircraft>> scanAirspace() =>
      _inFlight ??= _scanAirspace().whenComplete(() { _inFlight = null; });

  Future<List<OverheadAircraft>> _scanAirspace() async {
    await SettingsService.instance.reloadFlags();
    final epoch = SettingsService.instance.onlineTurn;
    _isScanning = true;
    _scanFailed = false;
    noPlace = false;
    _nearbyFlights = [];
    _issPass = null;
    _refusal = null;
    _lastScanTime = null;
    notifyListeners();
    try {
      await _requireOnline(epoch);
      final fix = await here();
      await _requireOnline(epoch);
      noPlace = fix == null;
      if (fix == null) return _nearbyFlights;
      final (:lat, :lon) = fix;
      // 1. Fetch live flights from OpenSky Network in +/- 0.6 degree bounding box (~40 miles)
      final lamin = lat - 0.6;
      final lamax = lat + 0.6;
      final lomin = lon - 0.6;
      final lomax = lon + 0.6;

      final url = Uri.parse(
        'https://opensky-network.org/api/states/all?lamin=$lamin&lamax=$lamax&lomin=$lomin&lomax=$lomax',
      );

      final response = await _client.get(url).timeout(const Duration(seconds: 5));
      await _requireOnline(epoch);
      _scanFailed = response.statusCode != 200;
      if (response.statusCode == 200) {
        final data = jsonDecode(response.body);
        final states = data['states'] as List?;
        if (states != null && states.isNotEmpty) {
          _nearbyFlights = [
            // Only what the feed really knows: in the air, with a place, a height and a speed.
            for (final st in states)
              if (st[8] != true && st[5] != null && st[6] != null && st[7] != null && st[9] != null) st,
          ].map((st) {
            final callsign = (st[1] ?? 'UNKNOWN').toString().trim();
            final origin = (st[2] ?? 'International').toString();
            final altMeters = (st[7] as num?)?.toDouble() ?? 10000.0;
            final velMps = (st[9] as num?)?.toDouble() ?? 220.0;
            final heading = (st[10] as num?)?.toDouble() ?? 90.0;
            final vertRate = (st[11] as num?)?.toDouble() ?? 0.0;

            final altFt = altMeters * 3.28084;
            final velKnots = velMps * 1.94384;
            final fLat = (st[6] as num?)?.toDouble() ?? lat;
            final fLon = (st[5] as num?)?.toDouble() ?? lon;
            final dist = _approxDistanceMiles(lat, lon, fLat, fLon);

            return OverheadAircraft(
              callsign: callsign.isEmpty ? 'CIVILIAN-AIR' : callsign,
              originCountry: origin,
              altitudeFeet: altFt,
              velocityKnots: velKnots,
              headingDegrees: heading,
              distanceMiles: dist,
              isDescending: vertRate < -1.0,
              isClimbing: vertRate > 1.0,
            );
          }).toList()
            ..sort((a, b) => a.distanceMiles.compareTo(b.distanceMiles));
        }
      }
      // A new provider only starts if the same Online approval is still live.
      await _requireOnline(epoch);
      await _queryIssPosition(epoch, lat, lon);
      _lastScanTime = DateTime.now();
    } on _RadarConsentEnded catch (ended) {
      _refusal = ended.reason;
      _nearbyFlights = [];
      _issPass = null;
    } catch (_) {
      // No made-up aircraft: an unreachable feed is reported as a failed scan.
      _nearbyFlights = [];
      _issPass = null;
      _scanFailed = true;
    } finally {
      _isScanning = false;
      notifyListeners();
    }
    return _nearbyFlights;
  }

  Future<void> _queryIssPosition(int epoch, double userLat, double userLon) async {
    try {
      final res = await _client
          .get(Uri.parse('http://api.open-notify.org/iss-now.json'))
          .timeout(const Duration(seconds: 4));
      await _requireOnline(epoch);
      if (res.statusCode == 200) {
        final d = jsonDecode(res.body);
        final pos = d['iss_position'];
        final issLat = double.parse(pos['latitude'].toString());
        final issLon = double.parse(pos['longitude'].toString());
        final dist = _approxDistanceMiles(userLat, userLon, issLat, issLon) * 1.60934;

        _issPass = SatellitePass(
          name: 'International Space Station (ISS)',
          latitude: issLat,
          longitude: issLon,
          altitudeKm: 420.0,
          distanceFromUserKm: dist,
        );
      }
    } on _RadarConsentEnded {
      rethrow;
    } catch (_) {
      _issPass = null;
    }
  }

  double _approxDistanceMiles(double lat1, double lon1, double lat2, double lon2) {
    final dLat = (lat2 - lat1) * 69.0;
    final dLon = (lon2 - lon1) * 54.6;
    return sqrt(dLat * dLat + dLon * dLon);
  }

  /// Spoken natural telemetry summary for J.A.R.V.I.S.
  Future<String> getSpokenAirspaceReport() async {
    await scanAirspace();
    if (_refusal case final reason?) return reason;
    if (noPlace) return 'I need to know where you are for that. Allow location for Haley in Permissions.';
    final count = _nearbyFlights.length;
    if (_scanFailed) {
      return "I couldn't look up planes: the flight service did not answer.";
    }
    if (count == 0) {
      return 'I see no planes within about 40 miles of you right now.';
    }

    final closest = _nearbyFlights.reduce((a, b) => a.distanceMiles < b.distanceMiles ? a : b);
    final altStr = (closest.altitudeFeet.toInt()).toString();
    final speedStr = (closest.velocityKnots.toInt()).toString();
    final distStr = closest.distanceMiles.toStringAsFixed(1);

    final sb = StringBuffer();
    sb.write('$count ${count == 1 ? 'plane is' : 'planes are'} within about 40 miles of you. ');
    sb.write('The closest is ${closest.callsign} from ${closest.originCountry}, ');
    sb.write('$distStr miles away at $altStr feet, heading ${closest.compassDirection} at $speedStr knots. ');

    if (_issPass != null) {
      final issDist = _issPass!.distanceFromUserKm.toInt();
      sb.write('The International Space Station is currently $issDist kilometers away at 420 kilometers altitude.');
    }

    return sb.toString();
  }
}

