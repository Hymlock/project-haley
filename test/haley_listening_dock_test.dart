import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:private_agent/services/jarvis_service.dart';
import 'package:private_agent/widgets/haley_listening_dock.dart';

void main() {
  testWidgets('comes up over what is open while she listens and answers, then goes by itself', (t) async {
    final changes = ValueNotifier(0);
    var phase = JarvisPhase.idle, heard = 'the last request', said = 'the last answer', covered = true;
    await t.pumpWidget(MaterialApp(
      home: Stack(children: [
        HaleyListeningDock(changes: changes, read: () => (phase: phase, heard: heard, said: said), covered: () => covered),
      ]),
    ));
    Future<void> now(JarvisPhase p) async {
      phase = p;
      changes.value++;
      await t.pump();
      await t.pump();
    }

    expect(find.text('Haley'), findsNothing);
    await now(JarvisPhase.listening);
    expect(find.text('Listening…'), findsOneWidget);
    expect(find.text('the last answer'), findsNothing, reason: 'not the words of an earlier talk');
    heard = 'zoom in';
    await now(JarvisPhase.thinking);
    expect(find.text('zoom in'), findsOneWidget);
    said = 'Zooming in.';
    await now(JarvisPhase.speaking);
    expect(find.text('Zooming in.'), findsOneWidget);
    await now(JarvisPhase.idle);
    await t.pump(const Duration(seconds: 2));
    expect(find.text('Haley'), findsOneWidget);
    await t.pump(const Duration(seconds: 3));
    expect(find.text('Haley'), findsNothing);

    covered = false; // her own home screen shows all of this already
    await now(JarvisPhase.listening);
    expect(find.text('Haley'), findsNothing);
    await now(JarvisPhase.idle);
    await t.pump(const Duration(seconds: 5));
  });
}
