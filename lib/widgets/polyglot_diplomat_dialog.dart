import '../theme/app_theme.dart';
import 'dart:async';
import '../theme/haley_look.dart';
import 'dart:ui';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import '../services/polyglot_diplomat_service.dart';
import '../services/voice_service.dart';
import '../screens/settings/haley_model_vault_screen.dart';

/// The translator: two languages, typed or spoken, read out both ways.
class PolyglotDiplomatDialog extends StatelessWidget {
  const PolyglotDiplomatDialog({super.key, this.start = false});

  /// Asked for by voice: she listens right away.
  final bool start;

  @override
  Widget build(BuildContext context) => HaleyDark(child: _PolyglotDiplomatDialog(start: start));
}

class _PolyglotDiplomatDialog extends StatefulWidget {
  const _PolyglotDiplomatDialog({required this.start});
  final bool start;

  @override
  State<_PolyglotDiplomatDialog> createState() => _PolyglotDiplomatDialogState();
}

class _PolyglotDiplomatDialogState extends State<_PolyglotDiplomatDialog> with WidgetsBindingObserver {
  final PolyglotDiplomatService _service = PolyglotDiplomatService.instance;
  final TextEditingController _textController = TextEditingController();
  bool _isListening = false;
  bool _goOn = false;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    _service.onOver = () {
      final route = mounted ? ModalRoute.of(context) : null;
      if (route != null && route.isActive) Navigator.of(context).removeRoute(route);
    };
    WidgetsBinding.instance.addPostFrameCallback((_) => unawaited(_ready()));
  }

  Future<void> _ready() async {
    if (!widget.start) await _service.prepare();
    final ears = await _service.hasEars();
    if (mounted && widget.start && ears) await _service.converse();
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.paused || state == AppLifecycleState.hidden) {
      _goOn = _goOn || _service.conversing;
      unawaited(_service.endConversation());
    } else if (state == AppLifecycleState.resumed && _goOn) {
      _goOn = false;
      unawaited(_service.converse()); // back from another app: nobody has to start it again
    }
  }

  Future<void> _getEars() async {
    await Navigator.of(context).push(MaterialPageRoute<void>(builder: (_) => HaleyModelVaultScreen(language: _service.targetLanguage)));
    if (mounted) await _service.hasEars();
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    _service.onOver = null;
    unawaited(_service.endConversation(free: true, notify: false));
    _service.cancelTranslation(notify: false);
    if (_isListening) unawaited(VoiceService.instance.stopListening());
    _textController.dispose();
    super.dispose();
  }

  Future<void> _startVoiceTranslation() async {
    if (_service.conversing) return _service.endConversation();
    if (_isListening || _service.isTranslating) return;
    if (await _service.hasEars()) return _service.converse();
    if (!mounted) return;
    setState(() => _isListening = true);
    HapticFeedback.mediumImpact();

    final started = await VoiceService.instance.startListening(
      manual: true,
      continuous: false,
      onResult: (text, isFinal, candidates) async {
        if (!mounted || !isFinal) return;
        setState(() => _isListening = false);
        if (text.trim().isNotEmpty) {
          _textController.text = text;
          await _service.translate(text: text);
        }
      },
    );
    if (!mounted) {
      if (started) unawaited(VoiceService.instance.stopListening());
      return;
    }
    if (!started) setState(() => _isListening = false);
  }

  @override
  Widget build(BuildContext context) {
    final cyan = haleyAccent;
    final scheme = Theme.of(context).colorScheme;

    return BackdropFilter(
      filter: ImageFilter.blur(sigmaX: 16, sigmaY: 16),
      child: Dialog(
        backgroundColor: Colors.transparent,
        insetPadding: const EdgeInsets.symmetric(horizontal: 16, vertical: 24),
        child: Container(
          height: 520,
          padding: const EdgeInsets.all(20),
          decoration: BoxDecoration(
            color: scheme.surface.withValues(alpha: 0.92),
            borderRadius: BorderRadius.circular(HaleyDesign.radius),
            border: Border.all(color: cyan.withValues(alpha: 0.40), width: 1.4),
            boxShadow: [
              BoxShadow(
                color: cyan.withValues(alpha: 0.2),
                blurRadius: 30,
              ),
            ],
          ),
          child: ListenableBuilder(
            listenable: _service,
            builder: (context, _) {
              return Column(
                children: [
                  if (_service.translationProblem case final String problem)
                    Semantics(liveRegion: true, child: Text(problem, style: TextStyle(color: AppTheme.danger.ink(context)))),
                  // Header
                  Row(
                    children: [
                      Container(
                        padding: const EdgeInsets.all(8),
                        decoration: BoxDecoration(
                          shape: BoxShape.circle,
                          color: cyan.withValues(alpha: 0.15),
                          border: Border.all(color: cyan.withValues(alpha: 0.5)),
                        ),
                        child: Icon(Icons.translate, color: cyan, size: 20),
                      ),
                      const SizedBox(width: 12),
                      Expanded(
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Text(
                              'Interpreter',
                              style: TextStyle(
                                color: cyan,
                                fontSize: HaleyDesign.label,
                                fontWeight: FontWeight.w800,
                              ),
                            ),
                            Text(
                              switch (_service.hearing) {
                                'opening' => 'Starting the microphone',
                                'listening' => 'Listening for either language',
                                'hearing' => 'Listening to speech',
                                'writing' => 'Writing down the words',
                                _ when _service.speaking => 'Reading the translation aloud',
                                _ when _service.isTranslating => 'Translating',
                                _ => 'Ready for typed or spoken translation',
                              },
                              style: TextStyle(
                                color: scheme.onSurfaceVariant,
                                fontSize: HaleyDesign.small,
                              ),
                            ),
                          ],
                        ),
                      ),
                      IconButton(
                        tooltip: 'Close',
                        icon: Icon(Icons.close, color: scheme.onSurfaceVariant, size: 20),
                        onPressed: () => Navigator.of(context).pop(),
                      ),
                    ],
                  ),

                  const SizedBox(height: 16),

                  // Everything between the title and the typing line scrolls as one list, so
                  // large text never squeezes the conversation out.
                  Expanded(child: ListView(children: [
                  if (_service.needsEars)
                    Padding(
                      padding: const EdgeInsets.only(bottom: 8),
                      child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                        Text(
                          'Hands-free listening in both languages needs the Hearing other languages model in Model Vault. You can still type phrases here.',
                          style: TextStyle(color: scheme.onSurfaceVariant, fontSize: HaleyDesign.small),
                        ),
                        TextButton(onPressed: _getEars, child: const Text('Open Model Vault')),
                      ]),
                    ),
                  if (!_service.needsEars)
                    Padding(
                      padding: const EdgeInsets.only(bottom: HaleyDesign.gutter),
                      child: Text('Say "stop interpreting" to end hands-free listening. It also stops after 30 minutes.',
                        style: TextStyle(color: scheme.onSurfaceVariant, fontSize: HaleyDesign.small)),
                    ),
                  // Language Selector Bar
                  Container(
                    padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 6),
                    decoration: BoxDecoration(
                      color: scheme.onSurface.withValues(alpha: 0.05),
                      borderRadius: BorderRadius.circular(HaleyDesign.radius),
                      border: Border.all(color: cyan.withValues(alpha: 0.2)),
                    ),
                    child: Row(
                      mainAxisAlignment: MainAxisAlignment.spaceBetween,
                      children: [
                        _langDropdown(_service.sourceLanguage, (val) {
                          if (val != null) _service.sourceLanguage = val;
                        }),
                        IconButton(
                          tooltip: 'Swap languages',
                          icon: Icon(Icons.swap_horiz, color: cyan),
                          onPressed: () {
                            HapticFeedback.lightImpact();
                            _service.swapLanguages();
                          },
                        ),
                        _langDropdown(_service.targetLanguage, (val) {
                          if (val != null) _service.targetLanguage = val;
                        }),
                      ],
                    ),
                  ),

                  const SizedBox(height: 14),

                  // Conversation Transcript
                  if (_service.history.isEmpty)
                          Padding(
                            padding: const EdgeInsets.symmetric(vertical: HaleyDesign.gutter),
                            child: Text(
                              _service.needsEars
                                  ? 'To dictate in English, select English as the input language and tap the microphone.'
                                  : _service.conversing
                                      ? 'Take turns speaking in ${_service.sourceLanguage} or ${_service.targetLanguage}. I translate each phrase into the other language.'
                                      : 'Tap the microphone to start. Then take turns speaking in ${_service.sourceLanguage} or ${_service.targetLanguage}.',
                              textAlign: TextAlign.center,
                              style: TextStyle(
                                color: scheme.onSurfaceVariant,
                                fontSize: HaleyDesign.small,
                              ),
                            ),
                          ),
                  for (final msg in _service.history.reversed) // the newest in sight without a touch
                             
                              Container(
                                margin: const EdgeInsets.symmetric(vertical: 6),
                                padding: const EdgeInsets.all(12),
                                decoration: BoxDecoration(
                                  color: scheme.onSurface.withValues(alpha: 0.06),
                                  borderRadius: BorderRadius.circular(HaleyDesign.radius),
                                  border: Border.all(color: cyan.withValues(alpha: 0.2)),
                                ),
                                child: Column(
                                  crossAxisAlignment: CrossAxisAlignment.start,
                                  children: [
                                    Row(
                                      children: [
                                        Expanded(child: Text(
                                          '${msg.sourceLanguage} to ${msg.targetLanguage}',
                                          style: TextStyle(
                                            color: cyan,
                                            fontSize: HaleyDesign.small,
                                            fontWeight: FontWeight.w700,
                                          ),
                                        )),
                                        // Heard in the wrong one of the two: one tap translates it the other way.
                                        if (identical(msg, _service.history.lastOrNull))
                                          IconButton(
                                            icon: Icon(Icons.swap_horiz_rounded, size: 20, color: cyan),
                                            tooltip: 'It was ${msg.targetLanguage}: translate it the other way',
                                            onPressed: _service.isTranslating ? null : () => _service.swapLast(),
                                          ),
                                        IconButton(
                                          icon: Icon(Icons.volume_up, size: 20, color: cyan),
                                          tooltip: 'Hear this translation',
                                          onPressed: () => _service.speakText(
                                            msg.translatedText,
                                            language: msg.targetLanguage,
                                          ),
                                        ),
                                      ],
                                    ),
                                    const SizedBox(height: 4),
                                    Text(
                                      msg.originalText,
                                      style: TextStyle(color: scheme.onSurfaceVariant, fontSize: HaleyDesign.small),
                                    ),
                                    const SizedBox(height: 4),
                                    Text(
                                      msg.translatedText,
                                      style: TextStyle(
                                        color: scheme.onSurface,
                                        fontSize: HaleyDesign.label,
                                        fontWeight: FontWeight.w600,
                                      ),
                                    ),
                                  ],
                                ),
                              ),
                  ])),

                  const SizedBox(height: 12),

                  // Input controls
                  Row(
                    children: [
                      Expanded(
                        child: TextField(
                          controller: _textController,
                          style: const TextStyle(fontSize: HaleyDesign.label),
                          decoration: InputDecoration(hintText: 'Type in ${_service.sourceLanguage}, then press Enter'),
                          onSubmitted: (val) async {
                            final translated = await _service.translate(text: val);
                            if (mounted && translated.isNotEmpty && _textController.text == val) {
                              _textController.clear();
                            }
                          },
                        ),
                      ),
                      const SizedBox(width: 8),
                      // Mic Button
                      Tooltip(
                        message: _service.conversing ? 'Stop interpreting'
                            : _isListening ? 'Listening for one phrase'
                            : _service.needsEars ? 'Dictate one English phrase'
                            : 'Start hands-free interpreting',
                        child: GestureDetector(
                        onTap: _startVoiceTranslation,
                        child: Container(
                          padding: const EdgeInsets.all(12),
                          decoration: BoxDecoration(
                            shape: BoxShape.circle,
                            color: (_isListening || _service.conversing ? AppTheme.danger : cyan).withValues(alpha: 0.25),
                            border: Border.all(color: _isListening || _service.conversing ? AppTheme.danger : cyan),
                          ),
                          child: Icon(
                            _service.conversing ? Icons.stop : _isListening ? Icons.mic : Icons.mic_none,
                            color: scheme.onSurface,
                            size: 24,
                          ),
                        ),
                      )),
                    ],
                  ),
                ],
              );
            },
          ),
        ),
      ),
    );
  }

  Widget _langDropdown(String current, ValueChanged<String?> onChanged) {
    final scheme = Theme.of(context).colorScheme;
    // Each list takes half the bar, so a long language name is shortened instead of running off.
    return Expanded(child: DropdownButton<String>(
      value: current,
      isExpanded: true,
      dropdownColor: scheme.surfaceContainerHighest,
      underline: const SizedBox(),
      icon: Icon(Icons.arrow_drop_down, color: haleyAccent),
      style: TextStyle(
        color: scheme.onSurface,
        fontSize: HaleyDesign.small,
        fontWeight: FontWeight.w700,
      ),
      items: PolyglotDiplomatService.supportedLanguages.map((lang) {
        return DropdownMenuItem(value: lang, child: Text(lang, overflow: TextOverflow.ellipsis));
      }).toList(),
      onChanged: onChanged,
    ));
  }
}
