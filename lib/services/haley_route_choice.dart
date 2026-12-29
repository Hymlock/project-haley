/// Describes where an existing route obtains its choices. A description is
/// neither a runtime selection nor an authorization to reuse one.
enum HaleyChoiceSource {
  fixed,
  installedApps,
  pinnedShortcuts,
  contacts,
  exactContactEndpoints,
  approvedFolder,
  approvedDocuments,
  voiceCatalog,
  configuredStyles,
  androidResolver,
}

/// Supplied by the executing route, never inferred from how it phrased a reply.
enum HaleyChoiceOutcome {
  needsChoice,
  selected,
  pending,
  done,
  cancelled,
  corrected,
  denied,
  failed,
  unknown,
}

/// A transient, content-free event; not proof of consent or successful execution.
typedef HaleyChoiceEvent = ({
  String skillId,
  String argumentId,
  String? optionId,
  HaleyChoiceOutcome outcome,
});

final class HaleyChoiceArgument {
  const HaleyChoiceArgument.fixed(this.id, this.options)
    : source = HaleyChoiceSource.fixed;
  const HaleyChoiceArgument.dynamic(this.id, this.source) : options = const [];

  final String id;
  final HaleyChoiceSource source;

  /// Stable built-in option IDs. Real app, person or file data is not static
  /// skill metadata; the authoritative resolver provides current UI choices.
  final List<String> options;
}

final class HaleyMeaningDestination {
  const HaleyMeaningDestination(this.id, this.request);
  final String id;
  final String request;
}

const haleyMeaningDestinations = <String, Map<String, HaleyMeaningDestination>>{
  'my photos': {
    "the phone's gallery": HaleyMeaningDestination(
      'phone_gallery',
      'open the gallery',
    ),
    "Haley's pictures": HaleyMeaningDestination(
      'haley_pictures',
      'show my pictures',
    ),
  },
  'my music': {
    'your music app': HaleyMeaningDestination(
      'phone_music',
      'open the music app',
    ),
    "Haley's songs": HaleyMeaningDestination('haley_songs', 'show my songs'),
  },
  'my recordings': {
    'your voice recorder': HaleyMeaningDestination(
      'phone_recorder',
      'open the voice recorder',
    ),
    "Haley's recordings": HaleyMeaningDestination(
      'haley_recordings',
      'show my recordings',
    ),
  },
  'my notes': {
    'your notes app': HaleyMeaningDestination(
      'phone_notes',
      'open the notes app',
    ),
    "Haley's notes": HaleyMeaningDestination('haley_notes', 'open haley notes'),
  },
  // Not "my calendar": that is the phone's calendar app, unasked (owner, Dec 7). Hers is "Haley's calendar".
};

/// The existing command map, derived from the same option IDs in the Skill Book.
final haleyMeaningRequests = Map<String, Map<String, String>>.unmodifiable({
  for (final e in haleyMeaningDestinations.entries)
    e.key: Map<String, String>.unmodifiable({
      for (final option in e.value.entries) option.key: option.value.request,
    }),
});
