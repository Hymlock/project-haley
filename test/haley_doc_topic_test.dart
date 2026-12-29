import 'package:flutter_test/flutter_test.dart';
import 'package:private_agent/services/haley_document_tools.dart';

void main() {
  test('a new document keeps the topic from the owner\'s own words', () {
    expect(HaleyDocumentTools.topicOf('Write a short document about caring for a houseplant'), 'caring for a houseplant');
    expect(HaleyDocumentTools.topicOf('draft a letter to my landlord about the heater.'), 'the heater');
    expect(HaleyDocumentTools.topicOf('write a document on bread baking'), 'bread baking');
    expect(HaleyDocumentTools.topicOf('write a document'), '');
    expect(HaleyDocumentTools.topicOf(null), '');
  });
}
