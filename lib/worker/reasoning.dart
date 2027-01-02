import 'dart:convert';

class ReasoningPayload {
  ReasoningPayload({
    required this.reasoning,
    required this.answer,
    required this.thinkClosed,
    this.durationMs,
  });

  final String reasoning;
  final String answer;
  final bool thinkClosed;
  final int? durationMs;

  ReasoningPayload copyWith({
    String? reasoning,
    String? answer,
    bool? thinkClosed,
    int? durationMs,
  }) {
    return ReasoningPayload(
      reasoning: reasoning ?? this.reasoning,
      answer: answer ?? this.answer,
      thinkClosed: thinkClosed ?? this.thinkClosed,
      durationMs: durationMs ?? this.durationMs,
    );
  }

  Map<String, dynamic> toJson() => {
        "reasoning": reasoning,
        "answer": answer,
        "thinkClosed": thinkClosed,
        if (durationMs != null) "durationMs": durationMs,
      };

  static ReasoningPayload fromJson(Map<String, dynamic> json) {
    return ReasoningPayload(
      reasoning: json["reasoning"] as String? ?? "",
      answer: json["answer"] as String? ?? "",
      thinkClosed: json["thinkClosed"] as bool? ?? false,
      durationMs: json["durationMs"] as int?,
    );
  }
}

final _reasoningComment = RegExp(r'<!--reasoning:([A-Za-z0-9+/=]+)-->');
final _tag = RegExp(r'</?think>', caseSensitive: false);

/// Cache the trimmed snapshot until this channel changes. Once thinking ends,
/// each subsequent answer refresh can reuse the same reasoning string.
class _Channel {
  final _buffer = StringBuffer();
  String? _cached;
  bool _newSection = false;

  String get text => _cached ??= _buffer.toString().trim();

  void write(String value) {
    if (value.isEmpty) return;
    if (_newSection) {
      value = value.trimLeft();
      if (value.isEmpty) return;
      final previous = text;
      _buffer.clear();
      if (previous.isNotEmpty) _buffer.write('$previous\n\n');
      _newSection = false;
    }
    _buffer.write(value);
    _cached = null;
  }

  void endSection() => _newSection = _buffer.isNotEmpty;
}

/// Split legacy inline thoughts incrementally. Only a possible tag suffix
/// (at most seven characters) needs to be inspected again on the next chunk.
class _InlineText {
  final answer = _Channel();
  final reasoning = _Channel();
  String _carry = '';
  bool started = false;
  bool thinking = false;
  bool get closed => started && !thinking;
  _Channel get _current => thinking ? reasoning : answer;

  void add(String chunk, {bool finalChunk = false}) {
    final text = _carry.isEmpty ? chunk : _carry + chunk;
    _carry = '';
    if (!text.contains('<')) {
      _current.write(text);
      return;
    }

    var offset = 0;
    for (final tag in _tag.allMatches(text)) {
      final closing = text[tag.start + 1] == '/';
      if (closing != thinking) continue;
      _current.write(text.substring(offset, tag.start));
      _current.endSection();
      started = true;
      thinking = !closing;
      offset = tag.end;
    }
    var end = text.length;
    if (!finalChunk) {
      final start = text.lastIndexOf('<');
      final expected = thinking ? '</think>' : '<think>';
      if (start >= offset &&
          end - start < expected.length &&
          expected.startsWith(text.substring(start).toLowerCase())) {
        _carry = text.substring(start);
        end = start;
      }
    }
    _current.write(text.substring(offset, end));
  }
}

ReasoningPayload parseRawAssistantText(String rawText,
    {bool streaming = false}) {
  if (!rawText.contains('<')) {
    return ReasoningPayload(
        reasoning: '', answer: rawText.trim(), thinkClosed: false);
  }
  final inline = _InlineText()..add(rawText, finalChunk: !streaming);
  return ReasoningPayload(
    reasoning: inline.reasoning.text,
    answer: inline.answer.text,
    thinkClosed: inline.closed,
  );
}

/// Merge native thinking and legacy tags without re-scanning the conversation
/// on every frame. Emit a complete string only for a rendered update.
class ReplyBuffer {
  final _inline = _InlineText();
  final _native = _Channel();
  final _elapsed = Stopwatch()..start();
  int? _thinkingEndedAt;

  void add(String content, {String? thinking}) {
    if (thinking != null) _native.write(thinking);
    if (content.isEmpty) return;
    _inline.add(content);
    if (_inline.thinking) {
      _thinkingEndedAt = null;
    } else if (_inline.closed ||
        (_native._buffer.isNotEmpty && content.trim().isNotEmpty)) {
      _thinkingEndedAt ??= _elapsed.elapsedMilliseconds;
    }
  }

  ReasoningPayload snapshot({required bool done}) {
    if (done) _inline.add('', finalChunk: true);
    final reasoning = _inline.reasoning.text.isNotEmpty
        ? _inline.reasoning.text
        : _native.text;
    if (done && reasoning.isNotEmpty) {
      _thinkingEndedAt ??= _elapsed.elapsedMilliseconds;
    }
    return ReasoningPayload(
      reasoning: reasoning,
      answer: _inline.answer.text,
      thinkClosed: _inline.closed || _thinkingEndedAt != null,
      durationMs: _thinkingEndedAt,
    );
  }
}

String encodeReasoningComment(
  ReasoningPayload payload, {
  bool includeAnswer = true,
}) {
  final data = payload.toJson();
  if (!includeAnswer) data.remove('answer');
  final encoded = base64Encode(utf8.encode(jsonEncode(data)));
  return '<!--reasoning:$encoded-->';
}

/// Keep the legacy comment format without storing the entire answer twice.
String assistantMessageText(ReasoningPayload payload) {
  if (payload.reasoning.isEmpty) return payload.answer;
  return payload.answer + encodeReasoningComment(payload, includeAnswer: false);
}

ReasoningPayload? decodeReasoningComment(String text,
    {Map<String, dynamic>? metadata}) {
  final live = metadata?['reasoning'];
  if (live is ReasoningPayload) return live;
  final match = _reasoningComment.firstMatch(text);
  if (match == null) return null;
  try {
    final data = jsonDecode(utf8.decode(base64Decode(match.group(1)!)))
        as Map<String, dynamic>;
    data['answer'] ??= stripReasoningComment(text);
    return ReasoningPayload.fromJson(data);
  } on FormatException {
    return null;
  } on TypeError {
    return null;
  }
}

String stripReasoningComment(String text) => text.contains('<!--reasoning:')
    ? text.replaceAll(_reasoningComment, '')
    : text;

/// Older conversations can contain raw tags or a saved reasoning comment.
String assistantAnswer(String text) =>
    parseRawAssistantText(stripReasoningComment(text)).answer;
