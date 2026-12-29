import 'package:flutter_test/flutter_test.dart';
import 'package:private_agent/services/ai_service.dart';
import 'package:private_agent/services/haley_headless_turn.dart';
import 'package:private_agent/services/haley_router.dart';
import 'package:private_agent/services/todo_service.dart';
import 'package:shared_preferences/shared_preferences.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  setUp(() async {
    SharedPreferences.setMockInitialValues({});
    HaleyHeadlessTurn.cardUnlocked = true;
    addTearDown(() => HaleyHeadlessTurn.cardUnlocked = false);
    await TodoService.instance.refresh();
  });

  test('the screen route and the card give the same answer for the same words', () async {
    const said = 'add to my to-do list buy cat food';
    final intent = JarvisIntent.fallback(said);
    expect(intent.type, JarvisIntentType.todo);
    final onScreen = await HaleyRouter.answer(intent, said);
    expect(onScreen, 'I have added "buy cat food" to your to-do agenda. Anything else?');

    SharedPreferences.setMockInitialValues({});
    await TodoService.instance.refresh();
    final onCard = await HaleyHeadlessTurn().run(said);
    expect(onCard['handled'], isTrue);
    expect(onCard['spoken'], onScreen);
    expect(TodoService.instance.pendingItems.map((i) => i.title), ['buy cat food'], reason: 'done once, not twice');
  });

  test('a task added by the other engine is seen after a refresh, and not written over', () async {
    await HaleyRouter.answer(JarvisIntent.fallback('add task water the plants'), 'add task water the plants');
    final stored = (await SharedPreferences.getInstance()).getString('jarvis_todos_v1');
    expect(stored, contains('water the plants'));
    // The other engine starts from storage.
    await HaleyRouter.refreshStores();
    await HaleyRouter.answer(JarvisIntent.fallback('add task call the vet'), 'add task call the vet');
    expect(TodoService.instance.pendingItems.map((i) => i.title).toSet(), {'water the plants', 'call the vet'});
  });

  test('task phrases omit the list instruction, and a blank add never creates a placeholder', () async {
    const say = 'add buy milk to my to-do list';
    final answer = await HaleyRouter.answer(JarvisIntent.fallback(say), say);
    expect(answer, contains('"buy milk"'));
    expect(TodoService.instance.items.single.title, 'buy milk');
    const empty = 'add to my to-do list';
    expect(await HaleyRouter.answer(JarvisIntent.fallback(empty), empty), contains('Nothing was added'));
    expect(JarvisIntent.fallback('add a task').type, JarvisIntentType.todo);
    expect(TodoService.instance.items, hasLength(1));
  });

  test('a shopping list takes several things at once, nothing twice, and is read by its name', () async {
    Future<String?> ask(String said) => HaleyRouter.answer(JarvisIntent.fallback(said), said);
    expect(await ask('add milk and eggs to my shopping list'), 'Added milk and eggs to your shopping list.');
    expect([for (final i in TodoService.instance.items) i.title], unorderedEquals(['milk', 'eggs']));
    expect(await ask('add milk and eggs to my shopping list'), 'Those are already on your shopping list.');
    expect(await ask('add bread, Milk and butter to the shopping list'), 'Added bread and butter to your shopping list.');
    expect(TodoService.instance.items, hasLength(4));
    final read = await ask("what's on my shopping list");
    expect(read, startsWith('Your shopping list has 4 things: '));
  });

  test('completion uses the exact unique title and never toggles a completed task open', () async {
    for (final said in ['add task wash car', 'add task wash windows']) {
      await HaleyRouter.answer(JarvisIntent.fallback(said), said);
      await Future<void>.delayed(const Duration(milliseconds: 2));
    }
    const partial = 'mark wash done';
    const exact = 'mark wash windows done';
    expect(await HaleyRouter.answer(JarvisIntent.fallback(partial), partial), contains('Nothing changed'));
    expect(await HaleyRouter.answer(JarvisIntent.fallback(exact), exact, allowNoteUndo: false), contains('Nothing changed'));
    expect(await HaleyRouter.answer(JarvisIntent.fallback(exact), exact), 'Marked "wash windows" done.');
    expect(await HaleyRouter.answer(JarvisIntent.fallback(exact), exact), contains('already marked done'));
    expect(TodoService.instance.pendingItems.single.title, 'wash car');
  });

  test('the card answers every kind the screen does', () async {
    expect(HaleyRouter.withoutScreen, HaleyRouter.types);
    expect(await HaleyRouter.answer(JarvisIntent.fallback('tell me a joke'), 'tell me a joke'), isNull);
  });

  test('wake-card task details are private and are not kept as a repeat reply', () async {
    final saved = await TodoService.instance.addTask('Synthetic private task');
    expect(await TodoService.instance.verifyTask(saved), isTrue);
    final home = HaleyHeadlessTurn(documentReply: (_) async => null, documentGoal: (_) async => null);
    HaleyHeadlessTurn.cardUnlocked = false;
    expect((await home.run('show tasks'))['spoken'], contains('Unlock your phone'));
    HaleyHeadlessTurn.cardUnlocked = true;
    final reply = await home.run('show tasks');
    expect(reply['spoken'], contains('Synthetic private task'));
    expect(reply['privateRead'], isTrue);
    expect(HaleyHeadlessTurn.lastSpoken, isEmpty);
    final redacted = await HaleyRouter.answer(JarvisIntent.fallback('show tasks'), 'show tasks', allowPrivateListRead: false);
    expect(redacted, isNot(contains('Synthetic private task')));
    expect(redacted, contains('private'));
  });

  test('"remove it from my to-do list" takes off that one task', () async {
    final list = TodoService.instance;
    await list.addTask('buy dog food');
    await list.addTask('call the vet');
    Future<String?> say(String said) => HaleyRouter.answer(JarvisIntent.fallback(said), said);
    expect(await say('remove buy dog food from my to-do list'), 'Removed "buy dog food" from your list.');
    expect(await say('take the vet off my to-do list'), 'Removed "call the vet" from your list.');
    expect(await say('delete milk from my to-do list'), contains('Nothing changed'));
    expect([for (final i in list.pendingItems) i.title], isNot(contains('call the vet')));
  });
}
