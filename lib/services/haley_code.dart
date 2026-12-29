// The one coding workspace the app uses: projects under Documents/Haley/Code
// (the app's own files folder when that cannot be written), the offline chat
// model for voice edits, and the live preview server. Built on first use so
// host tests and other answerers never touch storage or the model.
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:path_provider/path_provider.dart';

import 'haley_code_preview.dart';
import 'haley_code_voice.dart';
import 'haley_code_workspace.dart';
import 'settings_service.dart';

const _chat = MethodChannel('com.local.haley/embedded_chat');

/// Sends the edit request to the phone's offline chat model. The embedded
/// model takes about 7000 characters in all, so the user part is trimmed from
/// the front (the request itself is last and always kept).
Future<String> haleyEmbeddedCodeModel(String system, String user) async {
  const budget = 7000;
  final room = budget - system.length;
  final u = user.length > room ? user.substring(user.length - room) : user;
  final text = await _chat.invokeMethod<String>('chat', [
    {'role': 'system', 'content': system},
    {'role': 'user', 'content': u},
  ]);
  return text ?? '';
}

const _shared = '/storage/emulated/0/Documents/Haley/Code';

const _git = MethodChannel('haley/files');

HaleyCodeVoice _build(Directory root) {
  final ws = HaleyCodeWorkspace(
    root: root,
    model: haleyEmbeddedCodeModel,
    onVersion: (project, note) => _git.invokeMethod<String>('git/commit', {'root': root.path, 'dir': project.path, 'message': note}),
  );
  return HaleyCodeVoice(ws, preview: HaleyCodePreview(() => ws.projectDir!, online: () => SettingsService.instance.onlineAllowed));
}

HaleyCodeVoice? _voice;
Future<HaleyCodeVoice>? _ready;

/// Storage identifier for an exact result, never an arbitrary filesystem path.
String? haleyCodeResultLocation(HaleyCodeWorkspace ws) => !Platform.isAndroid ? null :
    ws.root.path == _shared ? 'code-shared' : 'code-private';

/// The workspace the coding panel shows (null until the first coding turn).
final haleyCodeCurrent = ValueNotifier<HaleyCodeVoice?>(null);

/// The workspace for deciding whether a turn is a coding request. Building it
/// touches no storage.
HaleyCodeVoice get haleyCodeVoice =>
    _voice ??= _build(Directory(Platform.isAndroid ? _shared : '${Directory.systemTemp.path}/HaleyCode'));

void _show(HaleyCodeVoice v) {
  if (haleyCodeCurrent.value != v) haleyCodeCurrent.value = v;
}

/// Call before answering: keeps Documents/Haley/Code when it can be written,
/// otherwise moves to the app's own files folder (nothing is open yet then).
Future<HaleyCodeVoice> haleyCodeReady() => _ready ??= _checkCodeRoot().then(
  (voice) => voice,
  onError: (Object error, StackTrace stack) {
    _ready = null;
    Error.throwWithStackTrace(error, stack);
  },
);

Future<HaleyCodeVoice> _checkCodeRoot() async {
  final v = haleyCodeVoice;
  try {
    await v.ws.root.create(recursive: true);
    final probe = File('${v.ws.root.path}/.haley-write-check');
    await probe.writeAsString('ok');
    await probe.delete();
    _show(v);
    return v;
  } on FileSystemException {
    final own = Directory('${(await getApplicationDocumentsDirectory()).path}/Code');
    await own.create(recursive: true);
    final moved = _voice = _build(own);
    _show(moved);
    return moved;
  }
}

/// True once the workspace has been built (the panel only listens then).
bool get haleyCodeStarted => _voice != null;
