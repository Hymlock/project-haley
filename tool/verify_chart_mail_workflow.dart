// dart run tool/verify_chart_mail_workflow.dart
// The retired ChartMailWorkflow is no longer part of Haley. Exercise the real
// workspace, OCR bridge, chart renderer and reviewed original-photo handoff.
// Method channels in the tests are fakes. No camera, accounts or outgoing mail.
import 'dart:io';

Future<void> main() => runChecks([
  'test/haley_ocr_chart_bridge_test.dart',
  'test/haley_home_document_chart_test.dart',
  'test/haley_document_workspace_test.dart',
  'test/haley_document_draft_test.dart',
  'test/haley_document_tools_test.dart',
  'test/haley_document_voice_test.dart',
  'test/haley_headless_document_test.dart',
]);

Future<void> runChecks(List<String> files) async {
  final root = File.fromUri(Platform.script).parent.parent;
  final child = await Process.start(
    'flutter',
    ['test', '--no-pub', ...files],
    workingDirectory: root.path,
    runInShell: Platform.isWindows,
    mode: ProcessStartMode.inheritStdio,
  );
  exitCode = await child.exitCode;
}
