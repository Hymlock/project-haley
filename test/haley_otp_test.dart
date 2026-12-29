import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:private_agent/services/haley_otp.dart';
import 'package:private_agent/services/haley_skill_book.dart';
import 'package:shared_preferences/shared_preferences.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  const channel = MethodChannel('test/otp');
  final calls = <String>[];
  var typeReply = <String, Object>{'status': 'OK', 'app': 'Bank'};

  setUp(() {
    calls.clear();
    SharedPreferences.setMockInitialValues({});
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger.setMockMethodCallHandler(channel, (call) async {
      calls.add(call.method);
      return switch (call.method) {
        'type' => typeReply,
        'status' => {'on': true, 'auto': false, 'reader': true, 'screenControl': false, 'waiting': true, 'from': 'Messages'},
        _ => true,
      };
    });
  });

  test('voice asks the phone to type the code; Dart never holds it', () async {
    final otp = HaleyOtp(channel: channel);
    expect(HaleyOtp.wants('type the verification code'), isTrue);
    expect(HaleyOtp.wants('enter my 2FA code'), isTrue);
    expect(HaleyOtp.wants('type a message to Sam'), isFalse);
    final r = await otp.answer('Haley, type the code');
    expect(r!.spoken, 'Typed your code into Bank.');
    expect(r.spoken, isNot(matches(RegExp(r'\d{4}'))));
    typeReply = {'status': 'OFF'};
    expect((await otp.answer('enter the code'))!.spoken, contains('off'));
    typeReply = {'status': 'NO_FIELD'};
    expect((await otp.answer('fill in the code'))!.spoken, contains('Tap the code box'));
    await otp.answer('forget the code');
    expect(calls.last, 'forget');
  });

  test('switches: turning off also turns off automatic typing and forgets the code', () async {
    final otp = HaleyOtp(channel: channel);
    await otp.setOn(true);
    await otp.setAuto(true);
    final p = await SharedPreferences.getInstance();
    expect(p.getBool(HaleyOtp.keyAuto), isTrue);
    await otp.setOn(false);
    expect(p.getBool(HaleyOtp.keyType), isFalse);
    expect(p.getBool(HaleyOtp.keyAuto), isFalse);
    expect(calls, contains('forget'));
    final s = await otp.status();
    expect(s.waiting, isTrue);
    expect(s.screenControl, isFalse);
  });

  test('skill book', () {
    expect(HaleySkillBook.match('type the verification code')?.id, 'phone.otp_type');
  });
}
