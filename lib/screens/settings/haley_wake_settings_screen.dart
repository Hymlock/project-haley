import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import '../../services/hermes_evolution_service.dart';
import 'package:permission_handler/permission_handler.dart';

import '../../services/haley_wake_training.dart';
import '../../services/voice_service.dart';
import '../../widgets/haley_follow_up_section.dart';
import 'haley_wake_training_section.dart';

class HaleyWakeSettingsScreen extends StatefulWidget {
  const HaleyWakeSettingsScreen({super.key});

  @override
  State<HaleyWakeSettingsScreen> createState() =>
      _HaleyWakeSettingsScreenState();
}

class _HaleyWakeSettingsScreenState extends State<HaleyWakeSettingsScreen>
    with WidgetsBindingObserver {
  static const _native = MethodChannel('com.local.haley/local_voice');
  static const _events = EventChannel('com.local.haley/local_voice_events');
  final _candidate = TextEditingController();
  final Object _owner = Object();
  StreamSubscription<Object?>? _eventsSubscription;
  bool _available = false;
  bool _busy = false;
  bool _visible = true;
  bool _trialStarted = false;
  bool _cancelRequested = false;
  String _label = 'Haley';
  String _status = 'Checking the offline wake-phrase bundle.';
  bool _backgroundRunning = false;
  bool _paused = false;
  bool _whileLocked = false;
  bool _edgeGlow = true;
  bool _bargeIn = false;
  bool _softEcho = false, _softEchoHere = false;
  bool _playback = false, _playbackHere = false, _playbackHeld = false, _playbackRunning = false;
  bool _backgroundTools = false;
  bool _closeApps = false;
  bool _closeAllowed = false;
  String _backgroundStatus = 'Checking background wake…';
  Timer? _backgroundPoll;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    unawaited(_load());
    unawaited(_loadBackground());
    _backgroundPoll = Timer.periodic(const Duration(seconds: 1), (_) {
      if (_visible) {
        unawaited(_loadBackground());
        if (_playback) unawaited(_refreshPlayback());
      }
    });
  }

  /// The real capture session, every second while this screen shows and on coming back from
  /// Android's question: the permission held, and whether it is removing sound now.
  Future<void> _refreshPlayback() async {
    try {
      final got = await _native.invokeMethod<Object?>('playbackSound');
      if (!mounted || got is! Map) return;
      final held = got['held'] == true, running = got['running'] == true;
      if (held != _playbackHeld || running != _playbackRunning) {
        setState(() {
          _playbackHeld = held;
          _playbackRunning = running;
        });
      }
    } on PlatformException {
      // Unknown: keep what is shown.
    } on MissingPluginException {
      // Optional Android feature.
    }
  }

  Future<void> _loadBackground() async {
    try {
      final state = await _native.invokeMapMethod<Object?, Object?>(
        'backgroundWakeStatus',
      );
      if (!mounted) return;
      var locked = _whileLocked;
      try {
        locked = await _native.invokeMethod<bool>('lockedWake') ?? false;
      } on PlatformException {
        // Lock-screen controls are optional. Keep the real start/stop status.
      } on MissingPluginException {
        // Older builds can still report and control ordinary wake.
      }
      var glow = true;
      try {
        glow = await _native.invokeMethod<bool>('edgeGlow') ?? true;
      } on PlatformException {
        // Older builds have no edge glow.
      } on MissingPluginException {
        // Optional Android feature.
      }
      var barge = false;
      try {
        barge = await _native.invokeMethod<Object?>('bargeIn') == true;
      } on PlatformException {
        // Older builds always allowed it.
      } on MissingPluginException {
        // Optional Android feature.
      }
      var soft = false, softHere = false;
      try {
        final got = await _native.invokeMethod<Object?>('softwareEcho');
        if (got is Map) {
          soft = got['on'] == true;
          softHere = got['available'] == true;
        }
      } on PlatformException {
        // Older builds have no software canceller.
      } on MissingPluginException {
        // Optional Android feature.
      }
      var playback = false, playbackHere = false, playbackHeld = false, playbackRunning = false;
      try {
        final got = await _native.invokeMethod<Object?>('playbackSound');
        if (got is Map) {
          playback = got['on'] == true;
          playbackHere = got['available'] == true;
          playbackHeld = got['held'] == true;
          playbackRunning = got['running'] == true;
        }
      } on PlatformException {
        // Older builds cannot hear other apps.
      } on MissingPluginException {
        // Optional Android feature.
      }
      var tools = false;
      try {
        tools = await _native.invokeMethod<Object?>('backgroundTools') == true;
      } on PlatformException {
        // Older builds have no background tools.
      } on MissingPluginException {
        // Optional Android feature.
      }
      var close = false, closeAllowed = false;
      try {
        final got = await _native.invokeMethod<Object?>('closeApps');
        if (got is Map) {
          close = got['on'] == true;
          closeAllowed = got['allowed'] == true;
        }
      } on PlatformException {
        // Older builds only put apps away.
      } on MissingPluginException {
        // Optional Android feature.
      }
      if (!mounted) return;
      unawaited(_checkAssistant());
      if (!mounted) return;
      setState(() {
        _closeApps = close;
        _closeAllowed = closeAllowed;
        _bargeIn = barge;
        _softEcho = soft;
        _playback = playback;
        _playbackHere = playbackHere;
        _playbackHeld = playbackHeld;
        _playbackRunning = playbackRunning;
        _softEchoHere = softHere;
        _backgroundTools = tools;
        _edgeGlow = glow;
        _whileLocked = locked;
        _backgroundRunning = state?['running'] == true;
        _paused = state?['paused'] == true;
        _backgroundStatus =
            [
          state?['status'] as String? ?? 'Background wake is off.',
          if (state?['running'] == true &&
              (state?['detector'] as String? ?? '').isNotEmpty)
            state!['detector'] as String,
        ].join('\n');
      });
    } on PlatformException {
      // Older builds keep their existing trial UI.
    } on MissingPluginException {
      // Optional Android feature.
    }
  }

  /// Wake from other apps needs Haley as the default assistant: the page says what is missing
  /// instead of only "off" (fresh setup, Dec 29).
  bool _notAssistant = false;

  Future<void> _checkAssistant() async {
    String? role;
    try {
      role = await const MethodChannel('com.local.haley/assistant_role').invokeMethod<String>('status');
    } on PlatformException {
      role = null;
    } on MissingPluginException {
      role = null;
    }
    if (mounted) setState(() => _notAssistant = role == 'inactive');
  }

  Future<void> _resume() async {
    try {
      await _native.invokeMethod<bool>('resumeBackgroundWake');
    } on PlatformException {
      // Older builds have no pause.
    } on MissingPluginException {
      // Optional Android feature.
    }
    await _loadBackground();
  }

  void _warnIfPaused() {
    if (!_paused || !mounted) return;
    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(
        content: const Text('Wake is paused, so Haley is not listening yet.'),
        action: SnackBarAction(label: 'Resume', onPressed: _resume),
      ),
    );
  }

  Future<void> _toggleBackground() async {
    if (_busy) return;
    setState(() => _busy = true);
    var reserved = false;
    try {
      if (_backgroundRunning) {
        await _native.invokeMethod<bool>('stopBackgroundWake');
      } else {
        final microphone = await Permission.microphone.request();
        final notification = await Permission.notification.request();
        if (!mounted ||
            !_visible ||
            !microphone.isGranted ||
            !notification.isGranted) {
          return;
        }
        reserved = await VoiceService.instance.reserveForLocalConversation(
          _owner,
        );
        if (!reserved || !mounted || !_visible) return;
        final started =
            await _native.invokeMethod<bool>('startBackgroundWake') ?? false;
        if (!started && mounted) {
          setState(
            () => _backgroundStatus =
                'Could not start. Stop other voice sessions, allow notifications, '
                'and check that Haley is already the selected Android assistant.',
          );
          return;
        }
      }
      await _loadBackground();
    } on PlatformException {
      if (mounted) {
        setState(
          () => _backgroundStatus = 'Android could not start background wake.',
        );
      }
    } on MissingPluginException {
      if (mounted) {
        setState(
          () => _backgroundStatus =
              'Background wake is unavailable in this build.',
        );
      }
    } finally {
      if (reserved) VoiceService.instance.releaseLocalConversation(_owner);
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _load({String? message}) async {
    Map<Object?, Object?>? result;
    try {
      if (!kIsWeb && defaultTargetPlatform == TargetPlatform.android) {
        result = await _native.invokeMapMethod<Object?, Object?>('wakeStatus');
      }
    } on PlatformException {
      // A build without the optional bundle cannot start a trial.
    } on MissingPluginException {
      // Not all platforms have this Android channel.
    }
    if (!mounted) return;
    setState(() {
      _available = result?['available'] == true;
      final label = result?['label'];
      if (label is String && label.isNotEmpty) {
        _label = label;
        HermesEvolutionService.instance.setWakePhrase(label);
      }
      _status =
          message ??
          (_available
              ? 'The phrase test is not running.'
              : 'This build does not include the offline wake-phrase test.');
    });
  }

  Future<void> _cancel() async {
    _cancelRequested = true;
    if (mounted && _visible && _busy) {
      setState(() => _status = 'Ending the microphone trial.');
    }
    try {
      await _native.invokeMethod<void>('cancelWakePhrase');
    } on PlatformException {
      // Android also cancels when the visible Activity loses focus.
    } on MissingPluginException {
      // No wake trial is active.
    }
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    _visible = state == AppLifecycleState.resumed;
    if (_visible && _playback) unawaited(_refreshPlayback());
    if (!_visible && _trialStarted) unawaited(_cancel());
  }

  @override
  void dispose() {
    _backgroundPoll?.cancel();
    WidgetsBinding.instance.removeObserver(this);
    _visible = false;
    unawaited(_cancel());
    final events = _eventsSubscription;
    if (events != null) unawaited(events.cancel());
    _candidate.dispose();
    super.dispose();
  }

  Future<void> _tryCandidate() async {
    if (!_available || !_visible || _busy) return;
    final label = _candidate.text.trim().replaceAll(RegExp(r' +'), ' ');
    if (label.length < 4 ||
        label.length > 40 ||
        !RegExp(r'^[A-Za-z]+(?: [A-Za-z]+){0,4}$').hasMatch(label)) {
      setState(() => _status = 'Choose one to five short English words.');
      return;
    }
    // Choosing another custom word erases what she learned for this one: warn first.
    final proceed = await HaleyWakeTraining.confirmWordChange(
      context,
      _label,
      label,
    );
    if (!mounted || !proceed) return;
    // Native refuses an erasing change unless this says the owner confirmed the warning.
    final eraseConfirmed = HaleyWakeTraining.changeErasesLearning(
      _label,
      label,
    );
    _cancelRequested = false;
    FocusScope.of(context).unfocus();
    var ownsMicrophone = false;
    setState(() {
      _busy = true;
      _status = 'Preparing the offline trial. Wait for the listening cue.';
    });
    try {
      final permission = await Permission.microphone.request();
      if (!mounted || _cancelRequested) return;
      if (!permission.isGranted) {
        setState(() => _status = 'Microphone permission was not granted.');
        return;
      }
      if (!_visible) {
        setState(() => _status = 'Return here and tap Test phrase again.');
        return;
      }
      ownsMicrophone = await VoiceService.instance.reserveForLocalConversation(
        _owner,
      );
      if (!mounted || _cancelRequested) return;
      if (!ownsMicrophone || !_visible) {
        setState(
          () => _status = 'The microphone is busy or not available here.',
        );
        return;
      }
      _eventsSubscription ??= _events.receiveBroadcastStream().listen((
        Object? value,
      ) {
        if (mounted &&
            _visible &&
            _trialStarted &&
            value is Map &&
            value['type'] == 'wakeTrial' &&
            value['value'] == 'listening') {
          setState(() => _status = 'Listening now. Say the new phrase once.');
        }
      }, onError: (Object _) => unawaited(_cancel()));
      _trialStarted = true;
      final result = await _native.invokeMethod<String>('tryWakePhrase', {
        'label': label,
        'eraseConfirmed': eraseConfirmed,
      });
      if (!mounted) return;
      final message = switch (result) {
        'activated' => 'Phrase recognized and saved. The test has ended.',
        'unchanged' => 'That is already your saved phrase.',
        'not_detected' =>
          'I did not hear that phrase. The previous phrase is unchanged.',
        'cancelled' => 'Trial ended.',
        'confirm_needed' =>
          'Changing the word erases what she learned. Nothing changed; tap Test phrase to see the warning.',
        'unavailable_phrase' =>
          'The offline model could not prepare that phrase.',
        _ =>
          'The trial could not finish. Check microphone access and try again.',
      };
      await _load(message: message);
    } on PlatformException {
      if (mounted) {
        setState(() => _status = 'Could not finish the local trial.');
      }
    } on MissingPluginException {
      if (mounted) {
        setState(() => _status = 'The local wake trial is unavailable.');
      }
    } finally {
      _trialStarted = false;
      if (ownsMicrophone) {
        VoiceService.instance.releaseLocalConversation(_owner);
      }
      if (mounted) setState(() => _busy = false);
    }
  }

  @override
  Widget build(BuildContext context) => Scaffold(
    appBar: AppBar(title: const Text('Wake phrase')),
    body: SafeArea(
      child: ListView(
        padding: const EdgeInsets.all(20),
        children: [
          Text('Saved wake phrase: $_label'),
          const SizedBox(height: 12),
          const Text(
            'With the microphone allowed and Haley as your default assistant, background wake is on '
            'unless you turn it off, even after you close Haley: say your phrase from Home or '
            'another app and a small Haley panel answers over it. A notification '
            'shows while it is on, with Pause and Turn off buttons. Audio stays on this phone. What she '
            'hears is not saved, except a short recording of each wake while "Learn my wake '
            'word from use" is on (see Training below). It pauses while another app uses the microphone, then resumes by itself. '
            'If Android closes Haley, it comes back by itself within seconds, also while the phone is locked; after a phone restart, once it is unlocked. '
            'On ZTE, Nubia and RedMagic phones this needs Auto-start set to Allowed (Permissions, "Start again by herself"). '
            'Turn off in the notification keeps it off until you open Haley again.',
          ),
          SwitchListTile(
            contentPadding: EdgeInsets.zero,
            title: const Text('Listen while locked'),
            subtitle: const Text(
              // What really runs locked (review Dec 30, #36; the limit is the owner's of Dec 13).
              'Hear your phrase with the screen off or the phone locked. Locked, she steers sound, '
              'music, Wi-Fi and Bluetooth; the rest waits for an unlock. Uses more battery.',
            ),
            value: _whileLocked,
            onChanged: (on) async {
              try {
                await _native.invokeMethod<bool>('setLockedWake', on);
                if (mounted) setState(() => _whileLocked = on);
                _warnIfPaused();
              } on PlatformException {
                // Older builds have no locked listening.
              } on MissingPluginException {
                // Optional Android feature.
              }
            },
          ),
          SwitchListTile(
            contentPadding: EdgeInsets.zero,
            title: const Text('Edge glow while Haley listens or works'),
            subtitle: const Text(
              'A faint outline while the wake panel listens or Haley answers over another app. '
              'Off keeps it invisible; she works the same either way.',
            ),
            value: _edgeGlow,
            onChanged: (on) async {
              try {
                await _native.invokeMethod<bool>('setEdgeGlow', on);
                if (mounted) setState(() => _edgeGlow = on);
              } on PlatformException {
                // Older builds have no edge glow.
              } on MissingPluginException {
                // Optional Android feature.
              }
            },
          ),
          if (_paused)
            Card(
              color: Theme.of(context).colorScheme.errorContainer,
              child: ListTile(
                leading: const Icon(Icons.mic_off_outlined),
                title: const Text('Wake is paused'),
                subtitle: const Text(
                  'Haley is not listening for her phrase. Changes here take effect after you resume.',
                ),
                trailing: FilledButton(
                  onPressed: _resume,
                  child: const Text('Resume'),
                ),
              ),
            ),
          Semantics(
            liveRegion: true,
            child: Text(
              _notAssistant && !_backgroundRunning
                  ? 'Background wake needs Haley as your Android default assistant. Choose her under '
                      'Android default assistant in Settings; with the microphone allowed, she then '
                      'starts listening for her name.'
                  : _backgroundStatus,
            ),
          ),
          FilledButton(
            onPressed: _busy || (!_available && !_backgroundRunning)
                ? null
                : _toggleBackground,
            child: Text(
              _backgroundRunning
                  ? 'Stop background wake'
                  : 'Start background wake',
            ),
          ),
          const SizedBox(height: 12),
          const Text(
            'Test a new phrase here before saving it. This test does not '
            'enable listening from other apps or while the screen is off.',
          ),
          const SizedBox(height: 12),
          TextField(
            controller: _candidate,
            enabled: _available && !_busy && !_backgroundRunning,
            maxLength: 40,
            decoration: const InputDecoration(labelText: 'New wake phrase'),
          ),
          Semantics(liveRegion: true, child: Text(_status)),
          const SizedBox(height: 12),
          FilledButton(
            onPressed: !_available || _backgroundRunning
                ? null
                : _busy
                ? _cancel
                : _tryCandidate,
            child: Text(_busy ? 'Cancel trial' : 'Test phrase'),
          ),
          const SizedBox(height: 12),
          SwitchListTile(
            contentPadding: EdgeInsets.zero,
            title: const Text('Really close apps when I say "close"'),
            subtitle: Text(_closeAllowed
                ? 'On: "close Pandora" ends the app. Off: she pauses it and puts it away.'
                : 'Not in this build. She pauses the app and puts it away.'),
            value: _closeApps,
            onChanged: !_closeAllowed
                ? null
                : (on) async {
                    try {
                      await _native.invokeMethod<bool>('setCloseApps', on);
                      if (mounted) setState(() => _closeApps = on);
                    } on PlatformException {
                      // Older builds only put apps away.
                    } on MissingPluginException {
                      // Optional Android feature.
                    }
                  },
          ),
          SwitchListTile(
            contentPadding: EdgeInsets.zero,
            title: const Text('Let me interrupt Haley by talking'),
            subtitle: const Text(
              'Saying "Haley" always stops her, on or off. On: any words over her do. '
              'Off: other talk waits until she has finished. Turn it off if she interrupts herself.',
            ),
            value: _bargeIn,
            onChanged: (on) async {
              try {
                await _native.invokeMethod<bool>('setBargeIn', on);
                if (mounted) setState(() => _bargeIn = on);
              } on PlatformException {
                // Older builds always allowed it.
              } on MissingPluginException {
                // Optional Android feature.
              }
            },
          ),
          if (_softEchoHere)
            SwitchListTile(
              key: const ValueKey('software-echo'),
              contentPadding: EdgeInsets.zero,
              title: const Text('Clean my voice in software'),
              subtitle: const Text(
                'On: Haley takes her own voice and steady background noise out of the microphone herself '
                '(WebRTC echo canceller and noise suppressor), so talking over her works on the normal '
                'speaker. Off: the phone\'s own canceller only.',
              ),
              value: _softEcho,
              onChanged: (on) async {
                try {
                  await _native.invokeMethod<bool>('setSoftwareEcho', on);
                  if (mounted) setState(() => _softEcho = on);
                } on PlatformException {
                  // Older builds have no software canceller.
                } on MissingPluginException {
                  // Optional Android feature.
                }
              },
            ),
          if (_playbackHere)
            SwitchListTile(
              key: const ValueKey('playback-sound'),
              contentPadding: EdgeInsets.zero,
              title: const Text('Remove what the phone is playing'),
              subtitle: const Text(
                'Most people do not need this: Haley already asks music and videos to wait while she listens. '
                'It helps her hear her name over loud music. Android shows its screen casting icon only while something '
                'plays and her microphone hears it. On Android 14 and later it stays for as long as the permission is held. '
                'On: music, videos and other apps are taken out of the microphone, from the phone speaker, '
                'a Bluetooth speaker or the car radio, so they cannot wake Haley or get into what you say. '
                "Android asks to record the screen, because that is its permission for other apps' sound. "
                'Haley takes only the sound and never saves it. If Android ends the session, resume it here. '
                'Haley does not ask at startup. Some apps do not allow capture.',
              ),
              value: _playback,
              onChanged: (on) async {
                try {
                  await _native.invokeMethod<bool>('setPlaybackSound', on);
                  if (mounted) setState(() => _playback = on);
                } on PlatformException {
                  // Older builds cannot hear other apps.
                } on MissingPluginException {
                  // Optional Android feature.
                }
              },
            ),
          // The real session, not the switch (Dec 26: on for days, never running): on, or paused with the resume.
          if (_playbackHere && _playback && _playbackHeld)
            Padding(
              padding: const EdgeInsets.symmetric(vertical: 8),
              child: Text(_playbackRunning
                  ? 'Sound filtering is on: removing what the phone plays now.'
                  : 'Sound filtering is ready (permission held). It starts when something plays.'),
            ),
          if (_playbackHere && _playback && !_playbackHeld)
            Align(
              alignment: Alignment.centerLeft,
              child: TextButton(
                onPressed: () async {
                  try {
                    await _native.invokeMethod<bool>('setPlaybackSound', true);
                  } on PlatformException {
                    // Android or this build may refuse playback capture.
                  } on MissingPluginException {
                    // Older Android builds do not have this control.
                  }
                  // What really happened shows on coming back from Android's question and in the
                  // screen's once-a-second check (_refreshPlayback), not after a guessed wait.
                },
                child: const Text('Paused. Resume sound filtering'),
              ),
            ),
          SwitchListTile(
            contentPadding: EdgeInsets.zero,
            title: const Text('Use my tools without opening Haley'),
            subtitle: const Text(
              'On: pictures, songs, documents, notes, calls, texts, memory, phone readings, translation '
              'and macros are answered on the wake cards without opening Haley, and finished pictures and '
              'songs arrive as a notification. It keeps a second copy of Haley in memory while the panel is up.',
            ),
            value: _backgroundTools,
            onChanged: (on) async {
              try {
                await _native.invokeMethod<bool>('setBackgroundTools', on);
                if (mounted) setState(() => _backgroundTools = on);
              } on PlatformException {
                // Older builds have no background tools.
              } on MissingPluginException {
                // Optional Android feature.
              }
            },
          ),
          HaleyFollowUpSection(channel: _native),
          HaleyWakeTrainingSection(label: _label),
        ],
      ),
    ),
  );
}
