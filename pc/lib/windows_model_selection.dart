/// Coordinates the local, owner-selected model without picking files, starting
/// chat, or downloading weights. UI and storage are injected by the Windows
/// shell so the save/restore rules can be tested without the actual filesystem.
enum WindowsModelSelectionResult {
  ready,
  noSelection,
  rejected,
  notSaved,
  busy,
  cancelled,
}

class WindowsModelSelection {
  factory WindowsModelSelection({
    required Future<String?> Function() read,
    required Future<void> Function(String path) persist,
    required Future<bool> Function(String path) verify,
  }) => WindowsModelSelection._(read, persist, verify);

  WindowsModelSelection._(this._read, this._persist, this._verify);

  final Future<String?> Function() _read;
  final Future<void> Function(String path) _persist;
  final Future<bool> Function(String path) _verify;
  String? _verifiedPath;
  bool _busy = false;

  String? get verifiedPath => _verifiedPath;

  /// Startup may recheck the one saved path. This never writes back a stale
  /// location and does not treat a preference as proof the file is usable.
  Future<WindowsModelSelectionResult> restore() => _run(() async {
    try {
      _verifiedPath = null;
      final path = await _read();
      if (path == null || path.isEmpty) {
        return WindowsModelSelectionResult.noSelection;
      }
      if (!await _verify(path)) return WindowsModelSelectionResult.rejected;
      _verifiedPath = path;
      return WindowsModelSelectionResult.ready;
    } on Exception {
      return WindowsModelSelectionResult.rejected;
    }
  });

  /// Keep the previous verified path until a replacement both verifies and
  /// persists. Passing null means the owner dismissed the native picker.
  /// If the requesting page closes while verification is pending, do not save.
  Future<WindowsModelSelectionResult> choose(
    String? path, {
    bool Function()? canUseSelection,
  }) => _run(() async {
    if (path == null || path.isEmpty) {
      return WindowsModelSelectionResult.noSelection;
    }
    try {
      if (!await _verify(path)) return WindowsModelSelectionResult.rejected;
    } on Exception {
      return WindowsModelSelectionResult.rejected;
    }
    try {
      if (canUseSelection?.call() == false) {
        return WindowsModelSelectionResult.cancelled;
      }
      await _persist(path);
    } on Exception {
      return WindowsModelSelectionResult.notSaved;
    }
    _verifiedPath = path;
    return WindowsModelSelectionResult.ready;
  });

  Future<WindowsModelSelectionResult> _run(
    Future<WindowsModelSelectionResult> Function() operation,
  ) async {
    if (_busy) return WindowsModelSelectionResult.busy;
    _busy = true;
    try {
      return await operation();
    } finally {
      _busy = false;
    }
  }
}
