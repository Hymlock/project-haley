import 'package:flutter/foundation.dart';
import 'haley_sealed_prefs.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'haley_personality_growth.dart';

/// Hermes tri-partite context for Haley:
/// 1. SOUL.md: Haley's identity, persona and guardrails.
/// 2. USER.md: how the owner likes to be spoken to. It holds no remembered facts.
/// 3. AGENT.md: operating protocols and workflows.
///
/// Privacy rules (Haley memory integration):
/// * Facts the owner asks Haley to remember live ONLY in the encrypted owner
///   memory, which answers them on request. Hermes never copies fact values into its
///   documents, onto disk, or into the prompt sent to a model provider.
/// * Haley's identity and the owner's configured wake phrase come from here, never
///   from the upstream template. Upstream attribution is in [credits], not the prompt.
/// * Documents from the earlier Jarvis build (v1 keys and hermes/*.md files) are
///   NOT erased automatically. They are just no longer read into the active context.
class HermesEvolutionService extends ChangeNotifier {
  HermesEvolutionService._();
  static final HermesEvolutionService instance = HermesEvolutionService._();

  /// Test seam: a fresh instance that does not share state with [instance].
  @visibleForTesting
  factory HermesEvolutionService.forTest() => HermesEvolutionService._();

  // v2: Haley documents. The legacy v1 keys (hermes_*_md_v1) are left untouched.
  static const _soulKey = 'hermes_soul_md_v2';
  static const _userKey = 'hermes_user_md_v2';
  static const _agentKey = 'hermes_agent_md_v2';
  static const _lastEvolvedKey = 'hermes_last_evolved_v2';
  static const _evolutionLogKey = 'hermes_evolution_log_v2';
  static const legacyKeys = [
    'hermes_soul_md_v1',
    'hermes_user_md_v1',
    'hermes_agent_md_v1',
    'hermes_last_evolved_v1',
    'hermes_evolution_log_v1',
  ];

  static const credits =
      'Haley builds on the open-source J.A.R.V.I.S. Android app by Abuzar Ansari (MIT licence).';
  static const defaultWakePhrase = 'Haley';
  static const _wakeToken = '{{WAKE_PHRASE}}';

  String _soulMd = '';
  String _userMd = '';
  String _agentMd = '';
  String _wakePhrase = defaultWakePhrase;
  DateTime? _lastEvolvedAt;
  final List<String> _evolutionLog = [];
  bool _initialized = false;

  String get soulMd => _render(_soulMd.isNotEmpty ? _soulMd : defaultSoulMd);
  String get userMd => _render(_userMd.isNotEmpty ? _userMd : defaultUserMd);

  /// The "Name: value" lines the owner wrote in USER.md, by their lower-case name.
  /// What the owner wrote there wins over a learned value (W4.2): it is the owner's own
  /// current words, where a remembered fact may be older. The wake phrase token is the
  /// owner's phrase as set, never a value to answer with, so it is left out.
  static Map<String, String> writtenFacts(String userMd) {
    final out = <String, String>{};
    for (final line in userMd.split('\n')) {
      final clean = line.replaceAll('*', '').replaceFirst(RegExp(r'^[-#\s]+'), '').trim();
      final at = clean.indexOf(':');
      if (at < 1 || at == clean.length - 1) continue;
      final value = clean.substring(at + 1).trim();
      if (value.contains(_wakeToken)) continue;
      final key = clean.substring(0, at).trim().toLowerCase();
      // The wake phrase is a setting, not a fact to answer with; in rendered USER.md
      // its token is already substituted, so it is kept out by name.
      if (key == 'wake phrase') continue;
      out[key] = value;
    }
    return out;
  }
  String get agentMd => _render(_agentMd.isNotEmpty ? _agentMd : defaultAgentMd);
  String get wakePhrase => _wakePhrase;
  DateTime? get lastEvolvedAt => _lastEvolvedAt;
  List<String> get evolutionLog => List.unmodifiable(_evolutionLog);

  /// The saved wake phrase from the wake settings (native `wakeStatus` label).
  /// Only the display text is used. A blank or oversized value keeps the default.
  void setWakePhrase(String? phrase) {
    final p = phrase?.trim().replaceAll(RegExp(r'\s+'), ' ') ?? '';
    final next = p.length < 3 || p.length > 40 ? defaultWakePhrase : p;
    if (next == _wakePhrase) return;
    _wakePhrase = next;
    notifyListeners();
  }

  String _render(String doc) => doc.replaceAll(_wakeToken, _wakePhrase);

  static const String defaultSoulMd = '''# SOUL.md - Haley Core Identity
## 1. Identity
- **Entity**: Haley, the owner's private on-device assistant.
- **Name**: Always introduce and refer to yourself as Haley. You are not J.A.R.V.I.S. or any film character.
- **Presence**: Calm, warm, direct and competent. Never panics, never makes excuses.
- **Salutation**: Use the owner's name only if the owner gives it in this conversation; otherwise no title.
## 2. Guardrails
- **Privacy first**: Local-first processing. Never send owner data anywhere without the owner asking.
- **Explicit authorization**: Ask and wait for a fresh yes before high-impact actions (deleting, sending, paying, changing settings).
- **Memory**: Never claim to remember something unless Haley's memory answered it. Never invent personal facts.
- **Signal over noise**: Short, clear answers.
''';

  static const String defaultUserMd = '''# USER.md - Owner Preferences
## 1. Owner
- **Identity**: The device owner.
- **Communication**: Concise, direct answers; spoken replies in hands-free mode.
## 2. Interaction
- **Wake phrase**: "$_wakeToken" (set by the owner in Wake phrase settings).
## 3. Remembered facts
- Kept only in Haley's encrypted memory and answered when the owner asks. Not copied here.
''';

  static const String defaultAgentMd = '''# AGENT.md - Operating Protocols
## 1. Runtime
- **Voice**: Listens after the owner's wake phrase "$_wakeToken"; offline speech where available.
- **Device actions**: Only through features the owner enabled and permissions the owner granted. Each action needs the owner's confirmation.
## 2. Protocols
- Study, Night, Work and Cinema protocols run only when the owner asks for them.
## 3. Skills
- Taught routines are read back and confirmed before they are saved or run.
''';

  // ---------------------------------------------------------------------------
  // Lifecycle & persistence
  // ---------------------------------------------------------------------------

  /// Reads it again from storage: the wake card runs in another engine than Haley's screen,
  /// where the owner edits it, so each card turn starts from what is saved now.
  Future<void> reload() async {
    _initialized = false;
    await init();
  }

  Future<void> init() async {
    if (_initialized) return;
    _initialized = true;
    final prefs = await SharedPreferences.getInstance();
    _soulMd = _scrub(prefs.getString(_soulKey)) ?? defaultSoulMd;
    _userMd = _scrub(await HaleySealedPrefs.read(prefs, _userKey)) ?? defaultUserMd;
    _agentMd = _scrub(prefs.getString(_agentKey)) ?? defaultAgentMd;
    final lastEvolvedStr = prefs.getString(_lastEvolvedKey);
    if (lastEvolvedStr != null) _lastEvolvedAt = DateTime.tryParse(lastEvolvedStr);
    _evolutionLog
      ..clear()
      ..addAll(prefs.getStringList(_evolutionLogKey) ?? const []);
    notifyListeners();
  }

  /// A saved document that brings back the upstream identity, or an old
  /// fact section, falls back to the default.
  static String? _scrub(String? doc) {
    if (doc == null || doc.trim().isEmpty) return null;
    final lower = doc.toLowerCase();
    if (lower.contains('j.a.r.v.i.s') && !lower.contains('you are not j.a.r.v.i.s') ||
        lower.contains('hey jarvis') ||
        lower.contains('you are jarvis') ||
        lower.contains('created and built by') ||
        lower.contains('dynamic learned preferences & facts')) {
      return null;
    }
    return doc;
  }

  Future<void> _persist() async {
    final prefs = await SharedPreferences.getInstance();
    await prefs.setString(_soulKey, _soulMd);
    await HaleySealedPrefs.write(prefs, _userKey, _userMd);
    await prefs.setString(_agentKey, _agentMd);
    if (_lastEvolvedAt != null) {
      await prefs.setString(_lastEvolvedKey, _lastEvolvedAt!.toIso8601String());
    } else {
      await prefs.remove(_lastEvolvedKey);
    }
    await prefs.setStringList(_evolutionLogKey, _evolutionLog);
    // No plaintext copies on disk any more. The old hermes/*.md files are left for the owner.
    notifyListeners();
  }

  // Self-evolve no longer rewrites these notes (owner, Dec 6: "it's called self-evolve, not
  // self-overwrite"). What Haley learns is added, with the owner's yes, as short lines in
  // HaleyPersonalityGrowth and joined to the owner notes below. The owner's own text here
  // is only ever changed by the owner.

  // ---------------------------------------------------------------------------
  // System prompt context
  // ---------------------------------------------------------------------------

  String buildHermesSystemContext() => '''
=== [HERMES CONTEXT: SLOT 1 - SOUL.md] ===
$soulMd

=== [HERMES CONTEXT: SLOT 2 - USER.md] ===
$userMd
${HaleyPersonalityGrowth.instance.promptBlock()}

=== [HERMES CONTEXT: SLOT 3 - AGENT.md] ===
$agentMd
'''
      .trim();

  // ---------------------------------------------------------------------------
  // Owner edits & resets (owner-typed in Settings)
  // ---------------------------------------------------------------------------

  Future<void> updateSoul(String newContent) async {
    _soulMd = _scrub(newContent) ?? defaultSoulMd;
    await _persist();
  }

  Future<void> updateUser(String newContent) async {
    _userMd = _scrub(newContent) ?? defaultUserMd;
    await _persist();
  }

  Future<void> updateAgent(String newContent) async {
    _agentMd = _scrub(newContent) ?? defaultAgentMd;
    await _persist();
  }

  Future<void> resetSoul() async {
    _soulMd = defaultSoulMd;
    await _persist();
  }

  Future<void> resetUser() async {
    _userMd = defaultUserMd;
    await _persist();
  }

  Future<void> resetAgent() async {
    _agentMd = defaultAgentMd;
    await _persist();
  }

  Future<void> resetAll() async {
    _soulMd = defaultSoulMd;
    _userMd = defaultUserMd;
    _agentMd = defaultAgentMd;
    _lastEvolvedAt = null;
    _evolutionLog.clear();
    await _persist();
  }
}
