import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:ollama_app/l10n/gen/app_localizations.dart';
import 'package:ollama_app/main.dart' as app;
import 'package:ollama_app/settings/host.dart';
import 'package:ollama_app/widgets/chat_composer.dart';
import 'package:ollama_app/widgets/chat_message.dart';
import 'package:ollama_app/widgets/edit_sheet.dart';
import 'package:ollama_app/worker/chat_store.dart';
import 'package:shared_preferences/shared_preferences.dart';

String _chat(String name) => jsonEncode({
      'uuid': name,
      'title': 'Chat $name',
      'model': 'llama:latest',
      'messages': jsonEncode([
        {'role': 'user', 'content': 'Question $name'},
        {'role': 'assistant', 'content': 'Answer $name'},
      ]),
    });

Future<void> _home(WidgetTester tester,
    {bool configured = true, Size size = const Size(390, 800)}) async {
  tester.view.devicePixelRatio = 1;
  tester.view.physicalSize = size;
  addTearDown(tester.view.resetPhysicalSize);
  addTearDown(tester.view.resetDevicePixelRatio);
  SharedPreferences.setMockInitialValues({
    'checkUpdateOnSettingsOpen': false,
    'enableHaptic': false,
    if (configured) ...{
      'host': 'http://localhost:11434/api/',
      'model': 'llama:latest',
      'chats': [_chat('A'), _chat('B')],
    },
  });
  app.prefs = await SharedPreferences.getInstance();
  app.chatUuid = null;
  app.messages = [];
  app.settingsOpen = false;
  await tester.pumpWidget(const MaterialApp(
    localizationsDelegates: AppLocalizations.localizationsDelegates,
    supportedLocales: AppLocalizations.supportedLocales,
    home: app.MainApp(),
  ));
  await tester.pumpAndSettle();
}

Future<void> _open(WidgetTester tester, String title) async {
  await tester.tap(find.byIcon(Icons.menu));
  await tester.pumpAndSettle();
  await tester.tap(find.text(title));
  await tester.pumpAndSettle();
}

void main() {
  final ios = TargetPlatformVariant.only(TargetPlatform.iOS);
  final input = find.descendant(
      of: find.byType(ChatComposer), matching: find.byType(TextField));

  testWidgets('first launch opens settings with the message draft intact',
      (tester) async {
    await _home(tester, configured: false, size: const Size(320, 568));
    expect(find.byIcon(Icons.settings_outlined), findsOneWidget);
    expect(find.byIcon(Icons.restart_alt_rounded), findsNothing);
    expect(find.byIcon(Icons.keyboard_arrow_down_rounded), findsNothing);
    await tester.enterText(input, 'before setup');
    await tester.pump();
    await tester.tap(find.byIcon(Icons.arrow_upward_rounded));
    await tester.pumpAndSettle();
    expect(find.byType(HostField), findsOneWidget);
    await tester.pageBack();
    await tester.pumpAndSettle();
    expect(find.text('before setup'), findsOneWidget);
    expect(app.messages, isEmpty);
  }, variant: ios);

  testWidgets('drafts belong to a conversation and edits survive switching',
      (tester) async {
    await _home(tester);
    expect(app.host, 'http://localhost:11434');
    await _open(tester, 'Chat A');
    await tester.enterText(input, 'draft A');
    await _open(tester, 'Chat B');
    expect(find.text('draft A'), findsNothing);
    await tester.enterText(input, 'draft B');
    await _open(tester, 'Chat A');
    expect(find.text('draft A'), findsOneWidget);
    await tester.longPress(find.byType(ChatMessage).last);
    await tester.pumpAndSettle();
    final edit = find.descendant(
        of: find.byType(EditSheet), matching: find.byType(TextField));
    await tester.enterText(edit, 'edited');
    await tester.tap(find.byIcon(Icons.check_rounded));
    await tester.pumpAndSettle();
    final saved = ChatStore(app.prefs!).history('A');
    expect(saved.map((e) => e['content']), contains('edited'));
    await _open(tester, 'Chat B');
    expect(find.text('draft B'), findsOneWidget);
    await _open(tester, 'Chat A');
    expect(find.text('edited', findRichText: true), findsOneWidget);
  }, variant: ios);

  testWidgets('double tapping a user turn asks before discarding later replies',
      (tester) async {
    await _home(tester);
    await _open(tester, 'Chat A');
    final store = ChatStore(app.prefs!);
    final question = find.text('Question A', findRichText: true);
    Future<void> doubleTapQuestion() async {
      await tester.tap(question);
      await tester.pump(const Duration(milliseconds: 80));
      await tester.tap(question);
      await tester.pumpAndSettle();
    }

    await doubleTapQuestion();
    final strings =
        AppLocalizations.of(tester.element(find.byType(AlertDialog)))!;
    expect(find.text(strings.truncatePrompt), findsOneWidget);
    await tester.tap(find.text(strings.deleteDialogCancel));
    await tester.pumpAndSettle();
    expect(store.history('A'), hasLength(2));
    expect(question, findsOneWidget);
    await doubleTapQuestion();
    await tester.tap(find.text(strings.deleteDialogDelete));
    await tester.pumpAndSettle();
    expect(store.find('A'), isNull);
    expect(app.messages, isEmpty);
    expect(store.history('B'), hasLength(2));
  }, variant: ios);

  testWidgets(
      'large tablet keeps history visible and delete needs confirmation',
      (tester) async {
    await _home(tester, size: const Size(1194, 834));
    expect(find.text('Chat B'), findsOneWidget);
    await tester.tap(find.text('Chat A'));
    await tester.pumpAndSettle();
    await tester.tap(find.byIcon(Icons.restart_alt_rounded));
    await tester.pumpAndSettle();
    final strings =
        AppLocalizations.of(tester.element(find.byType(AlertDialog)))!;
    await tester.tap(find.text(strings.deleteDialogCancel));
    await tester.pumpAndSettle();
    expect(app.chatUuid, 'A');
    await tester.tap(find.byIcon(Icons.restart_alt_rounded));
    await tester.pumpAndSettle();
    await tester.tap(find.text(strings.deleteDialogDelete));
    await tester.pumpAndSettle();
    expect(app.chatUuid, isNull);
    expect(find.text('Chat A'), findsNothing);
    expect(find.text('Chat B'), findsOneWidget);
  }, variant: ios);
}
