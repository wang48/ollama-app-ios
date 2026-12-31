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

final _openTag = RegExp('<think>', caseSensitive: false);
final _closeTag = RegExp('</think>', caseSensitive: false);
final _reasoningComment = RegExp(r'<!--reasoning:([A-Za-z0-9+/=]+)-->');

// A stream can split either tag across chunks. Hide only a possible tag suffix
// while waiting for the next chunk. A final answer may legitimately end in <.
String _withoutPartialTag(String text) {
  final offset = text.lastIndexOf('<');
  if (offset < 0 || text.length - offset >= 8) return text;
  final suffix = text.substring(offset).toLowerCase();
  return ('<think>'.startsWith(suffix) && suffix != '<think>') ||
          '</think>'.startsWith(suffix)
      ? text.substring(0, offset)
      : text;
}

ReasoningPayload parseRawAssistantText(
  String rawText, {
  bool streaming = false,
}) {
  final text = streaming ? _withoutPartialTag(rawText) : rawText;
  final start = _openTag.firstMatch(text);
  if (start == null) {
    return ReasoningPayload(
      reasoning: '',
      answer: text.trim(),
      thinkClosed: false,
    );
  }

  final end = text.indexOf(_closeTag, start.end);
  final before = text.substring(0, start.start).trim();
  if (end == -1) {
    return ReasoningPayload(
      reasoning: text.substring(start.end).trim(),
      answer: before,
      thinkClosed: false,
    );
  }

  final after = text.substring(end + '</think>'.length).trim();
  return ReasoningPayload(
    reasoning: text.substring(start.end, end).trim(),
    answer: [before, after].where((part) => part.isNotEmpty).join('\n\n'),
    thinkClosed: true,
  );
}

/// Merge Ollama's native thinking field and older inline tags. Parse once per
/// rendered update, not per network chunk, and never fall back to the unparsed
/// response while the model is still thinking.
class ReplyBuffer {
  final _content = StringBuffer();
  final _thinking = StringBuffer();
  final _elapsed = Stopwatch()..start();
  int? _thinkingEndedAt;

  void add(String content, {String? thinking}) {
    if (thinking != null && thinking.isNotEmpty) _thinking.write(thinking);
    if (_thinking.isNotEmpty && content.trim().isNotEmpty) {
      _thinkingEndedAt ??= _elapsed.elapsedMilliseconds;
    }
    _content.write(content);
  }

  ReasoningPayload snapshot({required bool done}) {
    final inline = parseRawAssistantText(_content.toString(), streaming: !done);
    final reasoning = inline.reasoning.isNotEmpty
        ? inline.reasoning
        : _thinking.toString().trim();
    if (reasoning.isEmpty) return inline;
    final closed = done || inline.thinkClosed || _thinkingEndedAt != null;
    if (closed) _thinkingEndedAt ??= _elapsed.elapsedMilliseconds;
    return inline.copyWith(
      reasoning: reasoning,
      thinkClosed: closed,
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

String stripReasoningComment(String text) =>
    text.replaceAll(_reasoningComment, '');

/// Older conversations can contain raw tags or a saved reasoning comment.
String assistantAnswer(String text) =>
    parseRawAssistantText(stripReasoningComment(text)).answer;
