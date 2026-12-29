import 'package:flutter/services.dart';

import 'haley_audio_selection.dart';
import 'haley_audio_voice_intent.dart';
import 'haley_experience.dart';
import 'haley_online_audio.dart';

/// Voice adapter for offline audio generation.
///
/// Hook for root (Jarvis/HaleyIntercepts integration is elsewhere, not here):
/// register an extra answerer that parses [HaleyAudioVoiceIntent] from the
/// owner transcript and, on [GenerateLocalAudio], calls [generate]. A
/// non-null [AudioVoiceOutcome] means the turn is CONSUMED — in particular
/// a denied/unavailable result must never fall through to other tools or
/// the chat model.
///
/// Same bridge and catalog as touch (`com.local.haley/generated_audio`,
/// HaleyGeneratedAudio). This adapter never autoplays and never exports:
/// success only asks the host to show the existing Generated audio review
/// screen with the exact catalog id+version.
typedef AudioChannelCall = Future<Object?> Function(String method, [Object? args]);

sealed class AudioVoiceOutcome {
  const AudioVoiceOutcome(this.spoken);
  final String spoken;
}

/// Audio is ready; the host should open the review screen for this item.
final class PresentAudioReview extends AudioVoiceOutcome {
  const PresentAudioReview(this.id, this.version, String spoken, {this.maker}) : super(spoken);
  final String? maker;
  final String id;
  final String version;
}

/// The bridge or catalog denied the request; turn is consumed regardless.
final class AudioTurnDenied extends AudioVoiceOutcome {
  const AudioTurnDenied(String spoken) : super(spoken);
}

/// Cancelled or superseded while generating; present nothing.
final class AudioTurnSuperseded extends AudioVoiceOutcome {
  const AudioTurnSuperseded() : super('Audio generation stopped.');
}

/// A spoken catalog page; [items] is the page numbers now refer to.
final class AudioListOutcome extends AudioVoiceOutcome {
  const AudioListOutcome(String spoken, this.items) : super(spoken);
  final List<GeneratedAudioSummary> items;
}

final class HaleyAudioVoiceAdapter {
  HaleyAudioVoiceAdapter({AudioChannelCall? call})
      : _call = call ?? const MethodChannel('com.local.haley/generated_audio')
            .invokeMethod<Object?>;

  final AudioChannelCall _call;
  final GeneratedAudioSelection _selection = GeneratedAudioSelection();
  int _turn = 0;

  /// The current turn token; increments on every new turn and on cancel.
  int get turn => _turn;

  Future<AudioTurnDenied?> soundLocalBlock() async =>
      await _safe(() => _call('available')) == true ? null : const AudioTurnDenied(
        'Sound generation is not available on this phone right now. Check Sounds in Model selection.',
      );

  Future<AudioVoiceOutcome> generate(GenerateLocalAudio intent, {bool keepCommitted = false, String? progressJobId,
      HaleyOnlineAudio? online, OnlineAudioApproval? approved, Future<void> Function()? beforePhone,
      bool Function()? externallyStopped}) async {
    final mine = ++_turn;
    bool stale() => mine != _turn || externallyStopped?.call() == true;
    if (stale()) return const AudioTurnSuperseded();
    final handled = await _useOnline(intent, online, approved, stale, keepCommitted, beforePhone);
    if (handled != null) return handled;
    final blocked = await soundLocalBlock();
    if (stale()) return const AudioTurnSuperseded();
    if (blocked != null) return blocked;
    Map<Object?, Object?>? item;
    try {
      final value = await _call('generate', {
        'prompt': intent.description,
        'seconds': intent.seconds,
        'jobId': ?progressJobId,
      });
      item = value is Map ? value.cast<Object?, Object?>() : null;
    } on PlatformException {
      item = null;
    } on MissingPluginException {
      item = null;
    }
    final id = item?['id'];
    final version = item?['version'];
    if (stale() && !(keepCommitted && id is String && version is String)) {
      return const AudioTurnSuperseded();
    }
    if (id is! String || version is! String) {
      return const AudioTurnDenied('The audio could not be generated.');
    }
    return PresentAudioReview(
      id,
      version,
      'Audio ready. Opening it for your review.',
    );
  }

  /// A cheap local readiness check, before a queue slot or when it runs.
  /// It never loads a model, downloads files, or tries an online provider.
  Future<AudioTurnDenied?> songLocalBlock() async {
    final ready = await _safe(() => _call('songAvailable'));
    if (ready is! Map || ready['engine'] != true) {
      return AudioTurnDenied(ready is Map && ready['unsupported'] == true
          ? 'This version of Haley cannot make songs on this phone. If you want to use a connected song service, choose one under Songs in Model selection.'
          : 'Songs are not included in this build yet.');
    }
    if (ready['models'] == true) return null;
    final missing = '${ready['missing'] ?? ''}'.trim();
    final all = missing.split(',').length >= 4 || missing.isEmpty;
    const choose = 'Choose an ACE-Step option under Songs in Model selection.';
    return AudioTurnDenied(all
        ? 'The song models are not on the phone yet. $choose'
        : 'The song models are not complete. Missing or the wrong size: $missing. $choose');
  }

  /// A song with sung words or longer music (ACE-Step), through the same
  /// bridge, catalog and review screen as short sounds.
  Future<AudioVoiceOutcome> song(GenerateLocalSong intent, {bool keepCommitted = false, String? progressJobId,
      HaleyOnlineAudio? online, OnlineAudioApproval? approved, Future<void> Function()? beforePhone,
      bool Function()? externallyStopped}) async {
    final mine = ++_turn;
    bool stale() => mine != _turn || externallyStopped?.call() == true;
    if (stale()) return const AudioTurnSuperseded();
    final handled = await _useOnline(intent, online, approved, stale, keepCommitted, beforePhone);
    if (handled != null) return handled;
    final blocked = await songLocalBlock();
    if (stale()) return const AudioTurnSuperseded();
    if (blocked != null) return blocked;
    Map<Object?, Object?>? item;
    try {
      final value = await _call('song', {
        'caption': intent.caption,
        'lyrics': intent.lyrics,
        'seconds': intent.seconds,
        'jobId': ?progressJobId,
      });
      item = value is Map ? value.cast<Object?, Object?>() : null;
    } on PlatformException catch (e) {
      if (e.code == 'BUSY') return const AudioTurnDenied('Another sound or song is still being made.');
      item = null;
    } on MissingPluginException {
      item = null;
    }
    final id = item?['id'];
    final version = item?['version'];
    if (stale() && !(keepCommitted && id is String && version is String)) {
      return const AudioTurnSuperseded();
    }
    if (id is! String || version is! String) {
      return AudioTurnDenied('The song could not be made.${HaleyExperience.locked ? ' Unlock the phone and ask again.' : ''}');
    }
    final clamped = intent.askedSeconds > GenerateLocalSong.maxSeconds
        ? ' Four minutes is the longest I can make.'
        : intent.askedSeconds > 0 && intent.askedSeconds < GenerateLocalSong.minSeconds
            ? ' Ten seconds is the shortest I can make.'
            : '';
    return PresentAudioReview(id, version,
        'Your ${songLength(intent.seconds)} ${intent.instrumental ? 'instrumental' : 'song'} is ready.$clamped Opening it for your review.');
  }

  Future<AudioVoiceOutcome?> _useOnline(
    HaleyAudioVoiceIntent intent, HaleyOnlineAudio? online, OnlineAudioApproval? approved,
    bool Function() stale, bool keepCommitted, Future<void> Function()? beforePhone,
  ) async {
    if (online == null || approved == null) return null;
    final result = await online.run(intent, _call, approved: approved, externallyStopped: stale);
    if (result.state == OnlineAudioState.kept && (keepCommitted || !stale())) {
      final item = result.item!;
      final kind = intent is GenerateLocalSong ? 'song' : 'sound';
      return PresentAudioReview(item['id'] as String, item['version'] as String,
          'Your $kind is ready, made by ${item['by']}. Opening it for your review.',
          maker: item['by'] as String?);
    }
    if (stale() || result.state == OnlineAudioState.stopped) return const AudioTurnSuperseded();
    if (result.state == OnlineAudioState.notKept) {
      return const AudioTurnDenied('The online service returned audio, but I could not keep it. I did not make a second one.');
    }
    await beforePhone?.call();
    return stale() ? const AudioTurnSuperseded() : null;
  }

  static String songLength(int seconds) {
    if (seconds % 60 == 0) return seconds == 60 ? 'one minute' : '${seconds ~/ 60} minute';
    if (seconds > 60) return '${seconds ~/ 60} minute ${seconds % 60} second';
    return '$seconds second';
  }

  /// Owner cancel / new turn / session close: invalidates any in-flight
  /// generation so its result can never be presented as current.
  Future<void> cancel() async {
    _turn++;
    await _safe(() => _call('cancel'));
  }

  // --- read-only library recall (seq353) -------------------------------------
  // Uses only the existing catalog 'list' and presents the chosen item for
  // review by exact id+version. Never calls play or any export method.

  Future<(List<GeneratedAudioSummary>, AudioTurnDenied?)> _fetchPage() async {
    const failed = AudioTurnDenied('I could not read your generated audio.');
    try {
      final value = await _call('list');
      if (value is! List) return (const <GeneratedAudioSummary>[], failed);
      final items = <GeneratedAudioSummary>[];
      final ids = <String>{};
      for (final entry in value) {
        if (entry is! Map) return (const <GeneratedAudioSummary>[], failed);
        final id = entry['id'];
        final version = entry['version'];
        final label = entry['label'];
        if (id is! String || version is! String || label is! String) {
          return (const <GeneratedAudioSummary>[], failed);
        }
        if (!ids.add(id)) {
          return (const <GeneratedAudioSummary>[], const AudioTurnDenied(
              'The audio library has duplicate entries. I did not open anything.'));
        }
        items.add(GeneratedAudioSummary(
            id: id, contentVersion: version, label: label));
      }
      return (items, null);
    } on MissingPluginException {
      return (const <GeneratedAudioSummary>[], const AudioTurnDenied('Audio is not included in this build.'));
    } on PlatformException catch (error) {
      return (const <GeneratedAudioSummary>[], error.code == 'UNAVAILABLE'
          ? const AudioTurnDenied('Unlock the phone to see your generated audio.')
          : failed);
    }
  }

  Future<AudioVoiceOutcome> list() async {
    final mine = ++_turn;
    _selection.close();
    final (items, denied) = await _fetchPage();
    if (mine != _turn) return const AudioTurnSuperseded();
    if (denied != null) return denied;
    final page = _selection.listPage(items.take(5));
    if (page.isEmpty) return const AudioTurnDenied('You have no generated audio yet.');
    final spoken = StringBuffer('Your generated audio: ');
    for (final (index, item) in page.indexed) {
      spoken.write('${index + 1}. ${item.label}. ');
    }
    return AudioListOutcome(spoken.toString().trim(), page);
  }

  Future<AudioVoiceOutcome> recall(HaleyAudioVoiceIntent intent) async {
    final mine = ++_turn;
    if (intent is ShowNumberedGeneratedAudio && _selection.shown.isEmpty) {
      return const AudioTurnDenied('Ask me to list your generated audio first.');
    }
    final (items, denied) = await _fetchPage();
    if (mine != _turn) return const AudioTurnSuperseded();
    if (denied != null) {
      _selection.close();
      return denied;
    }
    final selection = intent is ShowNumberedGeneratedAudio
        ? _selection
        : (GeneratedAudioSelection()..listPage(items));
    if (intent is ShowNumberedGeneratedAudio) {
      final prior = selection.numbered(intent.number);
      if (prior is AudioRecallFound && !items.any((item) =>
          item.id == prior.item.id &&
          item.contentVersion == prior.item.contentVersion)) {
        _selection.close();
        return const AudioTurnDenied('The audio list changed. Ask me to list it again.');
      }
    }
    final resolution = switch (intent) {
      ShowLatestGeneratedAudio() => selection.latest(),
      ShowNumberedGeneratedAudio(:final number) => selection.numbered(number),
      ShowNamedGeneratedAudio(:final label) => selection.named(label),
      _ => const AudioRecallNone(),
    };
    return switch (resolution) {
      AudioRecallFound(:final item) => PresentAudioReview(
          item.id, item.contentVersion, 'Opening that audio for your review.'),
      AudioRecallAmbiguous(:final candidates) => AudioTurnDenied(
          'Which one: ${candidates.map((c) => c.label).join(', or ')}?'),
      AudioRecallNone() => const AudioTurnDenied('I could not find that audio.'),
    };
  }

  /// Session close: forget the shown page so numbers/labels from a dead
  /// session can never resolve against a later catalog.
  void closeSelection() {
    _turn++;
    _selection.close();
  }

  Future<Object?> _safe(Future<Object?> Function() call) async {
    try {
      return await call();
    } on PlatformException {
      return null;
    } on MissingPluginException {
      return null;
    }
  }
}
