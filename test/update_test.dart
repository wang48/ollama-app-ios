import 'dart:async';
import 'dart:convert';

import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:ollama_app/l10n/gen/app_localizations.dart';
import 'package:ollama_app/main.dart' as app;
import 'package:ollama_app/settings/about.dart';
import 'package:ollama_app/worker/update.dart';
import 'package:shared_preferences/shared_preferences.dart';

http.Response _release(String version, {int id = 6752573799}) =>
    http.Response.bytes(
      utf8.encode(jsonEncode({
        'results': [
          {
            'trackId': id,
            'version': version,
            'releaseNotes': '修复了问题',
            'trackViewUrl': 'https://example.org/wrong-app',
          },
        ],
      })),
      200,
    );

UpdateChecker _checker(MockClientHandler handler,
        {String installed = '1.2.0+9', Duration? timeout}) =>
    UpdateChecker(
      createClient: () => MockClient(handler),
      readVersion: () async => installed,
      timeout: timeout,
    );

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  final ios = TargetPlatformVariant.only(TargetPlatform.iOS);

  setUp(() async {
    SharedPreferences.setMockInitialValues({'enableHaptic': false});
    app.prefs = await SharedPreferences.getInstance();
  });

  test('only an iOS opt-in enables startup lookup', () async {
    debugDefaultTargetPlatformOverride = TargetPlatform.iOS;
    addTearDown(() => debugDefaultTargetPlatformOverride = null);
    expect(await checkUpdate(), isFalse);
    expect(appUpdates.status, UpdateStatus.idle);
    debugDefaultTargetPlatformOverride = TargetPlatform.android;
    await app.prefs!.setBool(autoCheckKey, true);
    expect(await checkUpdate(), isFalse);
    expect(appUpdates.status, UpdateStatus.idle);
  });

  test('compares versions numerically and only opens the fixed App Store ID',
      () async {
    final service = _checker((request) async {
      expect(request.url.host, 'itunes.apple.com');
      expect(request.url.path, '/lookup');
      expect(request.url.queryParameters['id'], '6752573799');
      expect(request.headers.containsKey('Authorization'), isFalse);
      return _release('v1.10');
    });
    expect(await service.check(), isTrue);
    expect(service.status, UpdateStatus.available);
    expect(service.latest, '1.10.0');
    expect(service.notes, '修复了问题');
    expect(
        storePage.toString(), 'https://apps.apple.com/app/getoai/id6752573799');
  });

  test(
      'coalesces concurrent checks and bypasses a fresh cache on manual refresh',
      () async {
    var requests = 0;
    Future<http.Response> lookup(http.Request _) async {
      requests++;
      return _release('1.2.0');
    }

    final first = _checker(lookup);
    expect(await Future.wait([first.check(), first.check()]), [false, false]);
    expect(first.status, UpdateStatus.current);
    expect(requests, 1);
    final next = _checker(lookup, installed: '1.1.0');
    expect(await next.check(automatic: true), isTrue);
    expect(requests, 1);
    await next.check();
    expect(requests, 2);
  });

  test('ignores expired, invalid and other-region cached results', () async {
    var requests = 0;
    final service = _checker((_) async {
      requests++;
      return _release('1.2.0');
    });
    for (final value in [
      '{',
      '{"checked":0}',
      '{"checked":${DateTime.now().millisecondsSinceEpoch},"country":"ZZ","version":"3.0"}'
    ]) {
      await app.prefs!.setString('appStoreRelease', value);
      expect(await service.check(automatic: true), isFalse);
      expect(service.status, UpdateStatus.current);
    }
    expect(requests, 3);
  });

  test('invalid and rate-limited results are retryable and never cached',
      () async {
    for (final response in [
      http.Response('{', 200),
      http.Response('{"results":[]}', 200),
      http.Response('{"results":{}}', 200),
      http.Response('oops', 500),
      _release('3.0', id: 1),
      _release('3.0.x'),
      _release('2.0.0.7'),
      http.Response('', 429),
    ]) {
      var attempts = 0;
      final service =
          _checker((_) async => ++attempts == 1 ? response : _release('1.2.0'));
      expect(await service.check(), isFalse);
      expect(
          service.status,
          response.statusCode == 429
              ? UpdateStatus.rateLimited
              : UpdateStatus.failed);
      expect(app.prefs!.containsKey('appStoreRelease'), isFalse);
      await service.check(automatic: true);
      expect(service.status, UpdateStatus.current);
      await app.prefs!.remove('appStoreRelease');
    }
  });

  test('a timed-out response cannot replace a later successful result',
      () async {
    final pending = Completer<http.Response>();
    var attempts = 0;
    final service = _checker(
        (_) async => ++attempts == 1 ? await pending.future : _release('1.8.0'),
        timeout: const Duration(milliseconds: 20));
    expect(await service.check(), isFalse);
    expect(service.status, UpdateStatus.failed);
    expect(await service.check(), isTrue);
    pending.complete(_release('1.0'));
    await Future<void>.delayed(Duration.zero);
    expect(service.latest, '1.8.0');
  });

  testWidgets(
      'About is offline until asked, then shows version and release notes',
      (tester) async {
    var calls = 0;
    final checker = _checker((_) async {
      calls++;
      return _release('1.3.0');
    });
    await _about(tester, checker);
    expect(find.text('GetOAI · App Store'), findsOneWidget);
    expect(find.textContaining('1.2.0'), findsOneWidget);
    expect(calls, 0);
    await tester.tap(find.text('Check for updates'));
    await tester.pumpAndSettle();
    expect(calls, 1);
    await tester.tap(find.textContaining('1.3.0'));
    await tester.pumpAndSettle();
    expect(find.text('修复了问题'), findsOneWidget);
    await tester.tap(find.text('Cancel'));
    await tester.pumpAndSettle();
    expect(find.byType(AlertDialog), findsNothing);
  }, variant: ios);

  testWidgets('closing About while package info or lookup is pending is safe',
      (tester) async {
    final version = Completer<String>();
    final checker = UpdateChecker(readVersion: () => version.future);
    await _about(tester, checker);
    await tester.pumpWidget(const SizedBox());
    version.complete('1.2');
    await tester.pumpAndSettle();
    expect(tester.takeException(), isNull);

    final data = Completer<http.Response>();
    final service = _checker((_) => data.future);
    await _about(tester, service);
    await tester.tap(find.text('Check for updates'));
    await tester.pump();
    await tester.pumpWidget(const SizedBox());
    data.complete(_release('1.3'));
    await tester.pumpAndSettle();
    expect(tester.takeException(), isNull);
  }, variant: ios);
}

Future<void> _about(WidgetTester tester, UpdateChecker updates) async {
  await tester.pumpWidget(MaterialApp(
    localizationsDelegates: AppLocalizations.localizationsDelegates,
    supportedLocales: AppLocalizations.supportedLocales,
    home: ScreenSettingsAbout(updates: updates),
  ));
  await tester.pumpAndSettle();
}
