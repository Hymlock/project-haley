import 'package:flutter_test/flutter_test.dart';
import 'package:private_agent/services/haley_continuation.dart';

void main() {
  test('a ", not ..." aside is dropped, and kept where it is content', () {
    final d = HaleyContinuation.dropContrast;
    expect(d('Set an alarm for noon, not midnight'), 'Set an alarm for noon');
    expect(d('Haley make a picture, not a search result, of an orange bicycle'), 'Haley make a picture of an orange bicycle');
    expect(d('Open the weather app, not a web search'), 'Open the weather app');
    expect(d('Call Morgan back when I am ready, not yet'), 'Call Morgan back when I am ready');
    expect(d('Remember that my favorite color is green, not blue'), 'Remember that my favorite color is green, not blue');
    expect(d('Text Sam saying I am fine, not sick'), 'Text Sam saying I am fine, not sick');
    expect(d('open the not so secret folder'), 'open the not so secret folder');
  });
}
