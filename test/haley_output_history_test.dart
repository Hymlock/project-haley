import 'dart:io';
import 'package:flutter/services.dart';
import 'dart:async';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:private_agent/services/haley_app_control.dart';
import 'package:private_agent/services/haley_document_tools.dart';
import 'package:private_agent/services/haley_output_history.dart';
import 'package:private_agent/services/haley_questions.dart';
import 'package:private_agent/widgets/haley_output_history_view.dart';
import 'package:shared_preferences/shared_preferences.dart';

void main() {
  final now = DateTime(2026, 12, 6, 15);
  OutputLink link(String id, OutputKind kind, DateTime at, [String? title]) =>
      OutputLink(id: id, kind: kind, title: title ?? id, at: at);

  test('save and share use the exact newest generated picture',()async{
    const channel=MethodChannel('com.local.haley/generated_images');
    final bus=TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
    final h=HaleyOutputHistory(sources:[()async=>[
      OutputLink(id:'pictures:new',kind:OutputKind.picture,title:'Fox',at:now,catalogId:'new',version:'v2'),
      OutputLink(id:'pictures:old',kind:OutputKind.picture,title:'Tree',at:now.subtract(const Duration(minutes:1)),catalogId:'old',version:'v1')
    ]],clock:()=>now)..filedIds=()async=>const {};
    final calls=<String>[];
    bus.setMockMethodCallHandler(channel,(call)async{
      calls.add(call.method);
      if(call.method=='saveToPictures') return 'Pictures';
      expect((call.arguments as Map)['version'],'v2');
      return call.method=='preview'?Uint8List(10):true;
    });
    addTearDown(()=>bus.setMockMethodCallHandler(channel,null));
    expect((await h.answer('save my last picture'))?.spoken,contains('Pictures'));
    expect((await h.answer('share my last picture'))?.spoken,contains('Sharing'));
    expect(calls,containsAllInOrder(['preview','saveToPictures']));
  });

  test('sharing a file reports only a real chooser request', () async {
    const channel = MethodChannel('haley/files');
    final bus = TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
    final h = HaleyOutputHistory(sources: [() async => [
      OutputLink(id: 'library:fixture', kind: OutputKind.document, title: 'Fixture report',
          at: now, path: '/storage/emulated/0/Documents/Haley/Documents/fixture.pdf'),
    ]], clock: () => now)..filedIds = () async => const {};
    Object? receipt;
    var requests = 0;
    bus.setMockMethodCallHandler(channel, (call) async {
      expect(call.method, 'share');
      expect((call.arguments as Map)['path'], 'Documents/Haley/Documents/fixture.pdf');
      requests++;
      return receipt;
    });
    addTearDown(() => bus.setMockMethodCallHandler(channel, null));
    final refused = await h.answer('share my last document');
    expect(refused?.spoken, contains('could not open'));
    expect(requests, 1);
    receipt = 'Requested Android chooser';
    final confirmed = await h.answer('share my last document');
    expect(confirmed?.spoken, contains('asked Android to open'));
    expect(confirmed?.spoken, contains('Nothing has been sent'));
    expect(requests, 2);
  });

  test('share it after hearing several items does not choose the first file', () async {
    var requests = 0;
    final h = HaleyOutputHistory(sources: [() async => [
      OutputLink(id: 'pictures:first', kind: OutputKind.picture, title: 'First synthetic picture',
          at: now, catalogId: 'first', version: 3),
      OutputLink(id: 'pictures:second', kind: OutputKind.picture, title: 'Second synthetic picture',
          at: now.subtract(const Duration(minutes: 1)), catalogId: 'second', version: 4),
    ]], clock: () => now)..filedIds = () async => const {};
    h.catalogCall = (_, method, __) async {
      if (method == 'share') requests++;
      return true;
    };
    await h.answer('list the pictures you made');
    expect(h.lastListed, hasLength(2));
    final reply = await h.answer('share it');
    expect(reply?.spoken, isNot(contains('Sharing First synthetic picture')));
    expect(requests, 0, reason: 'Neither item has been identified by the owner.');
  });

  test('a named sharing request reviews the exact item before opening a chooser', () async {
    addTearDown(HaleyQuestions.instance.clear);
    const channel = MethodChannel('haley/files');
    final bus = TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
    final h = HaleyOutputHistory(sources: [() async => [
      OutputLink(id: 'library:fixture', kind: OutputKind.document, title: 'Fixture report',
          at: now, path: '/storage/emulated/0/Documents/Haley/Documents/fixture.pdf'),
    ]], clock: () => now)..filedIds = () async => const {};
    h.present = (_) async => true;
    var requests = 0;
    bus.setMockMethodCallHandler(channel, (call) async {
      requests++;
      return 'Requested Android chooser';
    });
    addTearDown(() => bus.setMockMethodCallHandler(channel, null));
    await h.answer('open my last document');
    final reply = await h.answer('share this with Sam');
    expect(reply?.spoken, contains('Open the share sheet for Fixture report'));
    expect(reply?.spoken, contains('choose the recipient yourself'));
    expect(requests, 0);
  });

  test('picture previews decline stale, empty and unreadable outputs', () async {
    final dir = await Directory.systemTemp.createTemp('haley_preview_');
    addTearDown(() => dir.delete(recursive: true));
    final file = File('${dir.path}/saved.png');
    final item = OutputLink(id: 'saved', kind: OutputKind.picture, title: 'Saved', at: now, path: file.path);
    expect(await item.pictureBytes(), isNull);
    await file.create();
    expect(await item.pictureBytes(), isNull);
    await file.writeAsBytes([1, 2, 3]);
    expect(await item.pictureBytes(), [1, 2, 3]);
    await file.delete();
    await Directory(file.path).create();
    expect(await item.pictureBytes(), isNull);
  });

  test('private preview retains version and declines empty channel data', () async {
    const channel = MethodChannel('com.local.haley/generated_images');
    final messenger = TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
    addTearDown(() => messenger.setMockMethodCallHandler(channel, null));
    messenger.setMockMethodCallHandler(channel, (call) async {
      expect(call.method, 'preview');
      expect(call.arguments, {'id': 'a', 'version': 7});
      return Uint8List(0);
    });
    final item = OutputLink(id: 'img', kind: OutputKind.picture, title: 'Image', at: now, catalogId: 'a', version: 7);
    expect(await item.pictureBytes(), isNull);
  });

  final made = [
    link('pictures:1', OutputKind.picture, DateTime(2026, 12, 6, 14), 'purple cow'),
    link('audio:1', OutputKind.song, DateTime(2026, 12, 6, 9), 'cat song'),
    link('pictures:2', OutputKind.picture, DateTime(2026, 12, 5, 20), 'sunset'),
    link('library:/x/notes.docx', OutputKind.document, DateTime(2026, 11, 20, 8), 'notes.docx'),
  ];

  HaleyOutputHistory history() =>
      HaleyOutputHistory(sources: [() async => made.reversed.toList()], clock: () => now)..filedIds = () async => const {};

  setUp(() => SharedPreferences.setMockInitialValues({}));

  test('links come newest first and group by day', () async {
    final h = history();
    final links = await h.links();
    expect(links.map((l) => l.title), ['purple cow', 'cat song', 'sunset', 'notes.docx']);
    final groups = HaleyOutputHistory.byDay(links, now);
    expect(groups.map((g) => g.$1), ['Today', 'Yesterday', 'November 20']);
    expect(groups.first.$2.length, 2);
  });

  test('removing a link, clearing and retention only ever drop links', () async {
    final h = history();
    await h.remove('audio:1');
    expect((await h.links()).map((l) => l.id), isNot(contains('audio:1')));
    await h.setRetentionDays(7);
    expect((await h.links()).map((l) => l.title), ['purple cow', 'sunset']);
    await h.setRetentionDays(0);
    await h.clear();
    expect(await h.links(), isEmpty);
    // The source (the catalogs and the library) still has all four: nothing was deleted.
    expect(made.length, 4);
    // Something made after the clear shows up again.
    final later = HaleyOutputHistory(
      sources: [() async => [...made, link('pictures:3', OutputKind.picture, now.add(const Duration(minutes: 5)), 'new one')]],
      clock: () => now.add(const Duration(hours: 1)),
    );
    expect((await later.links()).map((l) => l.title), ['new one']);
  });

  test('a source that cannot be read adds nothing and breaks nothing', () async {
    final h = HaleyOutputHistory(sources: [() async => throw StateError('no storage'), () async => made], clock: () => now);
    expect((await h.links()).length, 4);
  });

  test('any everyday way of asking for the list of what Haley made (owner, Dec 8)', () {
    final h = history();
    for (final said in [
      'can I get a list of all the files we have generated',
      'can I see everything you have made',
      'I want a list of the files you generated',
      "what files have you made",
      'show me all the stuff you created',
      'give me a list of everything we made',
      'could you list the files you made for me',
      'what have we generated so far',
      'list everything you generated today',
      'which files did you create',
      'do you have a list of the things you made',
      'how many files have you generated',
      "i'd like to see all the songs you made",
    ]) {
      expect(h.parse(said), isNotNull, reason: said);
    }
    expect(h.parse('can I get a pizza'), isNull);
    expect(h.parse('list my files'), isNull, reason: 'all files on the phone, not what Haley made');
    expect(h.parse('what have you been up to'), isNull);
  });

  test('spoken requests: kind and day, list or open', () async {
    final h = history();
    expect(h.parse('what is the weather'), isNull);
    expect(h.parse('show me the purple one'), isNull);
    final y = h.parse('show me the picture from yesterday')!;
    expect(y.kind, OutputKind.picture);
    expect(y.day, DateTime(2026, 12, 5));
    expect(y.open, isTrue);
    expect(h.parse('what did you make today')!.day, DateTime(2026, 12, 6));
    expect(h.parse('show my output history')!.open, isFalse);

    final shown = <String>[];
    h.present = (l) async {
      shown.add(l.title);
      return true;
    };
    expect((await h.answer('show me the picture from yesterday'))!.spoken, 'Here is sunset.');
    expect(shown, ['sunset']);
    expect((await h.answer('what did you make today'))!.spoken, contains('2 things today'));
    expect((await h.answer('show me the video from yesterday'))!.spoken, "I don't have a video in the history yesterday.");
    h.present = null;
    expect((await h.answer('show me the picture from yesterday'))!.spoken, contains("I couldn't open it"));
    h.onCard = true;
    expect((await h.answer('show me the picture from yesterday'))!.result, {'launch': 'haley-app', 'words': 'show me the picture from yesterday'});
    h.onCard = false;
    var all = 0;
    h.presentAll = () async {
      all++;
      return true;
    };
    expect((await h.answer('show my output history'))!.spoken, contains('4 items'));
    expect(all, 1);
  });

  testWidgets('row shows the newest and See all opens the list; a link can be removed', (tester) async {
    final h = history();
    final opened = <AppPage>[];
    final opener = HaleyOutputOpener(
      openPage: (p) async {
        opened.add(p);
        return true;
      },
      say: (_) {},
    );
    await tester.pumpWidget(MaterialApp(home: Scaffold(body: HaleyOutputRow(opener: opener, history: h))));
    await tester.pumpAndSettle();
    expect(find.text('purple cow'), findsOneWidget);
    await tester.tap(find.text('cat song'));
    await tester.pumpAndSettle();
    expect(opened, [AppPage.audio]);

    await tester.pumpWidget(MaterialApp(home: HaleyOutputHistoryScreen(opener: opener, history: h, now: () => now)));
    await tester.pumpAndSettle();
    expect(find.text('TODAY'), findsOneWidget);
    expect(find.text('YESTERDAY'), findsOneWidget);
    await tester.tap(find.text('Audio'));
    await tester.pumpAndSettle();
    expect(find.text('purple cow'), findsNothing);
    await tester.tap(find.text('All'));
    await tester.pumpAndSettle();
    await tester.tap(find.byTooltip('Remove this link (keeps the song)'));
    await tester.pumpAndSettle();
    expect(find.text('cat song'), findsNothing);
    expect(find.text('purple cow'), findsOneWidget);
    await tester.tap(find.text('Undo'));
    await tester.pumpAndSettle();
    expect(find.text('cat song'), findsOneWidget);
  });

  test('any way of asking for a list of what Haley made, by kind (owner, Dec 8)', () async {
    final h = history();
    for (final words in [
      "tell me the names of all of the sound files i've generated",
      'what sounds have you made',
      'which songs did you make',
      'how many pictures have you made',
      'what songs do i have',
      'list my soundbites',
      'name all of my songs',
      'can you tell me the pictures you generated',
      'read me the sound effects you made',
      'give me the names of the documents you wrote',
    ]) {
      expect(h.parse(words), isNotNull, reason: words);
    }
    expect(h.parse('play the sound'), isNull);
    expect(h.parse('close the sound'), isNull);
    expect(h.parse('make a sound of rain'), isNull);
    final r = (await h.answer("tell me the names of all of the sound files i've generated"))!.spoken;
    expect(r, contains('cat song'), reason: 'songs are sounds too');
  });

  test('play or open a made thing by kind, topic, newest or its number in the last list', () async {
    final h = history();
    final played = <Object?>[];
    h.audioCall = (m, [a]) async {
      played.add((a as Map)['id']);
      return true;
    };
    final made2 = [
      OutputLink(id: 'audio:9', kind: OutputKind.song, title: 'a country song about trucks', at: DateTime(2026, 12, 6, 14), catalogId: 'a9', version: 'v'),
      OutputLink(id: 'audio:8', kind: OutputKind.sound, title: 'calm piano music', at: DateTime(2026, 12, 6, 10), catalogId: 'a8', version: 'v'),
    ];
    final h2 = HaleyOutputHistory(sources: [() async => made2], clock: () => now)..audioCall = h.audioCall;
    expect(h2.wants('play the country song about trucks'), isTrue);
    expect((await h2.answer('play the country song about trucks'))!.spoken, 'Playing a country song about trucks.');
    expect((await h2.answer('play my last song'))!.spoken, contains('trucks'));
    expect((await h2.answer('play the sound about piano'))!.spoken, 'Playing calm piano music.');
    expect(h2.wants('play number 2'), isFalse, reason: 'nothing listed yet');
    await h2.answer('what sounds have you made');
    expect(h2.wants('play number 2'), isTrue);
    expect((await h2.answer('play number 2'))!.spoken, 'Playing calm piano music.');
    expect(played, ['a9', 'a9', 'a8', 'a8']);
    expect(h2.wants('play some jazz'), isFalse);
    expect(h2.wants('open pandora'), isFalse);
  });

  test('numbers mean the rows spoken, and a named kind must match', () async {
    final items = [
      for (var i = 1; i <= 7; i++)
        OutputLink(id: 'audio:$i', kind: i == 2 ? OutputKind.picture : OutputKind.sound, title: 'item $i', at: DateTime(2026, 12, 6, 14 - i), catalogId: 'a$i', version: 'v'),
    ];
    final h = HaleyOutputHistory(sources: [() async => items], clock: () => now)..audioCall = (m, [a]) async => true;
    await h.answer('what did you make today');
    expect((await h.answer('play number 6'))!.spoken, startsWith('Did you mean item 1, item 2'));
    expect((await h.answer('play the second sound'))!.spoken, startsWith("I couldn't find"));
    expect((await h.answer('play number 3'))!.spoken, 'Playing item 3.');
  });

  test('delete, rename and share a made thing by voice; delete waits for yes', () async {
    final made = [
      OutputLink(id: 'audio:9', kind: OutputKind.song, title: 'a country song about trucks', at: DateTime(2026, 12, 6, 14), catalogId: 'a9', version: 'v'),
      OutputLink(id: 'pictures:4', kind: OutputKind.picture, title: 'a red fox', at: DateTime(2026, 12, 6, 12), catalogId: 'p4', version: 'v'),
    ];
    final calls = <String>[];
    final h = HaleyOutputHistory(sources: [() async => made], clock: () => now)
      ..audioCall = ((m, [a]) async => true)
      ..catalogCall = (channel, method, args) async {
        calls.add('${channel.split('/').last} $method ${args['id']}${args['name'] == null ? '' : ' ${args['name']}'}');
        return true;
      };
    expect(h.wants('delete that picture'), isFalse, reason: 'plain words stay with the library and the card');
    expect(h.wants('delete the song about trucks'), isTrue);
    expect((await h.answer('delete the song about trucks'))!.spoken,
        'Delete the song a country song about trucks? This cannot be undone. Say yes to delete it.');
    expect(calls, isEmpty);
    // The yes goes through the shared read-back gate: a new conversation drops it.
    final docs = HaleyDocumentTools.instance;
    expect(docs.holding, isTrue);
    HaleyDocumentTools.endSession();
    expect(docs.holding, isFalse);
    expect(await docs.ownerReply('yes'), isNull);
    await h.answer('delete the song about trucks');
    docs.markDelivered();
    expect((await docs.ownerReply('yes'))!.spoken, 'Deleted a country song about trucks.');
    expect(docs.holding, isFalse);
    expect((await h.answer('rename my last picture to Fox in snow'))!.spoken, 'Done. It is called Fox in snow now.');
    expect((await h.answer('call it Snow fox'))!.spoken, 'Done. It is called Snow fox now.');
    expect((await h.answer('share my last picture'))!.spoken, 'Sharing a red fox. Pick where it goes.');
    expect((await h.answer('delete my last picture'))!.spoken, contains('Say yes'));
    docs.markDelivered();
    expect((await docs.ownerReply('no'))!.spoken, 'Okay, I kept it.');
    expect(calls, ['generated_audio forget a9', 'generated_images rename p4 Fox in snow', 'generated_images rename p4 Snow fox', 'generated_images share p4 a red fox']);
  });

  test('a dismissed Library lookup does not ask or delete; a shown request still expires', () async {
    final started = Completer<void>();
    final release = Completer<void>();
    var active = true, deletes = 0;
    final h = HaleyOutputHistory(sources: [() async {
      if (!started.isCompleted) started.complete();
      await release.future;
      return [OutputLink(id: 'pictures:1', kind: OutputKind.picture, title: 'a synthetic fox',
          at: now, catalogId: 'fixture', version: 'v')];
    }], clock: () => now)
      ..catalogCall = (_, __, ___) async { deletes++; return true; };
    final docs = HaleyDocumentTools.instance;
    HaleyDocumentTools.endSession();
    final pending = h.answer('delete my last picture', stillActive: () => active);
    await Future.any<void>([started.future, pending.then((_) { fail('lookup was not exercised'); })]);
    active = false;
    release.complete();
    expect((await pending)?.spoken, contains('request ended'));
    expect(docs.holding, isFalse);
    active = true;
    expect((await h.answer('delete my last picture', stillActive: () => active))?.spoken, contains('Say yes'));
    docs.markDelivered();
    active = false;
    expect((await docs.ownerReply('yes'))?.spoken, contains('request expired'));
    expect(deletes, 0);
    HaleyDocumentTools.endSession();
  });

  // Owner's phone, Dec 12: "my last three sounds" started the newest song by itself.
  test('on the card, sounds are shown, and only "play" makes one', () async {
    OutputLink song(String id, int hour) =>
        OutputLink(id: 'audio:$id', kind: OutputKind.song, title: 'song $id', at: DateTime(2026, 12, 6, hour), catalogId: id, version: 'v');
    final h = HaleyOutputHistory(sources: [() async => [song('a', 9), song('b', 10), song('c', 11)]], clock: () => now)..onCard = true;
    expect((await h.answer('show my last three songs'))!.result, {'sounds': 3});
    expect((await h.answer('show me the last song'))!.result, {'sound': 'c', 'title': 'song c', 'version': 'v'});
    expect((await h.answer('show me the last song'))!.result!.containsKey('play'), isFalse);
  });
}
