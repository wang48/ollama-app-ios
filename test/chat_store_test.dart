import 'dart:async';
import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:ollama_app/worker/chat_store.dart';
import 'package:shared_preferences/shared_preferences.dart';

Map<String, dynamic> text(String content) =>
    {'role': 'user', 'content': content};
Map<String, dynamic> chat(String id, dynamic messages) =>
    {'uuid': id, 'title': 'Chat $id', 'messages': messages};

void main() {
  late SharedPreferences prefs;
  late ChatStore store;
  setUp(() async {
    SharedPreferences.setMockInitialValues({});
    prefs = await SharedPreferences.getInstance();
    store = ChatStore(prefs);
    await store.create('one', 'Original');
  });

  test('round trips exported chats, inline lists, and image metadata',
      () async {
    final image = {
      'role': 'user',
      'type': 'image',
      'name': 'photo.jpg',
      'size': '3',
      'content': 'AQID'
    };
    final backup = jsonEncode([
      jsonEncode(chat('a', jsonEncode([image, text('Describe this')]))),
      chat('b', [text('你好')]),
    ]);
    await store.importBackup(backup);
    expect(store.summaries.map((e) => e.uuid), ['a', 'b']);
    expect(store.history('a'), [image, text('Describe this')]);
    expect(store.history('b').single['content'], '你好');
    final exported = jsonEncode(prefs.getStringList('chats'));
    await store.importBackup(exported);
    expect(store.history('a').first, image);
  });

  test('invalid or duplicate records never replace existing data', () async {
    final original = prefs.getStringList('chats');
    for (final invalid in [
      'not JSON',
      '{}',
      '[]',
      '["{}"]',
      jsonEncode([chat('a', []), chat('a', [])]),
      jsonEncode([chat('a', []), chat('b', '[3]')]),
      jsonEncode([
        chat('a', [
          {'role': 'other', 'content': 'x'}
        ])
      ]),
      jsonEncode([
        chat('a', [
          {'role': 'assistant', 'content': 0}
        ])
      ]),
      jsonEncode([
        chat('a', [
          {
            'role': 'user',
            'type': 'image',
            'content': 'invalid!',
            'name': 'a.jpg',
            'size': '12'
          }
        ])
      ]),
    ]) {
      await expectLater(store.importBackup(invalid), throwsFormatException);
      expect(prefs.getStringList('chats'), original);
    }
  });

  test('corrupt rows are preserved without blocking usable history', () async {
    await prefs
        .setStringList('chats', ['bad row', ...prefs.getStringList('chats')!]);
    expect(store.summaries.single.title, 'Original');
    expect(store.history('missing'), isEmpty);
    await store.rename('one', 'Restored');
    expect(store.summaries.single.title, 'Restored');
    expect(prefs.getStringList('chats')!.first, 'bad row');
  });

  test('a late attachment cannot overwrite a newer save or a rename', () async {
    final first = Completer<List<Map<String, dynamic>>>();
    final stale = store.save('one', 'old', () => first.future);
    await ChatStore(prefs)
        .save('one', 'new', () async => [text('Final')], system: 'Policy');
    await store.rename('one', 'Manual');
    first.complete([text('Stale')]);
    await stale;
    expect(
        store.summaries.single, (uuid: 'one', model: 'new', title: 'Manual'));
    expect(store.history('one').last, text('Final'));
    await store.save('one', 'new', () async => [text('Updated')],
        system: 'New');
    expect(store.history('one').first['content'], 'Policy');
  });

  test('save rechecks identity after deletion or import of identical ID',
      () async {
    final writing = Completer<List<Map<String, dynamic>>>();
    final pending = store.save('one', null, () => writing.future);
    await store.delete('one');
    await store.importBackup(jsonEncode([
      chat('one', [text('Backup')])
    ]));
    writing.complete([text('Stale')]);
    await pending;
    expect(store.history('one').single, text('Backup'));
  });
}
