import 'dart:async';
import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:ollama_app/l10n/gen/app_localizations.dart';
import 'package:ollama_app/widgets/model_picker.dart';
import 'package:ollama_dart/ollama_dart.dart' as llama;

void main() {
  testWidgets('fetches only tags until the user chooses a model',
      (tester) async {
    final requests = <http.Request>[];
    ModelChoice? choice;
    await openPicker(tester, (request) async {
      requests.add(request);
      if (request.url.path == '/api/tags') {
        return modelList(['gemma:7b', 'llava:latest', 'gemma:2b']);
      }
      return http.Response('{"capabilities":["vision"]}', 200);
    }, onChoice: (value) => choice = value);
    expect(requests.single.url.path, '/api/tags');
    expect(find.text('gemma:7b'), findsOneWidget);
    expect(find.text('gemma:2b'), findsOneWidget);
    await tester.tap(find.text('llava:latest'));
    await tester.pumpAndSettle();
    expect(requests.length, 2);
    expect(requests.last.url.path, '/api/show');
    expect(jsonDecode(requests.last.body)['model'], 'llava:latest');
    expect(choice, (name: 'llava:latest', vision: true));
  });

  testWidgets('uses vision information from tags without a second request',
      (tester) async {
    var count = 0;
    ModelChoice? choice;
    await openPicker(tester, (request) async {
      count++;
      return http.Response(
          '{"models":[{"model":"vl:latest","details":'
          '{"families":["clip"],"parameter_size":"7B","quantization_level":"Q4"}}]}',
          200);
    }, onChoice: (value) => choice = value);
    expect(find.text('7B · Q4'), findsOneWidget);
    await tester.tap(find.text('vl'));
    await tester.pumpAndSettle();
    expect(count, 1);
    expect(choice, (name: 'vl:latest', vision: true));
  });

  testWidgets('empty model list keeps the add action available',
      (tester) async {
    ModelChoice? choice;
    await openPicker(tester, (_) async => modelList([]),
        onChoice: (value) => choice = value);
    expect(find.text('No models found'), findsOneWidget);
    await tester.tap(find.byIcon(Icons.add_rounded));
    await tester.pumpAndSettle();
    expect(choice, (name: '', vision: false));
  });

  testWidgets('search filters locally by name or tag without refetching',
      (tester) async {
    var calls = 0;
    await openPicker(tester, (_) async {
      calls++;
      return modelList(['llama:7b', 'llava:3b', 'gemma:2b', 'a', 'b', 'c']);
    });
    await tester.enterText(find.byType(TextField), '  GEMMA ');
    await tester.pumpAndSettle();
    expect(find.text('gemma'), findsOneWidget);
    expect(find.text('llama'), findsNothing);
    await tester.enterText(find.byType(TextField), '7B');
    await tester.pumpAndSettle();
    expect(find.text('llama'), findsOneWidget);
    expect(find.text('gemma'), findsNothing);
    await tester.enterText(find.byType(TextField), 'no-match');
    await tester.pumpAndSettle();
    expect(find.text('No models found'), findsOneWidget);
    expect(calls, 1);
  });

  testWidgets('failed listing can retry and a missing show API is optional',
      (tester) async {
    var attempts = 0;
    ModelChoice? choice;
    await openPicker(tester, (request) async {
      if (request.url.path == '/api/show') return http.Response('', 404);
      attempts++;
      if (attempts == 1) return http.Response('', 500);
      if (attempts == 2) return http.Response('', 429);
      return modelList(['test:latest']);
    }, onChoice: (value) => choice = value);
    expect(find.byIcon(Icons.refresh), findsOneWidget);
    await tester.tap(find.byIcon(Icons.refresh));
    await tester.pumpAndSettle();
    expect(attempts, 2);
    await tester.tap(find.byIcon(Icons.refresh));
    await tester.pumpAndSettle();
    expect(attempts, 3);
    await tester.tap(find.text('test'));
    await tester.pumpAndSettle();
    expect(choice, (name: 'test:latest', vision: false));
  });

  testWidgets('a dismissed picker ignores late capability responses',
      (tester) async {
    final pending = Completer<http.Response>();
    await openPicker(tester, (request) async {
      if (request.url.path == '/api/show') return pending.future;
      return modelList(['model']);
    });
    await tester.tap(find.text('model'));
    await tester.pump();
    await tester.binding.handlePopRoute();
    await tester.pumpAndSettle();
    pending.complete(http.Response('{"capabilities":["vision"]}', 200));
    await tester.pumpAndSettle();
    expect(find.text('Open'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets('long tags fit on a small screen and preserve the full model ID',
      (tester) async {
    tester.view.devicePixelRatio = 1;
    tester.view.physicalSize = const Size(320, 568);
    addTearDown(tester.view.reset);
    final name = 'registry.local:11434/team/model:${"very-long-tag-" * 12}';
    ModelChoice? choice;
    await openPicker(tester, (request) async {
      if (request.url.path == '/api/show') return http.Response('{}', 200);
      return modelList([name, 'second:7b']);
    }, showTags: true, selected: name, onChoice: (value) => choice = value);
    expect(find.byIcon(Icons.check_rounded), findsOneWidget);
    expect(tester.getSize(find.text(name)).height, lessThan(100));
    await tester.tap(find.text(name));
    await tester.pumpAndSettle();
    expect(choice?.name, name);
  });

  testWidgets('a registry port is not treated as a model tag', (tester) async {
    await openPicker(tester,
        (_) async => modelList(['registry.local:11434/team/test:latest']));
    expect(find.text('registry.local:11434/team/test'), findsOneWidget);
  });

  testWidgets('search remains usable in landscape with the keyboard visible',
      (tester) async {
    tester.view.devicePixelRatio = 1;
    tester.view.physicalSize = const Size(568, 320);
    addTearDown(tester.view.reset);
    await openPicker(
        tester, (_) async => modelList(['a', 'b', 'c', 'd', 'e', 'f']));
    await tester.enterText(find.byType(TextField), 'f');
    tester.view.viewInsets = const FakeViewPadding(bottom: 190);
    await tester.pumpAndSettle();
    expect(tester.takeException(), isNull);
    final row =
        find.descendant(of: find.byType(ListTile), matching: find.text('f'));
    expect(row.hitTestable(), findsOneWidget);
  });
}

http.Response modelList(List<String> names) => http.Response(
    jsonEncode({
      'models': names.map((name) => {'model': name}).toList()
    }),
    200);

Future<void> openPicker(WidgetTester tester, MockClientHandler handler,
    {bool showTags = false,
    String? selected,
    ValueChanged<ModelChoice?>? onChoice}) async {
  final client = llama.OllamaClient(client: MockClient(handler));
  await tester.pumpWidget(MaterialApp(
    localizationsDelegates: AppLocalizations.localizationsDelegates,
    supportedLocales: AppLocalizations.supportedLocales,
    home: Scaffold(
      body: Builder(
          builder: (context) => TextButton(
                onPressed: () async {
                  final result = await showModalBottomSheet<ModelChoice>(
                    context: context,
                    isScrollControlled: true,
                    useSafeArea: true,
                    showDragHandle: true,
                    builder: (_) => ModelPicker(
                      client: client,
                      timeout: const Duration(seconds: 3),
                      selected: selected,
                      showTags: showTags,
                      recommended: const ['gemma'],
                    ),
                  );
                  onChoice?.call(result);
                },
                child: const Text('Open'),
              )),
    ),
  ));
  await tester.tap(find.text('Open'));
  await tester.pumpAndSettle();
}
