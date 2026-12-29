import 'package:haley_link/pc_store.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import 'local_dictation_capture_job.dart';
import 'local_text_session.dart';

/// A preview-only entry point. No transcript, tools, sync, or background jobs.
class LocalTextPreview extends StatefulWidget {
  const LocalTextPreview({
    super.key,
    required this.backend,
    this.setupBusy = false,
    this.draftController,
    this.speech,
    this.dictate,
    this.onBusyChanged,
  });

  final LocalTextBackend? backend;

  /// Optional owner of the unsent draft across model changes. Not persisted.
  final TextEditingController? draftController;

  /// Optional offline-only backend: speak this text and acknowledge "played"
  /// only after the owned audio stream drains. Cancel settles after flushing.
  final LocalTextBackend? speech;

  /// An explicit speech capture and recognition job whose answer settles
  /// only after its owned capture and recognizer have stopped.
  final LocalTextJob Function()? dictate;
  final bool setupBusy;
  final ValueChanged<bool>? onBusyChanged;

  @override
  State<LocalTextPreview> createState() => _LocalTextPreviewState();
}

class _LocalTextPreviewState extends State<LocalTextPreview> {
  late final _session = switch (widget.backend) {
    final backend? => LocalTextSession(backend),
    null => null,
  };
  final _draftFocus = FocusNode(debugLabel: 'Haley request');
  final _askFocus = FocusNode(debugLabel: 'Haley Ask');
  final _cancelFocus = FocusNode(debugLabel: 'Haley Cancel');
  TextEditingController? _ownedInput;
  TextEditingController get _input =>
      widget.draftController ?? (_ownedInput ??= TextEditingController());
  late final _speechSession = widget.speech == null
      ? null
      // The native worker separately bounds playback by actual audio length
      // and stops a stalled stream. This outer cap also covers model setup.
      : LocalTextSession(
          widget.speech!,
          deadline: const Duration(seconds: 90),
          inputBudget: LocalTextSession.maxReplyBytes,
        );
  LocalTextJob? _dictation;
  bool _dictationCancelled = false;
  bool _captureFinished = false;
  int _draftClearRevision = 0;
  bool _copying = false;
  bool _reading = false;
  bool _readSettling = false;
  bool _waiting = false;
  bool _settling = false;
  String _status = '';
  String? _reply;
  bool _replyIsPrevious = false;

  Future<void> _submit() async {
    final session = _session;
    if (session == null) return;
    if (_dictation != null || _settling || _readSettling || widget.setupBusy) {
      return;
    }
    final draft = _input;
    final submitted = draft.value;
    // Pointer, keyboard, and accessibility activation all use this path.
    if (submitted.isComposingRangeValid && !submitted.composing.isCollapsed) {
      return;
    }
    final prompt = submitted.text.trim();
    if (prompt.isEmpty || LocalTextSession.exceedsPromptBudget(prompt)) {
      setState(
        () => _status = prompt.isEmpty
            ? 'Enter a request first.'
            : 'This request is too long. Shorten it and try again.',
      );
      return;
    }
    final fromAsk = _askFocus.hasFocus;
    final surroundingScope = _askFocus.enclosingScope;
    setState(() {
      _waiting = true;
      _settling = true;
      _status = 'Working locally…';
      _replyIsPrevious = _reply != null;
    });
    widget.onBusyChanged?.call(true);
    if (fromAsk) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (!mounted || !_waiting) return;
        final current = FocusManager.instance.primaryFocus;
        if (current == _askFocus || current == surroundingScope) {
          _cancelFocus.requestFocus();
        }
      });
    }
    final link = PcLink.current;
    final paired = link != null && link.paired;
    final change = paired && RegExp(r'^(?:remember .+? = .+|forget .+)$').hasMatch(prompt);
    final saved = paired ? link.peer.replica.answer(prompt, DateTime.now()) : null;
    final LocalTextResult result;
    try {
      result = change
          ? (status: LocalTextStatus.answered, text: await link.command(prompt))
          : saved == null ? await session.ask(prompt) : (status: LocalTextStatus.answered, text: saved);
    } on Object {
      if (!mounted) return;
      setState(() {
        _waiting = false;
        _settling = false;
        _status = 'Could not apply the memory change.';
      });
      widget.onBusyChanged?.call(false);
      return;
    }
    final failedSave = mounted && paired && !change && saved == null &&
        result.status == LocalTextStatus.answered && !await link.record(prompt, result.text!);
    if (!mounted) return;
    if (_cancelFocus.hasFocus && !widget.setupBusy) {
      _draftFocus.requestFocus();
    }
    setState(() {
      _waiting = false;
      _status = switch (result.status) {
        LocalTextStatus.answered => failedSave ? 'Response ready. Memory was not saved.' : 'Response ready',
        LocalTextStatus.unavailable =>
          'Local model unavailable. No online fallback was used.',
        LocalTextStatus.invalidInput => 'Enter a short, non-empty request.',
        LocalTextStatus.busy =>
          'The previous request is still stopping. Try again shortly.',
        LocalTextStatus.cancelled => 'Cancelled',
        LocalTextStatus.timedOut => 'The request timed out.',
      };
      if (result.status == LocalTextStatus.answered) {
        _reply = result.text;
        _replyIsPrevious = false;
        // The shared controller may have received a different draft in the meantime.
        if (identical(_input, draft) &&
            draft.text == submitted.text &&
            draft.value.composing.isCollapsed) {
          draft.clear();
        }
      }
    });
    // Show Cancelled promptly, but keep model replacement locked until the
    // exact old helper exits. A replacement would create a new session.
    await session.whenIdle;
    if (!mounted) return;
    setState(() => _settling = false);
    widget.onBusyChanged?.call(false);
  }

  Future<void> _readReply() async {
    final speech = _speechSession;
    final reply = _reply;
    if (speech == null ||
        reply == null ||
        _dictation != null ||
        _settling ||
        _readSettling ||
        widget.setupBusy) {
      return;
    }
    setState(() {
      _reading = true;
      _readSettling = true;
      _status = 'Reading the reply locally.';
    });
    widget.onBusyChanged?.call(true);
    final result = await speech.ask(reply);
    if (!mounted) return;
    setState(() {
      _reading = false;
      _status = switch (result.status) {
        LocalTextStatus.cancelled ||
        LocalTextStatus.timedOut => 'Stopping speech.',
        LocalTextStatus.answered when result.text == 'played' =>
          'Read aloud complete.',
        LocalTextStatus.answered when result.text == 'speech-too-long' =>
          'This reply is too long to read aloud. The text reply is still here.',
        LocalTextStatus.answered when result.text == 'speech-empty' =>
          'There is no text to read aloud in this reply.',
        LocalTextStatus.invalidInput => 'This reply is too long to read aloud.',
        _ => 'Offline speech unavailable. The text reply is still here.',
      };
    });
    await speech.whenIdle;
    if (!mounted) return;
    setState(() {
      _readSettling = false;
      if (result.status == LocalTextStatus.cancelled) {
        _status = 'Speech stopped.';
      }
      if (result.status == LocalTextStatus.timedOut) {
        _status = 'Speech timed out.';
      }
    });
    widget.onBusyChanged?.call(false);
  }

  Future<void> _startDictation() async {
    final begin = widget.dictate;
    if (begin == null ||
        _dictation != null ||
        _settling ||
        _readSettling ||
        widget.setupBusy) {
      return;
    }
    if (_input.text.isNotEmpty) {
      setState(() => _status = 'Clear or send your draft before dictating.');
      return;
    }
    late final LocalTextJob job;
    try {
      job = begin();
    } on Object {
      setState(() => _status = 'Offline dictation unavailable.');
      return;
    }
    setState(() {
      _dictation = job;
      _dictationCancelled = false;
      _captureFinished = false;
      _status = job is LocalDictationCaptureJob
          ? 'Waiting for microphone audio.'
          : 'Taking dictation locally. Not submitted.';
    });
    widget.onBusyChanged?.call(true);
    if (job is LocalDictationCaptureJob) {
      job.hasPcm.then((present) {
        if (present &&
            mounted &&
            identical(_dictation, job) &&
            !_captureFinished &&
            !_dictationCancelled) {
          setState(() => _status = 'Listening. Choose Finish when done.');
        }
      });
    }
    final draft = _input;
    final clearRevision = _draftClearRevision;
    var lastText = draft.text;
    var draftEdited = false;
    void trackDraftEdits() {
      if (draft.text != lastText) {
        lastText = draft.text;
        draftEdited = true;
      }
    }

    draft.addListener(trackDraftEdits);
    String? transcript;
    var noAudio = false;
    var captureTimedOut = false;
    try {
      transcript = await job.answer;
    } on DictationNoAudio {
      noAudio = true;
    } on DictationCaptureTimedOut {
      captureTimedOut = true;
    } on Object {
      // The status below distinguishes a stopped session from failure.
    } finally {
      draft.removeListener(trackDraftEdits);
    }
    if (!mounted || !identical(_dictation, job)) return;
    setState(() {
      _dictation = null;
      if (_dictationCancelled) {
        _status = 'Dictation cancelled.';
      } else if (noAudio) {
        _status =
            'No microphone audio received. Check your input and try again.';
      } else if (captureTimedOut) {
        _status = 'Dictation timed out. Try again and choose Finish sooner.';
      } else if (transcript == null) {
        _status = 'Offline dictation unavailable.';
      } else if (transcript.trim().isEmpty) {
        _status = 'No speech recognized.';
      } else if (identical(draft, _input) &&
          !draftEdited &&
          clearRevision == _draftClearRevision &&
          draft.text.isEmpty &&
          draft.value.composing.isCollapsed) {
        draft.text = transcript;
        _status = _session == null
            ? 'Review or edit what Haley heard. Choose a local model to ask Haley.'
            : 'Review or edit what Haley heard, then choose Ask.';
      } else {
        _status = 'Kept your edits. Dictation did not replace your draft.';
      }
    });
    widget.onBusyChanged?.call(false);
  }

  void _finishCapture() {
    final job = _dictation;
    if (job is! LocalDictationCaptureJob ||
        _captureFinished ||
        _dictationCancelled) {
      return;
    }
    setState(() {
      _captureFinished = true;
      _status = 'Finishing capture and preparing your draft.';
    });
    job.finishCapture();
  }

  void _stopDictation() {
    if (_dictationCancelled) return;
    setState(() {
      _dictationCancelled = true;
      _status = 'Stopping dictation.';
    });
    _dictation?.cancel();
  }

  Future<void> _copyDraft() async {
    if (_dictation != null || _copying || widget.setupBusy) return;
    final controller = _input;
    final draft = controller.value;
    if (draft.text.trim().isEmpty ||
        (draft.isComposingRangeValid && !draft.composing.isCollapsed)) {
      return;
    }
    final revision = _draftClearRevision;
    final before = _status;
    setState(() => _copying = true);
    var copied = false;
    try {
      await Clipboard.setData(ClipboardData(text: draft.text));
      copied = true;
    } on PlatformException {
      // The clipboard can be held by another Windows process.
    } on MissingPluginException {
      // A host without clipboard support has not copied anything.
    } finally {
      if (mounted) {
        setState(() {
          _copying = false;
          if (identical(controller, _input) &&
              controller.text == draft.text &&
              _draftClearRevision == revision &&
              _status == before) {
            _status = copied ? 'Draft copied.' : 'Could not copy the draft.';
          }
        });
      }
    }
  }

  void _clear() {
    _draftClearRevision++;
    _input.clear();
    setState(() {
      _reply = null;
      _replyIsPrevious = false;
      _status = '';
    });
  }

  @override
  void dispose() {
    _dictation?.cancel();
    _session?.close();
    _speechSession?.close();
    _ownedInput?.dispose();
    _draftFocus.dispose();
    _askFocus.dispose();
    _cancelFocus.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final cancelActive = _waiting
        ? _session?.cancel
        : _reading
        ? _speechSession?.cancel
        : _dictation != null && !_dictationCancelled
        ? _stopDictation
        : null;
    final panel = Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Text(
          widget.backend == null
              ? 'Local dictation preview. Haley does not save or sync this draft.'
              : 'Local text preview. Nothing here is saved or synced.',
        ),
        const SizedBox(height: 12),
        CallbackShortcuts(
          bindings: {
            if (widget.backend != null)
              const SingleActivator(
                LogicalKeyboardKey.enter,
                control: true,
                includeRepeats: false,
              ): _submit,
          },
          child: TextField(
            controller: _input,
            focusNode: _draftFocus,
            // Keep Escape reachable without another Tab, while preventing edits
            // to the submitted draft until the reply (or cancel) is reported.
            readOnly: _waiting,
            enabled:
                (_dictation == null || _captureFinished) && !widget.setupBusy,
            maxLines: 2,
            decoration: InputDecoration(
              labelText: widget.backend == null
                  ? 'Dictation draft'
                  : 'Ask Haley',
              helperText: widget.backend == null
                  ? 'Choose a local model before asking.'
                  : 'Ctrl+Enter to ask',
            ),
          ),
        ),
        Wrap(
          spacing: 8,
          runSpacing: 8,
          children: [
            FilledButton(
              focusNode: _askFocus,
              onPressed:
                  widget.backend == null ||
                      _dictation != null ||
                      _settling ||
                      _readSettling ||
                      widget.setupBusy
                  ? null
                  : _submit,
              child: const Text('Ask'),
            ),
            OutlinedButton(
              focusNode: _cancelFocus,
              onPressed: _waiting ? _session?.cancel : null,
              child: const Text('Cancel'),
            ),
            TextButton(
              onPressed:
                  (_dictation != null && !_captureFinished) ||
                      _waiting ||
                      _readSettling ||
                      widget.setupBusy
                  ? null
                  : _clear,
              child: const Text('Clear'),
            ),
            if (widget.backend == null)
              ValueListenableBuilder<TextEditingValue>(
                valueListenable: _input,
                builder: (context, draft, _) => OutlinedButton(
                  onPressed:
                      _dictation != null ||
                          _copying ||
                          widget.setupBusy ||
                          draft.text.trim().isEmpty ||
                          (draft.isComposingRangeValid &&
                              !draft.composing.isCollapsed)
                      ? null
                      : _copyDraft,
                  child: const Text('Copy draft'),
                ),
              ),
            if (_dictation is LocalDictationCaptureJob)
              OutlinedButton(
                onPressed: _captureFinished || _dictationCancelled
                    ? null
                    : _finishCapture,
                child: const Text('Finish'),
              ),
            if (widget.dictate != null)
              OutlinedButton(
                onPressed: _dictation != null
                    ? (_dictationCancelled ? null : _stopDictation)
                    : (_settling || _readSettling || widget.setupBusy
                          ? null
                          : _startDictation),
                child: Text(
                  _dictation != null ? 'Cancel dictation' : 'Dictate',
                ),
              ),
            if (widget.speech != null && _reply != null)
              OutlinedButton(
                onPressed: _reading
                    ? _speechSession!.cancel
                    : _dictation != null ||
                          _settling ||
                          _readSettling ||
                          widget.setupBusy
                    ? null
                    : _readReply,
                child: Text(_reading ? 'Stop reading' : 'Read aloud'),
              ),
          ],
        ),
        if (_status.isNotEmpty)
          Semantics(liveRegion: true, child: Text(_status)),
        if (_settling && !_waiting)
          Semantics(
            liveRegion: true,
            child: const Text(
              'Waiting for the local model to stop before you can ask again.',
            ),
          ),
        if (_replyIsPrevious && _reply != null)
          Semantics(header: true, child: const Text('Previous reply')),
        if (_reply case final reply?) SelectableText(reply),
      ],
    );
    return CallbackShortcuts(
      bindings: {
        const SingleActivator(LogicalKeyboardKey.escape, includeRepeats: false):
            ?cancelActive,
      },
      child: panel,
    );
  }
}
