import 'package:flutter_test/flutter_test.dart';
import 'package:private_agent/services/workflow_service.dart';
import 'package:shared_preferences/shared_preferences.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  test(
    'named modes bind only a direct order or a whole saved trigger',
    () async {
      SharedPreferences.setMockInitialValues({});
      final store = WorkflowService.instance;
      await store.refresh();
      expect(
        store.findDirectMatch('Could you start cinema mode, please?')?.id,
        'cinema',
      );
      expect(store.findDirectMatch('movie mode')?.id, 'cinema');
      expect(store.findDirectMatch('I have an exam tomorrow'), isNull);
      expect(store.findDirectMatch('write down cinema mode'), isNull);
      expect(store.findDirectMatch('what is study mode'), isNull);
      await store.learnWorkflow(
        const JarvisWorkflow(
          id: 'a',
          name: 'Morning Lights',
          triggerKeywords: ['Morning Lights'],
          description: '',
          spokenConfirmation: '',
        ),
      );
      expect(
        store.findDirectMatch('Start my Morning Lights workflow')?.id,
        'a',
      );
      await store.learnWorkflow(
        const JarvisWorkflow(
          id: 'b',
          name: 'Morning Lights',
          triggerKeywords: ['Morning Lights'],
          description: '',
          spokenConfirmation: '',
        ),
      );
      expect(store.findDirectMatch('Start my Morning Lights workflow'), isNull);
    },
  );
}
