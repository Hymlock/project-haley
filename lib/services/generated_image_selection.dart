/// Exact, session-local selection of generated images by their spoken list number.
/// This policy knows no filesystem paths and performs no writes. A trusted
/// Android adapter supplies IDs and content versions and retains actual grants.
final class GeneratedImageSummary {
  GeneratedImageSummary({
    required this.id,
    required this.contentVersion,
    required String label,
  }) : label = _displayLabel(label) {
    if (id.isEmpty || contentVersion.isEmpty) {
      throw ArgumentError('Images need a stable identity and content version.');
    }
  }

  final String id;
  final String contentVersion;
  final String label;

  static String _displayLabel(String input) {
    final clean = input
        .replaceAll(
          RegExp(r'[\u0000-\u001f\u007f-\u009f\u202a-\u202e\u2066-\u2069]'),
          ' ',
        )
        .replaceAll(RegExp(r'\s+'), ' ')
        .trim();
    return clean.isEmpty
        ? 'Untitled image'
        : String.fromCharCodes(clean.runes.take(96));
  }
}

final class ImageTrashReview {
  ImageTrashReview._(this.items, this._createdAt);
  final List<GeneratedImageSummary> items;
  final int _createdAt;
}

/// Keep one instance per live assistant session. Close on lock, dismissal,
/// permission handoff or session replacement, not just a change of panel.
final class GeneratedImageSelection {
  GeneratedImageSelection(this._elapsedMilliseconds);
  final int Function() _elapsedMilliseconds;
  static const reviewLifetimeMs = 30000;

  List<GeneratedImageSummary> _shown = const [];
  ImageTrashReview? _pending;

  List<GeneratedImageSummary> listPage(
    Iterable<GeneratedImageSummary> ordered,
  ) {
    close();
    final page = ordered.take(20).toList(growable: false);
    if (page.map((item) => item.id).toSet().length != page.length) {
      throw ArgumentError('Ambiguous image catalog.');
    }
    return _shown = List.unmodifiable(page);
  }

  ImageTrashReview? proposeTrash(Iterable<int> spokenNumbers) {
    _pending = null;
    final numbers = spokenNumbers.take(21).toList(growable: false);
    if (numbers.isEmpty ||
        numbers.length > 20 ||
        numbers.toSet().length != numbers.length ||
        numbers.any((n) => n < 1 || n > _shown.length)) {
      return null;
    }
    return _pending = ImageTrashReview._(
      List.unmodifiable(numbers.map((n) => _shown[n - 1])),
      _elapsedMilliseconds(),
    );
  }

  /// Accept only the very review the user confirmed, never a new lookup by
  /// name/position. Missing, changed, or unauthorized images reject the whole
  /// selection. Android must recheck grants immediately before requesting trash.
  List<GeneratedImageSummary>? consumeApproved(
    ImageTrashReview review,
    GeneratedImageSummary? Function(String id) currentlyAuthorized,
  ) {
    if (!identical(review, _pending)) return null;
    _pending = null;
    final age = _elapsedMilliseconds() - review._createdAt;
    if (age < 0 || age >= reviewLifetimeMs) return null;
    for (final shown in review.items) {
      final now = currentlyAuthorized(shown.id);
      if (now == null ||
          now.id != shown.id ||
          now.contentVersion != shown.contentVersion ||
          now.label != shown.label) {
        return null;
      }
    }
    return review.items;
  }

  void close() {
    _pending = null;
    _shown = const [];
  }
}
