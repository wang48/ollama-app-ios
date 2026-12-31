import 'dart:async';
import 'dart:convert';

import 'package:file_selector/file_selector.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:ollama_app/l10n/gen/app_localizations.dart';
import 'package:ollama_app/main.dart' as app;
import 'package:ollama_app/settings/export.dart';
import 'package:ollama_app/worker/chat_store.dart';
import 'package:shared_preferences/shared_preferences.dart';

void main() {
  final original = jsonEncode({'uuid': 'old', 'title': '原来', 'messages': '[]'});
  final replacement =
      jsonEncode({'uuid': 'new', 'title': '新的', 'messages': '[]'});

  Future<void> open(WidgetTester tester, ScreenSettingsExport page) async {
    SharedPreferences.setMockInitialValues({
      'enableHaptic': false,
      'chats': [original],
    });
    app.prefs = await SharedPreferences.getInstance();
    app.chatUuid = 'old';
    await tester.pumpWidget(MaterialApp(
      localizationsDelegates: AppLocalizations.localizationsDelegates,
      supportedLocales: AppLocalizations.supportedLocales,
      locale: const Locale('en'),
      home: Scaffold(body: Builder(builder: (context) {
        return TextButton(
          onPressed: () => Navigator.push<void>(
              context, MaterialPageRoute(builder: (_) => page)),
          child: const Text('settings'),
        );
      })),
    ));
    await tester.tap(find.text('settings'));
    await tester.pumpAndSettle();
  }

  XFile backup(String content) =>
      XFile.fromData(utf8.encode(content), path: 'backup.json');

  Future<void> tap(WidgetTester tester, String label) async {
    await tester.tap(find.text(label));
    await tester.pumpAndSettle();
  }

  testWidgets('import asks before replacing and returns to settings only',
      (tester) async {
    await open(
        tester,
        ScreenSettingsExport(
          pickBackup: () async => backup(jsonEncode([replacement])),
        ));
    await tap(tester, 'Import chats');
    expect(find.text('backup.json'), findsOneWidget);
    await tap(tester, 'Cancel');
    expect(app.prefs!.getStringList('chats'), [original]);
    expect(app.chatUuid, 'old');
    await tap(tester, 'Import chats');
    await tap(tester, 'Replace chats');
    expect(find.text('settings'), findsOneWidget);
    expect(find.text('Chats imported successfully'), findsOneWidget);
    expect(app.chatUuid, isNull);
    expect(ChatStore(app.prefs!).summaries.single.title, '新的');
  });

  testWidgets('cancelled picker and invalid file preserve existing chats',
      (tester) async {
    XFile? selected;
    await open(tester, ScreenSettingsExport(pickBackup: () async => selected));
    await tap(tester, 'Import chats');
    expect(find.byType(AlertDialog), findsNothing);
    expect(find.byType(SnackBar), findsNothing);
    selected = backup('{invalid}');
    await tap(tester, 'Import chats');
    await tap(tester, 'Replace chats');
    expect(find.textContaining('Could not read or save'), findsOneWidget);
    expect(app.prefs!.getStringList('chats'), [original]);
    expect(app.chatUuid, 'old');
    expect(find.text('Import chats'), findsOneWidget);
  });

  testWidgets('export waits for storage and keeps UTF-8 legacy backup format',
      (tester) async {
    final saved = Completer<bool>();
    String? exported;
    String? filename;
    await open(tester, ScreenSettingsExport(saveBackup: (name, bytes) {
      filename = name;
      exported = utf8.decode(bytes);
      return saved.future;
    }));
    await tester.tap(find.text('Export chats'));
    await tester.pump();
    expect(filename, endsWith('.json'));
    expect(jsonDecode(exported!), [original]);
    expect(find.byType(SnackBar), findsNothing);
    expect(find.byType(LinearProgressIndicator), findsOneWidget);
    saved.complete(true);
    await tester.pumpAndSettle();
    expect(find.text('Chats exported successfully'), findsOneWidget);
    expect(find.byType(LinearProgressIndicator), findsNothing);
  });

  testWidgets('late picker result after navigation cannot replace data',
      (tester) async {
    final selection = Completer<XFile?>();
    await open(
        tester, ScreenSettingsExport(pickBackup: () => selection.future));
    await tester.tap(find.text('Import chats'));
    await tester.pump();
    await tester.pageBack();
    await tester.pumpAndSettle();
    selection.complete(backup(jsonEncode([replacement])));
    await tester.pumpAndSettle();
    expect(find.byType(AlertDialog), findsNothing);
    expect(app.prefs!.getStringList('chats'), [original]);
    expect(tester.takeException(), isNull);
  });
}
