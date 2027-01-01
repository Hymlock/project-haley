import 'haley_name_match.dart';
import 'haley_standard_commands.dart';

/// "Open X and Y" said as one request: X an app on the phone, Y what to do in it. Steps her
/// own routes do alone ("show me the timer") are split off before this (HaleyMultiRequest).
final class HaleyOpenThen {
  HaleyOpenThen._();

  static final _shape = RegExp(
      r'^(?:please\s+)?(?:(?:can|could|would)\s+you\s+)?(?:please\s+)?(?:open|launch|start|go\s+to|bring\s+up|pull\s+up)\s+(?:up\s+)?(.+?),?\s+(?:and\s+then|and|then)\s+(.+?)[.!?]*$',
      caseSensitive: false);

  /// The words in that shape, whatever the app part names. Null otherwise.
  static ({String app, String rest})? shape(String said) {
    final m = _shape.firstMatch(said.trim());
    if (m == null) return null;
    final app = m[1]!.trim(), rest = m[2]!.trim();
    return app.isEmpty || rest.isEmpty ? null : (app: app, rest: rest);
  }

  /// The plain app name: "the clock app" is "clock".
  static String name(String app) => HaleyNameMatch.plain(app)
      .replaceFirst(RegExp(r'^(?:the|my) '), '')
      .replaceFirst(RegExp(r' (?:app|application)$'), '');

  /// The words in that shape, and the app part is the exact name of an app on the phone ([labels])
  /// or the phone's clock. Null otherwise.
  static Future<({String app, String rest})?> read(String said, Future<List<String>> Function() labels) async {
    final it = shape(said);
    if (it == null) return null;
    final want = name(it.app);
    if (want.isEmpty) return null;
    if (HaleyStandardCommands.opensClock('open $want')) return it;
    try {
      return (await labels()).any((l) => name(l) == want) ? it : null;
    } on Object {
      return null;
    }
  }
}
