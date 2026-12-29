import 'package:flutter_test/flutter_test.dart';
import 'package:private_agent/services/haley_phone_sounds.dart';
import 'package:private_agent/services/haley_skill_book.dart';

void main() {
  final item = <Object?, Object?>{'id': 'a1', 'version': 'f' * 64, 'label': 'Rain chime'};

  HaleyPhoneSounds make(List<String> log, {bool allowed = true, String prepare = 'REVIEW', String confirm = 'OK'}) =>
      HaleyPhoneSounds(
        allowed: () => allowed,
        call: (method, [args]) async {
          log.add(method);
          return switch (method) {
            'prepareSound' => {'status': prepare, 'token': 't1', 'name': 'Rain chime', 'type': (args as Map)['type']},
            'confirmSound' => {'status': confirm},
            _ => null,
          };
        },
      );

  test('off by default switch: nothing is asked of Android', () async {
    final log = <String>[];
    expect(await make(log, allowed: false).setAs(item, PhoneSound.ringtone, (_, _) async => true), contains('are off'));
    expect(log, isEmpty);
  });

  test('asks first, then confirms with Android', () async {
    final log = <String>[];
    String? asked;
    final said = await make(log).setAs(item, PhoneSound.alarm, (name, what) async {
      asked = '$name|$what';
      return true;
    });
    expect(asked, 'Rain chime|alarm sound');
    expect(said, 'Rain chime is now your alarm sound.');
    expect(log, ['prepareSound', 'confirmSound']);
  });

  test('a no changes nothing; missing grant and failures are reported', () async {
    final log = <String>[];
    expect(await make(log).setAs(item, PhoneSound.ringtone, (_, _) async => false), 'Nothing changed.');
    expect(log, ['prepareSound', 'cancelSound']);
    expect(await make([], prepare: 'NEEDS_WRITE_SETTINGS').setAs(item, PhoneSound.ringtone, (_, _) async => true),
        contains('Modify system settings'));
    expect(await make([], confirm: 'FAILED').setAs(item, PhoneSound.notification, (_, _) async => true),
        contains('did not confirm'));
  });

  test('switch revoked during review prevents a confirmation call', () async {
    var allowed = true;
    final methods = <String>[];
    final p = HaleyPhoneSounds(allowed: () => allowed, call: (method, [args]) async {
      methods.add(method);
      if (method == 'prepareSound') {
        expect(args, {'id': 'a1', 'version': 'f' * 64, 'type': 'notification', 'name': 'Rain chime'});
        return {'status': 'REVIEW', 'token': 't1', 'name': 'Rain chime', 'type': 'notification'};
      }
      return null;
    });
    expect(await p.setAs(item, PhoneSound.notification, (_, _) async {
      allowed = false;
      return true;
    }), 'Nothing changed.');
    expect(methods, ['prepareSound', 'cancelSound']);
  });

  test('skill book entry', () {
    expect(HaleySkillBook.match('set that sound as my ringtone')?.id, 'media.phone_sound');
  });

  test('only a known action with an exact presented version can show a review', () {
    expect(HaleyPhoneSounds.reviewKind('review-ringtone', 'exact-v1'), PhoneSound.ringtone);
    expect(HaleyPhoneSounds.reviewKind('review-alarm', 'exact-v1'), PhoneSound.alarm);
    expect(HaleyPhoneSounds.reviewKind('review-notification', 'exact-v1'), PhoneSound.notification);
    for (final version in [null, 4, '', '  ']) {
      expect(HaleyPhoneSounds.reviewKind('review-alarm', version), isNull);
    }
    expect(HaleyPhoneSounds.reviewKind('apply-alarm', 'exact-v1'), isNull);
  });
}