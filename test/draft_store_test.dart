import 'dart:async';
import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:ollama_app/worker/draft_store.dart';
import 'package:ollama_app/worker/chat_store.dart';
import 'preferences_failure.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  test('failed draft save restores the previous draft and permits retry',
      () async {
    SharedPreferences.setMockInitialValues({});
    final prefs = await SharedPreferences.getInstance();
    await DraftStore(prefs).save({'a': 'old'}, 'a');
    final store = DraftStore(FailingPreferences(prefs, DraftStore.key));
    await expectLater(store.save({'a': 'new'}, 'a'), throwsStateError);
    expect(store.read({'a'}).drafts, {'a': 'old'});
    await store.save({'a': 'retry'}, 'a');
    expect(store.read({'a'}).drafts, {'a': 'retry'});
  });
  test('drafts restore only known chats and retain an unsent new chat',
      () async {
    SharedPreferences.setMockInitialValues({});
    final prefs = await SharedPreferences.getInstance();
    final store = DraftStore(prefs);
    await store.save({null: 'new', 'known': '你好', 'deleted': 'old'}, 'known');
    final restored = DraftStore(prefs).read({'known'});
    expect(restored.active, 'known');
    expect(restored.drafts, {null: 'new', 'known': '你好'});
    final first = store.save({'known': 'first'}, 'known');
    final last = store.save({'known': 'last'}, 'known');
    await Future.wait([first, last]);
    expect(store.read({'known'}).drafts, {'known': 'last'});
  });

  test('a successful backup clears drafts for reused IDs before returning',
      () async {
    SharedPreferences.setMockInitialValues({});
    final prefs = await SharedPreferences.getInstance();
    final chats = ChatStore(prefs);
    final drafts = DraftStore(prefs);
    await chats.create('same', 'Original');
    await drafts.save({'same': 'private', null: 'new'}, 'same');
    await expectLater(chats.importBackup('{}'), throwsFormatException);
    expect(drafts.read({'same'}).drafts['same'], 'private');
    await chats.importBackup(jsonEncode([
      {'uuid': 'same', 'title': 'Replacement', 'messages': '[]'}
    ]));
    expect(chats.summary('same')?.title, 'Replacement');
    expect(prefs.containsKey(DraftStore.key), isFalse);
    expect(drafts.read({'same'}).active, isNull);
    expect(drafts.read({'same'}).drafts, isEmpty);
  });

  test(
      'lifecycle writes queued during replacement cannot resurrect stale drafts',
      () async {
    SharedPreferences.setMockInitialValues({});
    final prefs = await SharedPreferences.getInstance();
    final drafts = DraftStore(prefs);
    await drafts.save({'same': 'old'}, 'same');
    final commit = Completer<void>();
    final started = Completer<void>();
    final replacing = DraftStore(prefs).replaceHistory(() async {
      started.complete();
      await commit.future;
    });
    await started.future;
    expect(prefs.containsKey(DraftStore.key), isFalse);
    final stale = drafts.save({'same': 'stale'}, 'same');
    commit.complete();
    await Future.wait([replacing, stale]);
    expect(drafts.read({'same'}).drafts, isEmpty);
    await drafts.save({'same': 'after'}, 'same');
    expect(drafts.read({'same'}).drafts, {'same': 'after'});
  });

  test('a rejected replacement restores prior drafts and permits a retry',
      () async {
    SharedPreferences.setMockInitialValues({});
    final prefs = await SharedPreferences.getInstance();
    final drafts = DraftStore(prefs);
    await drafts.save({'same': 'old'}, 'same');
    await expectLater(
      drafts.replaceHistory(() async => throw StateError('disk full')),
      throwsStateError,
    );
    expect(drafts.read({'same'}).drafts, {'same': 'old'});
    expect(drafts.revision, 0);
    await drafts.replaceHistory(() async {});
    expect(drafts.read({'same'}).drafts, isEmpty);
    expect(drafts.revision, 1);
  });

  test('malformed or outdated drafts cannot prevent launching', () async {
    for (final value in [
      'invalid',
      '[]',
      jsonEncode({
        'active': [],
        'drafts': {'a': 2}
      })
    ]) {
      SharedPreferences.setMockInitialValues({DraftStore.key: value});
      final store = DraftStore(await SharedPreferences.getInstance());
      expect(store.read({'a'}).active, isNull);
      expect(store.read({'a'}).drafts, isEmpty);
    }
  });
}
