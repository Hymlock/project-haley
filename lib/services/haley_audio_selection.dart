/// Session-local selection over the generated-audio catalog.
/// Mirrors GeneratedImageSelection's safety rules for audio: a spoken list
/// page is the only thing numbers can refer to, exact labels must match
/// exactly, ambiguity is answered with a question â€” never a guess â€” and
/// nothing here plays, exports, or writes. A trusted bridge supplies the
/// catalog summaries (id + content version + label).
final class GeneratedAudioSummary {
  GeneratedAudioSummary({
    required this.id,
    required this.contentVersion,
    required String label,
  }) : label = _displayLabel(label) {
    if (id.isEmpty || contentVersion.isEmpty) {
      throw ArgumentError('Audio needs a stable identity and content version.');
    }
  }

  final String id;
  final String contentVersion;
  final String label;

  static String _displayLabel(String input) {
    final clean = input
        .replaceAll(RegExp(r'[\u0000-\u001f\u007f-\u009f\u202a-\u202e\u2066-\u2069]'), ' ')
        .replaceAll(RegExp(r'\s+'), ' ')
        .trim();
    return clean.isEmpty ? 'Untitled audio' : String.fromCharCodes(clean.runes.take(96));
  }
}

sealed class AudioRecallResolution {
  const AudioRecallResolution();
}

/// Exactly one item is meant; present it for review by id+version.
final class AudioRecallFound extends AudioRecallResolution {
  const AudioRecallFound(this.item);
  final GeneratedAudioSummary item;
}

/// More than one item could be meant; the owner must say which.
final class AudioRecallAmbiguous extends AudioRecallResolution {
  const AudioRecallAmbiguous(this.candidates);
  final List<GeneratedAudioSummary> candidates;
}

/// Nothing matches; say so without inventing an item.
final class AudioRecallNone extends AudioRecallResolution {
  const AudioRecallNone();
}

/// Keep one instance per live assistant session; close on lock, dismissal,
/// or session replacement (same lifetime rule as the image selection).
final class GeneratedAudioSelection {
  List<GeneratedAudioSummary> _shown = const [];

  /// Replace the shown page (a fresh spoken list). Newest first, max 20.
  List<GeneratedAudioSummary> listPage(Iterable<GeneratedAudioSummary> ordered) {
    final page = ordered.take(20).toList(growable: false);
    if (page.map((item) => item.id).toSet().length != page.length) {
      throw ArgumentError('Ambiguous audio catalog.');
    }
    return _shown = List.unmodifiable(page);
  }

  List<GeneratedAudioSummary> get shown => _shown;

  AudioRecallResolution latest() =>
      _shown.isEmpty ? const AudioRecallNone() : AudioRecallFound(_shown.first);

  AudioRecallResolution numbered(int number) {
    if (number < 1 || number > _shown.length) return const AudioRecallNone();
    return AudioRecallFound(_shown[number - 1]);
  }

  /// Exact label match only (case-insensitive, whitespace-normalized).
  /// Two or more exact matches is ambiguity, never a first-hit guess;
  /// a partial/substring match does not count as found.
  AudioRecallResolution named(String spokenLabel) {
    final wanted = _normalize(spokenLabel);
    if (wanted.isEmpty) return const AudioRecallNone();
    final exact = _shown.where((item) => _normalize(item.label) == wanted).toList();
    if (exact.length == 1) return AudioRecallFound(exact.single);
    if (exact.length > 1) return AudioRecallAmbiguous(List.unmodifiable(exact));
    return const AudioRecallNone();
  }

  void close() => _shown = const [];

  static String _normalize(String value) =>
      value.toLowerCase().replaceAll(RegExp(r'\s+'), ' ').trim();
}
