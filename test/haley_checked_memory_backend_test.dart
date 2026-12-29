import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:private_agent/services/memory_backend.dart';
import 'package:private_agent/services/memory_backend_channel.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  const wire = MethodChannel('haley/test_checked_owner_memory');
  final messenger = TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
  final checked = ChannelMemoryBackend(wire);
  final stamp = 'a' * 64;
  tearDown(() => messenger.setMockMethodCallHandler(wire, null));

  test('checked restore sends the same version and opaque stamp', () async {
    final methods = <String>[];
    messenger.setMockMethodCallHandler(wire, (call) async {
      methods.add(call.method);
      if (call.method == 'loadChecked') {
        return {'status': 'OK', 'version': 7, 'payload': '{}', 'stamp': stamp};
      }
      expect(call.arguments, {'expected': 7, 'stamp': stamp, 'payload': '{"restored":true}'});
      return {'status': 'CONFLICT', 'version': 7};
    });
    final preview = await checked.loadChecked();
    final result = await checked.commitChecked(preview, '{"restored":true}');
    expect(result.status, BackendStatus.conflict);
    expect(methods, ['loadChecked', 'commitChecked']);
  });

  test('an older or malformed native method cannot approve a checked restore', () async {
    final methods = <String>[];
    messenger.setMockMethodCallHandler(wire, (call) async {
      methods.add(call.method);
      return {'status': 'EMPTY', 'version': 0};
    });
    final preview = await checked.loadChecked();
    expect(preview.status, BackendStatus.unreadable);
    expect((await checked.commitChecked(preview, '{}')).status, BackendStatus.badRequest);
    expect(methods, ['loadChecked']);
    messenger.setMockMethodCallHandler(wire, null);
    expect((await checked.loadChecked()).status, BackendStatus.unreadable);
  });
}
