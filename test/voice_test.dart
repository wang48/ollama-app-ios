import 'dart:convert';

import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:ollama_app/l10n/gen/app_localizations.dart';
import 'package:ollama_app/main.dart' show prefs;
import 'package:ollama_app/screen_voice.dart';
import 'package:ollama_app/settings/voice.dart';
import 'package:ollama_app/worker/voice.dart';
import 'package:permission_handler/permission_handler.dart';
import 'package:shared_preferences/shared_preferences.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  final messenger =
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
  const permissions = MethodChannel('flutter.baseflow.com/permissions/methods');
  const speech = MethodChannel('plugin.csdcorp.com/speech_to_text');
  const tts = MethodChannel('flutter_tts');
  final requests = <int>[];
  final calls = <String>[];
  var access = PermissionStatus.denied;

  setUp(() {
    access = PermissionStatus.denied;
    requests.clear();
    calls.clear();
    messenger.setMockMethodCallHandler(permissions, (call) async {
      if (call.method == 'checkPermissionStatus') return access.index;
      if (call.method == 'requestPermissions') {
        final id = (call.arguments as List).single as int;
        requests.add(id);
        return {id: PermissionStatus.granted.index};
      }
      throw MissingPluginException();
    });
    messenger.setMockMethodCallHandler(speech, (call) async {
      calls.add(call.method);
      if (call.method == 'locales') return ['en_US:English', 'zh_CN:中文'];
      return true;
    });
    messenger.setMockMethodCallHandler(tts, (call) async {
      if (call.method == 'getLanguages') return ['en-US', 'zh-CN'];
      return 1;
    });
  });

  tearDown(() {
    debugDefaultTargetPlatformOverride = null;
    messenger.setMockMethodCallHandler(permissions, null);
    messenger.setMockMethodCallHandler(speech, null);
    messenger.setMockMethodCallHandler(tts, null);
    prefs = null;
  });

  Future<void> open(WidgetTester tester, Widget page) async {
    SharedPreferences.setMockInitialValues({'enableHaptic': false});
    prefs = await SharedPreferences.getInstance();
    await tester.pumpWidget(
      MaterialApp(
        localizationsDelegates: AppLocalizations.localizationsDelegates,
        supportedLocales: AppLocalizations.supportedLocales,
        locale: const Locale('en'),
        home: page,
      ),
    );
    await tester.pumpAndSettle();
  }

  Future<void> transcript(String words, {bool done = false}) async {
    final result = jsonEncode({
      'alternates': [
        {'recognizedWords': words, 'confidence': 1},
      ],
      'finalResult': done,
    });
    await messenger.handlePlatformMessage(
      speech.name,
      speech.codec.encodeMethodCall(MethodCall('textRecognition', result)),
      null,
    );
  }

  test(
    'iOS prompts only on request, for microphone and speech in order',
    () async {
      debugDefaultTargetPlatformOverride = TargetPlatform.iOS;
      expect(await prepareVoice(), VoiceAccess.denied);
      expect(requests, isEmpty);
      expect(calls, isEmpty);
      expect(await prepareVoice(request: true), VoiceAccess.ready);
      expect(requests, [Permission.microphone.value, Permission.speech.value]);
    },
  );

  test(
    'denied and restricted access do not re-prompt or start speech',
    () async {
      access = PermissionStatus.permanentlyDenied;
      expect(await prepareVoice(request: true), VoiceAccess.settings);
      access = PermissionStatus.restricted;
      expect(await prepareVoice(request: true), VoiceAccess.unavailable);
      expect(requests, isEmpty);
      expect(calls, isEmpty);
    },
  );

  test('locale matching preserves the device ID and respects region', () {
    expect(matchVoiceLocale('en_US', ['en-GB', 'en-US']), 'en-US');
    expect(matchVoiceLocale('ZH-hans-cn', ['zh-TW', 'zh_CN']), 'zh_CN');
    expect(
      matchVoiceLocale('zh_Hans_CN', ['zh-CN', 'zh-Hans-CN']),
      'zh-Hans-CN',
    );
    expect(matchVoiceLocale('pt-BR', ['pt_PT']), isNull);
    expect(matchVoiceLocale(null, ['en-US']), isNull);
  });

  test('punctuation never replaces speech with a model answer', () {
    expect(punctuatedTranscript('你好世界', '你好，世界。'), '你好，世界。');
    expect(punctuatedTranscript('how are you', 'how are you?'), 'how are you?');
    expect(punctuatedTranscript('how are you', 'I am fine.'), 'how are you');
    expect(punctuatedTranscript('send 10', 'send 100.'), 'send 10');
    expect(punctuatedTranscript('keep me', ''), 'keep me');
  });

  testWidgets('silence submits the latest words exactly once', (tester) async {
    access = PermissionStatus.granted;
    expect(await prepareVoice(), VoiceAccess.ready);
    final updates = <String>[];
    final result = VoiceCapture().listen('en_US', updates.add);
    await tester.pump();
    await transcript('hello');
    await tester.pump(const Duration(seconds: 2));
    await transcript('hello world');
    await tester.pump(const Duration(seconds: 2));
    expect(calls, isNot(contains('cancel')));
    await tester.pump(const Duration(seconds: 1));
    expect(await result, 'hello world');
    await transcript('late callback', done: true);
    expect(updates, ['hello', 'hello world']);
    expect(calls.where((method) => method == 'cancel'), hasLength(1));
    expect(recognizer.statusListener, isNull);
    expect(recognizer.errorListener, isNull);
  });

  testWidgets('cancel discards partial speech and ignores late results', (
    tester,
  ) async {
    access = PermissionStatus.granted;
    expect(await prepareVoice(), VoiceAccess.ready);
    final capture = VoiceCapture();
    final updates = <String>[];
    final result = capture.listen('en_US', updates.add);
    await tester.pump();
    await transcript('discard');
    capture.cancel();
    await tester.pump();
    await transcript('too late', done: true);
    expect(await result, isEmpty);
    expect(updates, ['discard']);
    expect(calls.last, 'cancel');
  });

  testWidgets('final speech ends listening without a timeout', (tester) async {
    access = PermissionStatus.granted;
    expect(await prepareVoice(), VoiceAccess.ready);
    final result = VoiceCapture().listen('zh_CN', (_) {});
    await tester.pump();
    await transcript('你好', done: true);
    await tester.pump();
    expect(await result, '你好');
    expect(calls.last, 'cancel');
  });

  testWidgets(
    'settings ask on enable, then persist the selected locale',
    (tester) async {
      await open(tester, const ScreenSettingsVoice());
      expect(requests, isEmpty);
      await tester.tap(find.text('Enable voice mode'));
      await tester.pumpAndSettle();
      expect(prefs!.getBool('voiceModeEnabled'), isTrue);
      expect(find.text('English'), findsOneWidget);
      expect(find.text('Text-to-speech not supported'), findsNothing);
      await tester.tap(find.text('English'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('中文'));
      await tester.pumpAndSettle();
      expect(prefs!.getString('voiceLanguage'), 'zh_CN');
    },
    variant: TargetPlatformVariant.only(TargetPlatform.iOS),
  );

  testWidgets(
    'backgrounding stops recognition without restarting on resume',
    (tester) async {
      access = PermissionStatus.granted;
      await open(tester, const ScreenVoice());
      await transcript('partial speech');
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.inactive);
      await tester.pump();
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
      await tester.pumpAndSettle();
      expect(calls.last, 'cancel');
      expect(find.text('Start listening'), findsOneWidget);
      await transcript('should be ignored', done: true);
      await tester.pump();
      expect(find.text('should be ignored'), findsNothing);
    },
    variant: TargetPlatformVariant.only(TargetPlatform.iOS),
  );

  testWidgets(
    'leaving the voice screen releases the microphone',
    (tester) async {
      access = PermissionStatus.granted;
      await open(tester, const ScreenVoice());
      expect(calls.last, 'listen');
      await transcript('unfinished phrase');
      await tester.pump();
      expect(find.text('unfinished phrase'), findsOneWidget);
      await tester.pumpWidget(const SizedBox.shrink());
      await tester.pump();
      await transcript('late callback', done: true);
      expect(calls.last, 'cancel');
      expect(tester.takeException(), isNull);
    },
    variant: TargetPlatformVariant.only(TargetPlatform.iOS),
  );
}
