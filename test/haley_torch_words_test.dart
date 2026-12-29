import 'package:flutter_test/flutter_test.dart';
import 'package:private_agent/services/ai_service.dart';

void main() {
  test('every way of asking for the flashlight is the flashlight, never a screen task', () {
    for (final s in [
      'turn on my flashlight', 'Turn on the flashlight.', 'turn the flashlight on', 'flashlight on', 'switch on the torch',
      'can you turn on my flash light', 'haley turn my torch on please', 'enable the flashlight',
    ]) {
      expect(JarvisIntent.torchWanted(s), true, reason: s);
      expect(JarvisIntent.fallback(s).type, JarvisIntentType.torch, reason: s);
      expect(JarvisIntent.fallback(s).toolArg, 'on', reason: s);
    }
    for (final s in ['turn off my flashlight', 'turn the torch off', 'flashlight off', 'kill the flashlight', 'disable my torch']) {
      expect(JarvisIntent.torchWanted(s), false, reason: s);
      expect(JarvisIntent.fallback(s).type, JarvisIntentType.torch, reason: s);
      expect(JarvisIntent.fallback(s).toolArg, 'off', reason: s);
    }
    for (final s in ['buy a flashlight', 'what is a torch', 'turn on the lights', 'how bright is my flashlight']) {
      expect(JarvisIntent.torchWanted(s), isNull, reason: s);
    }
  });
}
