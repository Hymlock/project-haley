import 'package:flutter/foundation.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:private_agent/services/haley_screen_diagnostic.dart';

void main() {
  test('layout errors retain only the overflow measurement and direction', () {
    final details = FlutterErrorDetails(
      exception: FlutterError(
        'A RenderFlex overflowed by 42 pixels on the bottom.',
      ),
    );
    expect(
      haleyScreenDiagnostic(details),
      'screen error: RenderFlex overflow by 42 px on bottom',
    );
  });

  test('general errors retain only a diagnostic category', () {
    final details = FlutterErrorDetails(
      exception: FlutterError('Could not display a sample document.'),
      context: ErrorDescription('opening a sample document'),
    );
    expect(haleyScreenDiagnostic(details), 'screen error: FlutterError [Flutter framework]');
  });
}
