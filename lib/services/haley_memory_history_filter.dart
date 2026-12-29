/// Filters the sealed Memory hub view without creating a copy or index.
/// Apply before paging: older matches must still be reachable.
class MemoryHistoryFilter {
  MemoryHistoryFilter(String query, {
    this.from, this.until, String person = '', String topic = '',
  }) : _phrases = [
          for (final criterion in [person, topic])
            if (criterion.trim().isNotEmpty) _tokens(criterion).join(' '),
        ],
        words = _words(query).take(24).toList(growable: false);

  final List<String> words;
  final List<String> _phrases;
  final DateTime? from, until;

  // Reject obvious misses before splitting long messages. Substrings alone
  // never qualify a result. Only query tokens are retained, never user rows.
  late final _required = _phrases.expand((phrase) => phrase.split(' '))
      .reduce((a, b) => a.length >= b.length ? a : b);
  bool get ownerOnly => _phrases.isNotEmpty;

  // Whole, contiguous words. Retain order and repetitions in names. A
  // mention is evidence of text only, never identification of a contact.
  static final _separator = RegExp(r'[^\p{L}\p{M}\p{N}]+', unicode: true);
  static Iterable<String> _tokens(String value) =>
      value.toLowerCase().split(_separator).where((v) => v.isNotEmpty);

  bool matchesOwner(Object? said) {
    if (!ownerOnly) return true;
    if (said is! String) return false;
    final lower = said.toLowerCase();
    if (!lower.contains(_required)) return false;
    final text = ' ${lower.replaceAll(_separator, " ")} ';
    return _phrases.every((phrase) => phrase.isNotEmpty && text.contains(' $phrase '));
  }

  static Iterable<String> _words(String value) =>
      _tokens(value).toSet();

  bool matches(Iterable<Object?> fields, {int? timestamp}) {
    if (from != null || until != null) {
      if (timestamp == null ||
          (from != null && timestamp < from!.millisecondsSinceEpoch) ||
          (until != null && timestamp >= until!.millisecondsSinceEpoch)) {
        return false;
      }
    }
    if (words.isEmpty) return true;
    final lower = fields.whereType<String>().join(' ').toLowerCase();
    if (!lower.contains(words.first)) return false;
    final text = lower.split(_separator).toSet();
    return words.every(text.contains);
  }
}

