import 'dart:convert';
import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_chat_types/flutter_chat_types.dart' as types;
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:ollama_app/l10n/gen/app_localizations.dart';
import 'package:ollama_app/main.dart' as app;
import 'package:ollama_app/worker/setter.dart';
import 'package:shared_preferences/shared_preferences.dart';

void main() {
  testWidgets(
      'cancelling a stalled model pull keeps the selected chat and model',
      (tester) async {
    SharedPreferences.setMockInitialValues({
      'enableHaptic': false,
      'host': 'http://localhost:11434',
      'model': 'old',
    });
    app.prefs = await SharedPreferences.getInstance();
    app.host = 'http://localhost:11434';
    app.model = 'old';
    app.chatUuid = 'original';
    await tester.pumpWidget(const MaterialApp(
      localizationsDelegates: AppLocalizations.localizationsDelegates,
      supportedLocales: AppLocalizations.supportedLocales,
      home: Scaffold(body: Text('home')),
    ));
    final stalled = StreamController<List<int>>();
    final paths = <String>[];
    final operation = http.runWithClient(
      () => addModel(tester.element(find.text('home')), (change) => change()),
      () => MockClient.streaming((request, _) async {
        paths.add(request.url.path);
        return http.StreamedResponse(
            request.url.path == '/api/pull'
                ? stalled.stream
                : Stream.value(utf8.encode('{"models":[]}')),
            200);
      }),
    );
    await tester.pumpAndSettle();
    await tester.enterText(find.byType(TextField), 'large-model');
    await tester.tap(find.byIcon(Icons.check_rounded));
    await tester.pumpAndSettle();
    await tester.tap(find.byType(FilledButton));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 300));
    await tester.tap(find.byType(TextButton));
    await tester.pumpAndSettle();
    await operation;
    expect(paths, ['/api/tags', '/api/pull']);
    expect(app.model, 'old');
    expect(app.chatUuid, 'original');
    expect(find.byType(AlertDialog), findsNothing);
    unawaited(stalled.close());
  });

  for (final success in [false, true]) {
    testWidgets(
        'download changes the active model only after verification ($success)',
        (tester) async {
      const address = 'https://ollama.example.org';
      SharedPreferences.setMockInitialValues({
        'enableHaptic': false,
        'host': address,
        'model': 'old',
      });
      app.prefs = await SharedPreferences.getInstance();
      app.chatUuid = 'original';
      app.host = address;
      app.model = 'old';
      app.messages = [
        types.TextMessage(author: app.user, id: 'first', text: 'Existing chat'),
      ];
      await tester.pumpWidget(const MaterialApp(
        localizationsDelegates: AppLocalizations.localizationsDelegates,
        supportedLocales: AppLocalizations.supportedLocales,
        home: Scaffold(body: Text('home')),
      ));
      final context = tester.element(find.text('home'));
      var pulled = false;
      final calls = <String>[];
      final operation = http.runWithClient(
        () => addModel(context, (change) => change()),
        () => MockClient((request) async {
          expectSync(request.url.origin, address);
          calls.add(request.url.path);
          if (request.url.path == '/api/pull') {
            expectSync(jsonDecode(request.body)['model'], 'new');
            pulled = true;
            return http.Response(
                '{"status":"pulling manifest","total":0}\n{"status":"success"}\n',
                200);
          }
          if (request.url.path == '/api/show') {
            return http.Response('{"capabilities":["vision"]}', 200);
          }
          return http.Response(
              jsonEncode({
                'models': [
                  {'model': 'old'},
                  if (pulled && success) {'model': 'new:latest'},
                ],
              }),
              200);
        }),
      );
      await tester.pumpAndSettle();
      await tester.enterText(find.byType(TextField), ' new ');
      await tester.tap(find.byIcon(Icons.check_rounded));
      await tester.pumpAndSettle();
      expect(pulled, isFalse);
      expect(find.byType(AlertDialog), findsOneWidget);
      await tester.tap(find.byType(FilledButton));
      await tester.pumpAndSettle();
      await operation;
      expect(find.byType(AlertDialog), findsNothing);
      expect(calls,
          ['/api/tags', '/api/pull', '/api/tags', if (success) '/api/show']);
      expect(app.model, success ? 'new:latest' : 'old');
      expect(app.prefs!.getString('model'), app.model);
      expect(app.chatUuid, success ? null : 'original');
      expect(app.messages.length, success ? 0 : 1);
      if (success) expect(app.multimodal, isTrue);
    });
  }
}
