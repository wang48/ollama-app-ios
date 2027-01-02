import 'dart:convert';

import 'package:shared_preferences/shared_preferences.dart';

/// Drafts stay on this device and are never included in chat backups.
class DraftStore {
  DraftStore._(this.preferences);
  static final _instances = Expando<DraftStore>();
  factory DraftStore(SharedPreferences preferences) =>
      _instances[preferences] ??= DraftStore._(preferences);

  final SharedPreferences preferences;
  static const key = 'chatDrafts';
  Future<void> _tail = Future.value();
  int _revision = 0;
  int get revision => _revision;

  ({Map<String?, String> drafts, String? active}) read(Set<String> chats) {
    try {
      final raw = preferences.get(key);
      final value = jsonDecode(raw is String ? raw : '{}');
      if (value is! Map) throw const FormatException();
      final entries = value['drafts'];
      return (
        drafts: {
          if (entries is Map)
            for (final entry in entries.entries)
              if (entry.key is String &&
                  (entry.key == '' || chats.contains(entry.key)) &&
                  entry.value is String &&
                  (entry.value as String).trim().isNotEmpty)
                entry.key == '' ? null : entry.key as String:
                    entry.value as String,
        },
        active:
            chats.contains(value['active']) ? value['active'] as String : null,
      );
    } on FormatException {
      return (drafts: {}, active: null);
    }
  }

  Future<void> save(Map<String?, String> drafts, String? active) {
    final snapshot = jsonEncode({
      'active': active,
      'drafts': {
        for (final entry in drafts.entries) entry.key ?? '': entry.value
      },
    });
    final revision = _revision;
    return _enqueue(() async {
      // A lifecycle flush requested during import still belongs to the old
      // history, even if its write runs after a successful replacement.
      if (revision != _revision) return;
      final before = preferences.get(key);
      if (snapshot == before) return;
      try {
        if (!await preferences.setString(key, snapshot)) {
          throw StateError('Could not save drafts');
        }
      } catch (_) {
        await _restore(before);
        rethrow;
      }
    });
  }

  /// Clear drafts before replacing a backup or switching servers. On success,
  /// even an immediate restart cannot reattach drafts to reused IDs. Restore
  /// them if the surrounding operation fails.
  Future<void> replaceHistory(Future<void> Function() commit) =>
      _enqueue(() async {
        final before = preferences.get(key);
        try {
          if (before != null && !await preferences.remove(key)) {
            throw StateError('Could not clear drafts');
          }
          await commit();
          _revision++;
        } catch (_) {
          if (before != null) await _restore(before);
          rethrow;
        }
      });

  Future<void> _restore(Object? before) async {
    // SharedPreferences mutates its in-memory cache before disk completes.
    try {
      if (before is String) {
        await preferences.setString(key, before);
      } else {
        await preferences.remove(key);
      }
    } catch (_) {
      // Keep the original error when the platform still refuses writes.
    }
  }

  Future<void> _enqueue(Future<void> Function() operation) {
    final result = _tail.then((_) => operation());
    _tail = result.catchError((Object _) {});
    return result;
  }
}
