import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import 'local_text_preview.dart';
import 'local_text_session.dart';
import 'windows_model_selection.dart';

class WindowsModelSetupPanel extends StatefulWidget {
  const WindowsModelSetupPanel({
    super.key,
    required this.selection,
    required this.pick,
    required this.backendFor,
    this.speech,
    this.dictate,
  });

  final WindowsModelSelection selection;
  final Future<String?> Function() pick;
  final LocalTextBackend Function(String path) backendFor;
  final LocalTextBackend? speech;
  final LocalTextJob Function()? dictate;

  @override
  State<WindowsModelSetupPanel> createState() => _WindowsModelSetupPanelState();
}

class _WindowsModelSetupPanelState extends State<WindowsModelSetupPanel> {
  final _draft = TextEditingController();
  LocalTextBackend? _backend;
  String? _activePath;
  bool _checking = true;
  bool _asking = false;
  bool _canRecheck = false;
  String _status = 'Checking for a saved model.';

  @override
  void initState() {
    super.initState();
    _restore();
  }

  void _finish(WindowsModelSelectionResult result, {bool restoring = false}) {
    if (!mounted) return;
    final path = widget.selection.verifiedPath;
    final status = switch (result) {
      WindowsModelSelectionResult.ready => 'Local model ready.',
      WindowsModelSelectionResult.noSelection =>
        path != null
            ? 'Local model ready.'
            : 'Local model not available. Choose a model to chat offline.',
      WindowsModelSelectionResult.rejected =>
        restoring
            ? 'Saved model not available. Reconnect its drive and recheck, or choose another local model.'
            : path == null
            ? 'That model could not be verified. Choose a local model to continue.'
            : 'That model could not be verified. The previous selection was not changed.',
      WindowsModelSelectionResult.notSaved =>
        path == null
            ? 'The selection could not be saved. Choose a local model to continue.'
            : 'The selection could not be saved. The previous selection was not changed.',
      WindowsModelSelectionResult.cancelled => 'Model selection cancelled.',
      WindowsModelSelectionResult.busy =>
        'Model verification is already running.',
    };
    setState(() {
      if (path != _activePath) {
        _activePath = path;
        _backend = path == null ? null : widget.backendFor(path);
      }
      if (restoring || result == WindowsModelSelectionResult.ready) {
        _canRecheck =
            restoring && result == WindowsModelSelectionResult.rejected;
      }
      _checking = false;
      _status = status;
    });
  }

  Future<void> _restore() async =>
      _finish(await widget.selection.restore(), restoring: true);

  Future<void> _recheckSavedModel() async {
    if (!_canRecheck || _checking || _asking) return;
    setState(() {
      _checking = true;
      _status = 'Rechecking the saved model.';
    });
    await _restore();
  }

  Future<void> _choose() async {
    if (_checking || _asking) return;
    final route = ModalRoute.of(context);
    bool canUseSelection() => mounted && (route?.isActive ?? true);
    final previousStatus = _status;
    setState(() {
      _checking = true;
      _status = 'Choose a local GGUF model.';
    });
    try {
      final path = await widget.pick();
      if (!canUseSelection()) return;
      if (path == null || path.isEmpty) {
        setState(() {
          _checking = false;
          _status = previousStatus;
        });
        return;
      }
      setState(() => _status = 'Verifying the selected model.');
      final result = await widget.selection.choose(
        path,
        canUseSelection: canUseSelection,
      );
      if (canUseSelection()) _finish(result);
    } on PlatformException catch (error) {
      if (!canUseSelection()) return;
      _showPickerFailure(switch (error.code) {
        'model_path_too_long' =>
          'That model path is too long. Move the file to a shorter local folder and choose it again.',
        'model_not_local' =>
          'Choose a GGUF file stored on this PC or a connected local drive.',
        'picker_unavailable' =>
          'Windows could not open the model picker. Try again.',
        _ => 'Could not select that local model.',
      });
    } on Exception {
      _showPickerFailure('Could not select that local model.');
    }
  }

  void _showPickerFailure(String message) {
    if (!mounted) return;
    setState(() {
      _checking = false;
      _status = _activePath == null
          ? message
          : '$message The previous selection was not changed.';
    });
  }

  @override
  void dispose() {
    _draft.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Semantics(liveRegion: true, child: Text(_status)),
        const SizedBox(height: 8),
        OutlinedButton.icon(
          onPressed: _checking || _asking ? null : _choose,
          icon: const Icon(Icons.folder_open_outlined),
          label: Text(
            _backend == null ? 'Choose local model' : 'Change local model',
          ),
        ),
        if (_canRecheck)
          Align(
            alignment: AlignmentDirectional.centerStart,
            child: TextButton(
              onPressed: _checking || _asking ? null : _recheckSavedModel,
              child: const Text('Recheck saved model'),
            ),
          ),
        if (_backend != null || widget.dictate != null)
          Padding(
            padding: const EdgeInsets.only(top: 12),
            child: LocalTextPreview(
              key: ValueKey(_activePath),
              backend: _backend,
              draftController: _draft,
              speech: widget.speech,
              dictate: widget.dictate,
              setupBusy: _checking,
              onBusyChanged: (busy) {
                if (mounted) setState(() => _asking = busy);
              },
            ),
          ),
        const SizedBox(height: 12),
        ExpansionTile(
          tilePadding: EdgeInsets.zero,
          title: const Text('Offline model status'),
          children: [
            ListTile(
              contentPadding: EdgeInsets.zero,
              title: const Text('Text chat'),
              subtitle: Text(
                _backend != null
                    ? 'Last verified: Fast Reflex (Qwen3 4B). Checked again before use.'
                    : _checking
                    ? 'Checking model availability.'
                    : 'No verified model. Choose a local model above.',
              ),
            ),
            ListTile(
              contentPadding: EdgeInsets.zero,
              title: const Text('Speech recognition'),
              subtitle: Text(
                widget.dictate == null
                    ? 'Not connected in this Windows preview.'
                    : _backend == null
                    ? 'Configured. Dictate works without a chat model.'
                    : 'Configured. Dictate adds an editable draft.',
              ),
            ),
            ListTile(
              contentPadding: EdgeInsets.zero,
              title: const Text('Spoken replies'),
              subtitle: Text(
                widget.speech == null
                    ? 'Not connected in this Windows preview.'
                    : _backend == null
                    ? 'Configured. Set up local chat to read replies.'
                    : 'Configured. Read aloud checks local voice files before use.',
              ),
            ),
            for (final role in const [
              'Wake word',
              'Image understanding',
              'Image generation',
              'Sound and music generation',
            ])
              ListTile(
                contentPadding: EdgeInsets.zero,
                title: Text(role),
                subtitle: const Text('Not connected in this Windows preview.'),
              ),
          ],
        ),
      ],
    );
  }
}
