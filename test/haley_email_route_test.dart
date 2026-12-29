// HaleyEmailRoute: "draft an email to <address> saying <text>" opens the phone's mail composer
// with the address, the subject when one was said, and the owner's own words. Never sends,
// never asks a model, and answers once.
import 'package:flutter_test/flutter_test.dart';
import 'package:private_agent/services/haley_email_route.dart';

void main() {
  test('reads the address, subject and words the way the owner says them', () {
    final a = HaleyEmailRoute.read('draft an email to sam@example.com saying this is a test')!;
    expect((a.address, a.subject, a.body), ('sam@example.com', '', 'this is a test'));
    final spoken = HaleyEmailRoute.read('Can you write an email to Ann at Example dot com about Friday saying see you there?')!;
    expect((spoken.address, spoken.subject, spoken.body), ('ann@example.com', 'Friday', 'see you there'));
    final subject = HaleyEmailRoute.read('compose an email to jo.smith+work@example.co.uk with the subject Rent saying the heater is fixed')!;
    expect((subject.address, subject.subject, subject.body), ('jo.smith+work@example.co.uk', 'Rent', 'the heater is fixed'));
    final verb = HaleyEmailRoute.read('email sam@example.com that I am running late')!;
    expect((verb.address, verb.body), ('sam@example.com', 'I am running late'));
    expect(HaleyEmailRoute.read('send an email to sam@example.com, saying hi')!.address, 'sam@example.com');
  });

  test('not an email to one address: the document tools, texts and questions keep their routes', () {
    for (final other in [
      'email this document to sam@example.com',
      'draft an email with this document to sam@example.com',
      'email the photo to ann at example dot com',
      'text Sam that I am late',
      'send Gabriel a text saying hi',
      'what is an email',
      'check my email',
      'write a letter to my landlord',
      'email my boss',
    ]) {
      expect(HaleyEmailRoute.read(other), isNull, reason: other);
    }
  });

  test('the composer link carries the address, subject and words; nothing else', () {
    final out = HaleyEmailRoute.answer('draft an email to sam@example.com about lunch & plans saying meet at 1? ok')!;
    expect(out.launch.toString(), 'mailto:sam@example.com?subject=Lunch%20%26%20plans&body=Meet%20at%201%3F%20ok');
    expect(out.spoken, contains('Nothing is sent until you press send'));
    expect(HaleyEmailRoute.answer('draft an email to sam@example.com saying this is a test')!.launch.toString(),
        'mailto:sam@example.com?body=This%20is%20a%20test');
  });

  test('no single address, or no words: one honest answer, nothing opened', () {
    final name = HaleyEmailRoute.answer('draft an email to my boss saying I am sick')!;
    expect(name.launch, isNull);
    expect(name.spoken, contains('nothing was written'));
    final two = HaleyEmailRoute.answer('draft an email to a@example.com and b@example.com saying hi')!;
    expect(two.launch, isNull);
    final empty = HaleyEmailRoute.answer('draft an email to sam@example.com')!;
    expect(empty.launch, isNull);
    expect(empty.spoken, 'What should the email to sam@example.com say?');
  });
}