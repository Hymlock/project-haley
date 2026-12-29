import 'package:flutter_test/flutter_test.dart';
import 'package:private_agent/models/screen_node.dart';
import 'package:private_agent/services/screen_automation_service.dart';

ScreenNode node(int i, String text, {bool clickable = false, String desc = '', bool enabled = true}) => ScreenNode.fromMap({
      'index': i, 'text': text, 'contentDescription': desc, 'isClickable': clickable, 'isEnabled': enabled,
    });

void main() {
  String? found(String text, List<ScreenNode> nodes) => ScreenAutomationService.recorded(text, nodes)?.index.toString();

  test('a replayed tap goes to the very thing that was tapped, or to nothing', () {
    final nodes = [node(1, 'Delete all'), node(2, 'Delete'), node(3, 'Delete', clickable: true), node(4, 'Send', enabled: false)];
    expect(found('delete', nodes), '3', reason: 'the one that can be pressed');
    expect(found('Delete', [nodes.first]), isNull, reason: 'holding the word is not being it');
    expect(found('Send', nodes), isNull, reason: 'switched off');
    expect(found('', nodes), isNull);
  });

  test('a row recorded with all its words is found by its title', () {
    final nodes = [node(1, 'Notification history'), node(2, 'Notifications'), node(3, 'Apps')];
    expect(found('Notifications Notification history, conversations', nodes), '2');
    expect(found('Search', [node(1, '', desc: 'Search', clickable: true)]), '1');
  });
}
