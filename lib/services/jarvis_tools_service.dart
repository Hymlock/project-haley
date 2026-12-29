import 'dart:async';
import 'dart:convert';

import 'package:flutter/services.dart';
import 'package:http/http.dart' as http;
import 'haley_public_net.dart';
import 'haley_web_snippets.dart';
import 'package:intl/intl.dart';

import 'ai_service.dart';
import 'app_launcher_service.dart';
import 'app_usage_service.dart';
import 'haley_web_pages.dart';
import 'haley_screen_help.dart';
import 'haley_experience.dart';
import 'screen_automation_service.dart';
import 'sentry_service.dart';
import 'sound_radar_service.dart';
import 'system_control_service.dart';
import 'system_diagnostics_service.dart';
import 'haley_lookups.dart';
import 'haley_memory.dart';
import 'settings_service.dart';

/// Real-time tools powering the J.A.R.V.I.S. intelligence core:
/// - Real-Time Breaking News (Google News Live RSS Feed)
/// - Live Web Search (DuckDuckGo & Wikipedia APIs)
/// - Real-Time Weather (wttr.in)
/// - Self-Evolving Workflows (Hermes Engine)
/// - Hardware Telemetry (Battery, Flashlight/Torch, Volume, Brightness)
/// - Temporal Computations (Exact Local & World Times)
/// - App Launching & Contact Dialer
class JarvisToolsService {
  JarvisToolsService._({http.Client? client, bool Function()? onlineAllowed})
      : _client = client ?? http.Client(),
        _pagesClient = client,
        _onlineAllowed = onlineAllowed ?? (() => SettingsService.instance.onlineAllowed && !SettingsService.instance.localFirstPrivacyMode);

  factory JarvisToolsService.forWebTest(http.Client client, bool Function() onlineAllowed) =>
      JarvisToolsService._(client: client, onlineAllowed: onlineAllowed);
  static final JarvisToolsService instance = JarvisToolsService._();

  static const MethodChannel _channel =
      MethodChannel('com.privateagent/accessibility');

  final http.Client _client;

  /// A test's own client for reading pages; otherwise one that reaches only the public internet.
  final http.Client? _pagesClient;
  final bool Function() _onlineAllowed;

  bool _lookupAllowed(int epoch) => !HaleyExperience.locked &&
      _onlineAllowed() && SettingsService.instance.onlineTurn == epoch;

  Future<bool> _lookupCurrent(int epoch) async {
    await SettingsService.instance.reloadFlags();
    return _lookupAllowed(epoch);
  }

  static const webOff = 'Online features are off. I didn’t search the web.';
  static const webServicesOff = 'Every search service is off in Connected accounts. I didn’t search the web.';
  static const webEmpty = 'The search services replied, but I didn’t find a clear result.';
  static const webProviderError = 'The search services replied with errors, so I couldn’t verify an answer.';
  static const webNoResponse = 'I couldn’t get a response from the search services.';
  static bool webStatusOnly(String value) =>
      const {webOff, webServicesOff, webEmpty, webProviderError, webNoResponse}.contains(value);

  // ------------------------------------------------------------------
  // 1. Live Breaking News (Google News & Bing News Multi-Feed)
  // ------------------------------------------------------------------

  /// Fetches real-time live breaking news headlines across categories or topics.
  Future<String> getLiveNews([String? topic]) async {
    final wanted = [for (final id in const ['googlenews', 'bingnews']) if (HaleyLookups.on(id)) id];
    if (wanted.isEmpty) return 'Google News and Bing News are both off in Connected accounts.';
    final settings = SettingsService.instance;
    await settings.reloadFlags();
    final epoch = settings.onlineTurn;
    if (!_lookupAllowed(epoch)) return webOff;
    final first = settings.defaultService('news');
    if (wanted.length == 2 && wanted.contains(first)) {
      // The owner's own choice alone; the other one only when it has nothing.
      final own = await _news(topic, {first}, epoch);
      if (!await _lookupCurrent(epoch)) return webOff;
      if (own != null) return own;
      wanted.remove(first);
    }
    final result = await _news(topic, {...wanted}, epoch);
    if (!await _lookupCurrent(epoch)) return webOff;
    return result ?? 'Unable to retrieve live breaking news at this moment.';
  }

  Future<String?> _news(String? topic, Set<String> from, int epoch) async {
    final cleanTopic = topic?.trim() ?? '';
    final buffer = StringBuffer();

    // 1. Google News RSS
    if (from.contains('googlenews') && await _lookupCurrent(epoch) && HaleyLookups.on('googlenews')) try {
      final gUrl = cleanTopic.isEmpty
          ? Uri.parse('https://news.google.com/rss?hl=en-US&gl=US&ceid=US:en')
          : Uri.parse(
              'https://news.google.com/rss/search?q=${Uri.encodeComponent(cleanTopic)}&hl=en-US&gl=US&ceid=US:en',
            );

      final resp = await _client.get(
        gUrl,
        headers: {
          'User-Agent':
              'Mozilla/5.0 (Linux; Android 14) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/120.0.0.0 Mobile Safari/537.36',
        },
      ).timeout(const Duration(seconds: 4));

      if (resp.statusCode == 200) {
        final xml = resp.body;
        final matches = RegExp(r'<item>[\s\S]*?<title>(.*?)</title>[\s\S]*?<pubDate>(.*?)</pubDate>')
            .allMatches(xml)
            .take(5)
            .map((m) {
              final t = (m.group(1) ?? '').replaceAll(RegExp(r'<[^>]*>'), '').trim();
              final pub = (m.group(2) ?? '').trim();
              return '- $t ($pub)';
            })
            .where((t) => t.isNotEmpty)
            .toList();

        if (matches.isNotEmpty) {
          buffer.writeln('GLOBAL WIRE HEADLINES:');
          for (final m in matches) {
            buffer.writeln(m
                .replaceAll('&amp;', '&')
                .replaceAll('&quot;', '"')
                .replaceAll('&#39;', "'")
                .replaceAll('&lt;', '<')
                .replaceAll('&gt;', '>'));
          }
        }
      }
    } catch (_) {}

    // 2. Bing News RSS (with full paragraph descriptions)
    if (from.contains('bingnews') && await _lookupCurrent(epoch) && HaleyLookups.on('bingnews')) try {
      final bQuery = cleanTopic.isEmpty ? 'top news headlines world' : cleanTopic;
      final bUrl = Uri.parse(
        'https://www.bing.com/news/search?q=${Uri.encodeComponent(bQuery)}&format=rss',
      );

      final resp = await _client.get(
        bUrl,
        headers: {
          'User-Agent':
              'Mozilla/5.0 (Windows NT 10.0; Win64; x64) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/120.0.0.0 Safari/537.36',
        },
      ).timeout(const Duration(seconds: 4));

      if (resp.statusCode == 200) {
        final xml = resp.body;
        final items = RegExp(r'<item>[\s\S]*?<title>(.*?)</title>[\s\S]*?<description>(.*?)</description>')
            .allMatches(xml)
            .take(4)
            .map((m) {
              final t = (m.group(1) ?? '').replaceAll(RegExp(r'<[^>]*>'), '').trim();
              final d = (m.group(2) ?? '').replaceAll(RegExp(r'<[^>]*>'), '').trim();
              return '- $t: $d';
            })
            .where((s) => s.length > 10)
            .toList();

        if (items.isNotEmpty) {
          if (buffer.isNotEmpty) buffer.writeln('');
          buffer.writeln('DETAILED NEWS BRIEFINGS:');
          for (final item in items) {
            buffer.writeln(item
                .replaceAll('&amp;', '&')
                .replaceAll('&quot;', '"')
                .replaceAll('&#39;', "'")
                .replaceAll('&lt;', '<')
                .replaceAll('&gt;', '>'));
          }
        }
      }
    } catch (_) {}

    return buffer.isEmpty ? null : buffer.toString().trim();
  }

  // ------------------------------------------------------------------
  // 2. Multi-Source Live Web Intelligence & Fact Engine
  // ------------------------------------------------------------------

  /// True for what [searchWeb] found: its words went to the search services already, so the same
  /// question may be asked of them again. Weather, a battery reading or a game score is not.
  static bool fromSearch(String found) =>
      RegExp(r'^(?:FACTUAL OVERVIEW \(|RECENT WEB NEWS & UPDATES:|LIVE ONLINE HEADLINES:|WEB SEARCH RESULTS:|DIRECT (?:ANSWER|ABSTRACT):)').hasMatch(found);

  /// The second round for [question]: the pages themselves, read. Null when none could be.
  Future<String?> readWeb(String question) async {
    final settings = SettingsService.instance;
    await settings.reloadFlags();
    final epoch = settings.onlineTurn;
    if (!_lookupAllowed(epoch)) return null;
    final client = _pagesClient ?? HaleyPublicNet.client();
    try {
      final pages = await HaleyWebPages(client, () => _lookupAllowed(epoch)).read(question);
      return await _lookupCurrent(epoch) ? pages : null;
    } finally {
      client.close();
    }
  }

  /// Performs an industrial multi-source live web query to fetch current information,
  /// real-time events, encyclopedic facts, or live news in the background.
  Future<String> searchWeb(String query) async {
    final settings = SettingsService.instance;
    await settings.reloadFlags();
    final epoch = settings.onlineTurn;
    if (!_lookupAllowed(epoch)) return webOff;
    var clean = query.trim();
    if (clean.isEmpty) return 'No search query provided.';

    // Strip leading conversational phrases
    clean = clean.replaceAll(
      RegExp(r'^(jarvis|search\s+for|look\s+up|google|find\s+out|tell\s+me\s+about|what\s+is|who\s+is|check\s+online\s+for)\s+', caseSensitive: false),
      '',
    ).trim();

    final lower = clean.toLowerCase();
    // Fast path: if the query is explicitly asking for today's news
    if (lower.contains('top news') ||
        lower.contains('breaking news') ||
        lower.contains('today headlines') ||
        lower.contains('what happened today')) {
      final topic = lower
          .replaceAll('news', '')
          .replaceAll('breaking', '')
          .replaceAll('headlines', '')
          .trim();
      return getLiveNews(topic.isNotEmpty ? topic : null);
    }

    final buffer = StringBuffer();
    final encoded = Uri.encodeComponent(clean);

    var replies = 0;
    var usableResponses = 0;
    void note(int? status) {
      if (status == null) return;
      replies++;
      if (status == 200) usableResponses++;
    }
    Future<http.Response> get(Uri uri, {Map<String, String>? headers}) async {
      if (!await _lookupCurrent(epoch)) throw StateError('Online features are off');
      final response = await _client.get(uri, headers: headers).timeout(const Duration(seconds: 4));
      note(response.statusCode);
      return response;
    }

    // Each source with the service it belongs to, so one that is off is not asked at all.
    final sources = <(String, Future<String?> Function())>[
      // 1. Wikipedia Search & Page Summary
      ('wikipedia', () async {
        try {
          final sUrl = Uri.parse(
            'https://en.wikipedia.org/w/api.php?action=query&list=search&srsearch=$encoded&utf8=&format=json',
          );
          final resp = await get(sUrl, headers: {'User-Agent': 'HALEY-PrivateAgent/1.0'});
          if (resp.statusCode == 200) {
            final json = jsonDecode(resp.body);
            final searchList = json?['query']?['search'] as List?;
            if (searchList != null && searchList.isNotEmpty) {
              final topTitle = searchList.first['title']?.toString() ?? '';
              if (topTitle.isNotEmpty) {
                final pageUrl = Uri.parse(
                  'https://en.wikipedia.org/api/rest_v1/page/summary/${Uri.encodeComponent(topTitle.replaceAll(' ', '_'))}',
                );
                final pageResp = await get(pageUrl, headers: {'User-Agent': 'HALEY-PrivateAgent/1.0'});
                if (pageResp.statusCode == 200) {
                  final pageData = jsonDecode(pageResp.body);
                  final extract = pageData?['extract']?.toString() ?? '';
                  if (extract.isNotEmpty) {
                    return 'FACTUAL OVERVIEW ($topTitle):\n$extract';
                  }
                }
              }
            }
          }
        } catch (_) {}
        return null;
      }),

      // 2. Bing News RSS (Titles & Summaries)
      ('bingnews', () async {
        try {
          final bUrl = Uri.parse('https://www.bing.com/news/search?q=$encoded&format=rss');
          final resp = await get(bUrl, headers: {'User-Agent': 'Mozilla/5.0'});
          if (resp.statusCode == 200) {
            final xml = resp.body;
            final items = RegExp(r'<item>[\s\S]*?<title>(.*?)</title>[\s\S]*?<description>(.*?)</description>')
                .allMatches(xml)
                .take(3)
                .map((m) {
                  final t = (m.group(1) ?? '').replaceAll(RegExp(r'<[^>]*>'), '').trim();
                  final d = (m.group(2) ?? '').replaceAll(RegExp(r'<[^>]*>'), '').trim();
                  return '- $t: $d';
                })
                .where((s) => s.length > 10)
                .toList();
            if (items.isNotEmpty) {
              return 'RECENT WEB NEWS & UPDATES:\n${items.join('\n')}';
            }
          }
        } catch (_) {}
        return null;
      }),

      // 3. Google News RSS Headlines
      ('googlenews', () async {
        try {
          final gUrl = Uri.parse('https://news.google.com/rss/search?q=$encoded&hl=en-US&gl=US&ceid=US:en');
          final resp = await get(gUrl, headers: {'User-Agent': 'Mozilla/5.0'});
          if (resp.statusCode == 200) {
            final xml = resp.body;
            final titles = RegExp(r'<item>[\s\S]*?<title>(.*?)</title>')
                .allMatches(xml)
                .take(3)
                .map((m) => '- ${(m.group(1) ?? '').replaceAll(RegExp(r'<[^>]*>'), '').trim()}')
                .where((t) => t.length > 5)
                .toList();
            if (titles.isNotEmpty) {
              return 'LIVE ONLINE HEADLINES:\n${titles.join('\n')}';
            }
          }
        } catch (_) {}
        return null;
      }),

      // 4. Web search results (the source that most often has the plain answer)
      ('duckduckgo', () async {
        if (!await _lookupCurrent(epoch)) return null;
        final result = await HaleyWebSnippets(client: _client).searchResult(clean, limit: 4);
        note(result.status);
        final found = result.items;
        return found.isEmpty ? null : 'WEB SEARCH RESULTS:\n${found.map((s) => '- $s').join('\n')}';
      }),

      // 5. DuckDuckGo Instant Answer
      ('duckduckgo', () async {
        try {
          final ddgUrl = Uri.parse('https://api.duckduckgo.com/?q=$encoded&format=json&no_html=1&skip_disambig=1');
          final resp = await get(ddgUrl);
          if (resp.statusCode == 200) {
            final data = jsonDecode(resp.body);
            if (data is Map) {
              final answer = data['Answer']?.toString() ?? '';
              final abstractText = data['AbstractText']?.toString() ?? '';
              if (answer.isNotEmpty) return 'DIRECT ANSWER: $answer';
              if (abstractText.isNotEmpty) return 'DIRECT ABSTRACT: $abstractText';
            }
          }
        } catch (_) {}
        return null;
      }),
    ];
    final usable = [for (final s in sources) if (HaleyLookups.on(s.$1)) s];
    if (usable.isEmpty) return webServicesOff;
    // The owner's default answers alone when it can; the others are asked only when it has nothing.
    final first = SettingsService.instance.defaultService('search');
    final own = [for (final s in usable) if (s.$1 == first) s], rest = [for (final s in usable) if (s.$1 != first) s];
    Future<List<String?>> ask(List<(String, Future<String?> Function())> these) => Future.wait([for (final s in these) s.$2()]);
    var results = await ask(own.isEmpty ? usable : own);
    if (!await _lookupCurrent(epoch)) return webOff;
    if (own.isNotEmpty && results.every((r) => r == null || r.trim().isEmpty)) results = await ask(rest);

    if (!await _lookupCurrent(epoch)) return webOff;
    for (final r in results) {
      if (r != null && r.trim().isNotEmpty) {
        if (buffer.isNotEmpty) buffer.writeln('\n');
        buffer.write(r
            .replaceAll('&amp;', '&')
            .replaceAll('&quot;', '"')
            .replaceAll('&#39;', "'")
            .replaceAll('&lt;', '<')
            .replaceAll('&gt;', '>'));
      }
    }

    if (buffer.isNotEmpty) {
      return buffer.toString().trim();
    }

    if (usableResponses > 0) return webEmpty;
    return replies > 0 ? webProviderError : webNoResponse;
  }

  // ------------------------------------------------------------------
  // 3. Real-Time Meteorological Telemetry
  // ------------------------------------------------------------------

  /// The weather address, in the owner's saved units ("I prefer Celsius" -> metric).
  static String weatherUrl(String location, String? units) =>
      'https://wttr.in/${Uri.encodeComponent(location)}?format=%l:+%c+%t,+%C,+wind+%w,+humidity+%h'
      '${units == 'metric' ? '&m' : units == 'imperial' ? '&u' : ''}';

  /// Retrieves real-time weather and temperature for [location].
  /// The phone's own position for "the weather" with no place named; a test replaces it.
  /// Only an already-granted location is used (no prompt), rounded to about a kilometre.
  static Future<({double lat, double lon})?> Function() weatherFix = () async {
    try {
      final r = await const MethodChannel('com.local.haley/location').invokeMapMethod<String, Object?>('fix')
          .timeout(const Duration(seconds: 6));
      if (r == null || r['status'] != 'ok') return null;
      final lat = (r['lat'] as num?)?.toDouble(), lon = (r['lon'] as num?)?.toDouble();
      return lat == null || lon == null ? null : (lat: lat, lon: lon);
    } on Object {
      return null;
    }
  };

  Future<String> getWeather(String location) async {
    final settings = SettingsService.instance;
    await settings.reloadFlags();
    final epoch = settings.onlineTurn;
    if (!HaleyLookups.on('weather')) return 'Weather is off in Connected accounts.';
    if (!_lookupAllowed(epoch)) return webOff;
    var loc = location.trim();
    // No place named: where the phone is, not where its internet address seems to be (owner's
    // phone, Dec 10: the weather came for a town the phone was not in).
    String? here;
    if (loc.isEmpty || RegExp(r'^@\+\d$').hasMatch(loc)) {
      final fix = await weatherFix();
      if (!await _lookupCurrent(epoch)) return webOff;
      if (fix != null) {
        here = '${fix.lat.toStringAsFixed(2)},${fix.lon.toStringAsFixed(2)}';
        loc = '$here$loc';
      }
    }
    final ahead = RegExp(r'@\+(\d)$').firstMatch(loc);
    if (ahead != null) {
      // A later day: that day's forecast, named with its date. Today's values are never
      // passed off as tomorrow's; if the forecast cannot be read she says so.
      loc = loc.substring(0, ahead.start).trim();
      final day = int.parse(ahead.group(1)!);
      final metric = HaleyMemory.instance.preferredUnits() == 'metric';
      try {
        final resp = await _client
            .get(Uri.parse('https://wttr.in/${Uri.encodeComponent(loc)}?format=j1'))
            .timeout(const Duration(seconds: 8));
        if (!await _lookupCurrent(epoch)) return webOff;
        final data = jsonDecode(resp.body) as Map<String, dynamic>;
        final days = data['weather'] as List<dynamic>;
        if (resp.statusCode == 200 && days.length > day) {
          final d = days[day] as Map<String, dynamic>;
          final hours = d['hourly'] as List<dynamic>;
          final noon = hours[hours.length ~/ 2] as Map<String, dynamic>;
          final sky = ((noon['weatherDesc'] as List<dynamic>).first as Map<String, dynamic>)['value'].toString().trim();
          final area = (data['nearest_area'] as List<dynamic>?)?.first as Map<String, dynamic>?;
          final place = area == null ? loc : ((area['areaName'] as List<dynamic>).first as Map<String, dynamic>)['value'].toString();
          final hi = metric ? '${d['maxtempC']}°C' : '${d['maxtempF']}°F';
          final lo = metric ? '${d['mintempC']}°C' : '${d['mintempF']}°F';
          final rain = noon['chanceofrain'];
          return '${place.isEmpty ? 'Here' : place}, ${day == 1 ? 'tomorrow' : 'the day after tomorrow'} (${d['date']}): '
              '$sky, high $hi, low $lo${rain == null ? '' : ', chance of rain $rain%'}.';
        }
      } catch (_) {}
      if (!await _lookupCurrent(epoch)) return webOff;
      return 'I could not get the forecast for ${day == 1 ? 'tomorrow' : 'that day'}${loc.isEmpty ? '' : ' in $loc'}, so I have nothing checked to tell you.';
    }
    try {
      final url = Uri.parse(weatherUrl(loc, HaleyMemory.instance.preferredUnits()));
      final resp = await _client.get(url).timeout(
            const Duration(seconds: 6),
          );
      if (!await _lookupCurrent(epoch)) return webOff;
      if (resp.statusCode == 200) {
        final body = resp.body.trim();
        if (body.isNotEmpty && !body.contains('Unknown location')) {
          // The service names a position by its numbers; the owner hears "where you are".
          return here != null && body.startsWith(here) ? 'Where you are${body.substring(here.length)}' : body;
        }
      }
    } catch (_) {}

    if (!await _lookupCurrent(epoch)) return webOff;
    return 'Unable to retrieve meteorological telemetry for "$location".';
  }

  // ------------------------------------------------------------------
  // 5. Hardware State (Battery, Torch, System)
  // ------------------------------------------------------------------

  /// Queries the Android battery service.
  Future<Map<String, dynamic>> getBatteryStatus() async {
    try {
      final result = await _channel
          .invokeMapMethod<String, dynamic>('getBatteryStatus');
      return {
        'level': result?['level'] as int? ?? -1,
        'isCharging': result?['isCharging'] as bool? ?? false,
      };
    } catch (_) {
      return {'level': -1, 'isCharging': false};
    }
  }

  /// Toggles device flashlight/torch.
  Future<bool> setTorch(bool enable) async {
    try {
      final result = await _channel.invokeMethod<bool>(
        'setTorch',
        {'enable': enable},
      );
      return result ?? false;
    } catch (_) {
      return false;
    }
  }

  // ------------------------------------------------------------------
  // 6. Temporal Diagnostics
  // ------------------------------------------------------------------

  /// Returns current local date and time in an articulate natural format.
  String getCurrentDateTime() {
    final now = DateTime.now();
    final dateStr = DateFormat('EEEE, MMMM d, y').format(now);
    final timeStr = DateFormat('h:mm a').format(now);
    return '$dateStr at $timeStr';
  }

  /// The answer to what was asked: the time for a time question, the date for a date
  /// question, both when the words ask for both or for neither by name. A short answer is
  /// also said sooner: the voice works out the whole line before it starts.
  String clockFor(String asked, {DateTime? at}) {
    final now = at ?? DateTime.now();
    final a = asked.toLowerCase();
    final date = RegExp(r"\b(?:date|day|month|year|today)\b").hasMatch(a);
    final time = RegExp(r"\b(?:time|clock|hour|o'clock)\b").hasMatch(a);
    final dateStr = DateFormat('EEEE, MMMM d, y').format(now);
    final timeStr = DateFormat('h:mm a').format(now);
    if (time && !date) return timeStr;
    if (date && !time) return dateStr;
    return '$dateStr at $timeStr';
  }

  // ------------------------------------------------------------------
  // 7. Contacts & App Management
  // ------------------------------------------------------------------

  /// Launches an app by name or package identifier.
  Future<bool> launchApp(String appName) async {
    final launched = await AppLauncherService.instance.launch(appName);
    return launched != null;
  }

  // ------------------------------------------------------------------
  // 8. Complete System Health Diagnostics
  // ------------------------------------------------------------------

  /// Compiles a diagnostic summary of device hardware.
  Future<String> getSystemDiagnostics() async {
    final battery = await getBatteryStatus();
    final volume = await SystemControlService.instance.getVolume();
    final brightness = await SystemControlService.instance.getBrightness();
    final serviceOn = await ScreenAutomationService.instance.isServiceEnabled();

    final battLevel = battery['level'] as int;
    final battText = battLevel >= 0 && battLevel <= 100 ? '$battLevel%' : null;
    final volPercent = volume == null ? null : (volume * 100).round();
    final brightPercent =
        brightness != null ? '${(brightness * 100).round()}%' : null;

    return [
      battText == null ? 'I could not read the battery level.' : 'Battery is at $battText.',
      volPercent == null ? 'I could not read the media volume.' : 'Media volume is at $volPercent%.',
      brightPercent == null ? 'I could not read brightness.' : 'Brightness reading: $brightPercent.',
      if (serviceOn) 'Screen automation is enabled.',
    ].join(' ');
  }

  // ------------------------------------------------------------------
  // 9. Superpowers: Hardware Specs (No UI Taps / No Settings Navigation)
  // ------------------------------------------------------------------

  /// Direct hardware specs query: Android OS, RAM, ROM, Battery, and Thermals.
  Future<String> getHardwareSpecsSpoken() async {
    return SystemDiagnosticsService.instance.getDiagnosticsSpoken();
  }

  // ------------------------------------------------------------------
  // 10. Superpowers: Top Installed Apps (No UI Taps)
  // ------------------------------------------------------------------

  /// Lists launcher applications directly from PackageManager.
  Future<String> getInstalledAppsSpoken({int limit = 10}) async {
    return AppUsageService.instance.getInstalledAppsSpoken(limit: limit);
  }

  // ------------------------------------------------------------------
  // 11. Superpowers: App Usage & Screen Time (No UI Taps)
  // ------------------------------------------------------------------

  /// Direct app usage and screen time query via UsageStatsManager.
  Future<String> getTopUsedAppsSpoken() async {
    return AppUsageService.instance.getTopUsedAppsSpoken();
  }

  // ------------------------------------------------------------------
  // 13. Superpowers: Tactical Sentry Mode Anti-Theft Watchdog
  // ------------------------------------------------------------------

  /// Arms the motion-sensor Sentry Watchdog.
  Future<bool> armSentry() async {
    return SentryService.instance.armSentry();
  }

  /// Disarms the Sentry Watchdog.
  Future<bool> disarmSentry() async {
    return SentryService.instance.disarmSentry();
  }

  // ------------------------------------------------------------------
  // 14. Superpowers: Acoustic Radar & Music Identification
  // ------------------------------------------------------------------

  /// Identifies music currently playing or queries song details.
  Future<String> identifyMusic([String? sampleOrHint]) async {
    return SoundRadarService.instance.identifyMusic(sampleOrHint);
  }

  /// Scans ambient physical sound environment.
  Future<String> scanAmbientEnvironment() async {
    return SoundRadarService.instance.scanAmbientEnvironment();
  }

  // ------------------------------------------------------------------
  // 15. Superpowers: The screen in front, in a few sentences
  // ------------------------------------------------------------------

  /// Dumps foreground screen text nodes (e.g. from Chrome or article reader),
  /// and returns the spoken summary.
  static const screenControlOffer = 'Haley Screen Control (accessibility) is off. Turn it on in Permissions to summarize the screen.';

  // Explicit screen reads use Android's guarded visible-text route.
  // Never fall back to the raw accessibility dump for these requests.
  Future<String?> _summarizeVisible(bool Function() active, {bool wholePage = false}) async {
    Future<Map<String, Object?>?> read() => _channel.invokeMapMethod<String, Object?>(
        'screenHelp', {'readText': true}).timeout(const Duration(milliseconds: 2700));
    final received = await read();
    if (!active()) return null;
    final status = received?['status'];
    if (status == 'off') return screenControlOffer;
    if (status != 'ok') return HaleyScreenHelp.describe(received ?? const {}).spoken;
    final words = received?['text'], window = received?['window'];
    if (words is! String || window is! String || window.isEmpty) return HaleyScreenHelp.changed;
    if (words.trim().isEmpty) return 'I could not detect any readable text on the current screen.';
    final lines = words.split('\n');
    final settings = SettingsService.instance;
    final epoch = settings.onlineTurn;
    bool canUsePublicPage() => active() && settings.onlineAllowed &&
        !settings.localFirstPrivacyMode && settings.onlineTurn == epoch;
    final page = wholePage && canUsePublicPage()
        ? await HaleyWebPages.visibleFront(lines, active: canUsePublicPage, expectedWindow: window)
        : (browser: false, host: '', text: '');
    if (!active()) return null;
    final usePage = page.text.isNotEmpty && canUsePublicPage();
    final title = lines.where((t) => t.length > 15).take(2).join(' ');
    final answer = await AiService.instance.summarizeScreenContent(usePage
        ? HaleyWebPages.passages(page.text, title, 3400)
        : lines.take(40).join('\n'));
    if (!active() || (usePage && !canUsePublicPage())) return null;
    final current = await read();
    if (!active()) return null;
    if (current?['status'] == 'off') return screenControlOffer;
    if (current?['status'] != 'ok') return HaleyScreenHelp.describe(current ?? const {}).spoken;
    if (current?['window'] != window || current?['text'] != words) return HaleyScreenHelp.changed;
    return wholePage && !usePage ? 'From the part of the page on the screen: ' : answer;
  }

  Future<String?> summarizeForegroundScreen({
    required bool Function() active,
    bool visibleOnly = false,
  }) async {
    try {
      if (!active()) return null;
      bool? enabled;
      try {
        enabled = await _channel.invokeMethod<bool>('isServiceEnabled');
      } on PlatformException {
        // An unavailable bridge is not proof that the owner turned it off.
      } on MissingPluginException {
        // Continue to the actual screen reader on builds without this check.
      }
      if (!active()) return null;
      if (enabled == false) return screenControlOffer;
      return await _summarizeVisible(active, wholePage: !visibleOnly);
    } catch (e) {
      return 'Unable to analyze the foreground screen article at this moment.';
    }
  }
}
