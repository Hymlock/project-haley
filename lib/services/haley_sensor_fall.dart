// The fall check (design 8.4; #2303 item 1): it stays off until the owner
// names the contact it would message. The name is matched against Contacts
// (several matches are asked, through HaleyNameMatch), its number is stored,
// and the Text permission is asked here. The watcher lives in
// HaleyContextWatch while she runs; the countdown and the SMS are native,
// and either engine settles them by saying she is okay.
import 'package:flutter/services.dart';
import 'haley_name_match.dart';
import 'haley_questions.dart';
import 'package:flutter/foundation.dart';
import 'package:permission_handler/permission_handler.dart' as grants;
import 'package:flutter_contacts/flutter_contacts.dart';
import 'package:shared_preferences/shared_preferences.dart';

abstract final class HaleySensorFall {
  static const onKey = 'haley_sensor_fall';
  static const contactKey = 'haley_sensor_fall_contact';
  static const numberKey = 'haley_sensor_fall_number';
  static const _channel = MethodChannel('haley/sensor_record');

  @visibleForTesting
  static Future<List<Contact>?> Function(String)? resolve;
  @visibleForTesting
  static Future<bool> Function()? requestText;

  static Future<bool> on() async {
    try { return await _channel.invokeMethod<bool>('fallStatus') == true; }
    on Exception { return false; }
  }

  static Future<String> contact() async {
    final p = await SharedPreferences.getInstance();
    await p.reload();
    return p.getString(contactKey) ?? '';
  }
  static Future<String> number() async =>
      (await SharedPreferences.getInstance()).getString(numberKey) ?? '';

  static Future<String> problem() async {
    try {
      final status = await _channel.invokeMapMethod<String,Object?>('status');
      return status?['fallFailure'] as String? ?? '';
    } on Exception { return ''; }
  }

  static bool? response(String words) {
    final t = words.toLowerCase().trim().replaceAll('\u2019', "'")
        .replaceAll(RegExp(r'[.!?,]+$'), '').replaceAll(RegExp(r'\s+'), ' ');
    if (RegExp(r"^(?:yes|(?:yes,? )?(?:(?:i'm|im|i am) )?(?:ok|okay|fine|all right|alright|safe))$").hasMatch(t)) return true;
    if (RegExp(r"^(?:no|help(?: me)?|(?:(?:i'm|im|i am) )?not (?:ok|okay|fine|safe))$").hasMatch(t)) return false;
    return null;
  }

  static Future<String?> handle(String words) async {
    final safe = response(words);
    if (safe == null) return null;
    // A plain yes or no belongs to the question she is asking; "I'm okay" and "help" stay the fall check's.
    if (HaleyQuestions.instance.current != null && const {'yes', 'no'}.contains(words.toLowerCase().replaceAll(RegExp(r'[^a-z]'), ''))) return null;
    try {
      if (await _channel.invokeMethod<bool>(safe ? 'fallOk' : 'fallHelp') != true) return null;
      return safe ? 'Fall check cancelled. No text was sent.' : 'I asked your phone to send the fall check text.';
    } on Object { return null; }
  }

  /// Contacts matching a spoken name, with numbers. Null when Contacts cannot
  /// be read (the caller says why); empty when nobody matches.
  static Future<List<Contact>?> matchesFor(String name) async {
    if (resolve != null) return resolve!(name);
    try {
      if (!await FlutterContacts.permissions.has(PermissionType.read)) {
        final asked = await FlutterContacts.permissions.request(PermissionType.read);
        if (asked != PermissionStatus.granted && asked != PermissionStatus.limited) return null;
      }
      final all = await FlutterContacts.getAll(properties: {ContactProperty.phone});
      final q = name.toLowerCase();
      return [
        for (final c in all)
          if ((c.displayName ?? '').toLowerCase().contains(q) && c.phones.isNotEmpty) c,
      ];
    } on Object {
      return null;
    }
  }

  /// Store one resolved person and turn the check on for them.
  static Future<String> storeAndTurnOn(Contact picked, String spokenName) async {
    final name = picked.displayName ?? spokenName;
    final distinct = <String,Phone>{};
    for (final phone in picked.phones) {
      final key = (phone.normalizedNumber ?? phone.number).replaceAll(RegExp(r'[^0-9+]'), '');
      if (key.isNotEmpty) distinct[key] = phone;
    }
    if (distinct.isEmpty) return 'I could not find a phone number for that contact.';
    final mobiles = distinct.values.where((p) => p.label.label == PhoneLabel.mobile).toList();
    if (mobiles.length == 1 || distinct.length == 1) {
      return _configure(name, (mobiles.length == 1 ? mobiles.single : distinct.values.single).number);
    }
    final options = <String,String>{};
    for (final entry in distinct.entries) {
      final number = entry.key;
      final end = number.length > 4 ? number.substring(number.length - 4) : number;
      final label = entry.value.label.label.name;
      final choice = '$label ending in $end';
      options[options.containsKey(choice) ? '$choice (option ${options.length + 1})' : choice] = entry.value.number;
    }
    return HaleyNameMatch.instance.ask('fall number', name, options.keys.toList(),
        (answer) => _configure(name, options[answer]!), keep:false, strict:true);
  }

  static Future<String> turnOn() async => _configure(await contact(), await number());

  static Future<String> _configure(String name, String phone) async {
    if (name.trim().isEmpty || phone.trim().isEmpty) {
      return 'The fall check stays off until you name the contact it should message. Say "turn on fall check for" and their name.';
    }
    try {
      final allowed = requestText != null ? await requestText!() :
          await grants.Permission.sms.isGranted || (await grants.Permission.sms.request()).isGranted;
      if (!allowed) return 'I need Text permission. Allow Text in Permissions.';
      final result = await _channel.invokeMethod<String>('fallConfigure',
          {'enable':true, 'name':name, 'number':phone});
      if (result != 'saved') return result ?? 'I could not start the fall check.';
      return 'Fall check is on. I will ask if you are okay and text $name if you do not answer in one minute.';
    } on Exception { return 'Open Sensors to check Text and Contacts permissions and start the fall check.'; }
  }

  static Future<bool> disable() async {
    try {
      final result = await _channel.invokeMethod<String>('fallConfigure', {'enable':false});
      return result == 'saved';
    } on Exception { /* No confirmation from Android. */ }
    return false;
  }

  static Future<String> turnOff() async {
    return await disable() ? 'Fall check is off. Your contact is kept.' : 'I could not confirm that the fall check stopped. Check Sensors.';
  }
}

enum FallState { idle, asking, answered }

/// "Test the fall check": the question and its answer, tried out. Nothing is ever sent from here; the
/// real watch and its countdown are the phone's own (HaleyContextWatch, HaleyFallCheck).
final class FallEscalation {
  FallEscalation({this.wait = const Duration(seconds: 60)});

  final Duration wait;
  FallState state = FallState.idle;
  DateTime? _since;
  String contact = '';

  String raise(DateTime now, String contactName) {
    contact = contactName;
    _since = now;
    state = FallState.asking;
    return 'This is only a test; nothing is sent to anyone. In a real check I ask: are you okay? '
        'Say "I\'m okay" to try it. With no answer in ${wait.inSeconds} seconds I would text $contact.';
  }

  /// The test has run its time without an answer.
  bool over(DateTime now) => _since != null && now.difference(_since!) >= wait;

  /// The owner's answer while asking. True when it settled the check.
  bool answer(String words, DateTime now) {
    if (state != FallState.asking) return false;
    if (HaleySensorFall.response(words) == true) {
      state = FallState.answered;
      return true;
    }
    return false;
  }
}
