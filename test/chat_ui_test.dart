import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_chat_types/flutter_chat_types.dart' as types;
import 'package:flutter_test/flutter_test.dart';
import 'package:ollama_app/l10n/gen/app_localizations.dart';
import 'package:ollama_app/widgets/chat_sidebar.dart';
import 'package:ollama_app/widgets/chat_composer.dart';
import 'package:ollama_app/widgets/chat_message.dart';
import 'package:ollama_app/worker/reasoning.dart';

Widget localized(Widget child, {String language = 'en'}) => MaterialApp(
      locale: Locale(language),
      localizationsDelegates: AppLocalizations.localizationsDelegates,
      supportedLocales: AppLocalizations.supportedLocales,
      home: Scaffold(body: child),
    );

void main() {
  testWidgets('first launch has a localized connection action on small screens',
      (tester) async {
    await tester.binding.setSurfaceSize(const Size(320, 280));
    addTearDown(() => tester.binding.setSurfaceSize(null));
    var opened = false;
    await tester.pumpWidget(localized(
        ChatWelcome(
          connected: false,
          selected: false,
          onSetup: () => opened = true,
        ),
        language: 'zh'));
    await tester.pumpAndSettle();
    await tester.ensureVisible(find.text('连接 Ollama'));
    await tester.tap(find.text('连接 Ollama'));
    expect(opened, isTrue);
  });

  testWidgets('stop and retry preserve the next draft and do not resubmit',
      (tester) async {
    final controller = TextEditingController();
    addTearDown(controller.dispose);
    String? sent;
    var stops = 0;
    var retries = 0;
    Widget composer(bool busy) => localized(ChatComposer(
          controller: controller,
          onSend: (value) => sent = value,
          onStop: busy ? () => stops++ : null,
          onRetry: busy ? null : () => retries++,
        ));
    await tester.pumpWidget(composer(true));
    await tester.enterText(find.byType(TextField), '  draft  ');
    await tester.tap(find.byTooltip('Stop generating'));
    expect(stops, 1);
    await tester.pumpWidget(composer(false));
    await tester.tap(find.text('Retry response'));
    expect(retries, 1);
    expect(sent, isNull);
    expect(controller.text, '  draft  ');
    await tester.tap(find.byIcon(Icons.arrow_upward_rounded));
    expect(sent, 'draft');
  });

  testWidgets('drawer searches titles and model tags without case sensitivity',
      (tester) async {
    String? active;
    await tester.pumpWidget(localized(ChatSidebar(
      chats: const [
        (uuid: 'a', title: 'Work', model: 'llama:7b'),
        (uuid: 'b', title: '周末', model: 'Demo:latest')
      ],
      current: 'a',
      onSelect: (id) => active = id,
      onDelete: (_) async => false,
      onRename: null,
      onSettings: null,
      onNew: () {},
      tip: null,
      onNextTip: () {},
    )));
    await tester.enterText(find.byType(TextField), 'DEMO');
    await tester.pumpAndSettle();
    expect(find.text('Work'), findsNothing);
    await tester.tap(find.text('周末'));
    expect(active, 'b');
    await tester.enterText(find.byType(TextField), 'work');
    await tester.pumpAndSettle();
    expect(find.text('Work'), findsOneWidget);
  });

  testWidgets('reasoning starts folded and is readable on demand',
      (tester) async {
    final text = assistantMessageText(ReasoningPayload(
        answer: 'Answer',
        reasoning: 'Thought',
        thinkClosed: true,
        durationMs: 1200));
    await tester.pumpWidget(localized(ChatMessage(
        fromUser: false,
        message: types.TextMessage(
            author: const types.User(id: 'assistant'), id: '1', text: text))));
    expect(find.text('Thought'), findsNothing);
    await tester.tap(find.text('Reasoning · 1.2s'));
    await tester.pumpAndSettle();
    expect(find.byType(SelectableText), findsOneWidget);
  });

  testWidgets('copy includes Markdown but excludes private reasoning',
      (tester) async {
    final messenger = tester.binding.defaultBinaryMessenger;
    String? clipboard;
    messenger.setMockMethodCallHandler(SystemChannels.platform, (call) async {
      if (call.method == 'Clipboard.setData') {
        clipboard = call.arguments['text'];
      }
      return null;
    });
    addTearDown(() =>
        messenger.setMockMethodCallHandler(SystemChannels.platform, null));
    final text = assistantMessageText(ReasoningPayload(
        answer: '**Answer**', reasoning: 'Private', thinkClosed: true));
    await tester.pumpWidget(localized(ChatMessage(
        fromUser: false,
        message: types.TextMessage(
            author: const types.User(id: 'assistant'), id: '1', text: text))));
    await tester.tap(find.byIcon(Icons.copy_rounded));
    await tester.pumpAndSettle();
    expect(clipboard, '**Answer**');
    expect(find.text('Answer copied'), findsOneWidget);
  });

  testWidgets('Markdown images wait for user consent', (tester) async {
    await tester.pumpWidget(localized(const ChatMessage(
        fromUser: false,
        message: types.TextMessage(
            author: types.User(id: 'assistant'),
            id: '1',
            text: '![remote](https://images.example.org/picture.png)'))));
    await tester.pumpAndSettle();
    expect(find.byType(Image), findsNothing);
    expect(find.textContaining('images.example.org'), findsOneWidget);
  });
}
