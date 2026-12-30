// The windowless engine (headlessMain) gets every plugin's Android side in Dart, as Haley's
// screen does: without it, paths and the rest were the platform-interface default there, and
// the panel's file jobs said "The shared job queue is unavailable".
import 'dart:io';
import 'package:flutter_test/flutter_test.dart';

void main() {
  test('both engines start through the binding that registers the Dart plugins', () {
    final binding = File('lib/services/haley_undo_doors.dart').readAsStringSync();
    final ensure = binding.substring(binding.indexOf('static void ensure()'));
    // Once, first, before the binding and before the prefs door wraps the store.
    final once = ensure.substring(ensure.indexOf('if (!_made)'), ensure.indexOf('HaleyBinding();'));
    expect(once, contains('DartPluginRegistrant.ensureInitialized()'));
    final main = File('lib/main.dart').readAsStringSync();
    final headless = main.substring(main.indexOf('void headlessMain()'));
    expect(headless.substring(0, headless.indexOf('}')).trim().split('\n')[1].trim(), 'HaleyBinding.ensure();');
  });
}
