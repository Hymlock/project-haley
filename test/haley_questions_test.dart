// One reading of yes and no, one waiting question, and "don't ask again" for all of them (audit finding 4).
import 'package:flutter_test/flutter_test.dart';
import 'package:private_agent/services/haley_approvals.dart';
import 'package:private_agent/services/haley_name_match.dart';
import 'package:private_agent/services/haley_questions.dart';
import 'package:shared_preferences/shared_preferences.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  final asked = HaleyQuestions.instance;
  late Set<String> open;
  String ask(String owner, {String? always, Set<String> verbs = const {}, String words = 'To Sam: "hi". Send it?'}) {
    open.add(owner);
    return asked.ask(owner, words, waiting: () => open.contains(owner), drop: () => open.remove(owner), always: always, verbs: verbs);
  }

  setUp(() async {
    SharedPreferences.setMockInitialValues({});
    open = {};
    asked.clear();
    HaleyNameMatch.instance.clear();
    await HaleyApprovals.instance.refresh();
    for (final f in HaleyApprovals.features) {
      if (HaleyApprovals.instance.isAlways(f.id)) await HaleyApprovals.instance.setAlways(f.id, false);
    }
  });

  test('the whole of what was said is the answer', () {
    const send = {'send'};
    for (final y in ['yes', 'Yes please.', 'yeah, go ahead', 'send it', 'ok do it', "that's right"]) {
      expect(HaleyReply.read(y, verbs: send), HaleyReply.yes, reason: y);
    }
    for (final n in ['no', 'No thanks', "don't send it", 'cancel', 'not now', 'never mind', 'leave it']) {
      expect(HaleyReply.read(n, verbs: send), HaleyReply.no, reason: n);
    }
    for (final a in ["yes, and don't ask again", "Yes, don't ask me again", 'always', 'always send it']) {
      expect(HaleyReply.read(a, verbs: send), HaleyReply.always, reason: a);
    }
    for (final other in ['yes and play some music', 'cancel my alarm', 'delete it', 'what time is it', 'send Sam a text']) {
      expect(HaleyReply.read(other, verbs: send), isNull, reason: other);
    }
  });

  test('only the newest question can be answered', () {
    ask('texting', always: 'send.text');
    ask('documents', always: 'files.delete', words: 'Delete notes.txt? Say yes to continue.');
    expect(open, {'documents'}, reason: 'the text can no longer be sent by that yes');
    expect(asked.current!.owner, 'documents');
    HaleyNameMatch.instance.ask('app', 'maps', const ['Maps', 'Maps Go'], (_) async => 'ok');
    expect(open, isEmpty);
    expect(HaleyQuestions.choices, ['Maps', 'Maps Go']);
  });

  test('buttons: yes, no, and not asking again where that can be allowed', () {
    ask('texting', always: 'send.text');
    expect(HaleyQuestions.choices, ['Yes', "Yes, don't ask again", 'No']);
    ask('router');
    expect(HaleyQuestions.choices, ['Yes', 'No']);
    open.clear();
    expect(HaleyQuestions.choices, isEmpty);
  });

  test('"do not ask again" is a yes now and no question next time', () async {
    ask('texting', always: 'send.text', verbs: const {'send'});
    expect(await asked.heard("yes, and don't ask again"), 'yes');
    expect(asked.takeNote(), contains("won't ask before"));
    expect(asked.takeNote(), isNull);
    expect(HaleyApprovals.instance.isAlways('send.text'), isTrue);
    open.clear();
    final said = HaleyQuestions.answeringItself(() => ask('texting', always: 'send.text'));
    expect(said, 'To Sam: "hi".');
    expect(asked.takeItself(), isTrue);
    expect(asked.takeItself(), isFalse, reason: 'once');
    // Nobody is there to give the yes: the question is asked in full.
    expect(ask('texting', always: 'send.text'), endsWith('Send it?'));
    expect(asked.hasItself, isFalse);
  });

  test('money and the boxes of Android are always asked', () async {
    for (final id in HaleyApprovals.neverSkipped) {
      expect(await HaleyApprovals.instance.setAlways(id, true), isFalse, reason: id);
      expect(HaleyApprovals.instance.isAlways(id), isFalse);
    }
  });

  test('another request is never turned into an answer', () async {
    ask('texting', always: 'send.text', verbs: const {'send'});
    expect(await asked.heard('what time is it'), 'what time is it');
    expect(await asked.heard('No, cancel it'), 'no');
  });
}
