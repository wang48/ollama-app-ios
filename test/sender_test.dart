import 'dart:async';
import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter_chat_types/flutter_chat_types.dart' as types;
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:ollama_app/l10n/gen/app_localizations.dart';
import 'package:ollama_app/main.dart' as app;
import 'package:ollama_app/worker/chat_store.dart';
import 'package:ollama_app/worker/reasoning.dart';
import 'package:ollama_app/worker/sender.dart';
import 'package:ollama_app/worker/setter.dart' show loadChat;
import 'package:shared_preferences/shared_preferences.dart';

String _chunk(String content, {bool done = false, String? thinking}) =>
    jsonEncode({
      'model': 'demo',
      'created_at': '2025-01-01T00:00:00Z',
      'message': {
        'role': 'assistant',
        'content': content,
        if (thinking != null) 'thinking': thinking,
      },
      'done': done,
    });

void _update(VoidCallback change) => change();

Future<BuildContext> _prepare(WidgetTester tester, {bool stream = true}) async {
  SharedPreferences.setMockInitialValues({
    'enableHaptic': false,
    'requestType': stream ? 'stream' : 'single',
    'generateTitles': false,
  });
  app.prefs = await SharedPreferences.getInstance();
  app.host = 'https://example.invalid';
  app.model = 'demo';
  app.chatUuid = null;
  app.messages = [];
  app.chatAllowed = true;
  await tester.pumpWidget(
    const MaterialApp(
      localizationsDelegates: AppLocalizations.localizationsDelegates,
      supportedLocales: AppLocalizations.supportedLocales,
      home: Scaffold(body: Text('test')),
    ),
  );
  return tester.element(find.text('test'));
}

void main() {
  tearDown(cancelGeneration);

  testWidgets(
    'a burst of tokens produces a single refresh and a final answer',
    (tester) async {
      final context = await _prepare(tester);
      final chunks = StreamController<List<int>>();
      final updates = <(String, bool)>[];
      final result = http.runWithClient(
        () => send(
          'question',
          context,
          _update,
          onStream: (text, done) => updates.add((text, done)),
        ),
        () => MockClient.streaming(
          (_, __) async => http.StreamedResponse(chunks.stream, 200),
        ),
      );
      expect(isGenerating, isTrue);
      expect(await send('duplicate', context, _update), isEmpty);
      await tester.pump();
      chunks.add(utf8.encode('${_chunk('', thinking: 'private')}\n'));
      for (var i = 0; i < 30; i++) {
        chunks.add(utf8.encode('${_chunk('x')}\n'));
      }
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 45));
      expect(updates, [('x' * 30, false)]);
      final live = app.messages.first as types.TextMessage;
      expect(live.text, 'x' * 30);
      expect(
          decodeReasoningComment(live.text, metadata: live.metadata)?.reasoning,
          'private');

      chunks.add(utf8.encode('${_chunk('!', done: true)}\n'));
      await chunks.close();
      expect(await result, '${'x' * 30}!');
      expect(updates.last, ('${'x' * 30}!', true));
      expect(updates, hasLength(2));
      expect(isGenerating, isFalse);
      expect(app.messages, hasLength(2));
      final reply = app.messages.first as types.TextMessage;
      expect(decodeReasoningComment(reply.text)?.reasoning, 'private');
      expect(getHistoryString().last['content'], '${'x' * 30}!');
    },
  );

  testWidgets(
    'a truncated response is retryable without duplicating the prompt',
    (tester) async {
      final context = await _prepare(tester);
      final events = <(String, bool)>[];
      final first = await http.runWithClient(
        () => send(
          'question',
          context,
          _update,
          onStream: (text, done) => events.add((text, done)),
        ),
        () => MockClient((_) async => http.Response(_chunk('partial'), 200)),
      );
      expect(first, isEmpty);
      expect(events.single, ('', true));
      expect(canRetryLastMessage, isTrue);
      expect(getHistoryString().last['content'], 'partial');

      List? turns;
      final retry = await http.runWithClient(
        () => retryLastMessage(context, _update),
        () => MockClient((request) async {
          turns = jsonDecode(request.body)['messages'];
          return http.Response(_chunk('answer', done: true), 200);
        }),
      );
      expect(retry, 'answer');
      expect(turns!.map((m) => m['role']), ['system', 'user']);
      expect(getHistoryString().map((m) => m['content']), [
        'question',
        'answer',
      ]);
      expect(canRetryLastMessage, isFalse);
    },
  );

  testWidgets(
    'a cancelled delayed reply cannot overwrite a newer conversation',
    (tester) async {
      final context = await _prepare(tester, stream: false);
      final late = Completer<http.Response>();
      final old = http.runWithClient(
        () => send('old', context, _update),
        () => MockClient((_) => late.future),
      );
      await tester.pump();
      final oldId = app.chatUuid!;
      cancelGeneration();
      expect(await old, isEmpty);
      expect(app.chatAllowed, isTrue);
      app.chatUuid = null;
      app.messages = [];
      final updates = <(String, bool)>[];
      final result = await http.runWithClient(
        () => send(
          'new',
          context,
          _update,
          onStream: (text, done) => updates.add((text, done)),
        ),
        () => MockClient(
          (_) async => http.Response(
            _chunk('<think>thought</think>answer', done: true),
            200,
          ),
        ),
      );
      late.complete(http.Response(_chunk('late', done: true), 200));
      await tester.pump();
      expect(result, 'answer');
      expect(updates.single, ('answer', true));
      expect(getHistoryString(oldId).single['content'], 'old');
      expect(getHistoryString().map((m) => m['content']), ['new', 'answer']);
      expect(app.messages, hasLength(2));
    },
  );

  testWidgets('idle stream times out and leaves the prompt retryable',
      (tester) async {
    final context = await _prepare(tester);
    final stalled = Completer<http.Response>();
    final result = http.runWithClient(
      () => send('question', context, _update),
      () => MockClient((_) => stalled.future),
    );
    await tester.pump();
    await tester.pump(const Duration(seconds: 31));
    expect(isGenerating, isFalse);
    expect(await result, isEmpty);
    expect(canRetryLastMessage, isTrue);
    stalled.complete(http.Response(_chunk('late', done: true), 200));
    await tester.pump();
    expect(getHistoryString().single['content'], 'question');
  });

  testWidgets('stopping mid-stream saves pending text and reasoning',
      (tester) async {
    final context = await _prepare(tester);
    final chunks = StreamController<List<int>>();
    final result = http.runWithClient(
      () => send('question', context, _update),
      () => MockClient.streaming(
          (_, __) async => http.StreamedResponse(chunks.stream, 200)),
    );
    await tester.pump();
    chunks.add(utf8.encode('${_chunk('partial', thinking: 'why')}\n'));
    await tester.pump();
    cancelGeneration();
    await chunks.close();
    expect(await result, isEmpty);
    expect(isGenerating, isFalse);
    expect(canRetryLastMessage, isTrue);
    final stored = ChatStore(app.prefs!).history(app.chatUuid!).last;
    final payload = decodeReasoningComment(stored['content']);
    expect(payload?.reasoning, 'why');
    expect(payload?.answer, 'partial');
    expect(payload?.thinkClosed, isTrue);
  });

  testWidgets('stopping during initial creation persists the user prompt', (
    tester,
  ) async {
    final context = await _prepare(tester);
    final result = send('keep me', context, _update);
    cancelGeneration();
    await tester.pump();
    expect(await result, isEmpty);
    expect(getHistoryString().single['content'], 'keep me');
    expect(canRetryLastMessage, isTrue);
  });

  testWidgets('background titles respect chat switches and manual renames', (
    tester,
  ) async {
    await _prepare(tester);
    final store = ChatStore(app.prefs!);
    await store.create('first', 'First');
    await store.create('second', 'Second');
    for (final rename in [false, true]) {
      app.chatUuid = 'first';
      final response = Completer<http.Response>();
      final pending = http.runWithClient(
        () => setTitleAi([
          {'role': 'user', 'content': 'topic'},
        ]),
        () => MockClient((_) => response.future),
      );
      app.chatUuid = 'second';
      if (rename) await store.rename('first', 'Manual');
      response.complete(
        http.Response(_chunk('<think>secret</think>Topic', done: true), 200),
      );
      await pending;
      expect(store.find('first')?['title'], rename ? 'Manual' : 'Topic');
      expect(store.find('second')?['title'], 'Second');
    }
  });
  testWidgets('a failed retry after reopening preserves the partial answer',
      (tester) async {
    final context = await _prepare(tester);
    final store = ChatStore(app.prefs!);
    await http.runWithClient(
      () => send('question', context, _update),
      () =>
          MockClient((_) async => http.Response(_chunk('first partial'), 200)),
    );
    final id = app.chatUuid!;
    expect(store.history(id).last['interrupted'], isTrue);
    await store.create('other', 'Other');
    expect(loadChat('other', _update), isTrue);
    expect(canRetryLastMessage, isFalse);
    expect(loadChat(id, _update), isTrue);
    expect(canRetryLastMessage, isTrue);
    final retry = http.runWithClient(
      () => retryLastMessage(context, _update),
      () => MockClient((_) async => http.Response('unavailable', 503)),
    );
    await tester.pump();
    await tester.pump(const Duration(seconds: 3));
    expect(isGenerating, isFalse);
    expect(await retry, isEmpty);
    expect(store.history(id).last['content'], 'first partial');
    expect((app.messages.first as types.TextMessage).text, 'first partial');
    expect(canRetryLastMessage, isTrue);
  });

  testWidgets('a reply from before an import cannot change a reused chat ID',
      (tester) async {
    final context = await _prepare(tester, stream: false);
    final response = Completer<http.Response>();
    final call = http.runWithClient(
      () => send('old question', context, _update),
      () => MockClient((_) => response.future),
    );
    await tester.pump();
    final id = app.chatUuid!;
    final store = ChatStore(app.prefs!);
    await store.importBackup(jsonEncode([
      {
        'uuid': id,
        'title': 'Restored',
        'messages': [
          {'role': 'user', 'content': 'restored question'}
        ]
      }
    ]));
    response.complete(http.Response(_chunk('stale', done: true), 200));
    expect(await call, isEmpty);
    expect(isGenerating, isFalse);
    expect(store.history(id).single['content'], 'restored question');
    expect((app.messages.single as types.TextMessage).text, 'old question');
  });
}
