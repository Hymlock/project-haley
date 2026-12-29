import 'haley_both_ways.dart';

void seedWebReader(HaleyBothWays h, List<Object?> read) {
  read.clear();
  h.answers.addAll({
    'com.privateagent/accessibility.screenHelp': (args) {
      if ((args as Map)['readText'] != true) throw StateError('Explicit screen read required');
      return {'status': 'ok', 'text': 'The train museum opens at ten.'};
    },
    'haley/reader.handle': (_) => throw StateError('A displayed web page is not a book'),
    'haley/reader.status': (_) => {'active': false},
    'haley/reader.books': (_) => [],
    'haley/reader.readText': (args) {
      read.add(args);
      return 'Reading the screen.';
    },
  });
}
