import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:flutter_tts/flutter_tts.dart';
import 'package:permission_handler/permission_handler.dart';
import 'package:speech_to_text/speech_to_text.dart';

// Both plugins use process-wide platform channels. Only the active voice
// session should own callbacks, even if the user reopens voice settings.
final recognizer = SpeechToText();
final synthesizer = FlutterTts();

enum VoiceAccess { ready, denied, settings, unavailable }

List<Permission> voicePermissions(TargetPlatform platform) => [
      Permission.microphone,
      if (platform == TargetPlatform.iOS || platform == TargetPlatform.macOS)
        Permission.speech,
      if (platform == TargetPlatform.android) Permission.bluetoothConnect,
    ];

Future<VoiceAccess> prepareVoice({
  bool request = false,
  bool Function()? canRequest,
}) async {
  try {
    for (final permission in voicePermissions(defaultTargetPlatform)) {
      var status = await permission.status;
      if (request && status.isDenied && (canRequest?.call() ?? true)) {
        status = await permission.request();
      }
      if (status.isRestricted) return VoiceAccess.unavailable;
      if (status.isPermanentlyDenied) return VoiceAccess.settings;
      if (!status.isGranted) return VoiceAccess.denied;
    }
    if (await recognizer.initialize()) return VoiceAccess.ready;
  } on Exception {
    // The speech service may be missing or disabled on this device.
  }
  return VoiceAccess.unavailable;
}

String _languageTag(String id) => id.replaceAll('_', '-').toLowerCase();

/// Preserve the native identifier when matching saved locales or TTS voices.
/// Some iOS voices omit the script subtag, e.g. zh_Hans_CN vs zh-CN.
String? matchVoiceLocale(String? locale, Iterable<String> available) {
  if (locale == null || locale.isEmpty) return null;
  final tag = _languageTag(locale);
  for (final id in available) {
    if (_languageTag(id) == tag) return id;
  }
  final parts = tag.split('-');
  if (parts.length == 3 && parts[1].length == 4) {
    return matchVoiceLocale('${parts.first}-${parts.last}', available);
  }
  return null;
}

Future<({List<LocaleName> languages, LocaleName? selected})> voiceLocales(
  String? preferred,
) async {
  final languages = await recognizer.locales();
  final id =
      matchVoiceLocale(preferred, languages.map((item) => item.localeId));
  final selected = id == null
      ? await recognizer.systemLocale()
      : languages.firstWhere((language) => language.localeId == id);
  return (languages: languages, selected: selected);
}

Future<List<String>> spokenLanguages() async {
  try {
    final values = await synthesizer.getLanguages;
    if (values is List) return values.whereType<String>().toList();
  } on Exception {
    // Recognition still works without a text-to-speech engine.
  }
  return const [];
}

/// Punctuation is optional. Some models translate the transcript or answer
/// the question instead, so never replace the user's words in that case.
String punctuatedTranscript(String original, String candidate) {
  final punctuation = RegExp(r'\p{P}', unicode: true);
  final whitespace = RegExp(r'\s+');
  String words(String value) =>
      value.replaceAll(punctuation, '').replaceAll(whitespace, ' ').trim();
  final input = words(original);
  if (input.isEmpty || input != words(candidate)) return original;
  // A minus sign or decimal separator changes the value of a number, even
  // though both can look like harmless punctuation.
  final number = RegExp(r'[+-]?\d+(?:[.,:/]\d+)*');
  List<String?> numbers(String value) =>
      number.allMatches(value).map((match) => match[0]).toList();
  return listEquals(numbers(original), numbers(candidate))
      ? candidate.trim()
      : original;
}

/// A single recognition turn. Finish once on a final result, a tap or silence.
/// The recognizer retains the last result listener until another listen call,
/// so clear the UI callback when the turn ends.
class VoiceCapture {
  // The plugin has only one native recognizer and no ID on result events.
  // Replacing its callbacks before cancel completes can turn stale words
  // from the previous recording into the next message.
  static VoiceCapture? _owner;
  final _released = Completer<void>();
  final _result = Completer<String>();
  ValueChanged<String>? _onText;
  Timer? _silence;
  String _text = '';

  Future<String> listen(String? locale, ValueChanged<String> onText) async {
    if (_result.isCompleted) return '';
    if (_owner == this) {
      throw StateError('Each voice capture can only listen once');
    }
    final previous = _owner;
    _owner = this;
    try {
      if (previous != null) {
        previous.cancel();
        await previous._released.future;
      }
      if (_result.isCompleted) return '';
      return await _record(locale, onText);
    } finally {
      if (_owner == this) _owner = null;
      _released.complete();
    }
  }

  Future<String> _record(String? locale, ValueChanged<String> onText) async {
    _onText = onText;
    recognizer.errorListener = (_) => cancel();
    recognizer.statusListener = (status) {
      // iOS also reports done when recognition fails with no final result.
      if (status == SpeechToText.doneStatus) cancel();
    };
    _silence = Timer(const Duration(seconds: 6), finish);
    try {
      final listening = recognizer.listen(
        localeId: locale,
        listenOptions: SpeechListenOptions(listenMode: ListenMode.dictation),
        onResult: (result) {
          if (_result.isCompleted) return;
          if (result.recognizedWords != _text) {
            _text = result.recognizedWords;
            _onText?.call(_text);
            _silence?.cancel();
            _silence = Timer(const Duration(seconds: 3), finish);
          }
          if (result.finalResult) finish();
        },
      );
      // A slow native startup must not delay cancellation on app background.
      await Future.any([listening, _result.future]);
      return await _result.future;
    } finally {
      cancel();
      _silence?.cancel();
      _onText = null;
      recognizer.errorListener = null;
      recognizer.statusListener = null;
      await recognizer.cancel();
    }
  }

  void finish() {
    if (!_result.isCompleted) _result.complete(_text.trim());
  }

  void cancel() {
    if (!_result.isCompleted) _result.complete('');
  }
}
