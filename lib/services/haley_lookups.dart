// The outside services Haley asks with no account: web search, news, weather, places and so on.
// One list, so Connected accounts can show each with its own switch, and one check: the online
// gate (HaleyOnlineGate), which every connection of the app passes, refuses the hosts of a
// service the owner turned off. A feature can't forget it.
import 'settings_service.dart';

enum LookupGroup { search, media, other }

final class HaleyLookup {
  const HaleyLookup(this.id, this.name, this.group, {required this.hosts, required this.about, required this.sent, this.job = '', this.said = const []});
  final String id, name, about;

  /// What it is for, when its own name says little.
  final String job;
  String get title => job.isEmpty ? name : '$job ($name)';

  /// What goes to it, after "Leaves the phone:".
  final String sent;
  final LookupGroup group;
  final List<String> hosts;

  /// What the owner calls it: "my weather service".
  final List<String> said;
}

abstract final class HaleyLookups {
  static const all = [
    HaleyLookup('duckduckgo', 'DuckDuckGo', LookupGroup.search, hosts: ['html.duckduckgo.com', 'api.duckduckgo.com'],
        about: 'Web search', sent: 'your search words', said: ['duck duck go', 'web search', 'search', 'search engine']),
    HaleyLookup('wikipedia', 'Wikipedia', LookupGroup.search, hosts: ['en.wikipedia.org'], about: 'Facts', sent: 'your search words'),
    HaleyLookup('googlenews', 'Google News', LookupGroup.search, hosts: ['news.google.com'],
        about: 'News headlines', sent: 'the topic you ask about', said: ['news']),
    HaleyLookup('bingnews', 'Bing News', LookupGroup.search, hosts: ['www.bing.com'], about: 'News stories', sent: 'the topic you ask about'),
    HaleyLookup('weather', 'wttr.in', LookupGroup.search, hosts: ['wttr.in'],
        job: 'Weather', about: 'Now and the days ahead', sent: 'the town, or roughly where you are', said: ['weather', 'forecast']),
    HaleyLookup('places', 'OpenStreetMap', LookupGroup.search, hosts: ['nominatim.openstreetmap.org', 'overpass-api.de'],
        job: 'Places', about: 'Finding places and opening hours', sent: 'the place, and where you are for "near me"', said: ['places', 'place', 'map', 'maps', 'open street map']),
    HaleyLookup('routes', 'OSRM', LookupGroup.search, hosts: ['router.project-osrm.org'],
        job: 'Drive times', about: 'Distances and your commute', sent: 'the start and the end of the trip', said: ['route', 'routes', 'traffic', 'commute']),
    HaleyLookup('area', 'Your town by internet', LookupGroup.search, hosts: ['ipwho.is', 'get.geojs.io'],
        about: 'ipwho.is and GeoJS, used when location is off', sent: 'your internet address', said: ['town', 'rough location']),
    HaleyLookup('songs', 'iTunes', LookupGroup.media, hosts: ['itunes.apple.com'], job: 'Song names', about: 'Finds a song from its words', sent: 'the words of the song', said: ['song', 'song names', 'songs']),
    HaleyLookup('flights', 'OpenSky', LookupGroup.other, hosts: ['opensky-network.org'],
        job: 'Planes overhead', about: 'What is flying above you', sent: 'the area of sky above you', said: ['flight', 'flights', 'plane', 'planes']),
    HaleyLookup('space', 'Open Notify', LookupGroup.other, hosts: ['api.open-notify.org'], job: 'Space station', about: 'Where it is right now', sent: 'nothing about you', said: ['space station']),
    HaleyLookup('prices', 'CoinGecko', LookupGroup.other, hosts: ['api.coingecko.com'], job: 'Coin prices', about: 'Bitcoin and others', sent: 'nothing about you', said: ['crypto', 'coin', 'coin price', 'coin prices', 'price', 'prices']),
  ];

  static HaleyLookup? of(String id) => all.where((l) => l.id == id).firstOrNull;
  static bool on(String id) => !SettingsService.instance.servicesOff.contains(id);

  static HaleyLookup? at(String host) => all.where((l) => l.hosts.contains(host.toLowerCase())).firstOrNull;

  /// Why [host] may not be reached, or null when it may.
  static String? refuses(String host) {
    final l = at(host);
    return l == null || on(l.id) ? null : offSays(l.id);
  }

  static String offSays(String id) => '${of(id)!.name} is off in Connected accounts.';

  /// The one the owner means by "weather", "news" or "CoinGecko".
  static HaleyLookup? named(String said) {
    final t = _plain(said);
    return all.where((l) => _plain(l.name) == t || _plain(l.id) == t || l.said.any((s) => _plain(s) == t)).firstOrNull;
  }

  static String _plain(String s) => s.toLowerCase().replaceAll(RegExp(r'[^a-z0-9]'), '');
}
