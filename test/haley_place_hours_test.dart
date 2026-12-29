import 'package:flutter_test/flutter_test.dart';
import 'package:private_agent/services/haley_place_hours.dart';
import 'package:private_agent/services/haley_web_snippets.dart';

void main() {
  test('reads the place and town out of an hours query', () {
    expect(HaleyPlaceHours.parse('nearest walmart hours near me'), (place: 'walmart', town: null));
    expect(HaleyPlaceHours.parse('walmart hours near me'), (place: 'walmart', town: null));
    expect(HaleyPlaceHours.parse('costco in denver hours'), (place: 'costco', town: 'denver'));
    expect(HaleyPlaceHours.parse('who won the game'), isNull);
  });

  test('listed hours become an honest sentence', () {
    final sundayNoon = DateTime(2026, 12, 6, 12);
    expect(HaleyPlaceHours.describe('Mo-Su 06:00-24:00', sundayNoon), contains('closes at midnight'));
    expect(HaleyPlaceHours.describe('Mo-Su 06:00-23:00', DateTime(2026, 12, 6, 23, 30)), contains('opens at 6 AM tomorrow'));
    expect(HaleyPlaceHours.describe('Mo-Fr 08:00-20:00; Sa 09:00-18:00; Su off', sundayNoon), contains('opens at 8 AM tomorrow'));
    expect(HaleyPlaceHours.describe('Mo-Sa 10:00-02:00', DateTime(2026, 12, 6, 1)), contains('closes at 2 AM'));
    expect(HaleyPlaceHours.describe('24/7', sundayNoon), contains('24 hours'));
    expect(HaleyPlaceHours.describe('sunrise-sunset', sundayNoon), 'Its listed hours are sunrise-sunset.');
    expect(HaleyPlaceHours.describe(null, sundayNoon), contains('no hours'));
  });

  test('web snippets give hours and a phone number, and disagreement is said', () {
    const snippets = [
      'Get store hours and driving directions at 100 Main St N, Riverton, ZZ 00000 or call 555-555-0100.',
      'Shopmart 1499, 100 Main St N, Riverton: opening hours Mon-Sun 6.00-23.00. Phone (555) 555-0100.',
    ];
    expect(HaleyWebSnippets.phone(snippets), '555-555-0100');
    expect(HaleyWebSnippets.street(snippets, '100'), 'Main St N');
    expect(HaleyWebSnippets.street(snippets, '12'), isNull);
    expect(HaleyWebSnippets.street(const ['Dairy Queen at 99 N Elm St in Millbrook, ZZ'], '99'), 'N Elm St');
    const local = ['Find a Dairy Queen in Springfield and enjoy treats.', 'Find a DQ Dairy Queen at 4200 Cedar Trail in Springfield, ZZ.'];
    expect(HaleyWebSnippets.listingIn(local, 'dairy queen', 'Springfield'), '4200 Cedar Trail');
    expect(HaleyWebSnippets.listingIn(local.take(1).toList(), 'dairy queen', 'Springfield'), isNull);
    expect(HaleyWebSnippets.hours(snippets), (360, 1380));
    expect(HaleyWebSnippets.hours(const ['Open daily 6 am - 11 pm for hours of fun']), (360, 1380));
    expect(HaleyWebSnippets.hours(const ['Rated 9-5 by shoppers']), isNull);
    final noon = DateTime(2026, 12, 6, 12);
    expect(HaleyPlaceHours.hoursFrom('24/7', (360, 1380), noon), contains('sources disagree'));
    expect(HaleyPlaceHours.hoursFrom(null, (360, 1380), noon), contains('closes at 11 PM'));
    expect(HaleyPlaceHours.hoursFrom(null, null, noon), contains('neither gives its hours'));
    expect(HaleyPlaceHours.hoursFrom('Mo-Su 06:00-23:00', (360, 1380), noon), contains('the map and a web listing'));
  });

  test('any kind of place question is offered to the model and its reply is read', () {
    for (final q in [
      'is there a pharmacy near me',
      'where is the closest hospital',
      'what is the address of the nearest Dairy Queen',
      'what time does the post office close',
      'how far is the library',
    ]) {
      expect(HaleyPlaceHours.maybePlace(q), isTrue, reason: q);
    }
    expect(HaleyPlaceHours.maybePlace('set a timer for five minutes'), isFalse);
    expect(HaleyPlaceHours.read('PLACE | Dairy Queen | none | address'), (place: 'dairy queen', town: null, want: 'address'));
    expect(HaleyPlaceHours.read('PLACE | the nearest pharmacy | Riverton | where'), (place: 'pharmacy', town: 'Riverton', want: 'where'));
    expect(HaleyPlaceHours.read('NO'), isNull);
    expect(HaleyPlaceHours.read('I am not sure.'), isNull);
  });

  test('the nearest town is never the one the owner is standing in', () {
    expect(HaleyPlaceHours.settlementKind('town'), 'town');
    expect(HaleyPlaceHours.settlementKind('other towns'), 'town');
    expect(HaleyPlaceHours.settlementKind('pharmacy'), isNull);
    final found = [
      (name: 'Hereville', lat: 38.00, lon: -80.00, kind: 'town'),
      (name: 'Tinyham', lat: 38.02, lon: -80.02, kind: 'village'),
      (name: 'Nexton', lat: 38.20, lon: -80.10, kind: 'town'),
      (name: 'Big City', lat: 38.90, lon: -80.90, kind: 'city'),
    ];
    expect(HaleyPlaceHours.pickSettlement(found, 38.001, -80.001, 'Hereville', 'town')?.name, 'Nexton');
    expect(HaleyPlaceHours.pickSettlement(found, 38.001, -80.001, 'Hereville', 'village')?.name, 'Tinyham');
    expect(HaleyPlaceHours.pickSettlement(found, 38.001, -80.001, 'Hereville', 'city')?.name, 'Big City');
    // No reverse lookup: the one being stood in is still left out.
    expect(HaleyPlaceHours.pickSettlement(found, 38.001, -80.001, null, 'town')?.name, 'Nexton');
  });

  test('web details are bound to one branch and conflicting evidence is not picked', () {
    const listing = [
      'Example Cafe at 18 Pine St, Riverton, phone 202-555-0140. Open daily 8 am - 5 pm.',
      'Example Cafe at 118 Pine St, Riverton, phone 202-555-0150. Open daily 9 am - 5 pm.',
      'Example Cafe at 18 Pine St, Easton, phone 202-555-0160.',
      'Another Cafe at 18 Pine St, Riverton, phone 202-555-0170.',
    ];
    final exact = HaleyWebSnippets.forListing(
      listing, place: 'Example Cafe', town: 'Riverton', address: '18 Pine St',
    );
    expect(exact, [listing.first]);
    expect(HaleyWebSnippets.phone(exact), '202-555-0140');
    expect(HaleyWebSnippets.hours(exact), (480, 1020));
    expect(HaleyWebSnippets.phone(listing), isNull);
    expect(HaleyWebSnippets.hours(listing), isNull);
    expect(HaleyWebSnippets.phone(['202-555-0140', '+1 (202) 555-0140']), '202-555-0140');
    expect(HaleyWebSnippets.street(['At 18 Pine St, Riverton', 'At 18 Oak St, Riverton'], '18'), isNull);
  });
}