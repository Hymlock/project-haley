import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:private_agent/services/haley_engine.dart';
import 'package:private_agent/widgets/haley_engine_group.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  var cores = 0;
  setUp(() {
    cores = 0;
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger.setMockMethodCallHandler(const MethodChannel('com.local.haley/local_voice'), (call) async {
      if (call.method == 'setEngineCores') cores = call.arguments as int;
      return call.method == 'engine'
          ? {'cores': cores, 'most': 8, 'usual': 4, 'processorOnly': false, 'working': false, 'free': 4 << 30, 'own': 2 << 30, 'warm': 33.4,
              'write': 9.5, 'read': 120.0, 'chip': false, 'threads': 4}
          : null;
    });
  });

  test('speed and cores by voice', () async {
    expect(await HaleyEngine.answer('how fast are you thinking'),
        'The last answer was written at 9.5 tokens a second and the question read at 120, on the processor with 4 cores. Haley uses 2.0 GB of memory and 4.0 GB is free. The phone is at 33 degrees Celsius.');
    expect(await HaleyEngine.answer('think with six cores'), contains('6 cores'));
    expect(cores, 6);
    expect(await HaleyEngine.answer('use automatic cores'), contains('myself again'));
    expect(cores, 0);
    expect(await HaleyEngine.answer('think with 12 cores'), contains('up to 8'));
    expect(await HaleyEngine.answer('think with two cores', unlocked: false), contains('Unlock'));
    expect(cores, 0);
    expect(await HaleyEngine.answer('use apple cores'), isNull);
    expect(await HaleyEngine.answer('how fast is a cheetah'), isNull);
  });

  test('relative cores and bounded context and temperature', () async {
    expect(await HaleyEngine.answer('use more cores'), contains('5 cores'));
    expect(cores,5);
    expect(await HaleyEngine.answer('set context to 2048'),contains('2048 tokens'));
    expect(await HaleyEngine.answer('set context to 1536'),contains('Choose a context of 1024 or 2048'));
    expect(await HaleyEngine.answer('set temperature to 0 7'),contains('0.7'));
    expect(await HaleyEngine.answer('set temperature to 10'),contains('between'));
    expect(await HaleyEngine.answer('set context to 2048',unlocked:false),contains('Unlock'));
  });

  test('an older native library never reports a change to unsupported sliders', () async {
    final calls=<String>[];
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger.setMockMethodCallHandler(const MethodChannel('com.local.haley/local_voice'), (call) async {
      calls.add(call.method);
      return {'tunable':false};
    });
    expect(await HaleyEngine.answer('set context to 1536'),contains('updated offline engine'));
    expect(await HaleyEngine.answer('set temperature to 0 5'),contains('updated offline engine'));
    expect(calls,['engine','engine']);
  });

  testWidgets('the slider sets the cores when the finger lifts', (t) async {
    await t.pumpWidget(const MaterialApp(home: Scaffold(body: SingleChildScrollView(child: HaleyEngineGroup()))));
    await t.pump();
    expect(find.text('Processor cores: Automatic (4)'), findsOneWidget);
    await t.tap(find.byKey(const ValueKey('engine-cores')));
    await t.pump();
    expect(cores, 4);
    expect(find.text('Processor cores: 4'), findsOneWidget);
    await t.pumpWidget(const SizedBox());
  });
}
