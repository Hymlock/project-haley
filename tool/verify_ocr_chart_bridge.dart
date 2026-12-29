// Keep the historical Dart entry point. The production renderer now uses dart:ui.
import 'verify_chart_mail_workflow.dart' as workflow;

Future<void> main() =>
    workflow.runChecks(['test/haley_ocr_chart_bridge_test.dart']);
