import 'package:flutter_test/flutter_test.dart';
import 'package:private_agent/services/jarvis_tools_service.dart';

void main() {
  test('the clock answers what was asked: the time, the date, or both', () {
    final at = DateTime(2026, 12, 7, 7, 31);
    final tools = JarvisToolsService.instance;
    expect(tools.clockFor('what time is it', at: at), '7:31 AM');
    expect(tools.clockFor("what's the date today", at: at), 'Monday, December 7, 2026');
    expect(tools.clockFor('what day is it', at: at), 'Monday, December 7, 2026');
    expect(tools.clockFor('what is the time and date', at: at), 'Monday, December 7, 2026 at 7:31 AM');
  });
}
