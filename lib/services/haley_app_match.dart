import 'haley_name_match.dart';

/// One installed app as the launcher knows it.
typedef HaleyApp = ({String label, String package});

/// Which installed app the owner means. The one place that decides it, for the screen, the card
/// and the planner.
///
/// "Open Google Drive" failed on the owner's phone (Dec 12): the app's label is only "Drive", and
/// every lookup wanted the label word for word. An app goes by its label, its maker and label, the
/// words in its package name, a common nickname, part of its name, or a near spelling.
final class HaleyAppMatch {
  const HaleyAppMatch._();

  /// Opened without asking from here up, when nothing else fits about as well.
  static const sure = 0.84;
  static const _tie = 0.03;

  /// From here up the app's own name was said (its maker, a nickname or "player" allowed for).
  static const byName = 0.93;

  /// What people call an app whose label or package does not say so.
  static const _nicknames = {
    'com.android.vending': ['play store', 'google play', 'google play store', 'app store'],
    'com.google.android.youtube': ['yt'],
    'com.instagram.android': ['insta', 'ig'],
    'com.facebook.katana': ['fb'],
    'com.facebook.orca': ['facebook messages', 'fb messenger'],
    'com.twitter.android': ['twitter'],
    'com.google.android.gm': ['google mail', 'google email', 'my email'],
    'com.google.android.googlequicksearchbox': ['google search'],
    'com.zhiliaoapp.musically': ['tik tok'],
    'org.videolan.vlc': ['vlc player', 'vlc media player'],
    'com.google.android.deskclock': ['clock'],
    'com.google.android.dialer': ['dialer'],
    'com.google.android.apps.tachyon': ['duo', 'google duo'],
    'com.google.android.apps.bard': ['bard'],
  };

  /// The phone's photo app by what it does. "Gallery" opened Edge Gallery, an app for trying AI
  /// models, because only its name has the word (owner's phone, Dec 10 and 12). A photo app fits as
  /// well as that name does, so with both on the phone she asks, and remembers the pick.
  static const _photoWords = {
    'gallery', 'photo gallery', 'phone gallery', 'photo', 'photos', 'phone photos', 'phone pictures', 'photo album', 'photo library',
    'photo roll', 'camera roll', 'camera photos', 'device photos', 'photos on phone',
  };
  static const _photoApps = {
    'com.google.android.apps.photos', 'com.sec.android.gallery3d', 'com.miui.gallery', 'com.android.gallery3d',
    'cn.nubia.gallery3d', 'com.zte.gallery', 'com.oneplus.gallery', 'com.coloros.gallery3d', 'com.motorola.gallery',
  };

  /// Who makes an app, by the start of its package.
  static const _makers = {
    'google': ['com.google.', 'com.android.chrome', 'com.android.vending'],
    'microsoft': ['com.microsoft.', 'com.skype.', 'com.azure.'],
    'samsung': ['com.samsung.', 'com.sec.'],
    'amazon': ['com.amazon.', 'com.audible.'],
    'facebook': ['com.facebook.'],
    'meta': ['com.facebook.', 'com.instagram.', 'com.whatsapp', 'com.oculus.'],
    'adobe': ['com.adobe.'],
    'apple': ['com.apple.'],
    'sony': ['com.sony.', 'com.playstation.'],
    'motorola': ['com.motorola.'],
    'nubia': ['cn.nubia.', 'com.zte.', 'zte.com.cn.'],
    'zte': ['com.zte.', 'cn.zte.', 'zte.com.cn.', 'cn.nubia.'],
  };

  /// Package parts that name nothing.
  static const _dull = {
    'com', 'org', 'net', 'android', 'app', 'apps', 'application', 'client', 'mobile', 'main', 'free', 'pro', 'lite', 'beta',
    'google', 'editors', 'office', 'example', 'local', 'github', 'webapk', 'chromium', 'digital', 'labs', 'mobileapp',
  };

  /// A kind word after a name adds nothing: "VLC player", "Pandora radio".
  static const _kind = {'player', 'radio', 'mobile', 'browser', 'website', 'game', 'messenger', 'email', 'mail'};

  /// Google left this package name on Drive; the words in it belong to another app.
  static const _noPackageWords = {'com.google.android.apps.docs'};

  static String ask(String said) {
    var w = HaleyNameMatch.plain(said);
    for (var before = ''; before != w;) {
      before = w;
      w = w
          .replaceFirst(RegExp(r'^(?:up|my|the|a|an|our|that|this) (?=\S)'), '')
          .replaceFirst(RegExp(r'(?<=\S) (?:app|apps|application|please|for me|now|again|on (?:my|the) phone)$'), '');
    }
    return w;
  }

  static Set<String> _makersOf(String package) => {
        for (final m in _makers.entries)
          if (m.value.any(package.startsWith)) m.key,
      };

  static bool _same(String a, String b) => a == b || (a.length > 2 && b.length > 2 && (a == '${b}s' || b == '${a}s'));

  /// How well [said] names this app, 0 to 1.
  static double score(String said, HaleyApp app) {
    final package = app.package.toLowerCase();
    if (said.trim().toLowerCase() == package) return 1;
    final want = ask(said);
    final label = HaleyNameMatch.plain(app.label);
    if (want.isEmpty) return 0;
    if (want == label || want.replaceAll(' ', '') == label.replaceAll(' ', '')) return 1;
    if (_nicknames[package]?.contains(want) ?? false) return 0.97;

    if (_photoWords.contains(want) && _photoApps.contains(package)) return 0.88;

    // The maker's name counts only for that maker's apps: "Google Calendar" is never Samsung's.
    final makers = _makersOf(package);
    final heardAll = want.split(' ');
    final named = label.split(' ');
    final otherMaker = heardAll.any((w) => _makers.containsKey(w) && !makers.contains(w) && !named.contains(w));
    if (otherMaker) return 0;
    final heard = heardAll.length > 1 ? [for (final w in heardAll) if (!makers.contains(w) || named.contains(w)) w] : heardAll;
    if (heard.isEmpty) return 0;
    final bare = [for (final w in named) if (!makers.contains(w)) w];
    final bareHeard = [for (final w in heard) if (!makers.contains(w)) w];
    if (bare.isNotEmpty && bareHeard.join() == bare.join()) return 0.97;
    if (bare.length == 1 && bareHeard.length == 1 && _same(bare.single, bareHeard.single)) return 0.95;

    // A kind word the name does not have: "VLC player", "Pandora radio".
    final short = [for (final w in heard) if (!_kind.contains(w) || named.contains(w)) w];
    if (short.isNotEmpty && short.length < heard.length && short.join() == label.replaceAll(' ', '')) return 0.93;

    bool inName(String w) => named.any((n) => _same(n, w));
    final parts = _noPackageWords.contains(package)
        ? const <String>{}
        : {for (final p in package.split(RegExp(r'[._]'))) if (p.length > 2 && !_dull.contains(p)) p};
    var best = 0.0;
    final words = short.isEmpty ? heard : short;
    if (words.join().length >= 3) {
      // Every word heard is in the name, at its front ("VLC" for "VLC for Android") or elsewhere.
      if (words.every(inName)) best = _same(words.first, named.first) ? 0.91 : 0.87;
      // ... or in the name and the package together ("Twitter" for the app now labelled "X").
      if (best == 0 && words.every((w) => inName(w) || parts.contains(w))) best = 0.86;
      if (best == 0 && parts.contains(words.join())) best = 0.86;
    }
    // A near spelling of the name, as the recogniser writes it. Sound alone only proposes.
    for (final h in {want, heard.join(' '), bareHeard.join(' ')}) {
      for (final n in {label, bare.join(' ')}) {
        if (h.isEmpty || n.isEmpty) continue;
        final s = HaleyNameMatch.score(h, n);
        if (h.length >= 5 && n.length >= 5 && _edits(h, n) <= (h.length >= 9 ? 2 : 1)) best = best < 0.85 ? 0.85 : best;
        if (s < sure && s > best) best = s;
      }
    }
    // Part of what was heard is the whole name ("YouTube Music", only YouTube installed): offered.
    if (best < 0.7 && label.length > 2 && named.every(heard.contains)) best = 0.7;
    return best;
  }

  static int _edits(String a, String b) => HaleyNameMatch.edits(a.replaceAll(' ', ''), b.replaceAll(' ', ''));

  /// The apps that fit [said], best first, each package once.
  static List<(HaleyApp, double)> rank(String said, Iterable<HaleyApp> apps) {
    final seen = <String>{};
    final out = [
      for (final a in apps)
        if (seen.add(a.package.toLowerCase())) (a, score(said, a)),
    ]..removeWhere((x) => x.$2 < HaleyNameMatch.closeScore);
    out.sort((a, b) => b.$2.compareTo(a.$2));
    return out;
  }

  /// [app] when one is meant. Otherwise [near]: the ones that fit equally well ([tie]), or the
  /// closest names, at most three.
  static ({HaleyApp? app, List<HaleyApp> near, bool tie}) find(String said, Iterable<HaleyApp> apps) {
    final r = rank(said, apps);
    if (r.isEmpty) return (app: null, near: const [], tie: false);
    final top = r.first.$2;
    final level = [for (final x in r) if (top == 1 ? x.$2 == 1 : top - x.$2 < _tie) x.$1];
    if (top >= sure) {
      return level.length == 1
          ? (app: level.single, near: const [], tie: false)
          : (app: null, near: level.take(3).toList(), tie: true);
    }
    return (app: null, near: [for (final x in r) if (top - x.$2 <= 0.15) x.$1].take(3).toList(), tie: false);
  }
}
