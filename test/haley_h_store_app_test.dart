import 'package:flutter_test/flutter_test.dart';
import 'package:private_agent/services/haley_first_slice.dart';

void main() {
  test(
    'app orders keep the store target; general downloads and updates do not enter it',
    () {
      expect(requestedStoreApp('install Instagram'), 'Instagram');
      expect(requestedStoreApp('download WhatsApp'), 'WhatsApp');
      expect(requestedStoreApp('get Spotify app'), 'Spotify');
      expect(
        requestedStoreApp(
          'could you install Microsoft Word from Google Play Store?',
        ),
        'Microsoft Word',
      );
      for (final other in [
        'download this file',
        'download my calendar',
        'download a new model',
        'install APK',
        'install updates',
        'get my appointments',
        'get application data',
        'how to install Instagram',
        'download https://example.invalid/test',
      ]) {
        expect(requestedStoreApp(other), isNull, reason: other);
      }
    },
  );
}
