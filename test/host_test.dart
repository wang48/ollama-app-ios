import 'dart:async';
import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:ollama_app/l10n/gen/app_localizations.dart';
import 'package:ollama_app/main.dart' as app;
import 'package:ollama_app/settings/host.dart';
import 'package:ollama_app/worker/clients.dart';
import 'package:ollama_app/worker/host.dart';
import 'package:ollama_app/worker/draft_store.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'preferences_failure.dart';

const server = 'https://example.org/ollama';
const headers = {'Authorization': 'Bearer test'};
const body = '{"models":[]}';

void main() {
  testWidgets('failed server save restores credentials and model together',
      (tester) async {
    await prepareServer();
    final previous = app.prefs!;
    await DraftStore(previous).save({'A': 'private'}, 'A');
    app.prefs = FailingPreferences(previous, 'hostHeaders');
    await showField(tester, (_) async => http.Response(body, 200));
    await enterHost(tester, 'other.local:11434');
    await tester.pumpAndSettle();
    expect(app.host, server);
    expect(previous.getString('host'), server);
    expect(hostHeaders, headers);
    expect(previous.getString('model'), 'gemma');
    expect(DraftStore(previous).read({'A'}).drafts, {'A': 'private'});
    expect(app.model, 'gemma');
    expect(app.multimodal, isTrue);
    expect(find.byIcon(Icons.link_rounded), findsOneWidget);
  });
  test('normalizes LAN endpoints, IPv6 and reverse-proxy prefixes', () {
    expect(normalizeHost(' 192.168.1.10:11434/ '), 'http://192.168.1.10:11434');
    expect(normalizeHost('[::1]:11434'), 'http://[::1]:11434');
    expect(normalizeHost('HTTPS://EXAMPLE.ORG:443/ollama/api/'), server);
    expect(normalizeHost('http://api/'), 'http://api');
    expect(normalizeHost('$server///'), server);
    expect(normalizeHost('$server/api/api/'), server);
  });

  test('rejects malformed or ambiguous server addresses without throwing', () {
    for (final input in [
      null,
      '',
      'http://',
      ':11434',
      'localhost',
      'ftp://server',
      'http://localhost:',
      'http://server:65536',
      'http://[::1',
      'http://user:pass@server',
      'http://@server',
      'http://some host',
      '$server?token=secret',
      '$server#anchor',
    ]) {
      expect(normalizeHost(input), isNull, reason: input);
    }
  });

  test('headers require strings, distinct names and valid HTTP syntax', () {
    expect(parseHostHeaders(''), isEmpty);
    expect(parseHostHeaders(jsonEncode(headers)), headers);
    for (final input in [
      '{',
      '[]',
      'null',
      '{"x":1}',
      '{"x":null}',
      '{"x":{}}',
      '{"x":"a","X":"b"}',
      '{"bad name":"abc"}',
      r'{"a":"b\r\nc:d"}',
    ]) {
      expect(parseHostHeaders(input), isNull, reason: input);
    }
  });

  test('validates the API, accepts an empty model list and refuses redirects',
      () async {
    for (final entry in <(int, String), String?>{
      (200, body): null,
      (200, 'Ollama is running'): 'host',
      (200, ''): 'host',
      (200, '{"models":null}'): 'host',
      (302, body): 'host',
      (401, ''): 'auth',
      (403, ''): 'auth',
      (429, ''): 'ratelimit',
      (504, ''): 'timeout',
    }.entries) {
      final client = MockClient((request) async {
        expect(request.url.toString(), '$server/api/tags');
        expect(request.headers['authorization'], headers['Authorization']);
        expect(request.followRedirects, isFalse);
        return http.Response(entry.key.$2, entry.key.$1);
      });
      expect(
          await checkOllamaHost(
              client, server, headers, const Duration(seconds: 1)),
          entry.value);
    }
  });

  test('timeout includes reading the response body', () async {
    final data = StreamController<List<int>>();
    final client = MockClient.streaming(
        (request, stream) async => http.StreamedResponse(data.stream, 200));
    expect(
        await checkOllamaHost(
            client, server, headers, const Duration(milliseconds: 10)),
        'timeout');
    await data.close();
  });

  test('chat clients enforce the same redirect and error handling', () async {
    await prepareServer();
    final client = createOllamaClient(client: MockClient((request) async {
      expect(request.followRedirects, isFalse);
      expect(request.headers['authorization'], headers['Authorization']);
      expect(request.url.toString(), '$server/api/tags');
      return http.Response('Unauthorized', 401);
    }));
    await expectLater(
        client.listModels(),
        throwsA(predicate<Object>(
            (error) => connectionErrorType(error) == 'auth')));
    expect(connectionErrorType(TimeoutException('')), 'timeout');
    expect(connectionErrorType(http.Response('', 429)), 'ratelimit');
  });

  testWidgets('only the latest verified address is saved', (tester) async {
    await prepareServer();
    await DraftStore(app.prefs!).save({'A': 'private'}, 'A');
    final slowResponse = Completer<http.Response>();
    await showField(tester, (request) async {
      if (request.url.host == 'example.org') return http.Response(body, 200);
      expect(request.headers.containsKey('Authorization'), isFalse);
      if (request.url.host == 'slow.local') return slowResponse.future;
      return http.Response(body, 200);
    });
    await enterHost(tester, 'slow.local:11434');
    await enterHost(tester, 'fast.local:11434/api/');
    await tester.pumpAndSettle();
    slowResponse.complete(http.Response(body, 200));
    await tester.pumpAndSettle();
    expect(app.host, 'http://fast.local:11434');
    expect(app.prefs!.getString('host'), app.host);
    expect(hostHeaders, isEmpty);
    expect(app.prefs!.getString('model'), isNull);
    expect(app.prefs!.containsKey(DraftStore.key), isFalse);
    expect(app.model, isNull);
    expect(app.multimodal, isFalse);
  });

  testWidgets(
      'failed validation and cancelled editing preserve the old configuration',
      (tester) async {
    await prepareServer();
    await showField(
        tester,
        (request) async =>
            http.Response(body, request.url.host == 'example.org' ? 200 : 401));
    await tester.tap(find.byIcon(Icons.key_rounded));
    await tester.pumpAndSettle();
    await tester.enterText(find.byType(TextFormField), '{"key":123}');
    await tester.tap(find.descendant(
        of: find.byType(AlertDialog), matching: find.byType(FilledButton)));
    await tester.pumpAndSettle();
    expect(find.byType(AlertDialog), findsOneWidget);
    await tester.tap(find.byType(TextButton));
    await tester.pumpAndSettle();
    await enterHost(tester, 'other.local:11434');
    await tester.pumpAndSettle();
    expect(app.host, server);
    expect(hostHeaders, headers);
    expect(app.model, 'gemma');
    expect(app.multimodal, isTrue);
  });

  testWidgets('only persist header edits after successful authentication',
      (tester) async {
    await prepareServer();
    final rejected = {'Authorization': 'Bearer rejected'};
    final accepted = {'Authorization': 'Bearer new'};
    await showField(
        tester,
        (request) async => http.Response(
            body,
            request.headers['authorization'] == rejected['Authorization']
                ? 403
                : 200));

    Future<void> edit(Map<String, String> value) async {
      await tester.tap(find.byIcon(Icons.key_rounded));
      await tester.pumpAndSettle();
      await tester.enterText(find.byType(TextFormField), jsonEncode(value));
      await tester.tap(find.descendant(
          of: find.byType(AlertDialog), matching: find.byType(FilledButton)));
      await tester.pumpAndSettle();
    }

    await edit(rejected);
    expect(hostHeaders, headers);
    await edit(accepted);
    expect(hostHeaders, accepted);
    expect(app.model, 'gemma');
  });

  testWidgets(
      'opening empty settings does not contact a default server and late results are ignored after disposal',
      (tester) async {
    SharedPreferences.setMockInitialValues({});
    app.prefs = await SharedPreferences.getInstance();
    app.host = null;
    final lateResult = Completer<http.Response>();
    var requests = 0;
    await showField(tester, (request) {
      requests++;
      return lateResult.future;
    });
    expect(requests, 0);
    await enterHost(tester, 'localhost:11434');
    expect(requests, 1);
    await tester.pumpWidget(const SizedBox());
    lateResult.complete(http.Response(body, 200));
    await tester.pumpAndSettle();
    expect(app.host, isNull);
    expect(app.prefs!.containsKey('host'), isFalse);
  });
}

Future<void> prepareServer() async {
  SharedPreferences.setMockInitialValues({
    'enableHaptic': false,
    'host': server,
    'hostHeaders': jsonEncode(headers),
    'model': 'gemma',
    'multimodal': true,
  });
  app.prefs = await SharedPreferences.getInstance();
  app.host = server;
  app.model = 'gemma';
  app.multimodal = true;
}

Future<void> showField(WidgetTester tester, MockClientHandler handler) async {
  await tester.pumpWidget(MaterialApp(
    localizationsDelegates: AppLocalizations.localizationsDelegates,
    supportedLocales: AppLocalizations.supportedLocales,
    home: Scaffold(body: HostField(createClient: () => MockClient(handler))),
  ));
  await tester.pumpAndSettle();
}

Future<void> enterHost(WidgetTester tester, String address) async {
  await tester.enterText(find.byType(TextField), address);
  await tester.pump();
  await tester.tap(find.byIcon(Icons.link_rounded));
  await tester.pump();
}
