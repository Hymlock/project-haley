// The one-time app registrations that let Google and Microsoft show their own sign-in page for
// Haley. These are public client IDs, not secrets: Haley signs in with PKCE and has no client
// secret. Each comes from the owner's own registration (Google Cloud console, Microsoft Entra);
// an empty one means that service's Connect button says it is not set up yet. A build may also
// pass them with --dart-define=HALEY_GOOGLE_CLIENT_ID=... / HALEY_MICROSOFT_CLIENT_ID=...
import 'dart:io';

final class HaleyAccountKeys {
  const HaleyAccountKeys._();

  /// Haley's Android package; Google's Android client is registered for it, and the sign-in
  /// page comes back to Haley on this scheme (appAuthRedirectScheme in build.gradle.kts).
  ///
  /// The app's own id, as Android started it ("id" or "id:process"): the permanent one, its test
  /// build and the old test install share this code, so no id is written here.
  static String package = _running();

  static String _running() {
    try {
      final id = String.fromCharCodes(File('/proc/self/cmdline').readAsBytesSync().takeWhile((b) => b != 0)).split(':').first;
      if (Platform.isAndroid && RegExp(r'^[a-zA-Z]\w*(\.\w+)+$').hasMatch(id)) return id;
    } on FileSystemException {
      // Not on a phone.
    }
    return 'haley.unknown';
  }

  /// Google Cloud console, OAuth client of type Android for [package] (custom URI scheme turned
  /// on under Advanced settings). Gmail, Google Drive and YouTube.
  static const google = String.fromEnvironment('HALEY_GOOGLE_CLIENT_ID',
      defaultValue: '2774005862-v4jchbpft5u82ld8b5nh7804fbbcbg0f.apps.googleusercontent.com');

  /// Microsoft Entra app registration, platform "Mobile and desktop applications", redirect URI
  /// `[package]://auth`, personal and work accounts. Outlook, Hotmail
  /// and Live mail.
  static const microsoft = String.fromEnvironment('HALEY_MICROSOFT_CLIENT_ID',
      defaultValue: '1b31f443-c5af-474b-bed2-42ca389bb78c');
}
