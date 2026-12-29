import 'dart:io';

import 'local_dictation_capture_job.dart';
import 'local_text_session.dart';
import 'windows_recognizer_worker.dart';
import 'windows_voice_receipt.dart';
import 'windows_voice_worker.dart';

/// A reviewed local runtime and its matching external model. Neither location
/// is a source of trust: the receipt must have been checked against the build's
/// independent digest. The caller supplies an installation-owned runtime.
typedef WindowsPinnedSpeechFiles = ({
  Directory runtime,
  Directory assets,
  WindowsVoiceBundleReceipt receipt,
});

/// Reuse the existing offline workers for one launch. This only binds
/// controls; it does not probe hardware or start a process on startup.
final class WindowsOfflineSpeech {
  WindowsOfflineSpeech({
    WindowsPinnedSpeechFiles? playback,
    WindowsPinnedSpeechFiles? recognition,
    DictationPcmCapture Function()? capture,
    required String Function(String) formatForSpeech,
    required VoiceChildLauncher launch,
  }) : readAloud = playback == null
           ? null
           : WindowsVoiceWorker(
               runtime: playback.runtime,
               voice: playback.assets,
               runtimeReceipt: playback.receipt.runtime,
               voiceReceipt: playback.receipt.voice,
               formatForSpeech: formatForSpeech,
               launch: launch,
             ),
       dictate = _bindRecognition(recognition, capture, launch);

  final LocalTextBackend? readAloud;
  final LocalTextJob Function()? dictate;

  static LocalTextJob Function()? _bindRecognition(
    WindowsPinnedSpeechFiles? files,
    DictationPcmCapture Function()? capture,
    VoiceChildLauncher launch,
  ) {
    if (files == null || capture == null) return null;
    final worker = WindowsRecognizerWorker(
      runtime: files.runtime,
      model: files.assets,
      runtimeReceipt: files.receipt.runtime,
      modelReceipt: files.receipt.voice,
      launch: launch,
    );
    return () => LocalDictationCaptureJob(
      capture: capture(),
      recognize: worker.transcribe,
    );
  }
}
