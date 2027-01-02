import 'dart:async';

import 'package:flutter/material.dart';
import 'package:http/http.dart' as http;
import 'package:ollama_dart/ollama_dart.dart' as llama;

import 'l10n/gen/app_localizations.dart';
import 'main.dart' show model, prefs;
import 'settings/voice.dart';
import 'worker/clients.dart';
import 'worker/haptic.dart';
import 'worker/reasoning.dart';
import 'worker/sender.dart';
import 'worker/theme.dart';
import 'worker/voice.dart';

class ScreenVoice extends StatefulWidget {
  const ScreenVoice({super.key});

  @override
  State<ScreenVoice> createState() => _ScreenVoiceState();
}

enum _Phase { idle, preparing, listening, generating, speaking }

class _ScreenVoiceState extends State<ScreenVoice> with WidgetsBindingObserver {
  final _scroll = ScrollController();
  _Phase _phase = _Phase.idle;
  int _session = 0;
  VoiceCapture? _capture;
  http.Client? _punctuation;
  Completer<bool>? _playback;
  String _text = '';
  String _reply = '';

  bool _current(int session) => mounted && session == _session;

  bool get _foreground =>
      WidgetsBinding.instance.lifecycleState == AppLifecycleState.resumed &&
      ModalRoute.of(context)?.isCurrent == true;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted) _start();
    });
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state != AppLifecycleState.resumed) _stop();
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    _stop(rebuild: false);
    _scroll.dispose();
    super.dispose();
  }

  void _stop({bool rebuild = true}) {
    if (_phase == _Phase.idle) return;
    _session++;
    _capture?.cancel();
    _capture = null;
    _punctuation?.close();
    _punctuation = null;
    if (_phase == _Phase.generating && isGenerating) cancelGeneration();
    if (_phase == _Phase.speaking) {
      _endPlayback(false);
      unawaited(_stopSpeaking());
    }
    _phase = _Phase.idle;
    if (rebuild && mounted) setState(() {});
  }

  Future<void> _stopSpeaking() async {
    try {
      await synthesizer.stop();
    } on Exception {
      // The audio session may already have been interrupted by iOS.
    }
  }

  Future<void> _settings() async {
    _stop();
    await Navigator.push<void>(
      context,
      MaterialPageRoute(builder: (_) => const ScreenSettingsVoice()),
    );
    if (mounted && !(prefs!.getBool('voiceModeEnabled') ?? false)) {
      Navigator.pop(context);
    }
  }

  void _showMessage(String message) {
    ScaffoldMessenger.of(context)
      ..hideCurrentSnackBar()
      ..showSnackBar(SnackBar(content: Text(message), showCloseIcon: true));
  }

  Future<String> _punctuate(String words) async {
    final selectedModel = model;
    if (selectedModel == null || !(prefs!.getBool('aiPunctuation') ?? true)) {
      return words;
    }
    final client = http.Client();
    _punctuation = client;
    try {
      final response = await createOllamaClient(client: client)
          .generateCompletion(
            request: llama.GenerateCompletionRequest(
              model: selectedModel,
              prompt: 'Add punctuation to the following text. Return only the '
                  'punctuated text, preserving all words and their order.\n\n$words',
              keepAlive:
                  int.tryParse(prefs!.getString('keepAlive') ?? '') ?? 300,
            ),
          )
          .timeout(
            Duration(
              seconds:
                  (10 * (prefs!.getDouble('timeoutMultiplier') ?? 1)).round(),
            ),
          );
      final answer = parseRawAssistantText(response.response ?? '').answer;
      return punctuatedTranscript(words, answer);
    } on Exception {
      // Punctuation is optional. Keep the original transcript on failure.
      return words;
    } on TypeError {
      // A proxy can return JSON that doesn't match the Ollama schema.
      return words;
    } finally {
      client.close();
      if (_punctuation == client) _punctuation = null;
    }
  }

  void _updateReply(String text) {
    if (_reply == text) return;
    final follow = !_scroll.hasClients || _scroll.position.extentAfter < 8;
    setState(() => _reply = text);
    if (follow) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted && _scroll.hasClients) {
          _scroll.jumpTo(_scroll.position.maxScrollExtent);
        }
      });
    }
  }

  void _endPlayback(bool completed) {
    final playback = _playback;
    if (playback == null) return;
    _playback = null;
    synthesizer.startHandler = null;
    synthesizer.completionHandler = null;
    synthesizer.errorHandler = null;
    synthesizer.cancelHandler = null;
    playback.complete(completed);
  }

  Future<bool> _speak(int session, String language, String answer) async {
    setState(() => _phase = _Phase.speaking);
    if (await synthesizer.setLanguage(language) == 0) return false;
    if (!_current(session)) return false;
    await synthesizer.setSpeechRate(0.6);
    if (!_current(session)) return false;

    // The iOS plugin does not resolve awaitSpeakCompletion when cancelled.
    final playback = Completer<bool>();
    _playback = playback;
    // The native channel has no utterance ID. Ignore a delayed completion
    // before this utterance starts, and callbacks retained by older turns.
    var started = false;
    void finish(bool completed) {
      if (_playback == playback) _endPlayback(completed);
    }

    final startup = Timer(const Duration(seconds: 10), () => finish(false));
    synthesizer.setStartHandler(() {
      startup.cancel();
      started = true;
    });
    synthesizer.setCompletionHandler(() {
      if (started) finish(true);
    });
    synthesizer.setCancelHandler(() => finish(false));
    synthesizer.setErrorHandler((_) => finish(false));
    try {
      final spoken = answer.replaceAll(RegExp(r'[*_`]'), '').trim();
      if (spoken.isEmpty) return false;
      final accepted = await Future.any([
        synthesizer.speak(spoken).then((status) => status != 0),
        playback.future,
      ]);
      if (!accepted) return false;
      return await playback.future;
    } finally {
      startup.cancel();
      if (_playback == playback) _endPlayback(false);
    }
  }

  Future<bool> _canListen(int session, AppLocalizations strings) async {
    if (!_current(session) || !_foreground) return false;
    setState(() => _phase = _Phase.preparing);
    final access = await prepareVoice();
    if (!_current(session) || !_foreground) return false;
    if (access == VoiceAccess.ready) return true;
    _showMessage(access == VoiceAccess.unavailable
        ? strings.settingsVoiceNotSupported
        : strings.settingsVoicePermissionNot);
    return false;
  }

  Future<void> _start() async {
    if (_phase != _Phase.idle || !_foreground) return;
    final session = ++_session;
    final strings = AppLocalizations.of(context)!;
    try {
      if (!await _canListen(session, strings)) return;
      final locales = await voiceLocales(prefs!.getString('voiceLanguage'));
      final language = locales.selected?.localeId;
      if (!_current(session)) return;
      if (language == null) {
        _showMessage(strings.settingsVoiceNotSupported);
        return;
      }
      final spoken = matchVoiceLocale(language, await spokenLanguages());

      while (_current(session) && _foreground) {
        final capture = VoiceCapture();
        _capture = capture;
        setState(() => _phase = _Phase.listening);
        final words = await capture.listen(language, (words) {
          if (_current(session)) setState(() => _text = words);
        });
        if (!_current(session) || !_foreground || words.isEmpty) return;
        _capture = null;
        heavyHaptic();
        setState(() {
          _phase = _Phase.generating;
          _reply = '';
        });
        final message = await _punctuate(words);
        if (!mounted || !_current(session) || !_foreground) return;
        setState(() => _text = message);
        final answer = await send(
          message,
          context,
          (VoidCallback update) {
            if (_current(session)) setState(update);
          },
          onStream: (current, done) {
            if (_current(session) && current.isNotEmpty) _updateReply(current);
          },
          addToSystem: (prefs!.getBool('voiceLimitLanguage') ?? true)
              ? 'You must write in the following language: $language!'
              : null,
        );
        if (!_current(session) || !_foreground || answer.trim().isEmpty) return;
        _updateReply(answer);
        if (spoken == null) {
          _showMessage(strings.settingsVoiceTtsNotSupported);
          return;
        }
        if (!await _speak(session, spoken, answer)) return;
        if (!await _canListen(session, strings)) return;
      }
    } on Exception {
      if (_current(session)) _showMessage(strings.settingsVoiceNotSupported);
    } finally {
      if (_current(session)) _stop();
    }
  }

  void _tap() {
    selectionHaptic();
    switch (_phase) {
      case _Phase.idle:
        _start();
      case _Phase.listening:
        _capture?.finish();
      case _Phase.preparing:
      case _Phase.generating:
      case _Phase.speaking:
        _stop();
    }
  }

  @override
  Widget build(BuildContext context) {
    final strings = AppLocalizations.of(context)!;
    final (icon, label) = switch (_phase) {
      _Phase.idle => (Icons.mic_none_rounded, strings.voiceListen),
      _Phase.preparing => (
          Icons.hourglass_top_rounded,
          strings.settingsVoicePermissionLoading,
        ),
      _Phase.listening => (Icons.mic_rounded, strings.voiceListening),
      _Phase.generating => (Icons.stop_rounded, strings.voiceThinking),
      _Phase.speaking => (Icons.volume_up_rounded, strings.voiceSpeaking),
    };
    final theme = themeDark();
    final colors = theme.colorScheme;
    return Theme(
      data: theme,
      child: PopScope(
        onPopInvokedWithResult: (didPop, result) {
          if (didPop) _stop(rebuild: false);
        },
        child: Scaffold(
          appBar: AppBar(
            leading: const CloseButton(),
            title: Text(
              model ?? strings.noSelectedModel,
              overflow: TextOverflow.ellipsis,
              style: theme.textTheme.titleMedium,
            ),
            centerTitle: true,
            actions: [
              IconButton(
                onPressed: _settings,
                tooltip: strings.optionSettings,
                icon: const Icon(Icons.settings_rounded),
              ),
            ],
          ),
          body: SafeArea(
            child: Padding(
              padding: const EdgeInsets.symmetric(horizontal: 24),
              child: Column(
                children: [
                  Expanded(
                    child: Center(
                      child: SingleChildScrollView(
                        child: Text(
                          _text,
                          textAlign: TextAlign.center,
                          style: theme.textTheme.titleMedium?.copyWith(
                            color: colors.onSurfaceVariant,
                          ),
                        ),
                      ),
                    ),
                  ),
                  Flexible(
                    flex: 2,
                    child: Column(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        Flexible(
                          child: FittedBox(
                            fit: BoxFit.scaleDown,
                            child: IconButton.filled(
                              onPressed: _tap,
                              tooltip: label,
                              iconSize: 48,
                              padding: const EdgeInsets.all(32),
                              icon: AnimatedSwitcher(
                                duration: const Duration(milliseconds: 180),
                                child: Icon(icon, key: ValueKey(_phase)),
                              ),
                            ),
                          ),
                        ),
                        const SizedBox(height: 12),
                        ExcludeSemantics(
                          child: Text(
                            label,
                            textAlign: TextAlign.center,
                            maxLines: 2,
                            overflow: TextOverflow.ellipsis,
                          ),
                        ),
                      ],
                    ),
                  ),
                  Expanded(
                    flex: 2,
                    child: Padding(
                      padding: const EdgeInsets.symmetric(vertical: 24),
                      child: Scrollbar(
                        controller: _scroll,
                        child: SingleChildScrollView(
                          controller: _scroll,
                          child: Text(
                            _reply,
                            textAlign: TextAlign.center,
                            style: theme.textTheme.bodyLarge,
                          ),
                        ),
                      ),
                    ),
                  ),
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }
}
