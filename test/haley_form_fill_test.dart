import 'dart:async';

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:private_agent/models/screen_node.dart';
import 'package:private_agent/services/form_filling_service.dart';
import 'package:private_agent/services/haley_experience.dart';
import 'package:private_agent/services/haley_name_match.dart';
import 'package:private_agent/services/haley_undo.dart';
import 'package:private_agent/services/screen_automation_service.dart';
import 'package:shared_preferences/shared_preferences.dart';

/// "Fill this form" against a form made here: only the owner's own details, shown first, checked after.
void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  const channel = MethodChannel('com.privateagent/accessibility');
  late List<Map<String, Object>> form;
  late String app, window, title;
  late int mark, checkedWindows;
  late List<String> typed;
  var takes = true;

  Map<String, Object> box(String id, int row, {String hint = '', String text = '', bool password = false}) => {
        'index': row, 'text': text, 'hint': hint, 'contentDescription': '', 'className': 'android.widget.EditText', 'viewId': id, 'isEditable': true,
        'isEnabled': true, 'isPassword': password, 'left': 100, 'right': 900, 'top': row * 200, 'bottom': row * 200 + 100, 'centerX': 500, 'centerY': row * 200 + 50,
      };
  Map<String, Object> words(String text, int row) => {
        'index': 50 + row, 'text': text, 'contentDescription': '', 'className': 'android.widget.TextView', 'viewId': '', 'isEnabled': true,
        'left': 100, 'right': 400, 'top': row * 200 - 60, 'bottom': row * 200 - 10, 'centerX': 250, 'centerY': row * 200 - 35,
      };

  setUp(() {
    SharedPreferences.setMockInitialValues({});
    HaleyNameMatch.instance.clear();
    HaleyUndo.instance = HaleyUndo();
    app = 'com.shop';
    window = '11:com.shop';
    mark = 11;
    checkedWindows = 0;
    title = 'Synthetic form';
    typed = [];
    takes = true;
    form = [
      box('com.shop:id/firstName', 1), box('', 2, hint: 'Email address'), words('Phone', 3), box('', 3), box('', 4, hint: 'Company'),
      box('com.shop:id/pw', 5, hint: 'Password', password: true), box('', 6, hint: 'Card number'), box('', 7, hint: 'City', text: 'Reno'), box('', 8),
    ];
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger.setMockMethodCallHandler(channel, (c) async {
      switch (c.method) {
        case 'screenHelp':
          checkedWindows++;
          return {'status': 'ok', 'window': window, 'text': title};
        case 'screenMark':
          return mark;
        case 'appInFront':
          return app;
        case 'dumpScreen':
          return form;
        case 'typeText':
          final a = c.arguments as Map;
          typed.add('${a['y'] ~/ 200}=${a['text']}');
          if (takes) form.firstWhere((n) => n['centerY'] == a['y'] && n['isEditable'] == true)['text'] = a['text'] as String;
          return true;
      }
      return null;
    });
  });

  FormFillingService service(Map<String, String> facts, {FormModel? model}) => FormFillingService.forTest(ScreenAutomationService.instance, () async => facts, model: model);
  const mine = {'name': 'Ana Reyes', 'email': 'ana@example.com', 'phone': '555 0100', 'city': 'Austin'};

  test('nothing is typed before the yes; then each box gets its own, and the rest is said', () async {
    final q = await service(mine).fillActiveForm();
    expect(q, 'I would put in first name: Ana, email: ana@example.com and phone number: 555 0100. I do not know your company. Tell me, like "my company is" and the answer, or say yes and I will leave that empty.');
    expect(typed, isEmpty);
    expect(await HaleyNameMatch.instance.reply('yes'), 'I filled in your first name, email and phone number. Still for you: company. Check it, then send it yourself.');
    expect(typed, ['1=Ana', '2=ana@example.com', '3=555 0100']);
  });

  test('a no types nothing', () async {
    await service(mine).fillActiveForm();
    await HaleyNameMatch.instance.reply('no');
    expect(typed, isEmpty);
  });

  test('with nothing known, nothing is made up', () async {
    expect(await service({}).fillActiveForm(), contains('I do not know your first name'));
    expect(HaleyNameMatch.instance.waiting, isFalse);
    expect(typed, isEmpty);
  });

  test('another app in front by the time of the yes gets nothing', () async {
    await service(mine).fillActiveForm();
    app = 'com.other';
    expect(await HaleyNameMatch.instance.reply('yes'), contains('could not fill it'));
    expect(typed, isEmpty);
  });


  test('another window in the same app cannot use the earlier form approval', () async {
    await service(mine).fillActiveForm();
    window = '19:com.shop'; // identical accessibility fields; different window
    mark = 19;
    expect(await HaleyNameMatch.instance.reply('yes'),
      anyOf(contains('form changed'), contains('form is not in front')));
    expect(typed, isEmpty);
  });


  test('a changed step in the same window cannot use the earlier form approval', () async {
    title = 'Workshop RSVP';
    await service(mine).fillActiveForm();
    title = 'Mailing preferences';
    expect(await HaleyNameMatch.instance.reply('yes'), contains('form changed'));
    expect(typed, isEmpty);
  });

  test('a lock after preview sends no form read or write', () async {
    await service(mine).fillActiveForm();
    final oldReads = checkedWindows;
    final reply = await runZoned(() => HaleyNameMatch.instance.reply('yes'),
        zoneValues: {HaleyExperience.lockedZoneKey: true});
    expect(reply, contains('Unlock'));
    expect(checkedWindows, oldReads);
    expect(typed, isEmpty);
  });

  test('a box that says something else by the time of the yes gets nothing', () async {
    await service(mine).fillActiveForm();
    // The same box in the same place, now under other words.
    form.firstWhere((n) => n['text'] == 'Phone')['text'] = 'Verification code';
    expect(await HaleyNameMatch.instance.reply('yes'), contains('Still for you: phone number and company'));
    expect(typed, ['1=Ana', '2=ana@example.com']);
  });

  test('a box that did not take it is not called filled', () async {
    await service(mine).fillActiveForm();
    takes = false;
    expect(await HaleyNameMatch.instance.reply('yes'), contains('could not fill it'));
  });

  test('what is missing is asked for, and the answer goes into the form with the rest', () async {
    final f = service(mine);
    await f.fillActiveForm();
    final q = await f.answer('my company is Reyes Books');
    expect(q, contains('company: Reyes Books. Shall I fill it in?'));
    expect(typed, isEmpty);
    await HaleyNameMatch.instance.reply('yes');
    expect(typed, ['1=Ana', '2=ana@example.com', '3=555 0100', '4=Reyes Books']);
  });

  test('unusual words are placed by the model, which sees no detail of the owner and can invent none', () async {
    form = [
      box('', 1, hint: 'How can we reach you online?'), box('', 2, hint: 'Where do you work?'), box('', 3, hint: 'T-shirt fit'),
      box('', 4, hint: 'Your pass code'), box('', 5, hint: 'Favourite bird'), box('', 6, hint: 'Shoe size (EU)'),
    ];
    final asked = <String>[];
    final f = service({...mine, 'shirt size': 'M', 'shoe size': '39', 'locker pin': '4417'}, model: (_, m) async {
      asked.add(m);
      return '0: email\n1: company\n2: shirt size\n3: email\n4: Robin\n9: city';
    });
    // The numbers are the box's place in the form, from nought.
    final q = await f.fillActiveForm();
    expect(asked.single, contains('0: How can we reach you online?'));
    expect(asked.single, contains('shirt size'));
    for (final v in [...mine.values, 'pass code', 'locker', '4417', '39']) {
      expect(asked.single, isNot(contains(v)), reason: v);
    }
    expect(q, isNot(contains('Robin')));
    expect(q, isNot(contains('4417')));
    expect(q, contains('email: ana@example.com (for "How can we reach you online?")'));
    expect(q, contains('shirt size: M'));
    expect(q, contains('shoe size: 39'));
    expect(q, contains('I do not know your company'));
  });

  test('the words that ask for it, and those that do not', () {
    for (final s in ['fill this form', 'fill out this form for me', 'fill in the contact form', 'fill in the form with my name and email', 'autofill this form', 'fill my details']) {
      expect(FormFillingService.wants(s), isTrue, reason: s);
    }
    for (final s in ['add a contact form', 'fill in the form in report.docx', 'what is a form', 'fill the column with zeros', 'my company is Acme']) {
      expect(FormFillingService.wants(s), isFalse, reason: s);
    }
  });

  test('what a box asks for', () {
    for (final (said, d) in const [
      ('E-mail', FormDetail.email), ('Email or phone', FormDetail.email), ('last_name', FormDetail.lastName), ('Company name', FormDetail.company),
      ('Full name', FormDetail.name), ('Postal code', FormDetail.zip), ('Street address', FormDetail.address), ('Email address', FormDetail.email),
      ('Username', null), ('User name', null), ('Password', null), ('Verification code', null), ('Card holder name', null), ('Capacity', null), ('Search', null), ('Statement', null),
    ]) {
      expect(FormFillingService.asksFor(said), d, reason: said);
    }
    expect(ScreenNode.fromMap(form[1]).hint, 'Email address');
  });
}
