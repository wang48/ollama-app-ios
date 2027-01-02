import 'dart:convert';

import 'package:shared_preferences/shared_preferences.dart';

import 'draft_store.dart';

class ChatWriteException implements Exception {
  const ChatWriteException(this.cause);
  final Object cause;
}

typedef ChatSummary = ({String uuid, String title, String? model});

/// Keep the original on-disk format: each preference is a JSON string whose
/// messages field is itself JSON. Some early versions used an inline list.
class ChatStore {
  ChatStore._(this._prefs);
  static final _instances = Expando<ChatStore>();
  factory ChatStore(SharedPreferences prefs) =>
      _instances[prefs] ??= ChatStore._(prefs);

  final SharedPreferences _prefs;
  int _importRevision = 0;
  int get importRevision => _importRevision;
  int _importsInFlight = 0;
  bool get importing => _importsInFlight != 0;
  final _pending = <String, Object>{};
  final _titles = <String, Object>{};
  Future<void> _writes = Future.value();
  List<String>? _beforeWrite;

  // SharedPreferences eagerly updates its cache, even if a write later fails.
  // Expose only the last committed snapshot, including during backup export.
  List<String> get exportRows =>
      _beforeWrite?.toList() ?? _prefs.getStringList('chats') ?? [];

  final _positions = <String, int>{};
  Map<String, ChatSummary> _byRow = Map.identity();
  Map<String, ChatSummary>? _index;

  // The drawer needs titles, not the potentially large base64 attachments.
  // Cache only small summaries, and invalidate them on changes.
  Iterable<ChatSummary> get summaries => (_index ??= _readIndex()).values;

  Map<String, ChatSummary> _readIndex() {
    final result = <String, ChatSummary>{};
    final rows = exportRows;
    final next = Map<String, ChatSummary>.identity();
    _positions.clear();
    for (var index = 0; index < rows.length; index++) {
      try {
        // Unchanged rows retain their String identity across preference
        // writes. Avoid decoding every conversation's images on each save.
        final row = rows[index];
        final summary = _byRow[row] ?? _summaryOf(_decode(row));
        _positions[summary.uuid] = index;
        result[summary.uuid] = next[row] = summary;
      } on FormatException {
        // A bad row must not prevent other chats from opening or being
        // exported for recovery. Leave the original data intact.
      }
    }
    _byRow = next;
    return result;
  }

  static ChatSummary _summaryOf(Map<String, dynamic> chat) => (
        uuid: chat['uuid'] as String,
        title: chat['title'] as String,
        model: chat['model'] as String?,
      );

  static Map<String, dynamic> _decode(Object? row) {
    final chat = row is String ? jsonDecode(row) : row;
    if (chat is! Map<String, dynamic> ||
        chat['uuid'] is! String ||
        (chat['uuid'] as String).trim().isEmpty ||
        chat['title'] is! String ||
        (chat['model'] != null && chat['model'] is! String) ||
        (chat['messages'] is! String && chat['messages'] is! List)) {
      throw const FormatException('Invalid conversation');
    }
    return chat;
  }

  static List<Map<String, dynamic>> _messages(Map<String, dynamic> chat,
      {bool validateImages = false}) {
    final raw = chat['messages'];
    final entries = raw is String ? jsonDecode(raw) : raw;
    if (entries is! List) throw const FormatException('Invalid history');
    final result = <Map<String, dynamic>>[];
    for (final entry in entries) {
      if (entry is! Map<String, dynamic> ||
          !const {'system', 'user', 'assistant'}.contains(entry['role']) ||
          entry['content'] is! String ||
          !const {null, 'text', 'image'}.contains(entry['type'])) {
        throw const FormatException('Invalid message');
      }
      if (entry['type'] == 'image') {
        final size = int.tryParse('${entry['size']}');
        if (entry['name'] is! String ||
            size == null ||
            size < 0 ||
            entry['content'].isEmpty ||
            entry['role'] == 'system') {
          throw const FormatException('Invalid attachment');
        }
        if (validateImages) base64Decode(entry['content'] as String);
      }
      result.add(entry);
    }
    return result;
  }

  int _locate(String uuid) {
    _index ??= _readIndex();
    return _positions[uuid] ?? -1;
  }

  Map<String, dynamic>? find(String uuid) {
    final rows = exportRows;
    final index = _locate(uuid);
    return index == -1 ? null : _decode(rows[index]);
  }

  List<Map<String, dynamic>> history(String uuid) {
    final chat = find(uuid);
    return chat == null ? [] : _messages(chat);
  }

  ChatSummary? summary(String uuid) => (_index ??= _readIndex())[uuid];

  // Serialize the read-modify-write, not just the platform call. In
  // particular a failed import must finish rolling back before the next edit.
  Future<void> _enqueue(Future<void> Function() operation) {
    final result = _writes.then((_) => operation());
    // Errors reach the originating caller without poisoning the next write.
    _writes = result.catchError((Object _) {});
    return result;
  }

  Future<void> _write(List<String> rows) async {
    final previous = _prefs.getStringList('chats');
    _beforeWrite = previous ?? [];
    try {
      if (!await _prefs.setStringList('chats', rows)) {
        throw StateError('Could not save conversations');
      }
      _index = null;
    } catch (error) {
      // Restore only this key. Reloading all preferences would discard
      // unrelated settings that might also be in the middle of a write.
      try {
        if (previous == null) {
          await _prefs.remove('chats');
        } else {
          await _prefs.setStringList('chats', previous);
        }
      } catch (_) {
        // The cache is restored synchronously even if the device still
        // refuses writes. Report the original failure to the caller.
      }
      throw ChatWriteException(error);
    } finally {
      _beforeWrite = null;
    }
  }

  Future<void> create(String uuid, String title) {
    final revision = importRevision;
    return _enqueue(() async {
      if (revision != importRevision || _locate(uuid) != -1) return;
      final rows = exportRows;
      rows.insert(
          0, jsonEncode({'uuid': uuid, 'title': title, 'messages': '[]'}));
      await _write(rows);
    });
  }

  Future<void> rename(String uuid, String title) {
    _titles.remove(uuid);
    return _rename(uuid, title);
  }

  Future<void> _rename(String uuid, String title, {Object? request}) {
    final revision = importRevision;
    return _enqueue(() async {
      if (revision != importRevision || title.trim().isEmpty) return;
      if (request != null && _titles[uuid] != request) return;
      final index = _locate(uuid);
      if (index == -1) return;
      final rows = exportRows;
      rows[index] = jsonEncode(_decode(rows[index])..['title'] = title.trim());
      await _write(rows);
    });
  }

  /// The latest title request wins. A manual rename or ID reuse invalidates
  /// it even when the new title is identical to the previous one.
  Future<void> generateTitle(
      String uuid, Future<String> Function() generate) async {
    if (importing || summary(uuid) == null) return;
    final request = _titles[uuid] = Object();
    try {
      final title = await generate();
      await _rename(uuid, title, request: request);
    } finally {
      if (_titles[uuid] == request) _titles.remove(uuid);
    }
  }

  Future<void> delete(String uuid) {
    _pending.remove(uuid);
    _titles.remove(uuid);
    final revision = importRevision;
    return _enqueue(() async {
      if (revision != importRevision) return;
      final index = _locate(uuid);
      if (index == -1) return;
      final rows = exportRows..removeAt(index);
      await _write(rows);
    });
  }

  /// Reading a picked file can finish after a later edit, rename, or delete.
  /// Commit only the latest snapshot, looking the row up again at commit time.
  Future<void> save(String uuid, String? model,
      Future<List<Map<String, dynamic>>> Function() encode,
      {String? system}) async {
    final revision = Object();
    _pending[uuid] = revision;
    try {
      final history = await encode();
      await _enqueue(() async {
        if (_pending[uuid] != revision) return;
        final rows = exportRows;
        final index = _locate(uuid);
        if (index == -1) return;
        final chat = _decode(rows.removeAt(index));
        final previous = _messages(chat);
        final initial =
            previous.isNotEmpty && previous.first['role'] == 'system'
                ? previous.first
                : previous.isEmpty && system != null
                    ? {'role': 'system', 'content': system}
                    : null;
        chat['model'] = model;
        chat['messages'] =
            jsonEncode([if (initial != null) initial, ...history]);
        rows.insert(0, jsonEncode(chat));
        await _write(rows);
      });
    } finally {
      if (_pending[uuid] == revision) _pending.remove(uuid);
    }
  }

  static List<String> validateBackup(String content) {
    final data = jsonDecode(content);
    if (data is! List || data.isEmpty) {
      throw const FormatException('No conversations');
    }
    final ids = <String>{};
    return data.map((row) {
      final chat = _decode(row);
      if (!ids.add(chat['uuid'] as String)) {
        throw const FormatException('Duplicate conversation ID');
      }
      final messages = _messages(chat, validateImages: true);
      chat['messages'] = jsonEncode(messages);
      return jsonEncode(chat);
    }).toList();
  }

  Future<void> importBackup(String content) async {
    final rows = validateBackup(content);
    _importsInFlight++;
    _titles.clear();
    try {
      await _enqueue(() async {
        await DraftStore(_prefs).replaceHistory(() => _write(rows));
        _pending.clear();
        _byRow.clear();
        _importRevision++;
      });
    } finally {
      _importsInFlight--;
    }
  }
}
