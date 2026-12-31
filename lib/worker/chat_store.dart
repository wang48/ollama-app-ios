import 'dart:convert';

import 'package:shared_preferences/shared_preferences.dart';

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
  final _pending = <String, Object>{};
  List<String> get _rows => _prefs.getStringList('chats') ?? [];
  final _positions = <String, int>{};
  Map<String, ChatSummary>? _index;

  // The drawer needs titles, not the potentially large base64 attachments.
  // Cache only small summaries, and invalidate them on changes.
  Iterable<ChatSummary> get summaries => (_index ??= _readIndex()).values;

  Map<String, ChatSummary> _readIndex() {
    final result = <String, ChatSummary>{};
    final rows = _rows;
    _positions.clear();
    for (var index = 0; index < rows.length; index++) {
      try {
        final chat = _decode(rows[index]);
        final id = chat['uuid'] as String;
        _positions[id] = index;
        result[id] = (
          uuid: id,
          title: chat['title'] as String,
          model: chat['model'] as String?,
        );
      } on FormatException {
        // A bad row must not prevent other chats from opening or being
        // exported for recovery. Leave the original data intact.
      }
    }
    return result;
  }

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
    final rows = _rows;
    final index = _locate(uuid);
    return index == -1 ? null : _decode(rows[index]);
  }

  List<Map<String, dynamic>> history(String uuid) {
    final chat = find(uuid);
    return chat == null ? [] : _messages(chat);
  }

  ChatSummary? summary(String uuid) => (_index ??= _readIndex())[uuid];

  Future<void> _write(List<String> rows) async {
    _index = null;
    if (!await _prefs.setStringList('chats', rows)) {
      throw StateError('Could not save conversations');
    }
  }

  Future<void> create(String uuid, String title) async {
    final rows = _rows;
    if (_locate(uuid) != -1) return;
    rows.insert(
        0, jsonEncode({'uuid': uuid, 'title': title, 'messages': '[]'}));
    await _write(rows);
  }

  Future<void> rename(String uuid, String title) async {
    final rows = _rows;
    final index = _locate(uuid);
    if (index == -1 || title.trim().isEmpty) return;
    rows[index] = jsonEncode(_decode(rows[index])..['title'] = title.trim());
    await _write(rows);
  }

  Future<void> delete(String uuid) async {
    _pending.remove(uuid);
    final rows = _rows;
    final index = _locate(uuid);
    if (index == -1) return;
    rows.removeAt(index);
    await _write(rows);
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
      if (_pending[uuid] != revision) return;
      final rows = _rows;
      final index = _locate(uuid);
      if (index == -1) return;
      final chat = _decode(rows.removeAt(index));
      final previous = _messages(chat);
      final initial = previous.isNotEmpty && previous.first['role'] == 'system'
          ? previous.first
          : previous.isEmpty && system != null
              ? {'role': 'system', 'content': system}
              : null;
      chat['model'] = model;
      chat['messages'] = jsonEncode([if (initial != null) initial, ...history]);
      rows.insert(0, jsonEncode(chat));
      await _write(rows);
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
    final previous = _rows;
    _pending.clear();
    try {
      await _write(rows);
      _importRevision++;
    } catch (_) {
      // SharedPreferences updates its memory cache even if the platform fails.
      await _write(previous);
      rethrow;
    }
  }
}
