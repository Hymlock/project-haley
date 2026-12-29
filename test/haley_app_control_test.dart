import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:private_agent/models/task_step.dart';
import 'package:private_agent/services/haley_app_control.dart';
import 'package:private_agent/services/haley_skill_book.dart';
import 'package:private_agent/services/owner_memory.dart';

import 'support/haley_both_ways.dart';

final class FakeHost implements HaleyAppHost {
  final opened = <AppPage>[];
  bool showing = true;
  @override
  Future<bool> openPage(AppPage page) async {
    if (!showing) return false;
    opened.add(page);
    return true;
  }
}

void main() {
  test('one of her pages opens however it is asked for, and only when nothing else is said', () {
    AppPage? page(String said) => switch (HaleyAppControl.match(said)) { OpenPage(:final page) => page, _ => null };
    expect(page('Pull up my models page'), AppPage.models);
    expect(page('let me see the permissions screen'), AppPage.permissions);
    expect(page('could you get me to your voice settings please'), AppPage.voice);
    expect(page("where's the workflows tab"), AppPage.workflows);
    expect(page('change your voice'), AppPage.voice);
    for (final said in ['delete my notes page', 'what is on the history page', 'pull up the calendar page']) {
      expect(page(said), isNull, reason: said);
    }
  });

  final binding = TestWidgetsFlutterBinding.ensureInitialized();
  const channel = MethodChannel('test/app_control');
  String preferred = 'auto', chat = 'nemotron', mic = 'OFF';
  final present = {'nemotron', 'gemma'};

  setUp(() {
    preferred = 'auto';
    chat = 'nemotron';
    mic = 'LISTENING';
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger.setMockMethodCallHandler(channel, (call) async {
      final a = (call.arguments as Map?) ?? const {};
      switch (call.method) {
        case 'models':
          return {
            'models': [for (final id in ['nemotron', 'gemma']) {'id': id, 'present': present.contains(id)}],
            'preferred': preferred,
            'chat': chat,
          };
        case 'setModel':
          preferred = '${a['id']}';
          if (preferred != 'auto') chat = preferred;
          return 'OK';
        case 'mic':
          final pause = a['pause'] == true;
          if (mic == 'OFF') return 'OFF';
          if (pause == (mic == 'PAUSED')) return 'ALREADY';
          mic = pause ? 'PAUSED' : 'LISTENING';
          return mic;
      }
      return null;
    });
  });

  test('a page is opened however it is asked for, and a deed on a page is not taken for that', () {
    AppPage? opens(String said) => switch (HaleyAppControl.match(said)) { OpenPage(:final page) => page, _ => null };
    for (final said in ['pull up my models page', 'Pull up the models page.', 'get me the models page', 'can you put my models page up',
        'let me have a look at my models page', 'models page please', 'fetch the model selection screen']) {
      expect(opens(said), AppPage.models, reason: said);
    }
    expect(opens('give me the memory page'), AppPage.memory);
    expect(opens('bring the voice settings page'), AppPage.voice);
    for (final said in ['close the models page', 'what is on the models page', 'turn on dark mode on the settings page', "don't pull up the models page",
        'go back from the memory page', 'read the page to me', 'next page', 'tell me about my memory', 'share the pictures screen', 'calendar page']) {
      expect(opens(said), isNull, reason: said);
    }
  });

  test('a request for my resume stays on the private document path', () async {
    final app = HaleyAppControl(channel: channel);
    final host = FakeHost();
    app.host = host;
    final foreground = await app.answer('open my résumé');
    expect(host.opened, [AppPage.documents]);
    expect(foreground?.spoken, contains('Choose'));
    final card = await app.answer('open my resume', withoutScreen: true);
    expect(card?.result, {'launch': 'haley-app', 'words': 'open my resume'});
    expect(host.opened, [AppPage.documents], reason: 'the card never opens a private file directly');
    final locked = await app.answer('open my resume', withoutScreen: true, launchAllowed: false);
    expect(locked?.spoken, contains('Unlock'));
    expect(locked?.result, isNull);
    for (final words in ['open the resume app', 'resume my music', 'opened my resume',
      'open my resume and email it', 'open my resume.pdf']) {
      expect(HaleyAppControl.match(words), isNull, reason: words);
    }
  });

  test('changing the wake word opens only existing enrollment and does not take or replay the phrase', () async {
    final app = HaleyAppControl(channel: channel);
    final host = FakeHost();
    app.host = host;
    final foreground = await app.answer("change your wake word to Night Owl");
    expect(host.opened, [AppPage.wake]);
    expect(foreground?.spoken, contains('Test phrase'));
    expect(foreground?.spoken, contains('not changed'));
    final wake = await app.answer('change the wake word', withoutScreen: true);
    expect(wake?.result, {'launch': 'haley-app', 'words': 'open wake phrase settings'});
    expect(host.opened, [AppPage.wake]);
    final locked = await app.answer('change the wake word', withoutScreen: true, launchAllowed: false);
    expect(locked?.spoken, contains('Unlock'));
    expect(locked?.result, isNull);
    expect(mic, 'LISTENING');
    expect(HaleyAppControl.match("don't change the wake word"), isNull);
    expect(HaleyAppControl.match('change your wake word and turn off listening'), isNull);
    expect(HaleyAppControl.match("what's your wake word"), isNull);
  });

  test('the app and wake route open enrollment instead of asking a model', () async {
    final h = await HaleyBothWays.start(binding, standIn: false);
    final app = HaleyAppControl.instance;
    final previous = app.host;
    final host = FakeHost();
    app.host = host;
    addTearDown(() => app.host = previous);
    await h.screen('change the wake word');
    expect(host.opened, [AppPage.wake]);
    expect(h.spoken, contains('Test phrase'));
    expect(h.asked, isEmpty);
    await h.card('change the wake word to Night Owl');
    expect(h.result['launch'], 'haley-app');
    expect(h.result['words'], 'open wake phrase settings');
    expect(h.spoken, isNot(contains('Night Owl')));
    expect(h.asked, isEmpty);
    await h.card('change the wake word', unlocked: false);
    expect(h.spoken, contains('Unlock'));
    expect(h.result['launch'], isNull);
    expect(host.opened, [AppPage.wake]);
  });

  test('bare request to edit memory opens review, with no model or edit', () async {
    final h = await HaleyBothWays.start(binding, standIn: false);
    final app = HaleyAppControl.instance;
    final previous = app.host;
    final host = FakeHost();
    app.host = host;
    addTearDown(() => app.host = previous);
    await h.screen('edit my memory');
    expect(host.opened, [AppPage.memory]);
    expect(h.asked, isEmpty);
    await h.card('edit my memory');
    expect(h.result['launch'], 'haley-app');
    expect(h.result['words'], 'open memory');
    expect(h.asked, isEmpty);
    await h.card('edit my memory', unlocked: false);
    expect(h.spoken, contains('Unlock'));
    expect(h.result['launch'], isNull);
    expect(host.opened, [AppPage.memory]);
    for (final other in ["don't edit my memory", 'edit my memory about the dentist',
      'edit my memory to say my dog is Finch', 'edit my memory then send Pat a message']) {
      expect(HaleyAppControl.match(other), isNot(isA<OpenPage>()), reason: other);
    }
  });

  test('conversation history uses the same review and never hands off from a locked wake', () async {
    final h = await HaleyBothWays.start(binding, standIn: false);
    final app = HaleyAppControl.instance;
    final previous = app.host;
    final host = FakeHost();
    app.host = host;
    addTearDown(() => app.host = previous);
    await h.screen('show our conversation history');
    expect(host.opened, [AppPage.conversation]);
    expect(h.asked, isEmpty);
    await h.card('show our conversation history', unlocked: false);
    expect(h.result['launch'], isNull);
    expect(h.spoken, contains('Unlock'));
    expect(host.opened, [AppPage.conversation]);
    await h.card('show our conversation history');
    expect(h.result['launch'], 'haley-app');
    expect(h.result['words'], 'open conversation history');
    expect(h.asked, isEmpty);
    expect(host.opened, [AppPage.conversation], reason: 'wake requests review but does not load private history');
  });

  test('sealed recovery never writes from either surface', () async {
    final app = HaleyAppControl(channel: channel);
    final host = FakeHost();
    app.host = host;
    for (final (words, page) in [
      ('back up my Haley', AppPage.backup),
      ('restore my backup', AppPage.backup),
      ('bring my Haley over', AppPage.move),
    ]) {
      final count = host.opened.length;
      expect((await app.answer(words))?.spoken, 'Opened ${page.title}.');
      expect(host.opened.skip(count), [page]);
      final wake = await app.answerSealedPage(words, withoutScreen: true);
      expect(wake?.result, {'launch': 'haley-app', 'words': 'open ${page.title.toLowerCase()}'});
      expect(host.opened.length, count + 1);
    }
    expect(await app.answerSealedPage('restore the picture', withoutScreen: true), isNull);
  });

  test('spoken commands are recognised, other talk is left alone', () {
    expect(HaleyAppControl.match('open wake phrase settings'), isA<OpenPage>().having((c) => c.page, 'page', AppPage.wake));
    expect(HaleyAppControl.match('go to my tasks'), isA<OpenPage>().having((c) => c.page, 'page', AppPage.tasks));
    expect(HaleyAppControl.match('show me the permissions page'), isA<OpenPage>().having((c) => c.page, 'page', AppPage.permissions));
    expect(HaleyAppControl.match('switch to the other model'), isA<ChooseModel>().having((c) => c.id, 'id', 'other'));
    expect(HaleyAppControl.match('use Gemma instead'), isA<ChooseModel>().having((c) => c.id, 'id', 'gemma'));
    expect(HaleyAppControl.match('pause the microphone'), isA<SetMic>().having((c) => c.pause, 'pause', true));
    expect(HaleyAppControl.match('start listening again'), isA<SetMic>().having((c) => c.pause, 'pause', false));
    for (final other in ['stop listening', 'pause listening', 'show me my notes about the garage', 'open the camera', 'what is on my calendar tomorrow', 'open YouTube', 'open my calendar', 'show me the calendar']) {
      expect(HaleyAppControl.match(other), isNull, reason: other);
    }
    // "Open my calendar" is the phone's calendar app; Haley's own sheet needs its name.
    for (final own in ["open Haley's calendar", 'open the local calendar', 'show my reminders calendar']) {
      expect(HaleyAppControl.match(own), isA<OpenPage>().having((c) => c.page, 'page', AppPage.calendar), reason: own);
    }
  });

  test('pages open only while Haley is on screen', () async {
    final host = FakeHost();
    final app = HaleyAppControl(channel: channel)..host = host;
    expect((await app.answer('open my memory'))!.spoken, 'Opened Memory.');
    host.showing = false;
    expect((await app.answer('open settings'))!.spoken, contains("can't open"));
    final r = await app.run(const TaskStep(action: 'app_switch_tab', params: {'section': 'calendar'}));
    expect(r.ok, isFalse);
    host.showing = true;
    expect((await app.run(const TaskStep(action: 'app_open_settings', params: {'page': 'voice'}))).ok, isTrue);
    expect(host.opened, [AppPage.memory, AppPage.voice]);
  });

  test('model choice switches to a present model and back to automatic', () async {
    final app = HaleyAppControl(channel: channel);
    expect((await app.answer('switch to the other model'))!.spoken, contains('Gemma'));
    expect(preferred, 'gemma');
    expect((await app.run(const TaskStep(action: 'app_swap_model', params: {'model': 'auto'}))).note, contains('by myself again'));
    expect(preferred, 'auto');
    present.remove('gemma');
    expect((await app.answer('use gemma')) !.spoken, contains('not on this phone'));
    present.add('gemma');
  });

  test('microphone pause and resume report the real state', () async {
    final app = HaleyAppControl(channel: channel);
    expect((await app.answer('pause the microphone'))!.spoken, contains('paused'));
    expect((await app.answer('pause the mic'))!.spoken, contains('already paused'));
    expect((await app.run(const TaskStep(action: 'app_set_mic_paused', params: {'paused': false}))).note, contains('again'));
    mic = 'OFF';
    expect((await app.answer('pause the microphone'))!.spoken, contains('Background listening is off'));
  });

  test('a memory change is read back and waits for the next owner turn', () async {
    final mem = await OwnerMemory.openBackend(_MemFake());
    final app = HaleyAppControl(channel: channel, memory: () async => mem);
    final r = await app.run(const TaskStep(action: 'app_patch_memory', params: {'subject': 'locker code', 'value': '22'}));
    expect(r.waitForOwner, isTrue);
    expect(app.wants('yes'), isTrue);
    await app.answer('yes');
    expect(app.hasPending, isFalse);
  });

  test('skills cover every app action and find their phrases', () {
    final used = {for (final s in HaleySkillBook.all) ...s.actions};
    for (final a in HaleyAppControl.actions) {
      expect(TaskStep.supportedActions, contains(a));
      expect(used, contains(a), reason: a);
    }
    expect(HaleySkillBook.match('pause the microphone')?.id, 'app.mic');
    expect(HaleySkillBook.match('switch to the other model')?.id, 'app.model');
    expect(HaleySkillBook.match('what model are you using')?.id, 'app.model_status');
    expect(HaleySkillBook.match('which offline chat model is selected')?.id, 'app.model_status');
  });
}

final class _MemFake implements MemoryBackend {
  int version = 0;
  String? payload;
  @override
  Future<BackendSnapshot> load() async =>
      payload == null ? BackendSnapshot(BackendStatus.empty, version) : BackendSnapshot(BackendStatus.ok, version, payload);
  @override
  Future<BackendSnapshot> commit(int expected, String p) async {
    if (expected != version) return BackendSnapshot(BackendStatus.conflict, version);
    version++;
    payload = p;
    return BackendSnapshot(BackendStatus.ok, version, p);
  }

  @override
  Future<BackendSnapshot> reset() async {
    payload = null;
    version = 0;
    return const BackendSnapshot(BackendStatus.empty, 0);
  }
}
