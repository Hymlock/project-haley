import 'package:flutter_test/flutter_test.dart';
import 'package:private_agent/services/haley_learning_index.dart';
import 'package:private_agent/services/haley_name_match.dart';
import 'package:shared_preferences/shared_preferences.dart';

void main() {
  setUp(() => SharedPreferences.setMockInitialValues({}));

  LearnedStore fake(String id, String title, Map<String, String> items, List<String> forgotten) => LearnedStore(
        id: id,
        title: title,
        list: () async => [
          for (final e in items.entries) LearnedEntry(store: id, id: e.key, label: e.value),
        ],
        forget: (entryId) async {
          if (!items.containsKey(entryId)) return false;
          items.remove(entryId);
          forgotten.add(entryId);
          return true;
        },
      );

  test('list groups every store and reads it out in one answer', () async {
    final forgotten = <String>[];
    final index = HaleyLearningIndex(
      locked: () => false,
      stores: [
        fake('names', 'Names you taught me', {'call|mum': '"mum" means Mum Mobile'}, forgotten),
        fake('workflows', 'Workflows', {'morning': 'morning'}, forgotten),
        fake('macros', 'Macros I recorded', {}, forgotten),
      ],
    );
    final groups = await index.list();
    expect(groups.map((g) => g.store.id), ['names', 'workflows', 'macros']);
    expect(groups[0].entries.single.label, contains('Mum Mobile'));
    final said = await index.whatWasLearned();
    expect(said, contains('Names you taught me'));
    expect(said, contains('Workflows'));
    expect(said, isNot(contains('Macros I recorded')), reason: 'empty stores are not read out');
    expect(forgotten, isEmpty, reason: 'listing never forgets or runs anything');
  });

  test('one match is forgotten through the store that owns it', () async {
    final forgotten = <String>[];
    final items = {'wf1': 'morning routine', 'wf2': 'evening routine'};
    final index = HaleyLearningIndex(
      locked: () => false,
      stores: [fake('workflows', 'Workflows', items, forgotten)],
    );
    expect(await index.forgetThat('morning routine'), contains('Forgotten'));
    expect(forgotten, ['wf1']);
    expect(items.keys, ['wf2'], reason: 'the other entry is untouched');
    expect(await index.forgetThat('nothing like this'), contains('nothing learned that matches'));
  });

  test('two matches ask which one through HaleyNameMatch and forget nothing yet', () async {
    final forgotten = <String>[];
    final names = HaleyNameMatch();
    final index = HaleyLearningIndex(
      locked: () => false,
      names: names,
      stores: [
        fake('taughtSkills', 'Taught skills', {'s1': 'gym routine'}, forgotten),
        fake('workflows', 'Workflows', {'w1': 'gym routine'}, forgotten),
      ],
    );
    final asked = await index.forgetThat('gym routine');
    expect(asked, contains('Did you mean'));
    expect(forgotten, isEmpty, reason: 'no pick yet, nothing forgotten');
    final done = await names.reply('the first one');
    expect(done, contains('Forgotten'));
    expect(forgotten, hasLength(1));
  });

  test('locking during the listing publishes nothing, and a late forget is inert', () async {
    var lockedNow = false;
    final forgotten = <String>[];
    final slow = LearnedStore(
      id: 'names',
      title: 'Names you taught me',
      list: () async {
        await Future<void>.delayed(const Duration(milliseconds: 10));
        lockedNow = true; // the phone locks while the store answers
        return const [LearnedEntry(store: 'names', id: 'call|mum', label: '"mum" means Mum Mobile')];
      },
      forget: (id) async {
        forgotten.add(id);
        return true;
      },
    );
    final index = HaleyLearningIndex(locked: () => lockedNow, stores: [slow]);
    expect(await index.list(), isEmpty);
    expect(await index.whatWasLearned(), contains('locked'));
    expect(await index.forgetThat('mum'), contains('locked'));
    expect(forgotten, isEmpty);
  });

  test('identical labels in two stores stay separately selectable', () async {
    final forgotten = <String>[];
    final names = HaleyNameMatch();
    final index = HaleyLearningIndex(
      locked: () => false,
      names: names,
      stores: [
        fake('taughtSkills', 'Taught skills', {'s1': 'gym routine'}, forgotten),
        fake('workflows', 'Workflows', {'w1': 'gym routine'}, forgotten),
      ],
    );
    final asked = await index.forgetThat('gym routine');
    expect(asked, contains('Taught skills'));
    expect(asked, contains('Workflows'));
    expect(names.choices, hasLength(2), reason: 'neither entry collapsed into the other');
    final done = await names.reply('Workflows: gym routine');
    expect(done, contains('Forgotten'));
    expect(forgotten, ['w1'], reason: 'the picked store, and only it, forgot');
  });

  test('locked: the index shows and forgets nothing', () async {
    final forgotten = <String>[];
    final index = HaleyLearningIndex(
      locked: () => true,
      stores: [fake('names', 'Names you taught me', {'call|mum': '"mum" means Mum Mobile'}, forgotten)],
    );
    expect(await index.list(), isEmpty);
    expect(await index.whatWasLearned(), contains('locked'));
    expect(await index.forgetThat('mum'), contains('locked'));
    expect(forgotten, isEmpty);
  });

  test('the voice door: list words, forget words, and a bare forget that is not hers', () async {
    final forgotten = <String>[];
    final route = HaleyLearningRoute(
      index: HaleyLearningIndex(
        locked: () => false,
        stores: [fake('names', 'Names you taught me', {'call|mum': '"mum" means Mum Mobile'}, forgotten)],
      ),
    );
    expect(route.wants('what have you learned'), isTrue);
    for (final s in ["show me everything you've learned", 'what things have you learned so far', 'Haley, what did I teach you?']) {
      expect(route.wants(s), isTrue, reason: s);
    }
    for (final s in ['forget that', 'what have you learned about me', 'what have you learned about the war', 'forget my password']) {
      expect(route.wants(s), isFalse, reason: s);
    }
    expect(route.wants('forget the mum name you learned'), isTrue);
    expect(route.wants('forget my password'), isFalse, reason: 'ordinary memory forgets keep their routes');
    expect(await route.answer('what have you learned?'), contains('Mum Mobile'));
    expect(route.wants('forget the mum name you learned'), isTrue);
    expect(await route.answer('forget what you learned about mum'), contains('Forgotten'));
    expect(forgotten, ['call|mum']);
  });
}
