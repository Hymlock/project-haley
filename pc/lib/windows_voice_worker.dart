import 'dart:io';

import 'local_text_session.dart';
import 'pipe_local_text_backend.dart';
import 'windows_voice_receipt.dart';

typedef VoiceChildLauncher =
    Future<TextPipeProcess> Function(
      String executable,
      String localVoiceDirectory,
      String workingDirectory,
    );

/// Preview integration boundary. The trusted caller supplies the expected
/// receipts and existing Haley speech formatter. A user-selected tree may
/// never supply its own expected hashes. Use installer-owned staging before
/// enabling this in normal launch; a checksum alone does not lock the files.
final class WindowsVoiceWorker implements LocalTextBackend {
  factory WindowsVoiceWorker({
    required Directory runtime,
    required Directory voice,
    required Map<String, VoiceFileReceipt> runtimeReceipt,
    required Map<String, VoiceFileReceipt> voiceReceipt,
    required String Function(String) formatForSpeech,
    required VoiceChildLauncher launch,
  }) {
    final expectedRuntime = Map<String, VoiceFileReceipt>.unmodifiable(
      runtimeReceipt,
    );
    final expectedVoice = Map<String, VoiceFileReceipt>.unmodifiable(
      voiceReceipt,
    );
    final voiceNames = expectedVoice.keys
        .map((path) => path.toLowerCase())
        .toSet();
    return WindowsVoiceWorker._(
      formatForSpeech,
      PipeLocalTextBackend.afterVerification((isCancelled) async {
        if (expectedRuntime.length != _runtimeNames.length ||
            !_runtimeNames.every(expectedRuntime.containsKey) ||
            !voiceNames.contains('en_us-amy-medium.onnx') ||
            !voiceNames.contains('tokens.txt') ||
            !voiceNames.any((p) => p.startsWith('espeak-ng-data/')) ||
            !await verifyWindowsVoiceTree(
              runtime,
              expectedRuntime,
              isCancelled: isCancelled,
            ) ||
            !await verifyWindowsVoiceTree(
              voice,
              expectedVoice,
              isCancelled: isCancelled,
            )) {
          throw const FormatException('offline voice files are unavailable');
        }
        final parent = await runtime.resolveSymbolicLinks();
        final installedVoice = await voice.resolveSymbolicLinks();
        return () => launch('$parent$sep$_helper', installedVoice, parent);
      }),
    );
  }

  WindowsVoiceWorker._(this._format, this._pipe);

  static const _helper = 'haley-local-voice.exe';
  static const _runtimeNames = {
    _helper,
    'sherpa-onnx-c-api.dll',
    'onnxruntime.dll',
  };
  static String get sep => Platform.pathSeparator;
  final String Function(String) _format;
  final PipeLocalTextBackend _pipe;

  @override
  LocalTextJob start(String displayedReply) {
    final speechText = _format(displayedReply);
    // Apply the pipe limit after formatting, not to the displayed Markdown.
    if (LocalTextSession.exceedsPromptBudget(speechText)) {
      return const _SpeechNotice('speech-too-long');
    }
    if (speechText.trim().isEmpty) {
      return const _SpeechNotice('speech-empty');
    }
    return _pipe.start(speechText);
  }

  /// Exact process path; no PATH search, shell, or passthrough environment.
  static VoiceChildLauncher? installedLauncher() {
    if (!Platform.isWindows) return null;
    final systemRoot = Platform.environment['SystemRoot'];
    if (systemRoot == null || systemRoot.isEmpty) return null;
    return (executable, localVoiceDirectory, workingDirectory) async {
      return OwnedTextProcess(
        await Process.start(
          executable,
          [localVoiceDirectory],
          workingDirectory: workingDirectory,
          runInShell: false,
          includeParentEnvironment: false,
          environment: {'SystemRoot': systemRoot},
        ),
      );
    };
  }
}

final class _SpeechNotice implements LocalTextJob {
  const _SpeechNotice(this._outcome);

  final String _outcome;

  @override
  Future<String> get answer async => _outcome;

  @override
  void cancel() {}
}
