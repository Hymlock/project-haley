import 'package:permission_handler/permission_handler.dart';

import 'haley_shell.dart';

/// Whether Android lets Haley show notifications (owner, Dec 13: it must be noticed and said, on
/// every install). One check for everything that tells the owner something later: the home page
/// shows it while they are off, and a reply that promises a notification says it would not show.
abstract final class HaleyNotesCheck {
  /// Known to be off. Unknown counts as on, so nothing is said on a guess.
  static bool off = false;

  static Future<bool> Function() allowed = () async {
    try {
      return await Permission.notification.isGranted;
    } on Object {
      return true;
    }
  };

  static Future<bool> refresh() async => off = !await allowed();

  /// Asks Android; where it no longer asks, Haley's page in its settings opens.
  static Future<void> turnOn() async {
    off = !await HaleyShell.notesAllowed();
    if (off) await openAppSettings();
  }

  static final _later = RegExp(
      r"\b(?:(?:reminder|alert)\b[^.?!]*\b(?:set|on|added|saved|started)\b|(?:set|started|added|saved)\b[^.?!]*\b(?:reminder|alert)\b|"
      r"i(?:'ll|’ll| will) (?:remind|alert|notify|tell|let) you\b)",
      caseSensitive: false);
  static const _said = 'Notifications are off for Haley, so nothing would show on your screen. Allow Notifications in Permissions.';

  /// Whether [reply] promises something that comes as a notification.
  static bool promises(String reply) => _later.hasMatch(reply);

  static String warn(String reply) =>
      !off || reply.trimRight().endsWith('?') || reply.contains('otifications') || !_later.hasMatch(reply) ? reply : '${reply.trimRight()} $_said';
}
