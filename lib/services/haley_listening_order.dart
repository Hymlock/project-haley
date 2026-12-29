/// A listener ending and a task cancellation have different effects. This
/// parser keeps the owners' words separate before either presenter acts.
enum HaleyListeningOrder {
  cancelTask,
  standDown;

  static final _explicitTask = RegExp(
    r"^(?:please )?(?:stop|cancel|abort) (?:my |the |this )?(?:current )?task(?: please| now)?[.!?]*$",
    caseSensitive: false,
  );

  // Keep the app's explicit farewells aligned with native wake, without
  // consuming the same words in a sentence or a quoted request. Keep "good
  // night" separate: it is also a configured home-scene request.
  static final _farewell = RegExp(
    r'^(?:(?:good ?bye|bye)(?: (?:for now|for today|for tonight|then|thanks|thank you|please))?|'
    r'bye bye(?: (?:for now|for today|for tonight|thanks|thank you|now))?)'
    r'(?:,? haley)?[.!?]*$',
  );

  static HaleyListeningOrder? forScreen(String words) {
    final lower = words.trim().toLowerCase();
    if (finished(lower) || _farewell.hasMatch(lower)) return standDown;
    if (const {'stop', 'cancel', 'abort'}.contains(lower) ||
        _explicitTask.hasMatch(lower)) {
      return cancelTask;
    }
    return const {
          'stand down',
          'go to sleep',
          'sleep',
          'thank you',
          'thanks',
          'no thanks',
          'no thank you',
          'that will be all',
          "that's all",
          'that is all',
          "i'm good",
          'im good',
        }.contains(lower)
        ? standDown
        : null;
  }

  /// "That'll be all", "okay, I think that's all for now, thank you": the talk is over.
  static final _finished = RegExp(
    r"^(?:(?:no|nope|ok|okay|alright|all right|well|yeah|yes|so|and|great|good|perfect|thanks|thank you|take it|i think|i guess|i believe|haley)\s+)*"
    r"(?:that will be|that'?ll be|that is|that'?s|this is|i am|i'?m|we are|we'?re) (?:all|everything|it|done|good|finished|all set)(?: i need(?:ed)?| i wanted| for me)?"
    r"(?: (?:for )?(?:now|today|tonight|thanks|thank you|then|haley|here|with you))*$",
  );
  static final _finishedSure = RegExp(r"\b(?:all|everything)\b|\b(?:for now|for today|for tonight|thanks|thank you)$");
  static bool finished(String said) {
    final t = said.toLowerCase().replaceAll('\u2019', "'").replaceAll(RegExp(r"[^a-z' ]"), ' ').replaceAll(RegExp(r'\s+'), ' ').trim();
    return _finished.hasMatch(t) && _finishedSure.hasMatch(t) && !RegExp(r"^(?:this is|i am|i'?m|we are|we'?re) (?:all|everything)(?! (?:set|done|good))").hasMatch(t);
  }

  static bool interruptsTask(String lower) =>
      _explicitTask.hasMatch(lower) ||
      const {
        'stop',
        'cancel',
        'abort',
        'stop it',
        'cancel that',
        'never mind',
      }.contains(lower);

  static bool endsConversation(String said, {required bool studioRecording}) {
    final phrase = said
        .toLowerCase()
        .replaceAll(RegExp(r"[^a-z' ]"), ' ')
        .replaceAll(RegExp(r'\s+'), ' ')
        .trim()
        // Speech is not always clear: common mishearings of the stop words count.
        .replaceAll(
          RegExp(
            r'\b(?:stopped|stops|stopping|stopt|stuff|step) (?=listen|listing|record)',
          ),
          'stop ',
        )
        .replaceAll(
          RegExp(r'\bstop (?:listen|listing|listenin|lessening|glistening)\b'),
          'stop listening',
        )
        .replaceAll(
          RegExp(r'\b(?:good by|good bye|goodby|good buy|good bi|bye bye)\b'),
          'goodbye',
        )
        .replaceFirst(
          RegExp(r'^(?:(?:hey|ok|okay) )?(?:haley|hailey|hayley) '),
          '',
        )
        .replaceFirst(RegExp(r'^please '), '');
    final words = phrase
        .replaceFirst(RegExp(r' (?:please|haley|(?<!from )now)$'), '');
    // "Stop recording" is never the end of the talk: it saves the recording, or she says nothing
    // is recording (Dec 29: from the panel it closed the talk and the mic stayed on).
    if (finished(said) || _farewell.hasMatch(phrase)) return true;
    return const {
      'stop',
      'cancel',
      'abort',
      'sleep',
      'stand down',
      'stop listening',
      'go to sleep',
      'quit listening',
      'pause listening',
      'never mind',
      "that's all",
      'thats all',
      'that is all',
      'be quiet',
      'goodbye',
      'good bye',
      'bye',
      'bye bye',
      'goodnight',
      'good night',
      // Coverage gaps (Dec 9): these went to the chat model.
      'stop talking',
      'stop speaking',
      'stop it',
      'shut up',
      'quiet',
      'hush',
      'stop record',
    }.contains(words);
  }
}
