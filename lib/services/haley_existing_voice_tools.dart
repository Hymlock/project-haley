import 'jarvis_tools_service.dart';

/// Reuse the existing Jarvis clock for unambiguous read-only voice requests.
String? haleyExistingVoiceToolReply(
  String transcript, {
  String Function()? currentDateTime,
}) {
  final normalized = transcript
      .trim()
      .toLowerCase()
      .replaceAll('’', "'")
      .replaceFirst(RegExp(r'[?.!]+$'), '')
      .replaceAll(RegExp(r'\s+'), ' ');
  const requests = {
    'what time is it',
    'tell me the time',
    "what's the time",
    'what is the time',
    "what's today's date",
    "what is today's date",
    'what day is it today',
  };
  if (!requests.contains(normalized)) return null;
  if (currentDateTime != null) return 'It is ' + currentDateTime() + '.';
  return 'It is ' + JarvisToolsService.instance.clockFor(normalized) + '.';
}
