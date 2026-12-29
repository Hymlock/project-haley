import 'dart:io';

import 'package:flutter_test/flutter_test.dart';

/// The sphere on her main screen and the one on the bubble and wake card are one sphere.
void main() {
  test('the native sphere has the same shader, colours and pace', () {
    String plain(String s) => s.replaceAll(RegExp(r'\s+'), '');
    final shader = File('shaders/haley.frag').readAsStringSync();
    var want = shader.substring(shader.indexOf('uniform vec2 resolution'))
        .replaceFirst('out vec4 fragColor;', '')
        .replaceFirst('void main() {', 'half4 main(float2 at) {')
        .replaceFirst('FlutterFragCoord().xy', 'at')
        .replaceFirst('fragColor = vec4(', 'return half4(')
        .replaceAllMapped(RegExp(r'\bvec([234])\b'), (m) => 'float${m[1]}')
        .replaceAll('mat2(', 'float2x2(');
    const java = 'android/app/src/main/java/com/local/haley/agent';
    expect(plain(File('$java/HaleyOrb.java').readAsStringSync()), contains(plain(want)));

    final state = File('$java/HaleyOrbState.java').readAsStringSync().toLowerCase();
    final hud = File('lib/widgets/jarvis_hud_widget.dart').readAsStringSync();
    final tones = RegExp(r'Color\.lerp\(accent, ?const Color\(0xff([0-9a-f]{6})\), ?(\.\d+)\)').allMatches(hud).toList();
    expect(tones, hasLength(4));
    for (final m in tones) {
      expect(state, contains('0xff${m[1]}, ${m[2]}f'));
    }
    for (final m in RegExp(r'JarvisPhase\.(\w+) => ([\d.]+),').allMatches(hud)) {
      final name = m[1] == 'executing' ? 'working' : m[1]!;
      expect(state, matches('$name\\([^)]*, ${RegExp.escape(m[2]!)}f\\)'), reason: name);
    }
  });
}
