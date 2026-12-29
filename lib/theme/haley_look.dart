import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../services/haley_internet_offer.dart';
import '../services/haley_questions.dart';
import '../services/screen_automation_service.dart';
import '../services/haley_undo.dart';
import 'app_theme.dart';

/// Which look Haley wears (owner, Dec 6): "Haley classic" (the Jarvis cyan HUD, the default)
/// or "Match my phone's theme" (the phone's own palette, which theme packs set, and
/// optionally colours learned from one picture of the home screen after the owner's yes).
///
/// Light or dark stays the existing System / Light / Dark control in Appearance, which
/// overrides whichever look is chosen; text size already follows the phone.
class HaleyLook extends ChangeNotifier {
  HaleyLook._();
  static final HaleyLook instance = HaleyLook._();

  @visibleForTesting
  factory HaleyLook.forTest() => HaleyLook._();

  static const classicAccent = Color(0xFF00E5FF);
  static const _modeKey = 'haley_look_mode_v1';
  static const _learnedKey = 'haley_look_learned_v1';
  static const _accentKey = 'haley_look_accent_v1';
  static const _channel = MethodChannel('haley/phone_theme');

  bool _matchPhone = false;
  Map<String, Object?> _phone = const {};
  Map<String, Object?> _learned = const {};

  bool get matchPhone => _matchPhone;
  bool get hasLearned => _learned['accent'] is int;
  bool get phoneHasPalette => _phone['accentDark'] is int || _phone['wallPrimary'] is int;

  /// The HUD and highlight colour: the classic cyan, or the phone's.
  Color get accent {
    if (!_matchPhone) return classicAccent;
    final c = _learned['accent'] ?? _phone['accentDark'] ?? _phone['wallPrimary'];
    return c is int ? readableOnDark(Color(c)) : classicAccent;
  }

  /// The seed for light screens (a deeper tone of the same colour).
  Color get seed {
    if (!_matchPhone) return const Color(0xFF6366F1);
    final c = _learned['accent'] ?? _phone['accentLight'] ?? _phone['accentDark'] ?? _phone['wallPrimary'];
    return c is int ? Color(c) : const Color(0xFF6366F1);
  }

  Color get secondary {
    final c = _matchPhone ? (_learned['secondary'] ?? _phone['secondary'] ?? _phone['wallSecondary']) : null;
    return c is int ? readableOnDark(Color(c)) : const Color(0xFF00E676);
  }

  /// A colour bright enough to glow on Haley's dark HUD (keeps its hue).
  static Color readableOnDark(Color c) {
    final hsl = HSLColor.fromColor(c);
    final light = hsl.lightness < 0.55 ? 0.62 : hsl.lightness.clamp(0.0, 0.8);
    final sat = hsl.saturation < 0.45 ? 0.6 : hsl.saturation;
    return hsl.withLightness(light).withSaturation(sat).toColor();
  }

  Future<void> init() async {
    await reloadSaved();
    await refreshPhone();
  }

  Future<void> reloadSaved() async {
    final p = await SharedPreferences.getInstance();
    await p.reload(); // A wake engine may have changed the shared appearance.
    _matchPhone = p.getBool(_modeKey) ?? false;
    final raw = p.getStringList(_learnedKey);
    if (raw != null && raw.length == 2) {
      _learned = {'accent': int.tryParse(raw[0]), 'secondary': int.tryParse(raw[1])};
    } else {
      _learned = const {};
    }
  }

  /// Reads the phone's palette again (it changes when the owner changes theme or wallpaper).
  Future<void> refreshPhone() async {
    if (kIsWeb || defaultTargetPlatform != TargetPlatform.android) return;
    try {
      final m = await _channel.invokeMapMethod<String, Object?>('read');
      if (m != null) _phone = m;
    } catch (_) {}
    _changed();
  }

  Future<void> setMatchPhone(bool on) async {
    _matchPhone = on;
    final p = await SharedPreferences.getInstance();
    await p.setBool(_modeKey, on);
    if (on) await refreshPhone();
    _changed();
  }

  /// Forgets the colours learned from the home screen (the phone palette stays).
  Future<void> clearLearned() async {
    _learned = const {};
    final p = await SharedPreferences.getInstance();
    await p.remove(_learnedKey);
    _changed();
  }

  @visibleForTesting
  void setForTest({Map<String, Object?>? phone, Map<String, Object?>? learned, bool? matchPhone}) {
    if (phone != null) _phone = phone;
    if (learned != null) _learned = learned;
    if (matchPhone != null) _matchPhone = matchPhone;
  }

  /// "Learn from my home screen", after the owner's yes: goes to the home screen, takes one
  /// picture with Haley's screen control, keeps two colours from it and drops the picture.
  /// Says what happened.
  Future<String> learnFromHomeScreen({ScreenAutomationService? screen}) async {
    final s = screen ?? ScreenAutomationService.instance;
    String? shot;
    try {
      if (await s.pressHome()) {
        await Future<void>.delayed(const Duration(milliseconds: 900));
        shot = await s.takeScreenshotBase64();
      }
    } catch (_) {}
    if (shot == null) {
      await refreshPhone();
      return 'I could not look at your home screen, because screen control is off. '
          'I matched your phone\'s theme colours instead.';
    }
    Map<String, Object?>? m;
    try {
      m = await _channel.invokeMapMethod<String, Object?>('analyse', shot);
    } catch (_) {}
    shot = null;
    final accent = m?['accent'];
    if (accent is! int) return 'Your home screen had no strong colour to copy, so I kept your phone\'s theme colours.';
    _learned = {'accent': accent, 'secondary': m?['secondary']};
    final p = await SharedPreferences.getInstance();
    await p.setStringList(_learnedKey, ['$accent', '${m?['secondary'] ?? ''}']);
    await setMatchPhone(true);
    return 'Done. I took my colours from your home screen. The picture was not kept.';
  }

  // ---------------------------------------------------------------------------------------
  // Voice: "match my phone's theme", "go back to classic", "learn my home screen's colours".

  static final _match = RegExp(
      r"^(?:please )?(?:match|use|follow|copy|switch to|change to) (?:my |the )?phone'?s? (?:theme|colou?rs|look|style)[.!]?$",
      caseSensitive: false);
  static final _classic = RegExp(
      r"^(?:please )?(?:go back to|switch (?:back )?to|use|change (?:back )?to) (?:the |your )?(?:haley )?classic(?: (?:theme|look|colou?rs))?[.!]?$|^(?:use )?(?:the )?classic (?:theme|look)[.!]?$",
      caseSensitive: false);
  static final _learn = RegExp(
      r"^(?:please )?(?:learn|copy|take|match)(?: the)? (?:colou?rs |style |look )?(?:from |of )?my home ?screen(?:'?s)?(?: (?:colou?rs|style|look|theme))?[.!]?$",
      caseSensitive: false);

  static bool matchesPhoneTheme(String said) => _match.hasMatch(said.trim());
  static bool needsPaletteScreen(String said) => _learn.hasMatch(said.trim());

  DateTime? _askedAt;

  bool wantsVoice(String said) {
    final t = said.trim();
    return _match.hasMatch(t) || _classic.hasMatch(t) || _learn.hasMatch(t) || awaitingAnswer;
  }

  bool get awaitingAnswer => _askedAt != null && DateTime.now().difference(_askedAt!) < const Duration(minutes: 2);

  /// What to say, or null when [said] is not about Haley's look.
  Future<Undone> _matchTo(bool on) async {
    if (_matchPhone == on) return const Undone.gone();
    await setMatchPhone(on);
    return Undone.done(on ? "I am wearing your phone's theme colours again." : 'I am back to Haley classic.', redo: () => _matchTo(!on));
  }

  Future<String?> handleVoice(String said) async {
    final t = said.trim();
    if (awaitingAnswer) {
      _askedAt = null;
      if (HaleyInternetOffer.isYes(t)) return learnFromHomeScreen();
      if (HaleyInternetOffer.isNo(t)) return 'Okay, I will not look at your home screen.';
    }
    if (_match.hasMatch(t)) {
      if (!_matchPhone) HaleyUndo.instance.did(() => _matchTo(false));
      await setMatchPhone(true);
      return phoneHasPalette
          ? 'Done. I am wearing your phone\'s theme colours. Say "go back to classic" to change back.'
          : 'Done. This phone does not share its theme colours with apps, so I look the same for now. '
              'Say "learn my home screen" and I can copy its colours.';
    }
    if (_classic.hasMatch(t)) {
      if (_matchPhone) HaleyUndo.instance.did(() => _matchTo(true));
      await setMatchPhone(false);
      return 'Done. I am back to Haley classic.';
    }
    if (_learn.hasMatch(t)) {
      _askedAt = DateTime.now();
      return HaleyQuestions.instance.ask('look', 'I will go to your home screen, take one picture of it to copy its colours, and not keep the '
          'picture. Go ahead?', waiting: () => awaitingAnswer, drop: () => _askedAt = null);
    }
    return null;
  }

  int _version = 0;
  int get version => _version;

  void _changed() {
    _version++;
    notifyListeners();
    unawaited(_keep());
  }

  /// Her bubble and wake card are drawn outside Flutter: HaleyTone.java reads her colour here.
  Future<void> _keep() async {
    try {
      final p = await SharedPreferences.getInstance();
      if (p.getInt(_accentKey) != accent.toARGB32()) await p.setInt(_accentKey, accent.toARGB32());
    } catch (_) {
      // They keep the colour they had.
    }
  }
}

/// A part of Haley that is dark in every look (her main screen, the studio, the HUD cards). Everything
/// inside takes the dark theme, so nothing in it is drawn with a light page's dark letters.
class HaleyDark extends StatelessWidget {
  const HaleyDark({super.key, required this.child, this.page = true});

  final Widget child;

  /// A whole dark page, so the clock and battery over it are drawn light. False for a dark part laid
  /// over any page: it fills the screen even when it shows nothing, and turned them white on white.
  final bool page;

  @override
  Widget build(BuildContext context) => ListenableBuilder(
        listenable: HaleyLook.instance,
        child: child,
        builder: (_, child) => Theme(data: AppTheme.dark(seed: HaleyLook.instance.matchPhone ? HaleyLook.instance.accent : null),
          // The clock and battery above a dark screen are drawn light.
          child: !page ? child! : AnnotatedRegion<SystemUiOverlayStyle>(
            value: SystemUiOverlayStyle.light.copyWith(statusBarColor: Colors.transparent),
            child: child!,
          ),
        ),
      );
}

/// Haley's bright accents are made for her dark screens. On a light page the same colour is drawn
/// deeper, with its hue kept, until letters and icons in it can be read.
extension HaleyInk on Color {
  static const _page = 0.96; // how bright a light page is

  Color ink(BuildContext context) {
    if (Theme.of(context).brightness == Brightness.dark) return this;
    var c = HSLColor.fromColor(this);
    while ((_page + 0.05) / (c.toColor().computeLuminance() + 0.05) < 4.6 && c.lightness > 0.02) {
      c = c.withLightness(c.lightness - 0.02);
    }
    return c.toColor();
  }
}

/// The HUD's highlight colour (the classic cyan unless "Match my phone's theme" is on).
Color get haleyAccent => HaleyLook.instance.accent;
