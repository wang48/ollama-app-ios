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
  test('failed writes roll back the eager cache before the next edit',
      () async {
    final memory = _ControlledPreferences();
    final chats = ChatStore(memory);
    await chats.create('one', 'Committed');
    final before = chats.exportRows;
    final completion = memory.pauseNextWrite();
    final first = chats.delete('one');
    await memory.writing;
    expect(chats.exportRows, before);
    expect(chats.summary('one')?.title, 'Committed');

    final second = chats.rename('one', 'Follow-up');
    completion.complete(false);
    await expectLater(first, throwsA(isA<ChatWriteException>()));
    await second;
    expect(chats.summary('one')?.title, 'Follow-up');
    expect(memory.getStringList('chats'), chats.exportRows);
  });

  test('a failed replace cannot roll back a concurrent message save', () async {
    final memory = _ControlledPreferences();
    final chats = ChatStore(memory);
    await chats.create('one', 'Original');
    final completion = memory.pauseNextWrite();
    final importing = chats.importBackup(jsonEncode([chat('two', [])]));
    await memory.writing;
    expect(chats.importing, isTrue);
    expect(chats.summary('two'), isNull);
    final pending = chats.save('one', 'demo', () async => [text('New')]);
    completion.completeError(StateError('no space'));
    await expectLater(importing, throwsA(isA<ChatWriteException>()));
    await pending;
    expect(chats.importing, isFalse);
    expect(chats.importRevision, 0);
    expect(chats.summaries.single.title, 'Original');
    expect(chats.history('one').single, text('New'));
  });

  test('updates begun during import cannot change a reused ID', () async {
    final memory = _ControlledPreferences();
    final chats = ChatStore(memory);
    await chats.create('one', 'Original');
    final title = Completer<String>();
    final previous = chats.generateTitle('one', () => title.future);
    final completion = memory.pauseNextWrite();
    final importing = chats.importBackup(jsonEncode([
      chat('one', [text('Imported')]),
    ]));
    await memory.writing;
    title.complete('Previous title');
    final stale = [
      previous,
      chats.rename('one', 'Temporary'),
      chats.save('one', 'demo', () async => [text('Stale')]),
      chats.create('other', 'Stale'),
    ];
    completion.complete(true);
    await importing;
    await Future.wait(stale);
    expect(chats.importRevision, 1);
    expect(chats.summaries.single.title, 'Chat one');
    expect(chats.history('one').single, text('Imported'));
  });

  test('older title requests never win, even after ID reuse', () async {
    final first = Completer<String>();
    final previous = store.generateTitle('one', () => first.future);
    await store.generateTitle('one', () async => 'Latest');
    first.complete('Stale');
    await previous;
    expect(store.summary('one')?.title, 'Latest');

    final second = Completer<String>();
    final reused = store.generateTitle('one', () => second.future);
    await store.delete('one');
    await store.create('one', 'Latest');
    second.complete('From deleted chat');
    await reused;
    expect(store.summary('one')?.title, 'Latest');
  });
}

/// Mirrors SharedPreferences' eager in-memory mutation while the platform
/// channel is in flight. Tests control the next platform response.
class _ControlledPreferences implements SharedPreferences {
  List<String>? _rows;
  Completer<bool>? _pending;
  late Completer<void> _started;

  Future<void> get writing => _started.future;

  Completer<bool> pauseNextWrite() {
    _started = Completer<void>();
    return _pending = Completer<bool>();
  }

  @override
  Object? get(String key) => null;

  @override
  List<String>? getStringList(String key) => _rows?.toList();

  @override
  Future<bool> setStringList(String key, List<String> value) async {
    _rows = value.toList();
    final pending = _pending;
    if (pending == null) return true;
    _pending = null;
    _started.complete();
    return pending.future;
  }

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}
