import 'dart:async';
import 'dart:convert';

/// Windows preview boundary for local, text-only inference. The real backend
/// must use private input (not the OS command line or a prompt file).
abstract interface class LocalTextBackend {
  LocalTextJob start(String prompt);
}

abstract interface class LocalTextJob {
  Future<String> get answer;
  void cancel();
}

enum LocalTextStatus {
  answered,
  unavailable,
  invalidInput,
  busy,
  cancelled,
  timedOut,
}

typedef LocalTextResult = ({LocalTextStatus status, String? text});

/// Keeps cancellation and deadlines outside the inference engine. A stopped
/// job still owns the slot until its backend confirms settlement.
final class LocalTextSession {
  LocalTextSession(
    this._backend, {
    this.deadline = const Duration(seconds: 45),
    this.inputBudget = maxPromptBytes,
  });

  final LocalTextBackend _backend;
  final Duration deadline;
  final int inputBudget;
  static const maxPromptBytes = 4096;
  static const maxReplyBytes = 16384;

  /// Check a trimmed request against the same UTF-8 limit as the worker.
  static bool exceedsPromptBudget(
    String prompt, [
    int budget = maxPromptBytes,
  ]) => prompt.length > budget || utf8.encode(prompt).length > budget;
  _Active? _active;
  bool _closed = false;

  Future<LocalTextResult> ask(String input) {
    if (_closed) return Future.value(_result(LocalTextStatus.unavailable));
    final prompt = input.trim();
    if (prompt.isEmpty || exceedsPromptBudget(prompt, inputBudget)) {
      return Future.value(_result(LocalTextStatus.invalidInput));
    }
    if (_active != null) return Future.value(_result(LocalTextStatus.busy));
    try {
      final job = _backend.start(prompt);
      final pending = _Active(job);
      _active = pending;
      pending.timer = Timer(
        deadline,
        () => _stop(pending, LocalTextStatus.timedOut),
      );
      unawaited(_settle(pending));
      return pending.visible.future;
    } on Object {
      return Future.value(_result(LocalTextStatus.unavailable));
    }
  }

  Future<void> _settle(_Active pending) async {
    var outcome = _result(LocalTextStatus.unavailable);
    try {
      final raw = await pending.job.answer;
      if (raw.length <= maxReplyBytes &&
          utf8.encode(raw).length <= maxReplyBytes) {
        final reply = raw.trim();
        if (reply.isNotEmpty) {
          outcome = (status: LocalTextStatus.answered, text: reply);
        }
      }
    } on Object {
      // Engine details can contain prompt and file paths; do not surface them.
    } finally {
      pending.timer?.cancel();
      if (identical(_active, pending)) _active = null;
      pending.settled.complete();
      if (!pending.visible.isCompleted) pending.visible.complete(outcome);
    }
  }

  Future<void> get whenIdle => _active?.settled.future ?? Future.value();

  void cancel() {
    final pending = _active;
    if (pending != null) _stop(pending, LocalTextStatus.cancelled);
  }

  void close() {
    _closed = true;
    cancel();
  }

  void _stop(_Active pending, LocalTextStatus status) {
    if (!identical(_active, pending) || pending.visible.isCompleted) return;
    pending.timer?.cancel();
    pending.visible.complete(_result(status));
    try {
      pending.job.cancel();
    } on Object {
      // Keep slot occupied until the backend confirms that it has stopped.
    }
  }

  static LocalTextResult _result(LocalTextStatus status) =>
      (status: status, text: null);
}

final class _Active {
  _Active(this.job);
  final LocalTextJob job;
  final visible = Completer<LocalTextResult>();
  final settled = Completer<void>();
  Timer? timer;
}
