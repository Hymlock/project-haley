// "Check it's me" (Stage 5 security item, approved Dec 9): Android's fingerprint, face or screen-lock
// question before the few things that are hard to take back. Off by default; one switch in
// Permissions. With it off everything works as before, with the spoken yes alone.
import 'package:flutter/services.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'haley_voice_id.dart';

class HaleyOwnerCheck {
  HaleyOwnerCheck({MethodChannel? channel}) : _channel = channel ?? const MethodChannel('haley/owner_check');
  static HaleyOwnerCheck instance = HaleyOwnerCheck();

  final MethodChannel _channel;
  static const key = 'haley_owner_check';

  Future<bool> on() async {
    try {
      final p = await SharedPreferences.getInstance();
      await p.reload(); // the screen or the card may have changed it
      return p.getBool(key) ?? false;
    } on Object {
      return false;
    }
  }

  /// Null when [what] may go ahead: the switch is off, or it was the owner just now. Otherwise what
  /// to say. [what] names the action in the question ("Unlock Front Door").
  /// Another person's voice is asked too, with Know my voice on.
  Future<String?> stops(String what) async => await on() || await HaleyVoiceId.instance.other() ? _ask(what) : null;

  static const twiceKey = 'haley_buy_twice';
  static const allowKey = 'haley_tap_allow';

  Future<bool> _flag(String k) async {
    try {
      final p = await SharedPreferences.getInstance();
      await p.reload();
      return p.getBool(k) ?? false;
    } on Object {
      return false;
    }
  }

  /// Buying by a second yes instead of the phone's lock. A choice, never the default (owner, Dec 12).
  Future<bool> twice() => _flag(twiceKey);

  /// Pressing Allow on Android's permission box: the owner's own copy only, and off until turned on.
  Future<bool> allows() => _flag(allowKey);
  Future<bool> ownCopy() async {
    try {
      return await _channel.invokeMethod<bool>('ownCopy') ?? false;
    } on Object {
      return false;
    }
  }

  /// Either of the two makes something easier to do in the owner's place: turning it on is the
  /// owner's own lock, turning it off is free.
  Future<String?> setFlag(String k, bool value) async {
    if (value && await _secured()) {
      final why = await _ask(k == twiceKey ? 'Let a second yes stand for your lock when buying' : 'Let Haley tap Allow for you');
      if (why != null) return why;
    }
    await (await SharedPreferences.getInstance()).setBool(k, value);
    return null;
  }

  /// Before anything that buys or pays: the phone's own PIN, pattern, finger or face, whatever
  /// "Check it's me" says. [said]: the owner already gave a second yes to a read-back, which is
  /// enough only when they chose that.
  Future<String?> buys(String what, {bool said = false}) async => said && await twice() ? await stops(what) : await _ask(what);

  static final _spends = RegExp(
      r'\b(?:pay|buy|purchase|order now|check ?out|subscribe|transfer|send money|donate|bid'
      r'|(?:place|submit|confirm|complete|finish|authori[sz]e|make|proceed to|continue to) (?:\w+ ){0,4}(?:orders?|payments?|donation))\b', caseSensitive: false);

  /// "Confirm" alone says nothing by itself; under a price and an order it is the press that pays.
  static final _bare = RegExp(r'^\W*(?:confirm|submit|order|approve|authori[sz]e)(?: and (?:continue|confirm|submit))?\W*$', caseSensitive: false);
  static final _basket = RegExp(r'\b(?:total|subtotal|payments?|orders?|basket|cart|checkout)\b', caseSensitive: false);

  /// A button that may spend money, by its label. As HaleyScreenTapWords.spends on the card.
  ///
  /// "Subscribe" to a channel is free, and so is a title that asks something ("How to buy a house"):
  /// only those need a price in sight to count, in any app. Paying, buying and ordering always
  /// count, however long the label. [screen] is what can be read there; null or empty when nothing
  /// could, and then the lock is asked.
  static bool spends(String label, [String? screen]) {
    if (_bare.hasMatch(label)) return screen == null || screen.trim().isEmpty || _price.hasMatch(screen) && _basket.hasMatch(screen);
    if (!_spends.hasMatch(label)) return false;
    final pays = _spends.hasMatch(label.replaceAll(RegExp(r'\bsubscribe\b', caseSensitive: false), ' ')) && !_asks.hasMatch(label);
    return pays || screen == null || screen.trim().isEmpty || _price.hasMatch('$label $screen');
  }

  static final _asks = RegExp(r'^\W*(?:how|why|what|when|where|who)\b', caseSensitive: false);
  static final _price = RegExp(
      r'\p{Sc} ?\d|\d ?\p{Sc}|\b(?:usd|eur|gbp|cad|aud|chf) ?\d|\d ?(?:usd|eur|gbp|cad|aud|chf|kr|zł)\b'
      r'|\bper (?:week|month|year)\b|\d ?/ ?(?:wk|week|mo|month|yr|year)\b', caseSensitive: false, unicode: true);

  /// Asks whatever the switch says, for handing over everything Haley knows. A phone without a
  /// screen lock has nothing to ask with, and then it goes ahead.
  Future<String?> ask(String what) async => await _secured() ? _ask(what) : null;

  /// As [ask], but a phone with no screen lock proves nothing, and that is said.
  Future<String?> proves(String what) => _ask(what);

  /// Turning it on needs a screen lock; turning it off needs the check itself. Null when done.
  Future<String?> setOn(bool value) async {
    // With the screen lock gone there is nothing left to check with, so it can always be turned off.
    if (value || await _secured()) {
      final why = await _ask(value ? 'Turn on the owner check' : 'Turn off the owner check');
      if (why != null) return why;
    }
    await (await SharedPreferences.getInstance()).setBool(key, value);
    return null;
  }

  Future<bool> _secured() async {
    try {
      return await _channel.invokeMethod<bool>('available') ?? true;
    } on Object {
      return true;
    }
  }

  Future<String?> _ask(String what) async {
    String? answer;
    try {
      answer = await _channel.invokeMethod<String>('ask', {'what': what}).timeout(const Duration(seconds: 70));
    } on Object {
      answer = null;
    }
    return switch (answer) {
      'OK' => null,
      'NO' => "I couldn't check it was you, so I left it.",
      'NONE' => 'Your phone has no screen lock, so I cannot check it is you. Set one in Android settings, then ask again.',
      'LOCKED' => 'Unlock your phone first, then ask again.',
      'BUSY' => 'Android is still asking about something else. Answer that first.',
      _ => 'The check did not open, so I left it.',
    };
  }

  static final _money = RegExp(
      r"[$€£]\s?\d|\b\d[\d,.]*\s?(?:dollars?|bucks|euros?|pounds?|usd|eur|gbp)\b"
      r'|\b(?:wire|transfer|send|pay|lend|owe|venmo|zelle|cash ?app|paypal|deposit)\b.{0,30}\b(?:\d{2,}|money|payment|rent|cash)\b'
      // In words: "five hundred dollars", "lend me two hundred", "a grand", "two k".
      r'|\b(?:ten|twenty|thirty|forty|fifty|sixty|seventy|eighty|ninety|hundred|thousand|million|one|two|three|four|five|six|seven|eight|nine)\s(?:dollars?|bucks|euros?|pounds?)\b'
      r'|\b(?:wire|transfer|send|sent|pay|paid|lend|lent|loan|borrow|owe|venmo|zelle|paypal|deposit|give|gave|cost|costs)\b.{0,30}\b(?:hundred|thousand|\d+k|(?:a|one|two|three|four|five|six|seven|eight|nine|ten|twenty) (?:k|grand))\b'
      r'|\b(?:a|one|two|three|four|five|six|seven|eight|nine|ten|twenty|\d+) grand\b(?! (?:piano|time|total|slam|finale|opening|old|tour|view|day|idea|plan|prix|kids?|children))'
      r'|\b(?:account|routing|card|sort code|iban|pin)\b.{0,15}\d{3,}',
      caseSensitive: false);

  static final _payAction = RegExp(
      r'\b(?:pay|pays|paying|payments?|payouts?|refunds?|refunding|purchas(?:e|es|ing)|buy|buys|buying|checkout|check out|donat(?:e|es|ion|ions)|withdraw(?:s|al|als)?|deposits?|money|funds|wire transfers?)\b'
      r'|\bcharges? (?:an? |the |your )?(?:customer|card|account|credit)\b'
      r'|\b(?:place|places|submit|submits|create|creates) (?:an? |the )?orders?\b');

  /// A connected service's action that moves money, by what it is called, what the service says it
  /// does, or the values in it ("create_payment", "refundCharge", "Sends funds to a person").
  static bool moneyAction(String name, String title, String about, Iterable<Object?> values) {
    // Names come as create_payment and createPayment.
    final words = '$name. $title. $about'
        .replaceAllMapped(RegExp(r'([a-z0-9])([A-Z])'), (m) => '${m[1]} ${m[2]}')
        .replaceAll(RegExp(r'[_\-/]+'), ' ')
        .toLowerCase();
    return _payAction.hasMatch(words) || aboutMoney('$title ${values.join(' ')}');
  }

  /// A message about paying or with account numbers in it.
  static bool aboutMoney(String body) => _money.hasMatch(body);
}
