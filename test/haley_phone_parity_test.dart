// Phone assistant parity (Dec 9): web addresses, wallpaper, store, App info, front camera photo.
import 'package:flutter_test/flutter_test.dart';
import 'package:private_agent/services/haley_standard_commands.dart';

void main() {
  late List<IntentSpec> sent;
  HaleyStandardCommands std({String? pkg = 'com.android.chrome'}) => HaleyStandardCommands(
      launch: (s) async {
        sent.add(s);
        return true;
      },
      findPackage: (_) async => pkg);
  setUp(() => sent = []);

  test('a web address opens in the browser without the Online switch', () async {
    final r = await std().answer('open youtube.com');
    expect(sent.single.data, 'https://youtube.com');
    expect(r!.spoken, contains('in your browser'));
    await std().answer('open wikipedia org');
    expect(sent.last.data, 'https://wikipedia.org');
    await std().answer('go to example dot com');
    expect(sent.last.data, 'https://example.com');
    await std().answer('go to the website en.wikipedia.org/wiki/Cat');
    expect(sent.last.data, 'https://en.wikipedia.org/wiki/Cat'); // preserve the literal path
  });

  test('wallpaper, install, uninstall, app info and cache', () async {
    await std().answer('change my wallpaper');
    expect(sent.last.action, 'android.intent.action.SET_WALLPAPER');
    final i = await std().answer('install whatsapp');
    expect(sent.last.data, 'market://search?q=whatsapp&c=apps');
    expect(i!.spoken, contains('Tap Install'));
    final u = await std().answer('uninstall chrome');
    expect(sent.last.action, 'android.settings.APPLICATION_DETAILS_SETTINGS');
    expect(sent.last.data, 'package:com.android.chrome');
    expect(u!.spoken, contains('Tap Uninstall'));
    expect((await std().answer('clear the cache for chrome'))!.spoken, contains('Clear cache'));
    expect((await std().answer('open app info for chrome'))!.spoken, startsWith('Here is App info for chrome'));
    final none = await std(pkg: null).answer('uninstall frobnicator');
    expect(none!.spoken, contains('could not find one app'));
    expect(std().wants('get the weather'), isFalse);
    expect(std().wants('download the missing models'), isFalse);
  });

  test('front camera photo and the gallery', () async {
    await std().answer('take a picture with the front camera');
    expect(sent.last.action, 'android.media.action.STILL_IMAGE_CAMERA');
    await std().answer('open the gallery');
    expect(sent.last.data, 'content://media/external/images/media');
  });

  test('photo with a self-timer; go back a page', () async {
    final r = await std().answer('take a photo in 5 seconds');
    expect(sent.last.extras['android.intent.extra.TIMER_DURATION_SECONDS'], 5);
    expect(r!.spoken, contains('5 second timer'));
    await std().answer('take a selfie with a ten second timer');
    expect(sent.last.extras['android.intent.extra.TIMER_DURATION_SECONDS'], 10);
    expect(sent.last.extras['android.intent.extra.USE_FRONT_CAMERA'], true);
    expect(std().wants('go back a page'), isTrue);
    expect((await std().answer('put the call on speaker'))!.spoken, contains('Tap Speaker'));
  });
}
