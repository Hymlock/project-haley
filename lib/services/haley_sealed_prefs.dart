import 'dart:io' show Platform;
import 'package:flutter/services.dart';
import 'package:shared_preferences/shared_preferences.dart';

/// Personal text kept in preferences, sealed by an Android Keystore key (security sweep S-9,
/// Dec 9). Conversation history, notes, to-dos, calendar items, the owner's USER notes and
/// task history were plain text inside the app's storage. Each is now stored as
/// "hs1:" + AES-256-GCM ciphertext made on the native side (HaleySecrets), bound to its key.
/// A plain value from an older build is still read, and sealed on its next write. Where the
/// sealing channel is missing (host tests) the value is written as before, so nothing is lost.
class HaleySealedPrefs {
  static const _channel = MethodChannel('haley/secrets');
  static const prefix = 'hs1:';

  /// The preference keys that hold personal text.
  static const keys = <String>{
    'jarvis_memory_history_v1',
    'jarvis_notes_knowledge_v1',
    'jarvis_todos_v1',
    'jarvis_calendar_items_v1',
    'hermes_user_md_v2',
    'task_history_v1',
    'haley.studio.history.v1',
    'haley.studio.graphs.v1',
    'haley_experience',
    'haley_taught_skills_v1', 'skill_memory_v1',
    'haley_macro_active',
    'jarvis_workflows_v1',
  };

  static String _name(String key) => 'pref:$key';

  /// The plain text of a stored value (sealed or not); null when it cannot be opened.
  static Future<String?> open(String key, String? stored) async {
    if (stored == null || !stored.startsWith(prefix)) return stored;
    try {
      return await _channel.invokeMethod<String>('open', {'name': _name(key), 'value': stored.substring(prefix.length)});
    } on Object {
      return null;
    }
  }

  /// Keys whose sealed value could not be opened on the last read. A write to one is refused,
  /// so a list that only looked empty never overwrites the real one.
  static final _unreadable = <String>{};

  static Future<String?> read(SharedPreferences prefs, String key) async {
    final stored = prefs.getString(key);
    final plain = await open(key, stored);
    if (stored != null && plain == null) {
      _unreadable.add(key);
    } else {
      _unreadable.remove(key);
    }
    return plain;
  }

  static Future<bool> write(SharedPreferences prefs, String key, String value) async {
    if (_unreadable.contains(key) && (prefs.getString(key) ?? '').startsWith(prefix)) return false;
    String? sealed;
    try {
      sealed = await _channel.invokeMethod<String>('seal', {'name': _name(key), 'value': value});
    } on Object {
      sealed = null;
    }
    if ((sealed == null || sealed.isEmpty) &&
        (Platform.isAndroid || (prefs.getString(key) ?? '').startsWith(prefix))) return false;
    return prefs.setString(key, sealed == null || sealed.isEmpty ? value : '$prefix$sealed');
  }
}
