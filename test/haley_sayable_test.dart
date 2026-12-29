import 'package:flutter_test/flutter_test.dart';
import 'package:private_agent/services/haley_speech_text.dart';
import 'package:private_agent/services/voice_service.dart';

/// Owner, Dec 6: "it's speaking emojis and it's speaking quotations and other symbols".
void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  test('emoji, flags, skin tones and emoticons are not spoken', () {
    expect(haleySayable('Great job! 🎉👍🏽 Have fun 🇺🇸 :)'), 'Great job! Have fun');
    expect(haleySayable('I ❤️ this 👨‍👩‍👧'), 'I this');
    expect(haleySayable('🔥🔥🔥'), '');
  });

  test('quote marks and brackets are not read; apostrophes stay', () {
    expect(haleySayable('She said "hello" and «bonjour».'), 'She said hello and bonjour.');
    expect(haleySayable('It’s the ‘best’ (really) [maybe] {ok}.'), "It's the best really maybe ok.");
    expect(haleySayable("Don't stop"), "Don't stop");
  });

  test('symbols with meaning are said as words', () {
    expect(haleySayable('Battery at 80%.'), 'Battery at 80 percent.');
    expect(haleySayable('It costs \$5.99, or \$1.'), 'It costs 5.99 dollars, or 1 dollar.');
    expect(haleySayable('£20 and €3'), '20 pounds and 3 euros');
    expect(haleySayable('Salt & pepper'), 'Salt and pepper');
    expect(haleySayable('It is 72°F outside, 22 °C inside.'), 'It is 72 degrees Fahrenheit outside, 22 degrees Celsius inside.');
    expect(haleySayable('Room #4, 2 + 2 = 4'), 'Room number 4, 2 plus 2 equals 4');
    expect(haleySayable('Open 9-5 pm, ~10 people'), 'Open 9 to 5 pm, about 10 people');
    expect(haleySayable('Home → Settings and/or Wi-Fi'), 'Home to Settings and or Wi-Fi');
    expect(haleySayable('Mail me at a@b.com'), 'Mail me at a at b.com');
    expect(haleySayable('Wait... really — yes'), 'Wait. really, yes');
    expect(haleySayable('See https://example.invalid/x?y=1 now'), 'See a link now');
  });

  test('every voice path in Dart uses it, after the markdown step', () {
    final v = VoiceService.instance;
    expect(v.sanitizeForSpeech('## Done ✅\n- **"Buy milk"** (2 L) — \$3'), 'Done. Buy milk 2 L, 3 dollars.');
    expect(v.sanitizeForSpeech('J.A.R.V.I.S. is here 😊'), 'Haley is here');
    // Applying it twice changes nothing (the online voice cleans again).
    const once = 'Battery at 80 percent, 5 dollars and a link.';
    expect(haleySayable(once), once);
  });
}
