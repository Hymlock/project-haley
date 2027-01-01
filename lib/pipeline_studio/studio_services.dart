// What Pipeline Studio nodes are allowed to touch: Haley's EXISTING engines and
// channels, nothing new. Every model call goes through HaleyModelManager so a
// workflow never loads two big models side by side. Tests swap in a fake.
import 'dart:async';
import '../services/haley_vision_requirement.dart';
import 'dart:convert';

import 'package:flutter/services.dart';

import '../models/task_step.dart';
import '../services/haley_ask.dart';
import '../services/ai_service.dart';
import '../services/app_launcher_service.dart';
import '../services/haley_owner_tools.dart';
import '../services/haley_document_workspace.dart';
import '../services/haley_model_manager.dart';
import '../services/haley_translation.dart';
import '../services/haley_voice_runtime.dart';
import '../services/jarvis_service.dart';
import '../services/notes_knowledge_service.dart';
import '../services/voice_service.dart';
import '../services/haley_online_pictures.dart';
import '../services/haley_online_audio.dart';
import '../services/haley_audio_voice_adapter.dart';
import '../services/haley_audio_voice_intent.dart';

/// A picture travelling on a wire. PNG or JPEG bytes plus a short label.
final class StudioImage {
  const StudioImage(this.bytes, this.label, {this.seed});
  final Uint8List bytes;
  final String label;
  final int? seed;
  @override
  String toString() => 'picture "$label"';
}

/// A sound in Haley's private generated-audio catalog.
final class StudioAudio {
  const StudioAudio(this.id, this.version, this.label, {this.maker});
  final String? maker;
  final String id;
  final String version;
  final String label;
  @override
  String toString() => 'audio "$label"' + (maker == null ? '' : ', made by $maker');
}

final class StudioNodeError implements Exception {
  StudioNodeError(this.message);
  final String message;
  @override
  String toString() => message;
}

abstract class StudioServices {
  Future<String> chat(String prompt);
  Future<String> translate(String text, String language, {String from = 'english'});
  Future<String> describeImage(StudioImage image, String question);
  /// [seed] null means a fresh random seed.
  Future<StudioImage> generateImage(String prompt, {int? seed});
  Future<StudioAudio> generateAudio(String prompt, int seconds, {
    String? lyrics, bool allowOnline = false, bool Function()? cancelled,
  });
  Future<void> playAudio(StudioAudio audio);
  Future<void> speak(String text);
  Future<List<StudioImage>> recentImages(int count);
  Future<StudioImage> cameraPicture();
  Future<String> readDocument(String name);
  Future<String> clipboardText();
  Future<void> copyText(String text);
  Future<void> saveNote(String title, String body);
  Future<String> searchNotes(String query);
  /// Saves into the owner's Haley folder; returns how many were saved.
  Future<int> savePictures(List<StudioImage> images);
  /// Listens once on the microphone; returns what was heard (empty if nothing).
  Future<String> listen(int seconds);
  /// Text of a document the owner picks (or photographs), read with offline text recognition.
  Future<String> pickDocumentText({bool camera = false});
  /// Writes into the owner's approved Haley folder. [format] txt, pdf (from text) or png.
  Future<String> saveToFolder(String name, String format, Uint8List bytes);
  /// Hands an owner-written request to Jarvis's own goal loop and tools (with their own approvals).
  Future<void> askJarvis(String command);
  /// Pictures the owner chooses in Android's own photo picker (up to [max]).
  Future<List<StudioImage>> pickPictures(int max);
  /// Runs JavaScript in Haley's isolated QuickJS worker; [input] is its only data.
  Future<String> runScript(String script, String input);
  /// Read-only lookup in the owner's memory (no teaching or forgetting here).
  Future<String> recallMemory(String subject);
  /// Opens an installed app by the owner-written name; returns what opened.
  Future<String> openApp(String name);
}

final class HaleyStudioServices implements StudioServices {
  HaleyStudioServices({HaleyOnlineAudio Function()? onlineAudio})
      : _onlineAudio = onlineAudio ?? HaleyOnlineAudio.new;
  final HaleyOnlineAudio Function() _onlineAudio;

  static const _images = MethodChannel('com.local.haley/generated_images');
  static const _audio = MethodChannel('com.local.haley/generated_audio');
  static const _vision = MethodChannel('com.local.haley/vision');
  static const _camera = MethodChannel('com.privateagent/accessibility');

  HaleyModelManager get _models => HaleyVoiceRuntime.instance.models;

  @override
  Future<String> chat(String prompt) => _models.run(
        ModelKind.chat,
        () => AiService.instance.chat(message: prompt, offlineVoice: true),
      );

  @override
  Future<String> translate(String text, String language, {String from = 'english'}) async {
    String code(String l) => HaleyTranslation.languages[l.trim().toLowerCase()] ?? l.trim().toLowerCase();
    final to = code(language), src = code(from);
    if (to == src) return text;
    final r = await HaleyTranslation.run(text, src, to);
    if (r['ok'] != true) throw StudioNodeError('${r['result'] ?? 'Translation did not answer.'}');
    return '${r['result']}';
  }

  Future<T?> _call<T>(MethodChannel channel, String method, [Object? args]) async {
    try {
      return await channel.invokeMethod<T>(method, args);
    } on PlatformException catch (e) {
      throw StudioNodeError(e.message ?? 'That engine refused the request.');
    } on MissingPluginException {
      throw StudioNodeError('That engine is not in this build.');
    }
  }

  /// Gemma 4 E4B with its vision projector, through the chat engine's own mtmd path.
  @override
  Future<String> describeImage(StudioImage image, String question) => _models.run(ModelKind.vision, () async {
        final why = await _call<String>(_vision, 'available');
        if (why == null) throw StudioNodeError('Picture describing is not in this build.');
        if (why != 'ok') throw HaleyVisionRequirement(why);
        final text = await _call<String>(_vision, 'describe', {'image': image.bytes, 'question': question});
        if (text == null || text.trim().isEmpty) throw StudioNodeError('Gemma gave no description.');
        return text.trim();
      });

  static final _pictures = HaleyPictures();
  static Future<Map<Object?, Object?>?> _picture(Object args) async {
    try {
      return await _pictures.call<Map<Object?, Object?>>('generate', args);
    } on PlatformException {
      return null;
    } on MissingPluginException {
      return null;
    }
  }

  @override
  Future<StudioImage> generateImage(String prompt, {int? seed}) => _models.run(ModelKind.image, () async {
        if (await _pictures.call<bool>('available') != true) {
          throw StudioNodeError('This phone cannot make pictures itself, and no connected online service can make them now.');
        }
        final item = await _picture(seed == null ? prompt : {'prompt': prompt, 'seed': seed});
        final preview = item?['preview'];
        if (item?['id'] is! String || preview is! Uint8List) throw StudioNodeError(_pictures.why.isEmpty ? 'The picture could not be made.' : _pictures.why);
        final used = item?['seed'];
        return StudioImage(preview, prompt, seed: used is int ? used : seed);
      });

  @override
  Future<StudioAudio> generateAudio(String prompt, int seconds, {
    String? lyrics, bool allowOnline = false, bool Function()? cancelled,
  }) async {
    final kind = lyrics == null ? 'sound' : 'song';
    final pin = allowOnline ? await HaleyOnlineAudio.prepare(kind) : null;
    final online = pin == null ? null : _onlineAudio();
    final adapter = HaleyAudioVoiceAdapter(call: (method, [args]) {
      if (method == 'generate' || method == 'song') {
        return _models.run(ModelKind.audio, () => _audio.invokeMethod<Object?>(method, args));
      }
      return _audio.invokeMethod<Object?>(method, args);
    });
    final out = lyrics == null
        ? await adapter.generate(GenerateLocalAudio(prompt, seconds: seconds),
            online: online, approved: pin, externallyStopped: cancelled)
        : await adapter.song(GenerateLocalSong(prompt, lyrics: lyrics, seconds: seconds),
            online: online, approved: pin, externallyStopped: cancelled);
    if (out is! PresentAudioReview) throw StudioNodeError(out.spoken);
    return StudioAudio(out.id, out.version, prompt, maker: out.maker);
  }

  @override
  Future<void> playAudio(StudioAudio audio) async {
    final ok = await _call<bool>(_audio, 'play', {'id': audio.id, 'version': audio.version});
    if (ok != true) throw StudioNodeError('That sound could not be played.');
  }

  @override
  Future<void> speak(String text) => VoiceService.instance.speak(text);

  @override
  Future<List<StudioImage>> recentImages(int count) async {
    final list = await _call<List<Object?>>(_images, 'list') ?? const [];
    final out = <StudioImage>[];
    for (final raw in list.reversed) {
      if (out.length >= count) break;
      if (raw is! Map) continue;
      final id = raw['id'], version = raw['version'];
      if (id is! String || version is! String) continue;
      final bytes = await _call<Uint8List>(_images, 'preview', {'id': id, 'version': version});
      if (bytes != null) out.add(StudioImage(bytes, '${raw['label'] ?? 'picture'}'));
    }
    if (out.isEmpty) throw StudioNodeError('There are no generated pictures yet.');
    return out;
  }

  /// Jarvis's existing camera capture (Android shows its camera; an announced hand-off).
  @override
  Future<StudioImage> cameraPicture() async {
    final raw = await _call<Map<Object?, Object?>>(_camera, 'captureCameraPhoto');
    final b64 = raw?['base64'];
    if (b64 is! String || b64.isEmpty) throw StudioNodeError('No photo was taken.');
    return StudioImage(base64Decode(b64.contains(',') ? b64.split(',').last : b64), 'camera photo');
  }

  @override
  Future<String> readDocument(String name) async {
    final docs = HaleyDocumentWorkspace.instance;
    final opened = await docs.openByName(name);
    if (opened is DocFailed || opened is DocHandoff || opened is DocChoose) {
      throw StudioNodeError(opened.spoken);
    }
    final read = await docs.read();
    if (read is DocFailed) throw StudioNodeError(read.spoken);
    final text = docs.text?.trim() ?? '';
    if (text.isEmpty) throw StudioNodeError('I found no text in $name.');
    return text;
  }

  @override
  Future<String> clipboardText() async => (await Clipboard.getData(Clipboard.kTextPlain))?.text ?? '';

  @override
  Future<void> copyText(String text) => Clipboard.setData(ClipboardData(text: text));

  @override
  Future<void> saveNote(String title, String body) async {
    await NotesKnowledgeService.instance.addNote(title: title, content: body, tags: const ['pipeline']);
  }

  @override
  Future<String> searchNotes(String query) async {
    await NotesKnowledgeService.instance.init();
    final hits = NotesKnowledgeService.instance.searchNotes(query).take(5);
    return hits.map((n) => '${n.title}: ${n.content}').join('\n\n');
  }

  @override
  Future<int> savePictures(List<StudioImage> images) async {
    var saved = 0;
    for (final i in images) {
      final r = await _call<Object?>(_images, 'saveToPictures', i.bytes);
      if (r != null) saved++;
    }
    if (saved == 0) throw StudioNodeError('The pictures could not be saved to your Haley folder.');
    return saved;
  }

  @override
  Future<String> listen(int seconds) async {
    final voice = VoiceService.instance;
    final heard = Completer<String>();
    var last = '';
    final ok = await voice.startListening(
      continuous: false,
      manual: true,
      onResult: (words, isFinal, _) {
        last = words;
        if (isFinal && !heard.isCompleted) heard.complete(words);
      },
    );
    if (!ok) throw StudioNodeError('The microphone is busy. Finish talking to Haley first.');
    try {
      return (await heard.future.timeout(Duration(seconds: seconds), onTimeout: () => last)).trim();
    } finally {
      await voice.stopListening();
    }
  }

  @override
  Future<String> pickDocumentText({bool camera = false}) async {
    final docs = HaleyDocumentWorkspace.instance;
    final opened = await docs.open(camera: camera, pick: !camera);
    if (opened is DocFailed || opened is DocHandoff || opened is DocChoose) throw StudioNodeError(opened.spoken);
    final read = await docs.read();
    if (read is DocFailed) throw StudioNodeError(read.spoken);
    final text = docs.text?.trim() ?? '';
    if (text.isEmpty) throw StudioNodeError('I found no text in that document.');
    return text;
  }

  @override
  Future<String> saveToFolder(String name, String format, Uint8List bytes) async {
    final raw = await _call<Object?>(const MethodChannel('haley/document'), 'exportFile', {'bytes': bytes, 'name': name, 'format': format});
    final code = raw is Map ? raw['status'] : null;
    return switch (code) {
      'OK' => 'Saved ${raw is Map && raw['name'] is String ? raw['name'] : 'it'} in your Haley folder.',
      'FOLDER_REQUIRED' => throw StudioNodeError('Choose Haley\'s folder in Settings first, then run again.'),
      'NOT_READY' => throw StudioNodeError('Keep Haley open on screen to save into the folder.'),
      'NOT_TEXT' => throw StudioNodeError('A PDF needs text to lay out.'),
      'INVALID_EXPORT' => throw StudioNodeError('That file is too big or its name is not allowed.'),
      null => throw StudioNodeError('The file could not be saved: the phone did not answer.'),
      _ => throw StudioNodeError('$name.$format could not be saved ($code).'),
    };
  }

  @override
  Future<void> askJarvis(String command) => 
      JarvisService.instance.processCommand(command, surface: AskSurface.studio, source: AskSource.ownerTap);

  static const _picker = MethodChannel('com.local.haley/photo_picker');
  static const _script = MethodChannel('com.local.haley/studio_script');

  @override
  Future<List<StudioImage>> pickPictures(int max) async {
    final raw = await _call<List<Object?>>(_picker, 'pick', {'max': max});
    final out = [for (final b in raw ?? const []) if (b is Uint8List && b.isNotEmpty) StudioImage(b, 'picked picture')];
    if (out.isEmpty) throw StudioNodeError('No picture was picked.');
    return out;
  }

  @override
  Future<String> recallMemory(String subject) async {
    final r = await HaleyOwnerTools.instance.run(TaskStep(action: 'memory_search', params: {'subject': subject}));
    final note = r.note.replaceFirst(RegExp(r'^MEMORY:\s*'), '');
    if (!r.ok || note.startsWith('nothing stored')) throw StudioNodeError('Haley has nothing remembered about $subject.');
    return note;
  }

  @override
  Future<String> openApp(String name) async {
    final opened = await AppLauncherService.instance.launch(name);
    final missed = AppLauncherService.instance.notUp;
    if (opened == null) throw StudioNodeError(missed != null ? AppLauncherService.notUpWords(missed) : 'I could not find an app called $name.');
    return opened;
  }

  @override
  Future<String> runScript(String script, String input) async {
    if (await _call<bool>(_script, 'available') != true) {
      throw StudioNodeError('The sealed JavaScript worker is not in this build.');
    }
    return await _call<String>(_script, 'run', {'script': script, 'input': input}) ?? '';
  }
}