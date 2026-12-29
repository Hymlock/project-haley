import 'package:flutter_test/flutter_test.dart';
import 'package:private_agent/services/haley_skill_phone.dart';

void main() {
  test('a shortcut heard right by one word is still found; unrelated names are not', () {
    const labels = ['Hymlock Groves', 'Morning news', 'Gym playlist', 'StarSlug'];
    expect(HaleySkillPhone.wordNear('hemlock bro', labels), ['Hymlock Groves']);
    expect(HaleySkillPhone.wordNear('morning muse', labels), ['Morning news']);
    expect(HaleySkillPhone.wordNear('budget sheet', labels), isEmpty);
  });
}
