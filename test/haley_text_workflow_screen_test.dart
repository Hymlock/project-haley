import 'package:flutter_test/flutter_test.dart';
import 'package:private_agent/screens/settings/haley_text_workflow_screen.dart';
import 'package:private_agent/services/haley_pipeline.dart';
import 'package:private_agent/services/haley_pipeline_store.dart';
import 'package:private_agent/services/haley_voice_runtime.dart';
import 'package:shared_preferences/shared_preferences.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  test(
    'authored text graph survives reload and works on manual and voice routes',
    () async {
      SharedPreferences.setMockInitialValues({});
      final store = HaleyPipelineStore.instance;
      await store.load();
      await store.save(
        encodeHaleyTextWorkflow('Shout Lines', [
          'trim',
          'uppercase',
          'number-lines',
        ]),
      );
      await store.load();
      final runtime = HaleyVoiceRuntime.instance;
      expect(await runtime.runSaved('Shout Lines', ' hello '), '1. HELLO');
      final voice = HaleyPipelineVoice(
        saved: () => store.graphs,
        modelAction: runtime.modelNode,
      );
      expect(
        await voice.answer('Run workflow Shout Lines with hello'),
        'Workflow result: 1. HELLO',
      );
    },
  );

  test('the text editor cannot create a workflow with non-text operations', () {
    expect(
      () => encodeHaleyTextWorkflow('Files', ['javascript']),
      throwsA(isA<PipelineError>()),
    );
    expect(
      () => encodeHaleyTextWorkflow('Read with me', ['trim']),
      throwsA(isA<PipelineError>()),
    );
    expect(
      () => encodeHaleyTextWorkflow('Empty', []),
      throwsA(isA<PipelineError>()),
    );
  });
}
