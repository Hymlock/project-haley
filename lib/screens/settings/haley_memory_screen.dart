import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../../services/memory_backend_channel.dart';
import '../../services/owner_memory.dart';
import '../../services/typed_memory_controller.dart';

/// Owner-typed memory: type one direct request, review the exact change, then
/// confirm or cancel it separately. Uses the encrypted on-device store only.
/// No model, no suggestions, no fact list, no logging.
class HaleyMemoryScreen extends StatefulWidget {
  const HaleyMemoryScreen({super.key, this.openMemory});

  /// Test seam; production opens the encrypted native store.
  final Future<OwnerMemory> Function()? openMemory;

  @override
  State<HaleyMemoryScreen> createState() => _HaleyMemoryScreenState();
}

class _HaleyMemoryScreenState extends State<HaleyMemoryScreen>
    with WidgetsBindingObserver {
  final _input = TextEditingController();
  TypedMemoryController? _controller;
  TypedMemoryView _view = TypedMemoryView.idle;
  bool _busy = false;
  bool _failed = false;
  // Stamp of the newest UI operation. Suspend, cancel and every new operation
  // bump it, so a completion that arrives late changes nothing on screen.
  int _op = 0;
  String? _notice; // value-free outcome of a confirm that finished while away

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    unawaited(_open());
  }

  Future<void> _open() async {
    try {
      final open =
          widget.openMemory ??
          () => OwnerMemory.openBackend(ChannelMemoryBackend());
      final memory = await open();
      if (!mounted) return;
      setState(() => _controller = TypedMemoryController(memory));
    } on Exception {
      if (mounted) setState(() => _failed = true);
    }
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    // Inactive (focus loss), hidden, paused or locked: nothing survives.
    if (state != AppLifecycleState.resumed) {
      _suspend();
    } else {
      _takeNotice();
    }
  }

  void _takeNotice() {
    final n = _controller?.takeNotice();
    if (n != null && mounted) setState(() => _notice = n);
  }

  bool get _foreground =>
      WidgetsBinding.instance.lifecycleState == AppLifecycleState.resumed;

  void _suspend() {
    _op++;
    _controller?.suspend();
    _input.clear();
    if (mounted) {
      setState(() {
        _view = TypedMemoryView.idle;
        _notice = null;
        _busy = false;
      });
    }
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    _op++;
    _controller?.suspend();
    _input.dispose();
    super.dispose();
  }

  Future<void> _submit() async {
    final c = _controller;
    if (c == null || _busy) return;
    final op = ++_op;
    setState(() {
      _busy = true;
      _notice = null;
    });
    final view = await c.submit(_input.text);
    if (!mounted || op != _op || view == null) return; // stale: leave newer state alone
    setState(() {
      _busy = false;
      _view = view;
    });
    final id = view.proposalId;
    if (view.reviewing && id != null) {
      // Confirm becomes possible only once the exact proposal has been laid out.
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (!mounted || op != _op || _view.proposalId != id) return;
        c.shown(id);
        setState(() {});
      });
    }
  }

  Future<void> _confirm() async {
    final c = _controller;
    final id = _view.proposalId;
    if (c == null || id == null || _busy) return;
    final op = ++_op;
    setState(() {
      _busy = true;
      _notice = null;
    });
    final view = await c.confirm(id);
    if (!mounted) return;
    if (op != _op || view == null) {
      // Finished after a suspend: only a value-free saved / not-saved note, and only in the foreground.
      if (_foreground) _takeNotice();
      return;
    }
    _input.clear();
    setState(() {
      _busy = false;
      _view = view;
    });
  }

  void _cancel() {
    final c = _controller;
    final id = _view.proposalId;
    if (c == null || id == null) return;
    _op++;
    _input.clear();
    setState(() => _view = c.cancel(id));
  }

  @override
  Widget build(BuildContext context) {
    final c = _controller;
    final reviewing = _view.reviewing;
    return Scaffold(
      appBar: AppBar(title: const Text('Haley memory')),
      body: SafeArea(
        child: ListView(
          padding: const EdgeInsets.all(20),
          children: [
            const Text(
              'Type one request at a time. Haley shows the exact change first and saves nothing until you tap Confirm. '
              'Memory stays encrypted on this phone and can not be used while it is locked.',
            ),
            const SizedBox(height: 16),
            if (_notice case final String note)
              Padding(
                padding: const EdgeInsets.only(bottom: 12),
                child: Text(note, key: const Key('memoryNotice')),
              ),
            if (_failed)
              const Text('Memory is unavailable on this device.')
            else if (c == null)
              const Text('Opening memory...')
            else ...[
              TextButton(
                onPressed: _busy || reviewing ? null : () async {
                  final op = ++_op;
                  final report = await c.capacityReport();
                  if (mounted && _op == op && _foreground) setState(() => _notice = report);
                },
                child: const Text('Check memory usage'),
              ),
              TextField(
                key: const Key('memoryRequest'),
                controller: _input,
                enabled: !_busy && !reviewing,
                autocorrect: false,
                enableSuggestions: false,
                enableIMEPersonalizedLearning: false,
                maxLength: TypedMemoryController.maxLength,
                maxLengthEnforcement: MaxLengthEnforcement.enforced,
                decoration: const InputDecoration(
                  labelText: 'Request',
                  hintText: 'remember my locker is 12',
                ),
                onSubmitted: (_) => _submit(),
              ),
              FilledButton(
                key: const Key('memoryReview'),
                onPressed: _busy || reviewing ? null : _submit,
                child: const Text('Review'),
              ),
              const SizedBox(height: 16),
              if (reviewing) ...[
                Semantics(
                  liveRegion: true,
                  child: Card(
                    child: Padding(
                      padding: const EdgeInsets.all(16),
                      child: Text(
                        _view.message.replaceFirstMapped(
                          RegExp(r' Say yes to (save|change|forget|reset) it\.$'),
                          (part) => ' Tap Confirm to ${part[1]} it.',
                        ),
                        key: const Key('memoryProposal'),
                      ),
                    ),
                  ),
                ),
                Row(
                  children: [
                    FilledButton(
                      key: const Key('memoryConfirm'),
                      onPressed: !_busy && c.canConfirm ? _confirm : null,
                      child: const Text('Confirm'),
                    ),
                    const SizedBox(width: 12),
                    OutlinedButton(
                      key: const Key('memoryCancel'),
                      onPressed: _busy ? null : _cancel,
                      child: const Text('Cancel'),
                    ),
                  ],
                ),
              ] else if (_view.message.isNotEmpty)
                Semantics(
                  liveRegion: true,
                  // Plain text: a recalled value is not offered to the clipboard.
                  child: Text(_view.message, key: const Key('memoryResult')),
                ),
            ],
          ],
        ),
      ),
    );
  }
}
