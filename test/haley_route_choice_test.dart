import 'package:flutter_test/flutter_test.dart';
import 'package:private_agent/services/haley_learned_meaning.dart';
import 'package:private_agent/services/haley_route_choice.dart';
import 'package:private_agent/services/haley_skill_book.dart';

void main() {
  test(
    'declared route choices point to actual skills and defined option sources',
    () {
      final skills = HaleySkillBook.all.map((skill) => skill.id).toSet();
      for (final row in HaleySkillBook.choices.entries) {
        expect(skills, contains(row.key));
        expect(row.value, isNotEmpty);
        final arguments = <String>{};
        for (final argument in row.value) {
          expect(arguments.add(argument.id), isTrue);
          if (argument.source == HaleyChoiceSource.fixed) {
            expect(argument.options.length, greaterThan(1));
            expect(argument.options.toSet().length, argument.options.length);
          } else {
            expect(
              argument.options,
              isEmpty,
              reason: 'dynamic labels stay with the real route',
            );
          }
        }
      }
      expect(HaleySkillBook.choices['phone.messages']!.map((a) => a.source), [
        HaleyChoiceSource.contacts,
        HaleyChoiceSource.exactContactEndpoints,
      ]);
      expect(
        HaleySkillBook.choices['plan.alarm']!.single.source,
        HaleyChoiceSource.androidResolver,
      );
    },
  );

  test(
    'every existing learned meaning has the same options in its Skill Book declaration',
    () {
      final arguments = {
        for (final a in HaleySkillBook.choices['phone.learned_meaning']!)
          a.id: a,
      };
      expect(arguments.length, HaleyLearnedMeaning.places.length);
      for (final route in HaleyLearnedMeaning.places.entries) {
        final options = haleyMeaningDestinations[route.key]!;
        expect(options.keys, orderedEquals(route.value.keys));
        expect(
          options.values.map((item) => item.request),
          orderedEquals(route.value.values),
        );
        expect(
          arguments[route.key.replaceAll(' ', '_')]!.options,
          orderedEquals(options.values.map((choice) => choice.id)),
        );
      }
    },
  );
}
